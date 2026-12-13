import Foundation

/// How Låda reaches a VM's guest over SSH: the user and port (stored with the VM), and the public
/// key Quick Install gave it.
public struct VMGuestAccess: Codable, Equatable, Sendable {
    public var user: String
    public var port: Int
    /// The `ssh-ed25519 …` line Låda put in the guest's `authorized_keys` (Quick Install); nil when
    /// the user installed the key by hand, or not at all.
    public var authorizedKey: String?

    public init(user: String = "", port: Int = 22, authorizedKey: String? = nil) {
        self.user = user
        self.port = port
        self.authorizedKey = authorizedKey
    }

    /// Why these values can't be used, in plain words, or nil.
    public var problem: String? {
        let user = user.trimmingCharacters(in: .whitespaces)
        if user.isEmpty { return nil }
        if user.count > 32 || user.range(of: "^[a-z_][a-z0-9_.-]*$", options: .regularExpression) == nil {
            return "The guest user must start with a lowercase letter or _ and use only a–z, 0–9, _, . and - (up to 32)."
        }
        if !(1...65_535).contains(port) { return "The SSH port must be between 1 and 65535." }
        return nil
    }
}

/// Where and as whom one SSH connection goes.
public struct VMSSHEndpoint: Equatable, Sendable {
    public let vmID: UUID
    public let host: String
    public let port: Int
    public let user: String
    public let privateKeyPath: String
    public let knownHostsPath: String
    /// A macOS guest (homes in /Users) rather than Linux (/home).
    public let macOSGuest: Bool

    /// The usual home folder of a guest user: /home/<user> (root: /root) on Linux, /Users/<user>
    /// (root: /var/root) on macOS.
    public static func homeFolder(user: String, macOS: Bool = false) -> String {
        if macOS { return user == "root" ? "/var/root" : "/Users/\(user)" }
        return user == "root" ? "/root" : "/home/\(user)"
    }

    public var homeFolder: String { Self.homeFolder(user: user, macOS: macOSGuest) }

    /// The socket that lets repeated commands share one connection (`ControlMaster`), or nil.
    public let controlPath: String?

    public init(vmID: UUID, host: String, port: Int, user: String, privateKeyPath: String, knownHostsPath: String,
                controlPath: String? = nil, macOSGuest: Bool = false) {
        self.macOSGuest = macOSGuest
        self.vmID = vmID
        self.host = host
        self.port = port
        self.user = user
        self.privateKeyPath = privateKeyPath
        self.knownHostsPath = knownHostsPath
        self.controlPath = controlPath
    }
}

/// `ssh`/`scp` argument arrays (run through `CommandRunner` or the PTY, never a shell on the Mac).
///
/// Every connection uses only Låda's key (`IdentitiesOnly`, no agent, no ~/.ssh/config), never asks
/// for a password (`BatchMode`), and checks the host key against Låda's own known_hosts file:
/// a VM's first key is accepted (`accept-new`), a changed key is refused. Keys are stored under
/// the VM's id (`HostKeyAlias`), not its address, because NAT hands the same address to other VMs.
public enum VMSSHCommand {
    public static let sshPath = "/usr/bin/ssh"
    public static let scpPath = "/usr/bin/scp"
    public static let connectTimeoutSeconds = 5
    /// How long a shared connection stays open after its last command.
    public static let controlPersistSeconds = 30
    /// Unix socket paths are limited to 104 bytes, and ssh adds `.` and 16 characters while it
    /// sets the socket up.
    static let maxControlPathLength = 104 - 18
    /// The remote command line: the guest's login shell only starts `/bin/sh -s`, and the real
    /// command goes in on stdin, so a login shell with other quoting rules (fish, csh) never reads it.
    public static let remoteShell = "/bin/sh -s"

    /// The `ControlPath` for a VM in `folder`: the VM's whole id in base64url (22 characters, so
    /// no two VMs share a socket and it fits the socket path limit), or nil when even that is too
    /// long or the folder can't be put on an ssh command line.
    public static func controlPath(in folder: URL, vmID: UUID) -> String? {
        let bytes = withUnsafeBytes(of: vmID.uuid) { Data($0) }
        let name = bytes.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        let path = folder.appendingPathComponent(name).path
        guard path.utf8.count <= maxControlPathLength, safePath(path) else { return nil }
        return path
    }

    public static func hostKeyAlias(_ id: UUID) -> String { "lada-vm-\(id.uuidString.lowercased())" }

