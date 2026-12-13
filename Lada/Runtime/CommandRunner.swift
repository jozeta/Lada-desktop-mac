import Foundation

public struct CommandExecutionResult: Sendable, Equatable {
    public let executablePath: String
    public let redactedCommand: String
    public let exitStatus: Int32
    public let stdout: String
    public let stderr: String
    public let durationMs: Int

    public init(
        executablePath: String,
        redactedCommand: String,
        exitStatus: Int32,
        stdout: String,
        stderr: String,
        durationMs: Int
    ) {
        self.executablePath = executablePath
        self.redactedCommand = redactedCommand
        self.exitStatus = exitStatus
        self.stdout = stdout
        self.stderr = stderr
        self.durationMs = durationMs
    }

    public var isSuccess: Bool {
        exitStatus == 0
    }

    public var combinedOutput: String {
        [stdout, stderr]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }
}

public protocol CommandExecuting: Sendable {
    func execute(
        executablePath: String,
        arguments: [String],
        environment: [String: String]?,
        stdinData: Data?,
        timeoutSeconds: TimeInterval?
    ) async throws -> CommandExecutionResult

    func stream(
        executablePath: String,
        arguments: [String],
        environment: [String: String]?,
        onStdoutLine: @escaping @Sendable (String) -> Void,
        onStderrLine: @escaping @Sendable (String) -> Void
    ) async throws -> CommandExecutionResult
}

