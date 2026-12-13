import Foundation

/// The rules a list folder's name follows, shared by the Virtual Machines and Containers folders
/// (each page keeps its own folders).
public enum FolderNameRules {
    public static let maxLength = 64

    /// What's wrong with a folder name, in plain words, or nil. `existing` are the page's folders;
    /// `excluding` is the folder being renamed.
    public static func problem(name: String, excluding: UUID?, existing: [(id: UUID, name: String)]) -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "Give the folder a name." }
        if trimmed.count > maxLength { return "Use at most \(maxLength) characters for the folder name." }
        if existing.contains(where: { $0.id != excluding && $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            return "A folder named “\(trimmed)” already exists."
        }
        return nil
    }

    /// "New Folder", or "New Folder 2", 3… when that is taken.
    public static func suggestedName(existing: [(id: UUID, name: String)]) -> String {
        var name = "New Folder"
        var number = 2
        while problem(name: name, excluding: nil, existing: existing) != nil {
            name = "New Folder \(number)"
            number += 1
        }
        return name
    }
}

/// Loading a folders file (`VMFolders.json`, `ContainerFolders.json`).
public enum FolderFile {
    /// A missing file is `empty` with no problem. A damaged one is moved aside to
    /// `<name>.damaged-<time>.json` (so the next save can't overwrite it) and the list starts
    /// without folders, with a problem in plain words that says where the file went. `label` names
    /// the folders in that problem ("VM folders").
    public static func load<Layout: Decodable>(
        _ type: Layout.Type, from url: URL, label: String, empty: Layout, now: Date = Date()
    ) -> (layout: Layout, problem: String?) {
        guard FileManager.default.fileExists(atPath: url.path) else { return (empty, nil) }
        do {
            return (try JSONDecoder().decode(Layout.self, from: Data(contentsOf: url)), nil)
        } catch {
            let reason = error.localizedDescription
            let stamp = now.formatted(Date.VerbatimFormatStyle(
                format: "\(year: .defaultDigits)\(month: .twoDigits)\(day: .twoDigits)-\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased))\(minute: .twoDigits)\(second: .twoDigits)",
                timeZone: .current, calendar: Calendar(identifier: .gregorian)))
            let stem = url.deletingPathExtension().lastPathComponent
            let aside = url.deletingLastPathComponent().appendingPathComponent("\(stem).damaged-\(stamp).json")
            let shown = aside.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")
            do {
                try FileManager.default.moveItem(at: url, to: aside)
                return (empty, "The \(label) (\(url.lastPathComponent)) couldn't be read (\(reason)), so the list starts without folders. The damaged file was kept as \(shown).")
            } catch {
                return (empty, "The \(label) (\(url.lastPathComponent)) couldn't be read (\(reason)) or moved aside (\(error.localizedDescription)), so the list starts without folders and the file is left as it is.")
            }
        }
    }

    public static func save<Layout: Encodable>(_ layout: Layout, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(layout).write(to: url, options: .atomic)
    }
}
