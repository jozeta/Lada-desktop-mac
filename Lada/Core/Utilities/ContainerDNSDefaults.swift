import Darwin
import Foundation

/// Default DNS for containers: the `[container.dns]` table of config.toml, read by `container
/// run`, `container build` and `container builder start` when no `--dns`, `--dns-search` or
/// `--dns-option` is given (container 1.7.1, apple/container#1614, docs/container-system-config.md).
/// Keys: `nameservers`, `searchDomains`, `options` (and `domain`, which Låda leaves alone).
public struct ContainerDNSDefaults: Equatable, Sendable {
    public var nameservers: [String] = []
    public var searchDomains: [String] = []
    public var options: [String] = []

    public init(nameservers: [String] = [], searchDomains: [String] = [], options: [String] = []) {
        self.nameservers = nameservers
        self.searchDomains = searchDomains
        self.options = options
    }

    public var isEmpty: Bool { nameservers.isEmpty && searchDomains.isEmpty && options.isEmpty }

    /// Splits a field the user typed: commas or spaces between values.
    public static func list(from text: String) -> [String] {
        text.split(whereSeparator: { $0 == "," || $0.isWhitespace }).map(String.init)
    }

    /// The first value that isn't valid, in plain words; nil when every value is.
    public var problem: String? {
        if let bad = (nameservers + searchDomains + options).first(where: ValidationUtils.containsControlCharacters) {
            return "'\(bad.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) })' contains a control character."
        }
        if let bad = nameservers.first(where: { !ValidationUtils.isValidIPAddress($0) }) {
            return "Nameserver '\(bad)' isn't an IPv4 or IPv6 address."
        }
        if let bad = searchDomains.first(where: { !ValidationUtils.isValidSearchDomain($0) }) {
            return "Search domain '\(bad)' isn't a valid DNS name."
        }
        if let bad = options.first(where: { !ValidationUtils.isValidDNSOption($0) }) {
            return "Option '\(bad)' isn't a resolver option: use a name such as rotate, or name:value such as ndots:2."
        }
        return nil
    }
}

public extension ValidationUtils {
    /// A plain IPv4 or IPv6 address (no prefix length, zone or port).
    static func isValidIPAddress(_ text: String) -> Bool {
        // inet_pton stops at a NUL, so "1.1.1.1\0…" would pass without this.
        guard !text.isEmpty, !text.contains("%"), !containsControlCharacters(text) else { return false }
        var v4 = in_addr()
        var v6 = in6_addr()
        return inet_pton(AF_INET, text, &v4) == 1 || inet_pton(AF_INET6, text, &v6) == 1
    }

    static func containsControlCharacters(_ text: String) -> Bool {
        text.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }

    /// A resolver search domain: dot-separated labels of letters, digits and hyphens.
    static func isValidSearchDomain(_ name: String) -> Bool {
        !name.hasPrefix(".") && isValidDNSAlias(name)
    }

    /// A resolv.conf option: `name` or `name:value` (ndots:2, timeout:1, rotate, edns0).
    static func isValidDNSOption(_ option: String) -> Bool {
        option.range(of: #"^[A-Za-z][A-Za-z0-9_-]*(:[A-Za-z0-9._-]+)?$"#, options: .regularExpression) != nil
    }
}

public extension ContainerConfigFile {
    private static let containerDNSTable = "container.dns"
    private static let containerDNSKeys = ["nameservers", "searchDomains", "options"]

    private static func values(_ defaults: ContainerDNSDefaults) -> [(key: String, values: [String])] {
        [("nameservers", defaults.nameservers), ("searchDomains", defaults.searchDomains), ("options", defaults.options)]
    }

    /// `key = ["a", "b"]`. Values are validated first, so they never hold quotes or backslashes.
    private static func line(_ key: String, _ values: [String]) -> String {
        "\(key) = [" + values.map { "\"\($0)\"" }.joined(separator: ", ") + "]"
    }

    /// The `[container.dns]` table Låda writes, as shown in the preview and the manual fix.
    static func containerDNSSnippet(_ defaults: ContainerDNSDefaults) -> String {
        (["[\(containerDNSTable)]"] + values(defaults).filter { !$0.values.isEmpty }.map { line($0.key, $0.values) })
            .joined(separator: "\n")
    }

    /// The key a line inside a table sets, quotes and spaces around dots removed
    /// (`'nameservers' = …` → nameservers, `"dns" . options = …` → dns.options).
    private static func key(of line: String) -> String? {
        let part = #"(?:"[^"]*"|'[^']*'|[A-Za-z0-9_-]+)"#
        guard let range = line.range(of: #"^\s*"# + part + #"(?:\s*\.\s*"# + part + #")*\s*="#,
                                     options: .regularExpression) else { return nil }
        let raw = line[range].dropLast().trimmingCharacters(in: .whitespaces)
        return raw.matches(of: /"([^"]*)"|'([^']*)'|([A-Za-z0-9_-]+)/)
            .map { String($0.1 ?? $0.2 ?? $0.3 ?? "") }
            .joined(separator: ".")
    }

