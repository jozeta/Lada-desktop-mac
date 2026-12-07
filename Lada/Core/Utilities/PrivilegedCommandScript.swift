import Foundation

/// A `.command` file that Terminal.app runs to perform one `container` command as an administrator
/// (`sudo`). The user types their password in Terminal, so Låda never runs a shell itself and
/// never sees or holds the password. Every word with a character the shell treats specially is
/// single-quoted by `ShellWords.join`, and
/// callers validate user-supplied values (such as DNS domain names) before building the script.
public enum PrivilegedCommandScript {
    public static func content(executable: String, arguments: [String]) -> String {
        let heading = "Lada: " + ([URL(fileURLWithPath: executable).lastPathComponent] + arguments).joined(separator: " ")
        return """
        #!/bin/sh
        clear
        printf '\\033[1;36m==> %s\\033[0m\\n' \(ExternalTerminalScript.quote(heading))
        printf 'This needs administrator rights. Type your Mac password when Terminal asks for it.\\n\\n'
        sudo \(ShellWords.join([executable] + arguments))
        status=$?
        if [ "$status" -eq 0 ]; then
            printf '\\n\\033[1;32m[Lada] Done. You can close this window.\\033[0m\\n'
        else
            printf '\\n\\033[1;31m[Lada] The command exited with status %d.\\033[0m\\n' "$status"
        fi
        printf 'Press Enter to close this window...'
        read -r _

        """
    }

    /// Writes the script as `lada-admin.command` (mode 0700) in a new private (0700) folder under
    /// the temporary directory and returns its URL. Callers remove the folder when done.
    public static func make(executable: URL, arguments: [String]) throws -> URL {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("lada-admin-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let url = folder.appendingPathComponent("lada-admin.command")
        let data = Data(content(executable: executable.path, arguments: arguments).utf8)
        guard fm.createFile(atPath: url.path, contents: data, attributes: [.posixPermissions: 0o700]) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path])
        }
        return url
    }
}

/// Typed arguments for `container system dns create|delete`. Nil when the name isn't a valid
/// lowercase DNS domain, so an invalid name never reaches a script.
public enum DNSDomainCommand {
    public static func createArguments(_ name: String) -> [String]? {
        ValidationUtils.isValidDNSDomainName(name) ? ["system", "dns", "create", name] : nil
    }

    public static func deleteArguments(_ name: String) -> [String]? {
        ValidationUtils.isValidDNSDomainName(name) ? ["system", "dns", "delete", name] : nil
    }
}
