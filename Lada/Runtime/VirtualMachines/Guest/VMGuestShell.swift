import Foundation

/// Runs commands in, and copies files to and from, a VM's guest over SSH.
public protocol VMGuestShell: Sendable {
    /// Runs `command` (argv; quoted for the guest's `/bin/sh`). A result with exit status 255 means
    /// ssh itself failed (see `VMSSHFailure.classify`). Output past `maxOutputBytes` stops the
    /// command and throws: the guest is the untrusted side.
    func run(_ endpoint: VMSSHEndpoint, _ command: [String], timeoutSeconds: TimeInterval,
             maxOutputBytes: Int) async throws -> CommandExecutionResult
    func download(_ endpoint: VMSSHEndpoint, remotePath: String, to localPath: String) async throws
    func upload(_ endpoint: VMSSHEndpoint, localPath: String, to remotePath: String) async throws
    /// Closes a VM's shared connection (the VM stopped, or nobody watches its numbers).
    func closeShared(controlPath: String) async
}

/// `/usr/bin/ssh` and `/usr/bin/scp` through `CommandRunner` (argument arrays, no shell on the Mac).
public struct LiveVMGuestShell: VMGuestShell {
    let executor: any CommandExecuting
    /// Runners for `run`, by output cap (a fresh `CommandRunner` with that cap by default).
    let cappedExecutor: @Sendable (Int) -> any CommandExecuting

    public init(executor: any CommandExecuting = CommandRunner(),
                cappedExecutor: @escaping @Sendable (Int) -> any CommandExecuting = { CommandRunner(maxOutputBytes: $0) }) {
        self.executor = executor
        self.cappedExecutor = cappedExecutor
    }

    public func run(_ endpoint: VMSSHEndpoint, _ command: [String], timeoutSeconds: TimeInterval,
                    maxOutputBytes: Int) async throws -> CommandExecutionResult {
        try await cappedExecutor(maxOutputBytes).execute(executablePath: VMSSHCommand.sshPath, arguments: try VMSSHCommand.run(endpoint),
                                                         environment: nil, stdinData: VMSSHCommand.script(command),
                                                         timeoutSeconds: timeoutSeconds)
    }

    public func closeShared(controlPath: String) async {
        // No socket: no master (never opened, or already gone), so nothing to ask.
        guard FileManager.default.fileExists(atPath: controlPath),
              let arguments = try? VMSSHCommand.closeShared(controlPath: controlPath) else { return }
        _ = try? await executor.execute(executablePath: VMSSHCommand.sshPath, arguments: arguments,
                                        environment: nil, stdinData: nil, timeoutSeconds: 5)
    }

    public func download(_ endpoint: VMSSHEndpoint, remotePath: String, to localPath: String) async throws {
        try await copy(try VMSSHCommand.download(endpoint, remotePath: remotePath, to: localPath), what: "download \(remotePath)")
    }

    public func upload(_ endpoint: VMSSHEndpoint, localPath: String, to remotePath: String) async throws {
        try await copy(try VMSSHCommand.upload(endpoint, localPath: localPath, to: remotePath), what: "upload to \(remotePath)")
    }

    private func copy(_ arguments: [String], what: String) async throws {
        let result = try await executor.execute(executablePath: VMSSHCommand.scpPath, arguments: arguments,
                                                environment: nil, stdinData: nil, timeoutSeconds: 600)
        guard result.isSuccess else {
            let failure = VMSSHFailure.classify(exitStatus: result.exitStatus, stderr: result.stderr)
            throw VMSSHError(message: failure.kind == .other ? "Couldn't \(what): \(SecretRedactor.redact(result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)))" : failure.message)
        }
    }
}

/// The Files tab over SSH: commands through `ssh`, copies through `scp`.
public struct VMSSHFileTransport: FileTransport {
    /// A listing of a very large folder still fits; a guest that streams more is cut off.
    public static let maxOutputBytes = 16 * 1_048_576
    public let shell: any VMGuestShell
    public let endpoint: VMSSHEndpoint

    public init(shell: any VMGuestShell, endpoint: VMSSHEndpoint) {
        self.shell = shell
        self.endpoint = endpoint
    }

    public func exec(_ command: [String]) async throws -> CommandExecutionResult {
        let result = try await shell.run(endpoint, command, timeoutSeconds: 60, maxOutputBytes: Self.maxOutputBytes)
        if result.exitStatus == 255 {
            throw VMSSHError(message: VMSSHFailure.classify(exitStatus: result.exitStatus, stderr: result.stderr).message)
        }
        return result
    }

    public func copyOut(_ path: String, to hostPath: String) async throws {
        try await shell.download(endpoint, remotePath: path, to: hostPath)
    }

    public func copyIn(_ hostPath: String, to path: String) async throws {
        try await shell.upload(endpoint, localPath: hostPath, to: path)
    }
}