public actor CommandRunner: CommandExecuting {
    public static let shared = CommandRunner()
    /// The most read from the pipes after a command without a cap exited.
    static let drainLimit = 64 * 1_048_576
    /// When set, a command whose stdout and stderr together pass this many bytes is killed and
    /// `execute` throws (for output an untrusted side controls, such as a VM guest over SSH).
    public let maxOutputBytes: Int?

    public init(maxOutputBytes: Int? = nil) {
        self.maxOutputBytes = maxOutputBytes
    }

    public func execute(
        executablePath: String,
        arguments: [String],
        environment: [String: String]? = nil,
        stdinData: Data? = nil,
        timeoutSeconds: TimeInterval? = 60
    ) async throws -> CommandExecutionResult {
        let start = Date()
        let correlationID = String(UUID().uuidString.prefix(8)).lowercased()
        let redactedPreview = SecretRedactor.formatCommandPreview(executable: executablePath, arguments: arguments)

        guard executablePath.hasPrefix("/") else {
            throw LadaError(
                category: .invalidConfiguration,
                explanation: "Executable path must be an absolute path: '\(executablePath)'.",
                suggestedRemediation: "Ensure runtime discovery resolves an absolute path such as `/usr/local/bin/container`.",
                isRetryable: false
            )
        }

        guard FileManager.default.isExecutableFile(atPath: executablePath) else {
            throw LadaError(
                category: .missingPrerequisites,
                explanation: "Executable not found or not executable at '\(executablePath)'.",
                suggestedRemediation: "Install Apple's `container` CLI or update the executable path in Settings → Runtime.",
                isRetryable: true
            )
        }

        StructuredLogger.shared.log(.debug, subsystem: "CommandRunner", correlationID: correlationID, "Executing: \(redactedPreview)")

        return try await withTaskCancellationHandler {
            try await runProcess(
                executablePath: executablePath,
                arguments: arguments,
                environment: environment,
                stdinData: stdinData,
                timeoutSeconds: timeoutSeconds,
                redactedPreview: redactedPreview,
                correlationID: correlationID,
                startTime: start
            )
        } onCancel: {
            StructuredLogger.shared.log(.warning, subsystem: "CommandRunner", correlationID: correlationID, "Cancelled: \(redactedPreview)")
        }
    }

    public func stream(
        executablePath: String,
        arguments: [String],
        environment: [String: String]? = nil,
        onStdoutLine: @escaping @Sendable (String) -> Void,
        onStderrLine: @escaping @Sendable (String) -> Void
    ) async throws -> CommandExecutionResult {
        let start = Date()
        let redactedPreview = SecretRedactor.formatCommandPreview(executable: executablePath, arguments: arguments)

        guard executablePath.hasPrefix("/"), FileManager.default.isExecutableFile(atPath: executablePath) else {
            throw LadaError(
                category: .missingPrerequisites,
                explanation: "Executable not found at '\(executablePath)'.",
                suggestedRemediation: "Install Apple's `container` CLI first.",
                isRetryable: true
            )
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = arguments

        var env = ProcessInfo.processInfo.environment
        let standardPaths = ["/usr/local/bin", "/opt/homebrew/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        let existingPath = env["PATH"] ?? ""
        env["PATH"] = (standardPaths + [existingPath]).filter { !$0.isEmpty }.joined(separator: ":")
        if let customEnv = environment {
            for (k, v) in customEnv { env[k] = v }
        }
        process.environment = env

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        let accumulator = StreamAccumulator()

        stdoutPipe.fileHandleForReading.readabilityHandler = { handle in
            accumulator.drainStdout(handle).forEach(onStdoutLine)
        }

        stderrPipe.fileHandleForReading.readabilityHandler = { handle in
            accumulator.drainStderr(handle).forEach(onStderrLine)
        }

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                process.terminationHandler = { proc in
                    stdoutPipe.fileHandleForReading.readabilityHandler = nil
                    stderrPipe.fileHandleForReading.readabilityHandler = nil
                    accumulator.drainStdout(stdoutPipe.fileHandleForReading, toEnd: true).forEach(onStdoutLine)
                    accumulator.drainStderr(stderrPipe.fileHandleForReading, toEnd: true).forEach(onStderrLine)
                    let (lastOut, lastErr) = accumulator.flushPartialLines()
                    lastOut.forEach(onStdoutLine)
                    lastErr.forEach(onStderrLine)
                    let durationMs = Int(Date().timeIntervalSince(start) * 1000)
                    let (outStr, errStr) = accumulator.snapshot()
                    let result = CommandExecutionResult(
                        executablePath: executablePath,
                        redactedCommand: redactedPreview,
                        exitStatus: proc.terminationStatus,
                        stdout: outStr,
                        stderr: errStr,
                        durationMs: durationMs
                    )
                    continuation.resume(returning: result)
                }

                do {
                    try process.run()
                } catch {
                    stdoutPipe.fileHandleForReading.readabilityHandler = nil
                    stderrPipe.fileHandleForReading.readabilityHandler = nil
                    continuation.resume(throwing: LadaError(
                        category: .internalError,
                        explanation: "Failed to launch process '\(executablePath)': \(error.localizedDescription)",
                        suggestedRemediation: "Verify executable permissions and path.",
                        isRetryable: false
                    ))
                }
            }
        } onCancel: {
            if process.isRunning {
                process.terminate()
            }
        }
    }

    private func runProcess(
        executablePath: String,
        arguments: [String],
        environment: [String: String]?,
        stdinData: Data?,
        timeoutSeconds: TimeInterval?,
        redactedPreview: String,
        correlationID: String,
        startTime: Date
    ) async throws -> CommandExecutionResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = arguments

        var env = ProcessInfo.processInfo.environment
        let standardPaths = ["/usr/local/bin", "/opt/homebrew/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        let existingPath = env["PATH"] ?? ""
        env["PATH"] = (standardPaths + [existingPath]).filter { !$0.isEmpty }.joined(separator: ":")
        if let customEnv = environment {
            for (k, v) in customEnv { env[k] = v }
        }
        process.environment = env

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        let stdinPipe: Pipe?
        if stdinData != nil {
            let p = Pipe()
            process.standardInput = p
            stdinPipe = p
        } else {
            stdinPipe = nil
        }

        let accumulator = StreamAccumulator()
        let overflowBox = TimeoutFlagBox()
        let cap = maxOutputBytes
        // Past the cap: stop reading and kill the process, so its output can't fill memory.
        let checkCap: @Sendable (FileHandle) -> Void = { handle in
            guard let cap, accumulator.byteCount > cap else { return }
            handle.readabilityHandler = nil
            overflowBox.markTimedOut()
            if process.isRunning { process.terminate() }
        }
        stdoutPipe.fileHandleForReading.readabilityHandler = { handle in
            _ = accumulator.drainStdout(handle)
            checkCap(handle)
        }
        stderrPipe.fileHandleForReading.readabilityHandler = { handle in
            _ = accumulator.drainStderr(handle)
            checkCap(handle)
        }

        let timeoutBox = TimeoutFlagBox()
        // A Task (Sendable) rather than a DispatchWorkItem, so it can be cancelled from the
        // @Sendable termination and cancellation handlers under Swift 6 strict concurrency.
        let timeoutWorkItem: Task<Void, Never>?
        if let timeoutSeconds, timeoutSeconds > 0 {
            timeoutWorkItem = Task.detached {
                try? await Task.sleep(for: .seconds(timeoutSeconds))
                guard !Task.isCancelled else { return }
                if process.isRunning {
                    timeoutBox.markTimedOut()
                    process.terminate()
                }
            }
        } else {
            timeoutWorkItem = nil
        }

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                process.terminationHandler = { proc in
                    timeoutWorkItem?.cancel()
                    stdoutPipe.fileHandleForReading.readabilityHandler = nil
                    stderrPipe.fileHandleForReading.readabilityHandler = nil

                    // What is left in the pipes, without waiting: whoever else holds a write end (a
                    // child left running, or the ssh master of a shared connection) can't make this
                    // wait or read past the cap. Then the read ends close.
                    let limit = cap.map { max(0, $0 - accumulator.byteCount) } ?? Self.drainLimit
                    _ = accumulator.drainStdoutWithoutWaiting(stdoutPipe.fileHandleForReading, limit: limit)
                    _ = accumulator.drainStderrWithoutWaiting(stderrPipe.fileHandleForReading,
                                                              limit: cap.map { max(0, $0 - accumulator.byteCount) } ?? Self.drainLimit)
                    try? stdoutPipe.fileHandleForReading.close()
                    try? stderrPipe.fileHandleForReading.close()
                    if overflowBox.isTimedOut || cap.map({ accumulator.byteCount > $0 }) == true {
                        continuation.resume(throwing: LadaError(
                            category: .containerLifecycleFailure,
                            explanation: "Stopped `\(redactedPreview)`: its output passed \(cap ?? 0) bytes.",
                            exitStatus: proc.terminationStatus,
                            suggestedRemediation: "The other side sent far more than expected; check it.",
                            isRetryable: true
                        ))
                        return
                    }

                    let durationMs = Int(Date().timeIntervalSince(startTime) * 1000)
                    let (outStr, errStr) = accumulator.snapshot()

                    if timeoutBox.isTimedOut {
                        continuation.resume(throwing: LadaError(
                            category: .containerLifecycleFailure,
                            explanation: "Command timed out after \(Int(timeoutSeconds ?? 0)) seconds: `\(redactedPreview)`",
                            exitStatus: proc.terminationStatus,
                            diagnosticOutput: errStr.isEmpty ? outStr : errStr,
                            suggestedRemediation: "Check whether the container API server is responsive or retry the operation.",
                            isRetryable: true
                        ))
                        return
                    }

                    let res = CommandExecutionResult(
                        executablePath: executablePath,
                        redactedCommand: redactedPreview,
                        exitStatus: proc.terminationStatus,
                        stdout: outStr,
                        stderr: errStr,
                        durationMs: durationMs
                    )
                    StructuredLogger.shared.log(
                        proc.terminationStatus == 0 ? .debug : .warning,
                        subsystem: "CommandRunner",
                        correlationID: correlationID,
                        "Completed (\(proc.terminationStatus)) in \(durationMs)ms: \(redactedPreview)"
                    )
                    continuation.resume(returning: res)
                }

                do {
                    try process.run()
                    if let stdinData, let stdinPipe {
                        try? stdinPipe.fileHandleForWriting.write(contentsOf: stdinData)
                        try? stdinPipe.fileHandleForWriting.close()
                    }
                } catch {
                    timeoutWorkItem?.cancel()
                    stdoutPipe.fileHandleForReading.readabilityHandler = nil
                    stderrPipe.fileHandleForReading.readabilityHandler = nil
                    continuation.resume(throwing: LadaError(
                        category: .internalError,
                        explanation: "Failed to execute '\(executablePath)': \(error.localizedDescription)",
                        suggestedRemediation: "Verify executable permissions and path.",
                        isRetryable: false
                    ))
                }
            }
        } onCancel: {
            timeoutWorkItem?.cancel()
            if process.isRunning {
                process.terminate()
            }
        }
    }
}

