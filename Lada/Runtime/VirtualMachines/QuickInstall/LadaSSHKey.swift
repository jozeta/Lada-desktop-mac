import CryptoKit
import Foundation
import Security

/// Låda's own SSH key pair: an Ed25519 key made once, kept in
/// `~/Library/Application Support/Lada/SSH/` (`id_ed25519`, mode 0600, in a 0700 folder, plus
/// `id_ed25519.pub`). Quick Install puts the public key in the new user's `authorized_keys` and
/// turns on the SSH server, so Låda can reach the VM with `ssh -i <privateKeyURL> <user>@<address>`.
///
/// API: `LadaSSHKey.ensure()` returns the key (creating it the first time); use `publicKeyLine`
/// for `authorized_keys` and `privateKeyURL` for `ssh -i`. The private key never leaves this file.
struct LadaSSHKey: Equatable {
    struct KeyProblem: LocalizedError {
        let errorDescription: String?
    }

    let privateKeyURL: URL
    let publicKeyURL: URL
    /// `ssh-ed25519 AAAA… <comment>`.
    let publicKeyLine: String

    static var defaultFolder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Lada/SSH", isDirectory: true)
    }

    static var defaultComment: String {
        let host = (Host.current().localizedName ?? "mac")
            .replacingOccurrences(of: "[^A-Za-z0-9.-]", with: "-", options: .regularExpression)
        return "lada@\(host)"
    }

    /// Loads the key, or makes one when there is none. A private key file others can read, or a
    /// link, is refused. `id_ed25519.pub` is always rebuilt from the private key, so a missing or
    /// stale one is repaired. A damaged private key (empty or unreadable, e.g. after a crash while
    /// it was written) is replaced, unless `keysGivenToVMs` (the public key blobs VMs were given)
    /// may include its public key: then it is reported, never silently replaced.
    ///
    /// Two Låda instances making the first key at once: each writes a complete private key to a
    /// temporary file and moves it into place only if no key is there yet (`RENAME_EXCL`); the
    /// one that loses uses the winner's key.
    static func ensure(in folder: URL = defaultFolder, comment: String = defaultComment,
                       keysGivenToVMs: Set<String> = []) throws -> LadaSSHKey {
        let fm = FileManager.default
        let privateURL = folder.appendingPathComponent("id_ed25519")
        let publicURL = folder.appendingPathComponent("id_ed25519.pub")
        if fm.fileExists(atPath: folder.path) || (try? fm.destinationOfSymbolicLink(atPath: folder.path)) != nil {
            try checkOwnedByMe(folder, type: .typeDirectory, privateMode: true)
        }
        for _ in 0..<4 {
            if (try? fm.attributesOfItem(atPath: privateURL.path)) != nil {
                try checkOwnedByMe(privateURL, type: .typeRegular, privateMode: true)
                if let parsed = parsePrivateKey(try Data(contentsOf: privateURL)) {
                    let line = "ssh-ed25519 \(parsed.blob.base64EncodedString()) \(parsed.comment)"
                    try writePublicKey(line, to: publicURL)
                    return LadaSSHKey(privateKeyURL: privateURL, publicKeyURL: publicURL, publicKeyLine: line)
                }
                let publicBlob = (try? String(contentsOf: publicURL, encoding: .utf8)).flatMap(blob(ofLine:))
                if !keysGivenToVMs.isEmpty, publicBlob.map(keysGivenToVMs.contains) ?? true {
                    throw KeyProblem(errorDescription: "Låda's SSH private key \(privateURL.path) is damaged (empty or unreadable), and virtual machines were given its public key, so Låda won't replace it on its own. Restore the file from a backup, or delete id_ed25519 and id_ed25519.pub to make a new key and add the new public key to those VMs (Configure → Guest Access).")
                }
                // Moved aside first: only one Låda can move it, the other one starts over.
                let aside = folder.appendingPathComponent("id_ed25519.damaged-\(UUID().uuidString)")
                if rename(privateURL.path, aside.path) == 0 {
                    try? fm.removeItem(at: aside)
                } else if errno != ENOENT {
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
                continue
            }
            // mkdir with 0700 (never a moment with wider access another Låda could see and refuse).
            try fm.createDirectory(at: folder.deletingLastPathComponent(), withIntermediateDirectories: true)
            if mkdir(folder.path, 0o700) != 0, errno != EEXIST { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            try checkOwnedByMe(folder, type: .typeDirectory, privateMode: true)
            let key = Curve25519.Signing.PrivateKey()
            let cleanComment = comment.replacingOccurrences(of: "[^A-Za-z0-9@._-]", with: "-", options: .regularExpression)
            let publicBlob = Self.publicBlob(key.publicKey.rawRepresentation)
            let pem = try Self.openSSHPrivateKey(key, publicBlob: publicBlob, comment: cleanComment)
            let staged = folder.appendingPathComponent(".id_ed25519.\(UUID().uuidString).tmp")
            try writeExclusively(Data(pem.utf8), to: staged, mode: 0o600)
            guard renamex_np(staged.path, privateURL.path, UInt32(RENAME_EXCL)) == 0 else {
                let code = errno
                try? fm.removeItem(at: staged)
                if code == EEXIST { continue } // another Låda was first: use its key
                throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
            }
            let line = "ssh-ed25519 \(publicBlob.base64EncodedString()) \(cleanComment)"
            try writePublicKey(line, to: publicURL)
            return LadaSSHKey(privateKeyURL: privateURL, publicKeyURL: publicURL, publicKeyLine: line)
        }
        throw KeyProblem(errorDescription: "Another Låda keeps changing its SSH key. Try again.")
    }

    /// The base64 key blob of an `ssh-ed25519 AAAA… comment` line.
    static func blob(ofLine line: String) -> String? {
        let parts = line.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: " ")
        guard parts.count >= 2, parts[0] == "ssh-ed25519" else { return nil }
        return String(parts[1])
    }

    /// Writes the public key file unless it already says exactly this, through a temporary file
    /// and a rename (never through a link, never half-written).
    private static func writePublicKey(_ line: String, to url: URL) throws {
        let data = Data((line + "\n").utf8)
        if (try? FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType) == .typeRegular,
           (try? Data(contentsOf: url)) == data { return }
        let staged = url.deletingLastPathComponent().appendingPathComponent(".id_ed25519.pub.\(UUID().uuidString).tmp")
        try writeExclusively(data, to: staged, mode: 0o644)
        guard rename(staged.path, url.path) == 0 else {
            let code = errno
            try? FileManager.default.removeItem(at: staged)
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
    }

    /// The public key blob and comment of an unencrypted OpenSSH Ed25519 private key, or nil when
    /// the file is empty, cut short or inconsistent (the private half must give the public half).
    static func parsePrivateKey(_ data: Data) -> (blob: Data, comment: String)? {
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        guard let begin = lines.firstIndex(of: "-----BEGIN OPENSSH PRIVATE KEY-----"), // secret-scan:allow (PEM header text, no key)
              let end = lines.firstIndex(of: "-----END OPENSSH PRIVATE KEY-----"), begin < end,
              let body = Data(base64Encoded: lines[(begin + 1)..<end].joined()) else { return nil }
        var reader = SSHReader(bytes: Array(body))
        guard reader.take(15) == Array("openssh-key-v1".utf8) + [0],
              reader.string() == Array("none".utf8), reader.string() == Array("none".utf8),
              reader.string() != nil, reader.uint32() == 1,
              let publicBlob = reader.string(), let section = reader.string() else { return nil }
        var inner = SSHReader(bytes: section)
        guard let check1 = inner.uint32(), let check2 = inner.uint32(), check1 == check2,
              inner.string() == Array("ssh-ed25519".utf8),
              let publicRaw = inner.string(), publicRaw.count == 32,
              let privateRaw = inner.string(), privateRaw.count == 64, Array(privateRaw[32...]) == publicRaw,
              let commentBytes = inner.string(),
              let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: Data(privateRaw[0..<32])),
              Array(key.publicKey.rawRepresentation) == publicRaw,
              Data(publicBlob) == Self.publicBlob(Data(publicRaw)) else { return nil }
        return (Data(publicBlob), String(decoding: commentBytes, as: UTF8.self))
    }

    private struct SSHReader {
        let bytes: [UInt8]
        var offset = 0

        mutating func take(_ count: Int) -> [UInt8]? {
            guard count >= 0, offset + count <= bytes.count else { return nil }
            defer { offset += count }
            return Array(bytes[offset..<offset + count])
        }

        mutating func uint32() -> UInt32? {
            take(4).map { $0.reduce(0) { $0 << 8 | UInt32($1) } }
        }

        mutating func string() -> [UInt8]? {
            uint32().flatMap { take(Int($0)) }
        }
    }

    /// A real file or folder (not a link) owned by this user; `privateMode`: no group or other access.
    private static func checkOwnedByMe(_ url: URL, type: FileAttributeType, privateMode: Bool) throws {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard attributes[.type] as? FileAttributeType == type else {
            throw KeyProblem(errorDescription: "\(url.path) isn't a plain \(type == .typeDirectory ? "folder" : "file") (a link?). Låda won't use it for its SSH key.")
        }
        guard (attributes[.ownerAccountID] as? NSNumber)?.uint32Value == getuid() else {
            throw KeyProblem(errorDescription: "\(url.path) belongs to another user. Låda won't use it for its SSH key.")
        }
        let mode = (attributes[.posixPermissions] as? NSNumber)?.intValue ?? 0o777
        if privateMode, mode & 0o077 != 0 {
            throw KeyProblem(errorDescription: "\(url.path), part of Låda's SSH key, can be read by others. Set it to \(type == .typeDirectory ? "0700 (chmod 700)" : "0600 (chmod 600)") and try again.")
        }
    }

    /// `O_CREAT | O_EXCL | O_NOFOLLOW`: fails when anything (a file or a link) is already there.
    /// The mode is set on the open file before anything is written, so no byte is ever readable
    /// with a wider mode (and nothing can swap the path in between).
    static func writeExclusively(_ data: Data, to url: URL, mode: mode_t) throws {
        let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        guard fchmod(fd, mode) == 0 else {
            try? handle.close()
            throw KeyProblem(errorDescription: "Låda couldn't set the mode of \(url.path).")
        }
        try handle.write(contentsOf: data)
        try handle.close()
    }

    /// Replaces `url` with `data` through a private temporary file in the same folder and a
    /// rename, so the file is never briefly readable by others or half written.
    static func replacePrivately(_ data: Data, at url: URL) throws {
        let temporary = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString)")
        try writeExclusively(data, to: temporary, mode: 0o600)
        guard rename(temporary.path, url.path) == 0 else {
            let error = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            unlink(temporary.path)
            throw error
        }
    }

    // MARK: OpenSSH encoding (PROTOCOL.key, RFC 8709)

    private static func sshString(_ bytes: [UInt8]) -> [UInt8] {
        let count = UInt32(bytes.count)
        return [UInt8(count >> 24), UInt8((count >> 16) & 0xff), UInt8((count >> 8) & 0xff), UInt8(count & 0xff)] + bytes
    }

    private static func publicBlob(_ raw: Data) -> Data {
        Data(sshString(Array("ssh-ed25519".utf8)) + sshString(Array(raw)))
    }

    private static func openSSHPrivateKey(_ key: Curve25519.Signing.PrivateKey, publicBlob: Data, comment: String) throws -> String {
        var check = [UInt8](repeating: 0, count: 4)
        guard SecRandomCopyBytes(kSecRandomDefault, 4, &check) == errSecSuccess else {
            throw KeyProblem(errorDescription: "Låda couldn't make an SSH key (no random bytes).")
        }
        let publicRaw = Array(key.publicKey.rawRepresentation)
        var section = check + check
        section += sshString(Array("ssh-ed25519".utf8))
        section += sshString(publicRaw)
        section += sshString(Array(key.rawRepresentation) + publicRaw)
        section += sshString(Array(comment.utf8))
        var pad: UInt8 = 1
        while section.count % 8 != 0 { section.append(pad); pad += 1 }
        var body = Array("openssh-key-v1".utf8) + [0]
        body += sshString(Array("none".utf8)) + sshString(Array("none".utf8)) + sshString([])
        body += [0, 0, 0, 1]
        body += sshString(Array(publicBlob))
        body += sshString(section)
        let base64 = Data(body).base64EncodedString()
        var lines: [String] = []
        var index = base64.startIndex
        while index < base64.endIndex {
            let end = base64.index(index, offsetBy: 70, limitedBy: base64.endIndex) ?? base64.endIndex
            lines.append(String(base64[index..<end]))
            index = end
        }
        return "-----BEGIN OPENSSH PRIVATE KEY-----\n" + lines.joined(separator: "\n") + "\n-----END OPENSSH PRIVATE KEY-----\n" // secret-scan:allow (PEM header text, no key)
    }
}