/// Mock runtime (Sandbox and tests): a guest that answers the /proc read with counters that grow
/// each call, lists a small home folder and accepts copies. Tests can script a failure.
public final class MockVMGuestShell: VMGuestShell, @unchecked Sendable {
    private let lock = NSLock()
    private var reads = 0
    /// When set, every call fails like ssh would with this error output.
    public var failure: String?
    /// When set, the /proc read answers this instead (e.g. a macOS guest's error).
    public var procOverride: String?
    /// When set, every call throws this (e.g. a `CancellationError`).
    public var thrown: Error?
    /// When set, every call takes this long and answers anyway, also when cancelled (like an ssh
    /// read whose answer was already on its way).
    public var delay: Duration? {
        get { lock.withLock { storedDelay } }
        set { lock.withLock { storedDelay = newValue } }
    }
    private var storedDelay: Duration?
    /// Every command run so far (read under the lock: `run` appends from other tasks).
    public var commands: [[String]] { lock.withLock { storedCommands } }
    private var storedCommands: [[String]] = []

    public init() {}

    /// Shared connections closed, by control path.
    public private(set) var closed: [String] = []
    /// The output cap of each `run`.
    public private(set) var caps: [Int] = []

    public func closeShared(controlPath: String) async {
        lock.withLock { closed.append(controlPath) }
    }

    public func run(_ endpoint: VMSSHEndpoint, _ command: [String], timeoutSeconds: TimeInterval,
                    maxOutputBytes: Int) async throws -> CommandExecutionResult {
        let (failure, thrown, delay, reads) = lock.withLock { () -> (String?, Error?, Duration?, Int) in
            storedCommands.append(command)
            caps.append(maxOutputBytes)
            if command == VMGuestProc.command { reads += 1 }
            return (self.failure, self.thrown, storedDelay, reads)
        }
        if let delay { try? await Task.sleep(for: delay) }
        if let thrown { throw thrown }
        if let failure { return Self.result(status: 255, stdout: "", stderr: failure) }
        if command == VMGuestProc.command {
            if let procOverride { return Self.result(status: 1, stdout: "", stderr: procOverride) }
            return Self.result(status: 0, stdout: Self.procText(reads), stderr: "")
        }
        if command.first == "ls" {
            return Self.result(status: 0, stdout: Self.listing, stderr: "")
        }
        return Self.result(status: 0, stdout: "", stderr: "")
    }

    public func download(_ endpoint: VMSSHEndpoint, remotePath: String, to localPath: String) async throws {
        if let failure { throw VMSSHError(message: VMSSHFailure.classify(exitStatus: 255, stderr: failure).message) }
        try Data("Sandbox file \(remotePath)\n".utf8).write(to: URL(fileURLWithPath: localPath))
    }

    public func upload(_ endpoint: VMSSHEndpoint, localPath: String, to remotePath: String) async throws {
        if let failure { throw VMSSHError(message: VMSSHFailure.classify(exitStatus: 255, stderr: failure).message) }
    }

    private static func result(status: Int32, stdout: String, stderr: String) -> CommandExecutionResult {
        CommandExecutionResult(executablePath: VMSSHCommand.sshPath, redactedCommand: "ssh", exitStatus: status,
                               stdout: stdout, stderr: stderr, durationMs: 1)
    }

    private static let listing = """
    total 24
    drwxr-x--- 4 lada lada 4096 Dec 13 09:12 .
    drwxr-xr-x 3 root root 4096 Dec 13 09:02 ..
    -rw-r--r-- 1 lada lada  220 Dec 13 09:02 .bash_logout
    -rw-r--r-- 1 lada lada 3771 Dec 13 09:02 .bashrc
    drwx------ 2 lada lada 4096 Dec 13 09:02 .ssh
    drwxr-xr-x 2 lada lada 4096 Dec 13 09:12 projects
    """

    /// /proc in the format of a real guest; each call adds a steady amount of work.
    static func procText(_ n: Int) -> String {
        let busy = 40 * n, idle = 160 * n
        return """
        ==> /proc/stat <==
        cpu  \(busy) 0 \(busy / 4) \(idle) 4 0 4 0 0 0
        cpu0 \(busy / 2) 0 \(busy / 8) \(idle / 2) 0 0 3 0 0 0
        cpu1 \(busy / 2) 0 \(busy / 8) \(idle / 2) 0 0 1 0 0 0
        btime 1797166306

        ==> /proc/meminfo <==
        MemTotal:        4027716 kB
        MemFree:         2892092 kB
        MemAvailable:    3021184 kB

        ==> /proc/net/dev <==
        Inter-|   Receive                                                |  Transmit
         face |bytes    packets errs drop fifo frame compressed multicast|bytes    packets errs drop fifo colls carrier compressed
            lo:       0       0    0    0    0     0          0         0        0       0    0    0    0     0       0          0
          enp0s1: \(262_000 * n)       3    0    0    0     0          0         0      \(76_000 * n)       2    0    0    0     0       0          0

        ==> /proc/diskstats <==
         254       0 vda 76 31 \(2_000 * n) 48 0 0 \(800 * n) 0 0 24 48 0 0 0 0 0 0
        """
    }
}