/// Collects raw output bytes and splits them into lines.
///
/// Pipe reads arrive in arbitrary chunks, so a multi-byte UTF-8 character (å, ä, ö, emoji) or a
/// line can be split between two reads. Decoding each chunk on its own drops the whole chunk when
/// a character is split, so bytes are kept as `Data` and only complete lines (split on `\n`,
/// which never occurs inside a multi-byte sequence) or the final full buffer are decoded.
final class StreamAccumulator: @unchecked Sendable {
    private let lock = NSLock()
    private var stdout = Data()
    private var stderr = Data()
    private var pendingStdout = Data()
    private var pendingStderr = Data()
    /// One per stream: a read and its append happen together, so a readability callback still in
    /// flight when the process exits can't append its chunk after the final read's (out of order).
    private let stdoutReadLock = NSLock()
    private let stderrReadLock = NSLock()

    /// Reads what's available (or, at exit, everything left) and appends it in order.
    func drainStdout(_ handle: FileHandle, toEnd: Bool = false) -> [String] {
        stdoutReadLock.lock()
        defer { stdoutReadLock.unlock() }
        let data = toEnd ? handle.readDataToEndOfFile() : handle.availableData
        return data.isEmpty ? [] : appendStdout(data)
    }

    func drainStderr(_ handle: FileHandle, toEnd: Bool = false) -> [String] {
        stderrReadLock.lock()
        defer { stderrReadLock.unlock() }
        let data = toEnd ? handle.readDataToEndOfFile() : handle.availableData
        return data.isEmpty ? [] : appendStderr(data)
    }