    /// Why this endpoint can't be put on a command line safely, or nil.
    public static func problem(_ endpoint: VMSSHEndpoint) -> String? {
        if let problem = VMGuestAccess(user: endpoint.user, port: endpoint.port).problem { return problem }
        if endpoint.user.isEmpty { return "No guest user is set." }
        let hostCharacters = CharacterSet(charactersIn: "0123456789abcdefABCDEF.:")
        if endpoint.host.isEmpty || !endpoint.host.unicodeScalars.allSatisfy(hostCharacters.contains) {
            return "The VM's address “\(endpoint.host)” isn't an IP address."
        }
        for path in [endpoint.privateKeyPath, endpoint.knownHostsPath] + [endpoint.controlPath].compactMap({ $0 })
        where !safePath(path) {
            return "Låda's SSH folder \(path) has characters ssh can't take."
        }
        if let control = endpoint.controlPath, control.utf8.count > maxControlPathLength {
            return "Låda's SSH folder path is too long for a shared connection."
        }
        return nil
    }

    private static func safePath(_ path: String) -> Bool {
        path.hasPrefix("/") && !path.contains("\"") && !path.contains("%") && !path.contains("\n")
    }

    /// Shares one connection per VM: the first command opens it, later ones reuse it, and it
    /// closes `controlPersistSeconds` after the last one (or when the VM stops).
    static func sharing(_ endpoint: VMSSHEndpoint) -> [String] {
        guard let control = endpoint.controlPath else { return [] }
        // The master notices a stalled or paused guest within ~10 s and exits.
        return ["-o", "ControlMaster=auto", "-o", "ControlPath=\"\(control)\"", "-o", "ControlPersist=\(controlPersistSeconds)",
                "-o", "ServerAliveInterval=5", "-o", "ServerAliveCountMax=2"]
    }

