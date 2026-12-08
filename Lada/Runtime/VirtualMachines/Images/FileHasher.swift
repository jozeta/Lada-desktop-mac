import CryptoKit
import Foundation

/// Checks a file against a published hash, reading it in 1 MB chunks so a 15 GB image never sits
/// in memory.
enum FileHasher {
    static let chunkSize = 1_048_576

    /// True when the file's digest equals the expected one (hex, case ignored).
    static func hash(of url: URL, algorithm: ImageChecksum) throws -> Bool {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let digest: String
        let expected: String
        switch algorithm {
        case .sha256(let value):
            var hasher = SHA256()
            try stream(handle) { hasher.update(data: $0) }
            digest = hex(of: hasher.finalize())
            expected = value
        case .sha1(let value):
            var hasher = Insecure.SHA1()
            try stream(handle) { hasher.update(data: $0) }
            digest = hex(of: hasher.finalize())
            expected = value
        }
        return digest == expected.lowercased()
    }

    private static func stream(_ handle: FileHandle, _ update: (Data) -> Void) throws {
        while let chunk = try handle.read(upToCount: chunkSize), !chunk.isEmpty {
            update(chunk)
        }
    }

    private static func hex<D: Digest>(of digest: D) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }
}