    /// After the process exited: reads what is in the pipe now (up to `limit` bytes) without
    /// waiting for end-of-file, which never comes while another process holds the write end.
    func drainStdoutWithoutWaiting(_ handle: FileHandle, limit: Int) -> [String] {
        stdoutReadLock.lock()
        defer { stdoutReadLock.unlock() }
        let data = Self.readWithoutWaiting(handle.fileDescriptor, limit: limit)
        return data.isEmpty ? [] : appendStdout(data)
    }

    func drainStderrWithoutWaiting(_ handle: FileHandle, limit: Int) -> [String] {
        stderrReadLock.lock()
        defer { stderrReadLock.unlock() }
        let data = Self.readWithoutWaiting(handle.fileDescriptor, limit: limit)
        return data.isEmpty ? [] : appendStderr(data)
    }

    /// Up to `limit + 1` bytes (one more, so a caller can tell the cap was passed).
    static func readWithoutWaiting(_ fd: Int32, limit: Int) -> Data {
        let flags = fcntl(fd, F_GETFL)
        guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0 else { return Data() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while data.count <= limit {
            let wanted = min(buffer.count, limit + 1 - data.count)
            let count = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, wanted) }
            if count > 0 {
                data.append(buffer, count: count)
            } else if count < 0 && errno == EINTR {
                continue
            } else {
                break // end of file, nothing more right now (EAGAIN), or an error
            }
        }
        return data
    }

    /// Appends a chunk and returns any lines it completed (non-empty, without line terminators).
    func appendStdout(_ chunk: Data) -> [String] {
        lock.lock()
        defer { lock.unlock() }
        stdout.append(chunk)
        return Self.extractLines(from: &pendingStdout, appending: chunk)
    }

    func appendStderr(_ chunk: Data) -> [String] {
        lock.lock()
        defer { lock.unlock() }
        stderr.append(chunk)
        return Self.extractLines(from: &pendingStderr, appending: chunk)
    }

    /// Returns the trailing text that had no final newline, for stdout and stderr.
    func flushPartialLines() -> ([String], [String]) {
        lock.lock()
        defer { lock.unlock() }
        let out = Self.lines(in: pendingStdout)
        let err = Self.lines(in: pendingStderr)
        pendingStdout.removeAll()
        pendingStderr.removeAll()
        return (out, err)
    }

    /// Bytes collected so far (stdout and stderr).
    var byteCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return stdout.count + stderr.count
    }

    func snapshot() -> (String, String) {
        lock.lock()
        defer { lock.unlock() }
        return (String(decoding: stdout, as: UTF8.self), String(decoding: stderr, as: UTF8.self))
    }

    private static func extractLines(from pending: inout Data, appending chunk: Data) -> [String] {
        pending.append(chunk)
        guard let lastNewline = pending.lastIndex(of: 0x0A) else { return [] }
        let complete = pending[pending.startIndex...lastNewline]
        let lines = lines(in: Data(complete))
        pending = Data(pending[pending.index(after: lastNewline)...])
        return lines
    }

    private static func lines(in data: Data) -> [String] {
        guard !data.isEmpty else { return [] }
        return String(decoding: data, as: UTF8.self)
            .components(separatedBy: .newlines)
            .filter { !$0.isEmpty }
    }
}

private final class TimeoutFlagBox: @unchecked Sendable {
    private let lock = NSLock()
    private var timedOut = false

    func markTimedOut() {
        lock.lock()
        timedOut = true
        lock.unlock()
    }

    var isTimedOut: Bool {
        lock.lock()
        defer { lock.unlock() }
        return timedOut
    }
}
