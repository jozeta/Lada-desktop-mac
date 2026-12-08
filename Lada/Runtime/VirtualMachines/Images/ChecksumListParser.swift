import Foundation

/// Reads SHA-256 checksum lists in GNU (`hash  name`, `hash *name`) and BSD (`SHA256 (name) = hash`) form.
/// Other lines (signatures, comments) are ignored, and names containing `/` are rejected.
enum ChecksumListParser {
    private static let gnu = try? NSRegularExpression(pattern: #"^([0-9a-fA-F]{64}) [ *](.+)$"#)
    private static let bsd = try? NSRegularExpression(pattern: #"^SHA256 \((.+)\) = ([0-9a-fA-F]{64})$"#)

    static func parse(_ text: String) -> [(fileName: String, sha256: String)] {
        var result: [(fileName: String, sha256: String)] = []
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = String(rawLine).trimmingCharacters(in: .whitespaces)
            let parsed: (name: String, hash: String)?
            if let groups = captures(gnu, in: line) {
                parsed = (groups[1], groups[0])
            } else if let groups = captures(bsd, in: line) {
                parsed = (groups[0], groups[1])
            } else {
                parsed = nil
            }
            guard let parsed, !parsed.name.isEmpty, !parsed.name.contains("/") else { continue }
            result.append((parsed.name, parsed.hash.lowercased()))
        }
        return result
    }

    private static func captures(_ regex: NSRegularExpression?, in line: String) -> [String]? {
        let range = NSRange(line.startIndex..., in: line)
        guard let match = regex?.firstMatch(in: line, range: range) else { return nil }
        return (1..<match.numberOfRanges).compactMap { index in
            Range(match.range(at: index), in: line).map { String(line[$0]) }
        }
    }
}
