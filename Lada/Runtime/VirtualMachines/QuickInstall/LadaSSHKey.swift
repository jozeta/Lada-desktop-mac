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
        if fm.fileExists(atPath: privateURL.path) {
            let mode = (try fm.attributesOfItem(atPath: privateURL.path)[.posixPermissions] as? NSNumber)?.intValue ?? 0o777
            guard mode & 0o077 == 0 else {
                throw KeyProblem(errorDescription: "Låda's SSH key \(privateURL.path) can be read by others. Set it to 0600 (chmod 600) and try again.")
            }
            let line = try String(contentsOf: publicURL, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
            guard line.hasPrefix("ssh-ed25519 ") else {
                throw KeyProblem(errorDescription: "Låda's SSH public key \(publicURL.path) is damaged. Delete both key files to make a new pair.")
            }
            return LadaSSHKey(privateKeyURL: privateURL, publicKeyURL: publicURL, publicKeyLine: line)
        }
        try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        let key = Curve25519.Signing.PrivateKey()
        let cleanComment = comment.replacingOccurrences(of: "[^A-Za-z0-9@._-]", with: "-", options: .regularExpression)
        let publicBlob = Self.publicBlob(key.publicKey.rawRepresentation)
        let line = "ssh-ed25519 \(publicBlob.base64EncodedString()) \(cleanComment)"
        let pem = try Self.openSSHPrivateKey(key, publicBlob: publicBlob, comment: cleanComment)
        // Created 0600 before any key byte is written.
        guard fm.createFile(atPath: privateURL.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw KeyProblem(errorDescription: "Låda couldn't write its SSH key to \(folder.path).")
        }
        try Data(pem.utf8).write(to: privateURL)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: privateURL.path)
        try Data((line + "\n").utf8).write(to: publicURL)
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: publicURL.path)
        return LadaSSHKey(privateKeyURL: privateURL, publicKeyURL: publicURL, publicKeyLine: line)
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
