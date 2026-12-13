import Foundation

/// The runtime's user configuration file, `config.toml`. Since container 1.0.0 it replaces
/// `container system property set`; the default DNS domain is the `domain` key of `[dns]`.
///
/// Path, from upstream `Sources/ContainerPersistence/PathUtils.swift` (`BaseConfigPath.home`) and
/// `ConfigurationLoader.swift`, and `docs/tutorials/container-system-config-tutorial.md`:
/// `$XDG_CONFIG_HOME/container/config.toml` when `XDG_CONFIG_HOME` is set and not empty,
/// otherwise `~/.config/container/config.toml`. The services read a copy of it on start, so a
/// change needs `container system stop` and `container system start` (docs/networking.md).
public enum ContainerConfigFile {
    public static func userConfigURL(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: String = NSHomeDirectory()
    ) -> URL {
        let base: String
        if let xdg = environment["XDG_CONFIG_HOME"], !xdg.isEmpty {
            base = xdg
        } else {
            base = (homeDirectory as NSString).appendingPathComponent(".config")
        }
        return URL(fileURLWithPath: base, isDirectory: true)
            .appendingPathComponent("container", isDirectory: true)
            .appendingPathComponent("config.toml")
    }

    /// The TOML to add by hand when Låda can't write the file.
    public static func snippet(domain: String) -> String {
        "[dns]\ndomain = \"\(domain)\""
    }

    /// What to do by hand when Låda can't change the file: add the snippet, or remove the key.
    public static func manualInstruction(domain: String?) -> String {
        guard let domain else { return "Remove the line domain = \"…\" from the [dns] table." }
        return "Add this to the file:\n" + snippet(domain: domain)
    }

    /// Why Låda won't edit this file, or nil when it can. Låda edits only a plain `[dns]` table:
    /// `dns` written as a top-level dotted key (`dns.domain = …`), an inline table
    /// (`dns = { … }`), a quoted header (`["dns"]`), a repeated `[dns]`, multi-line strings or
    /// mixed or bare-CR line endings are left alone, because adding a `[dns]` table to them could
    /// give the runtime a file it can't parse.
    public static func unsupportedDNSLayout(in toml: String) -> String? {
        let eol = lineEnding(of: toml)
        let lines = toml.components(separatedBy: eol)
        if lines.contains(where: { $0.contains("\r") || $0.contains("\n") }) {
            return "it mixes line endings"
        }
        if toml.contains("\"\"\"") || toml.contains("'''") {
            return "it contains multi-line strings"
        }
        var seenHeader = false
        var bareDNSHeaders = 0
        for line in lines {
            if let name = tableName(line) {
                seenHeader = true
                if name == "dns" {
                    bareDNSHeaders += 1
                } else if name.range(of: #"^["']dns["']\s*(\.|$)"#, options: .regularExpression) != nil {
                    return "it defines [dns] with a quoted name"
                }
            } else if !seenHeader, line.range(of: #"^\s*(dns|"dns"|'dns')\s*(\.|=)"#, options: .regularExpression) != nil {
                return "it sets dns as a dotted key or inline table"
            }
        }
        return bareDNSHeaders > 1 ? "it defines [dns] more than once" : nil
    }

    /// `setDNSDomain`, or nil when the file uses a layout Låda doesn't edit (`unsupportedDNSLayout`).
    public static func editingDNSDomain(_ name: String?, in toml: String) -> String? {
        unsupportedDNSLayout(in: toml) == nil ? setDNSDomain(name, in: toml) : nil
    }

    /// Sets (`name`) or removes (`nil`) the `domain` key of the top-level `[dns]` table. Only that
    /// one line changes: every other line, comment and table (including `[container.dns]`) stays
    /// byte-identical, with the file's own line endings. A missing `[dns]` table is appended at
    /// the end. Check `unsupportedDNSLayout` first (or use `editingDNSDomain`).
    public static func setDNSDomain(_ name: String?, in toml: String) -> String {
        let eol = lineEnding(of: toml)
        var lines = toml.components(separatedBy: eol)
        let newLine = name.map { "domain = \"\($0)\"" }

        guard let header = lines.firstIndex(where: { tableName($0) == "dns" }) else {
            guard let newLine else { return toml }
            if toml.isEmpty { return "[dns]\(eol)\(newLine)\(eol)" }
            var prefix = toml
            if !prefix.hasSuffix(eol) { prefix += eol }
            if !prefix.hasSuffix(eol + eol) { prefix += eol }
            return prefix + "[dns]\(eol)\(newLine)\(eol)"
        }

        let end = lines[(header + 1)...].firstIndex(where: { tableName($0) != nil }) ?? lines.count
        let keyIndex = lines[(header + 1)..<end].firstIndex(where: { isDomainKey($0) })
        switch (keyIndex, newLine) {
        case let (index?, line?): lines[index] = line
        case let (index?, nil): lines.remove(at: index)
        case let (nil, line?): lines.insert(line, at: header + 1)
        case (nil, nil): break
        }
        return lines.joined(separator: eol)
    }

    static func lineEnding(of toml: String) -> String {
        toml.contains("\r\n") ? "\r\n" : "\n"
    }

    /// `[name]` → `name` for a table header line (not `[[array]]`), nil for any other line.
    static func tableName(_ line: String) -> String? {
        var trimmed = line.trimmingCharacters(in: .whitespaces)
        if let hash = trimmed.firstIndex(of: "#") {
            trimmed = String(trimmed[..<hash]).trimmingCharacters(in: .whitespaces)
        }
        guard trimmed.hasPrefix("["), trimmed.hasSuffix("]"), !trimmed.hasPrefix("[[") else { return nil }
        // `[ container . dns ]` is the same table as `[container.dns]`.
        return String(trimmed.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
            .replacing(/\s*\.\s*/, with: ".")
    }

    private static func isDomainKey(_ line: String) -> Bool {
        line.range(of: #"^\s*"?domain"?\s*="#, options: .regularExpression) != nil
    }
}