    /// The line without its trailing comment (quoted `#` stays).
    private static func withoutComment(_ line: String) -> String {
        String(line.dropLast(trailingComment(of: line).count))
    }

    /// The quoted strings of a one-line array value (comments ignored).
    private static func strings(in line: String) -> [String] {
        let value = withoutComment(line).split(separator: "=", maxSplits: 1).last.map(String.init) ?? ""
        return value.matches(of: /"([^"]*)"|'([^']*)'/).map { String($0.1 ?? $0.2 ?? "") }
    }

    /// A `# comment` after a key's value, with the spaces before it; "" when there is none.
    /// `#` inside a quoted string isn't a comment.
    private static func trailingComment(of line: String) -> String {
        guard let equals = line.firstIndex(of: "=") else { return "" }
        var quote: Character?
        var index = line.index(after: equals)
        while index < line.endIndex {
            let char = line[index]
            if let open = quote {
                if char == open { quote = nil }
            } else if char == "\"" || char == "'" {
                quote = char
            } else if char == "#" {
                var start = index
                while start > equals, line[line.index(before: start)].isWhitespace { start = line.index(before: start) }
                return String(line[start...])
            }
            index = line.index(after: index)
        }
        return ""
    }

    /// Why Låda won't edit `[container.dns]` in this file, or nil when it can. Like
    /// `unsupportedDNSLayout`: only a plain `[container.dns]` table with one-line arrays is edited.
    static func unsupportedContainerDNSLayout(in toml: String) -> String? {
        let eol = lineEnding(of: toml)
        let lines = toml.components(separatedBy: eol)
        if lines.contains(where: { $0.contains("\r") || $0.contains("\n") }) { return "it mixes line endings" }
        if toml.contains("\"\"\"") || toml.contains("'''") { return "it contains multi-line strings" }
        var table: String?
        var headers = 0
        for line in lines {
            if let name = tableName(line) {
                table = name
                if name == containerDNSTable { headers += 1 }
                if name.range(of: #"^["']container["']|^container\s*\.\s*["']dns["']"#, options: .regularExpression) != nil {
                    return "it names the container table with quotes"
                }
                continue
            }
            guard let key = key(of: line) else { continue }
            switch table {
            case nil where key == "container" || key.hasPrefix("container."):
                return "it sets container as a dotted key or inline table"
            case "container"? where key == "dns" || key.hasPrefix("dns."):
                return "it sets dns inside [container] as a dotted key or inline table"
            case containerDNSTable? where containerDNSKeys.contains(key):
                let value = withoutComment(line).split(separator: "=", maxSplits: 1).last.map(String.init) ?? ""
                if value.contains("["), !value.contains("]") { return "its \(key) list spans several lines" }
            default:
                break
            }
        }
        return headers > 1 ? "it defines [container.dns] more than once" : nil
    }

    /// The values in `[container.dns]` (empty lists when it or a key is missing).
    static func containerDNSDefaults(in toml: String) -> ContainerDNSDefaults {
        var defaults = ContainerDNSDefaults()
        var inTable = false
        for line in toml.components(separatedBy: lineEnding(of: toml)) {
            if let name = tableName(line) {
                inTable = name == containerDNSTable
                continue
            }
            guard inTable, let key = key(of: line), containerDNSKeys.contains(key) else { continue }
            let strings = strings(in: line)
            switch key {
            case "nameservers": defaults.nameservers = strings
            case "searchDomains": defaults.searchDomains = strings
            default: defaults.options = strings
            }
        }
        return defaults
    }

    /// Sets the three keys of `[container.dns]` (an empty list removes its key). Every other line,
    /// `domain` and other tables stay byte-identical, with the file's own line endings. A missing
    /// table is appended. Check `unsupportedContainerDNSLayout` first.
    static func setContainerDNSDefaults(_ defaults: ContainerDNSDefaults, in toml: String) -> String {
        let eol = lineEnding(of: toml)
        var lines = toml.components(separatedBy: eol)
        guard let header = lines.firstIndex(where: { tableName($0) == containerDNSTable }) else {
            guard !defaults.isEmpty else { return toml }
            let table = containerDNSSnippet(defaults).replacingOccurrences(of: "\n", with: eol)
            if toml.isEmpty { return table + eol }
            var prefix = toml
            if !prefix.hasSuffix(eol) { prefix += eol }
            if !prefix.hasSuffix(eol + eol) { prefix += eol }
            return prefix + table + eol
        }
        var missing: [String] = []
        for (key, values) in values(defaults) {
            let end = lines[(header + 1)...].firstIndex(where: { tableName($0) != nil }) ?? lines.count
            let index = lines[(header + 1)..<end].firstIndex(where: { self.key(of: $0) == key })
            switch (index, values.isEmpty) {
            case let (index?, false):
                // A line that already holds these values stays as it is.
                if strings(in: lines[index]) != values { lines[index] = line(key, values) + trailingComment(of: lines[index]) }
            case let (index?, true): lines.remove(at: index)
            case (nil, false): missing.append(line(key, values))
            case (nil, true): break
            }
        }
        lines.insert(contentsOf: missing, at: header + 1)
        return lines.joined(separator: eol)
    }
}