    /// The folder for shared-connection sockets (`c` in Låda's SSH folder), made 0700; nil when
    /// it can't be made, or is there but not a private folder of this user's.
    static func controlFolder(in sshFolder: URL = LadaSSHKey.defaultFolder) -> URL? {
        let folder = sshFolder.appendingPathComponent("c", isDirectory: true)
        if mkdir(folder.path, 0o700) != 0, errno != EEXIST { return nil }
        var info = stat()
        guard lstat(folder.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, info.st_uid == getuid(),
              info.st_mode & 0o077 == 0 else { return nil }
        return folder
    }

    /// `ssh -O exit`: closes a VM's shared connection.
    public static func closeShared(controlPath: String) throws -> [String] {
        guard safePath(controlPath) else { throw VMSSHError(message: "Låda's SSH folder \(controlPath) has characters ssh can't take.") }
        return ["-F", "/dev/null", "-o", "ControlPath=\"\(controlPath)\"", "-O", "exit", "lada-vm"]
    }

    static func options(_ endpoint: VMSSHEndpoint) -> [String] {
        [
            "-F", "/dev/null",
            "-i", endpoint.privateKeyPath,
            "-o", "IdentitiesOnly=yes",
            "-o", "IdentityAgent=none",
            "-o", "BatchMode=yes",
            "-o", "StrictHostKeyChecking=accept-new",
            // Quoted: the path has a space ("Application Support") and the option takes a list.
            "-o", "UserKnownHostsFile=\"\(endpoint.knownHostsPath)\"",
            "-o", "GlobalKnownHostsFile=/dev/null",
            "-o", "HostKeyAlias=\(hostKeyAlias(endpoint.vmID))",
            "-o", "HashKnownHosts=no",
            "-o", "ConnectTimeout=\(connectTimeoutSeconds)",
            "-o", "LogLevel=ERROR"
        ]
    }

    /// `ssh … user@host -- /bin/sh -s`; send `script(command)` on stdin.
    public static func run(_ endpoint: VMSSHEndpoint) throws -> [String] {
        try check(endpoint)
        return options(endpoint) + sharing(endpoint)
            + ["-p", String(endpoint.port), "-T", "\(endpoint.user)@\(endpoint.host)", "--", remoteShell]
    }

    /// What `/bin/sh -s` in the guest reads: the command with every word POSIX-quoted, its stdin
    /// closed (so it can't read the rest of the script), and nothing after it.
    public static func script(_ command: [String]) -> Data {
        Data("exec \(ShellWords.join(command)) </dev/null\n".utf8)
    }

    /// The Terminal tab: an interactive login shell (`-t`).
    public static func terminal(_ endpoint: VMSSHEndpoint) throws -> [String] {
        try check(endpoint)
        return options(endpoint) + ["-o", "ServerAliveInterval=15", "-p", String(endpoint.port), "-t", "\(endpoint.user)@\(endpoint.host)"]
    }

    /// `scp` (SFTP protocol) from the guest to the Mac; `-r` copies folders too.
    public static func download(_ endpoint: VMSSHEndpoint, remotePath: String, to localPath: String) throws -> [String] {
        try check(endpoint)
        try checkTransferPath(remotePath)
        return options(endpoint) + ["-P", String(endpoint.port), "-q", "-r", "--", remote(endpoint, remotePath), localPath]
    }

    /// `scp` from the Mac into the guest.
    public static func upload(_ endpoint: VMSSHEndpoint, localPath: String, to remotePath: String) throws -> [String] {
        try check(endpoint)
        try checkTransferPath(remotePath)
        return options(endpoint) + ["-P", String(endpoint.port), "-q", "-r", "--", localPath, remote(endpoint, remotePath)]
    }

    private static func remote(_ endpoint: VMSSHEndpoint, _ path: String) -> String {
        let host = endpoint.host.contains(":") ? "[\(endpoint.host)]" : endpoint.host
        return "\(endpoint.user)@\(host):\(path)"
    }

    private static func check(_ endpoint: VMSSHEndpoint) throws {
        if let problem = problem(endpoint) { throw VMSSHError(message: problem) }
    }

    /// The SFTP protocol expands wildcards in remote paths; Låda refuses them rather than copy
    /// files nobody picked.
    static func checkTransferPath(_ path: String) throws {
        guard path.hasPrefix("/") else { throw VMSSHError(message: "Guest path must be absolute: “\(path)”.") }
        if path.contains(where: { "*?[]{}\\\n".contains($0) }) {
            throw VMSSHError(message: "“\(path)” has * ? [ ] { } or \\ in it, which copying over SSH would treat as a pattern. Rename it in the Terminal tab first.")
        }
    }
}

public struct VMSSHError: LocalizedError, Equatable {
    public let message: String
    public var errorDescription: String? { message }
}

/// Why an SSH connection failed, in plain words with what to do.
public struct VMSSHFailure: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case keyRefused, refused, unreachable, hostKeyChanged, noFileTransfer, other
    }

    public let kind: Kind
    public let message: String

    /// From ssh's exit status (255 = ssh itself failed) and its error output.
    public static func classify(exitStatus: Int32, stderr: String) -> VMSSHFailure {
        let text = stderr.lowercased()
        if text.contains("host identification has changed") || text.contains("host key verification failed") {
            return VMSSHFailure(kind: .hostKeyChanged,
                                message: "The VM's SSH host key isn't the one Låda saw before (was it reinstalled?). If you expect that, choose Forget Host Key and connect again.")
        }
        if text.contains("permission denied") || text.contains("too many authentication failures") {
            return VMSSHFailure(kind: .keyRefused,
                                message: "The guest refused Låda's key. Add Låda's public key to the user's ~/.ssh/authorized_keys (Configure → Guest Access → Copy Låda's Public Key), and check the user name.")
        }
        if text.contains("connection refused") {
            return VMSSHFailure(kind: .refused,
                                message: "Nothing answers on the SSH port. Install and start the SSH server in the guest (for example: sudo apt install openssh-server).")
        }
        if text.contains("timed out") || text.contains("no route to host") || text.contains("host is down") || text.contains("network is unreachable") {
            return VMSSHFailure(kind: .unreachable,
                                message: "The VM doesn't answer at its address. It may still be booting, or a firewall in the guest blocks SSH.")
        }
        if text.contains("subsystem request failed") || text.contains("sftp-server") {
            return VMSSHFailure(kind: .noFileTransfer,
                                message: "The guest's SSH server can't copy files: it has no SFTP server. Install it in the guest (for example: sudo apk add openssh-sftp-server, or sudo apt install openssh-sftp-server).")
        }
        let line = stderr.split(whereSeparator: \.isNewline).last.map(String.init) ?? "exit status \(exitStatus)"
        return VMSSHFailure(kind: .other, message: "SSH failed: \(SecretRedactor.redact(line))")
    }
}

/// Låda's known_hosts file (`Application Support/Lada/SSH/known_hosts`), keyed by VM.
public enum VMKnownHosts {
    public static var defaultURL: URL { LadaSSHKey.defaultFolder.appendingPathComponent("known_hosts") }

    /// `text` without the lines for this VM (comments and other hosts stay as they were).
    public static func removing(vmID: UUID, from text: String) -> String {
        let alias = VMSSHCommand.hostKeyAlias(vmID)
        let kept = text.split(separator: "\n", omittingEmptySubsequences: false).filter { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.hasPrefix("#"), let hosts = trimmed.split(separator: " ").first else { return true }
            let names = hosts.split(separator: ",").map { name -> Substring in
                // `[alias]:port` when the port isn't 22.
                if name.hasPrefix("["), let close = name.firstIndex(of: "]") { return name[name.index(after: name.startIndex)..<close] }
                return name
            }
            return !names.contains { $0 == alias }
        }
        return kept.joined(separator: "\n")
    }

    /// Forgets the VM's host key (Forget Host Key, or when the VM is deleted).
    public static func forget(vmID: UUID, at url: URL = defaultURL) throws {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return }
        let updated = removing(vmID: vmID, from: text)
        guard updated != text else { return }
        try LadaSSHKey.replacePrivately(Data(updated.utf8), at: url)
    }
}
