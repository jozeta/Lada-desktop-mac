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

    /// Loads the key, or makes one when there is none. A private key file others can read is refused.
    static func ensure(in folder: URL = defaultFolder, comment: String = defaultComment) throws -> LadaSSHKey {
        let fm = FileManager.default
        let privateURL = folder.appendingPathComponent("id_ed25519")
        let publicURL = folder.appendingPathComponent("id_ed25519.pub")
        if fm.fileExists(atPath: folder.path) || (try? fm.destinationOfSymbolicLink(atPath: folder.path)) != nil {
            try checkOwnedByMe(folder, type: .typeDirectory, privateMode: true)
        }
        if (try? fm.attributesOfItem(atPath: privateURL.path)) != nil {
            return try load(privateURL: privateURL, publicURL: publicURL)
        }
        try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        try checkOwnedByMe(folder, type: .typeDirectory, privateMode: true)
        let key = Curve25519.Signing.PrivateKey()
        let cleanComment = comment.replacingOccurrences(of: "[^A-Za-z0-9@._-]", with: "-", options: .regularExpression)
        let publicBlob = Self.publicBlob(key.publicKey.rawRepresentation)
        let line = "ssh-ed25519 \(publicBlob.base64EncodedString()) \(cleanComment)"
        let pem = try Self.openSSHPrivateKey(key, publicBlob: publicBlob, comment: cleanComment)
        // A public key without its private key is left from an interrupted first run.
        if (try? fm.attributesOfItem(atPath: publicURL.path)) != nil { try fm.removeItem(at: publicURL) }
        // The public key first, so a key pair found by another Låda is always complete. Both are
        // created exclusively (never through a link, never over a file another Låda just made).
        do {
            try writeExclusively(Data((line + "\n").utf8), to: publicURL, mode: 0o644)
        } catch let error as POSIXError where error.code == .EEXIST {
            throw KeyProblem(errorDescription: "Another Låda is making its SSH key right now. Try again.")
        }
        do {
            try writeExclusively(Data(pem.utf8), to: privateURL, mode: 0o600)
        } catch let error as POSIXError where error.code == .EEXIST {
            return try load(privateURL: privateURL, publicURL: publicURL)
        }
        return LadaSSHKey(privateKeyURL: privateURL, publicKeyURL: publicURL, publicKeyLine: line)
    }

    private static func load(privateURL: URL, publicURL: URL) throws -> LadaSSHKey {
        try checkOwnedByMe(privateURL, type: .typeRegular, privateMode: true)
        try checkOwnedByMe(publicURL, type: .typeRegular, privateMode: false)
        let line = try String(contentsOf: publicURL, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        guard line.hasPrefix("ssh-ed25519 ") else {
            throw KeyProblem(errorDescription: "Låda's SSH public key \(publicURL.path) is damaged. Delete both key files to make a new pair.")
        }
        return LadaSSHKey(privateKeyURL: privateURL, publicKeyURL: publicURL, publicKeyLine: line)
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
    private static func writeExclusively(_ data: Data, to url: URL, mode: mode_t) throws {
        let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try handle.write(contentsOf: data)
        try handle.close()
        guard fchmodSafe(url, mode) else { throw KeyProblem(errorDescription: "Låda couldn't set the mode of \(url.path).") }
    }

    private static func fchmodSafe(_ url: URL, _ mode: mode_t) -> Bool {
        (try? FileManager.default.setAttributes([.posixPermissions: Int(mode)], ofItemAtPath: url.path)) != nil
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
