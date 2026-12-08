import Foundation

/// A log file that never grows past `limit` bytes: when an append would pass it, only the newest
/// half of the limit is kept. Thread-safe (the serial pipe writes from its own queue).
final class CappedLogFile: @unchecked Sendable {
    static let defaultLimit = 5 * 1_048_576

    let url: URL
    let limit: Int
    private let lock = NSLock()
    private var handle: FileHandle?
    private var size: Int

    init(url: URL, limit: Int = CappedLogFile.defaultLimit) throws {
        self.url = url
        self.limit = max(limit, 2)
        if !FileManager.default.fileExists(atPath: url.path) {
            guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
                throw VMErrors.failure("Couldn't create the console log at \(url.path).")
            }
        }
        let handle = try FileHandle(forUpdating: url)
        size = Int(try handle.seekToEnd())
        self.handle = handle
    }

    func append(_ data: Data) {
        guard !data.isEmpty else { return }
        lock.withLock {
            guard let handle else { return }
            do {
                if size + data.count <= limit {
                    try handle.write(contentsOf: data)
                    size += data.count
                    return
                }
                // Over the cap: keep the newest half of the limit (old output + new together).
                try handle.seek(toOffset: 0)
                let old = try handle.readToEnd() ?? Data()
                let keep = limit / 2
                let combined = old + data
                let tail = combined.suffix(keep)
                try handle.truncate(atOffset: 0)
                try handle.write(contentsOf: tail)
                size = tail.count
            } catch {
                // A log that can't be written stops logging; the VM keeps running.
                try? handle.close()
                self.handle = nil
            }
        }
    }

    func close() {
        lock.withLock {
            try? handle?.close()
            handle = nil
        }
    }
}

/// A running VM's serial console, captured into the bundle's `console.log` (capped at 5 MB): the
/// guest writes into a pipe whose output is appended to the log.
final class VMSerialLog: @unchecked Sendable {
    private let pipe = Pipe()
    private let file: CappedLogFile

    /// The handle the guest's serial output is written to (`VZFileHandleSerialPortAttachment`).
    var guestOutput: FileHandle { pipe.fileHandleForWriting }

    init(url: URL, limit: Int = CappedLogFile.defaultLimit) throws {
        file = try CappedLogFile(url: url, limit: limit)
        let file = file
        pipe.fileHandleForReading.readabilityHandler = { handle in
            file.append(handle.availableData)
        }
    }

    func close() {
        pipe.fileHandleForReading.readabilityHandler = nil
        try? pipe.fileHandleForWriting.close()
        try? pipe.fileHandleForReading.close()
        file.close()
    }
}
