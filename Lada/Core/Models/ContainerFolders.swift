import Foundation
import Observation

/// A folder in the Containers list: a name, the items in it and whether it is collapsed. An item
/// is a container's ID or a whole stack (`stack:<name>`, the stack row's ID). One level only; an
/// item is in at most one folder. Separate from the Virtual Machines folders.
public struct ContainerFolder: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public var name: String
    public var itemIDs: [String]
    public var collapsed: Bool

    public init(id: UUID = UUID(), name: String, itemIDs: [String] = [], collapsed: Bool = false) {
        self.id = id
        self.name = name
        self.itemIDs = itemIDs
        self.collapsed = collapsed
    }
}

/// The Containers list's folders. Rows inside a folder and at the top level keep the table's sort
/// order (no manual order); folders sort by name and come before the loose rows. Items that no
/// longer exist are ignored when the list is built.
public struct ContainerFolderLayout: Codable, Equatable, Sendable {
    public var folders: [ContainerFolder] = []

    public init(folders: [ContainerFolder] = []) {
        self.folders = folders
    }

    public struct NameError: Error, LocalizedError, Equatable {
        public let message: String
        public var errorDescription: String? { message }
    }

    /// The folder item for a whole stack: the same ID as its row in the list.
    public static func itemID(stack name: String) -> String {
        ContainerListRow.stackPrefix + name
    }

    /// What's wrong with a folder name, in plain words, or nil (`excluding`: the folder being renamed).
    public static func problem(name: String, excluding: UUID?, folders: [ContainerFolder]) -> String? {
        FolderNameRules.problem(name: name, excluding: excluding, existing: folders.map { ($0.id, $0.name) })
    }

    public func suggestedName() -> String {
        FolderNameRules.suggestedName(existing: folders.map { ($0.id, $0.name) })
    }

    @discardableResult
    public mutating func addFolder(named name: String) throws -> ContainerFolder {
        if let problem = Self.problem(name: name, excluding: nil, folders: folders) { throw NameError(message: problem) }
        let folder = ContainerFolder(name: name.trimmingCharacters(in: .whitespacesAndNewlines))
        folders.append(folder)
        return folder
    }

    public mutating func rename(_ id: UUID, to name: String) throws {
        guard let index = folders.firstIndex(where: { $0.id == id }) else { return }
        if let problem = Self.problem(name: name, excluding: id, folders: folders) { throw NameError(message: problem) }
        folders[index].name = name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The folder goes; its items show at the top level again. No container is touched.
    public mutating func deleteFolder(_ id: UUID) {
        folders.removeAll { $0.id == id }
    }

    public mutating func setCollapsed(_ id: UUID, _ collapsed: Bool) {
        guard let index = folders.firstIndex(where: { $0.id == id }) else { return }
        folders[index].collapsed = collapsed
    }

    public func folder(of item: String) -> ContainerFolder? {
        folders.first { $0.itemIDs.contains(item) }
    }

    /// Moves an item into a folder (`folder` nil: out to the top level). Already there: nothing
    /// changes. An unknown folder changes nothing.
    public mutating func move(_ item: String, to folder: UUID?) {
        if let folder, !folders.contains(where: { $0.id == folder }) { return }
        if folder != nil, self.folder(of: item)?.id == folder { return }
        for index in folders.indices { folders[index].itemIDs.removeAll { $0 == item } }
        if let folder, let index = folders.firstIndex(where: { $0.id == folder }) {
            folders[index].itemIDs.append(item)
        }
    }

    /// Removes deleted containers. Returns whether anything changed.
    @discardableResult
    public mutating func forget(_ items: Set<String>) -> Bool {
        let before = self
        for index in folders.indices { folders[index].itemIDs.removeAll { items.contains($0) } }
        return self != before
    }

    /// A folder's items that match no container or stack in `known` (removed outside Låda), in
    /// the folder's order.
    public func missingItems(in folder: UUID, known: Set<String>) -> [String] {
        folders.first { $0.id == folder }?.itemIDs.filter { !known.contains($0) } ?? []
    }

    /// Takes the folder's missing items out of it (the user asked): only those in `listed` (what
    /// the menu showed) that are still missing from `known`. Returns whether anything changed.
    @discardableResult
    public mutating func removeMissingItems(in folder: UUID, listed: [String], known: Set<String>) -> Bool {
        guard let index = folders.firstIndex(where: { $0.id == folder }) else { return false }
        let gone = Set(listed).subtracting(known)
        let before = folders[index].itemIDs
        folders[index].itemIDs.removeAll { gone.contains($0) }
        return folders[index].itemIDs != before
    }

    /// What a container list offers to folders: containers outside stacks (by ID) and whole
    /// stacks (`stack:<name>`). A stack member moves only with its stack.
    public static func items(for containers: [ContainerModel]) -> Set<String> {
        Set(containers.map { container in container.composeProject.map(itemID(stack:)) ?? container.id })
    }

    /// The rows by folder and the rest at the top level, each in the order given (the table's
    /// sort). Folders sort by name. With a filter on (`hideEmptyFolders`), a folder shows only
    /// when some of its rows match.
    public func grouped<Item: Identifiable>(_ items: [Item], hideEmptyFolders: Bool)
        -> (folders: [(folder: ContainerFolder, items: [Item])], loose: [Item]) where Item.ID == String {
        var folderOf: [String: UUID] = [:]
        for folder in folders {
            for item in folder.itemIDs where folderOf[item] == nil { folderOf[item] = folder.id }
        }
        let sortedFolders = folders.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        let grouped = sortedFolders.map { folder in
            (folder: folder, items: items.filter { folderOf[$0.id] == folder.id })
        }
        let loose = items.filter { folderOf[$0.id] == nil }
        return (hideEmptyFolders ? grouped.filter { !$0.items.isEmpty } : grouped, loose)
    }

    /// A hand-edited file made consistent: one folder per id, each item once and in one folder
    /// (the first that lists it).
    public func sanitized() -> ContainerFolderLayout {
        var seenFolders: Set<UUID> = []
        var seenItems: Set<String> = []
        var clean: [ContainerFolder] = []
        for var folder in folders where seenFolders.insert(folder.id).inserted {
            folder.itemIDs = folder.itemIDs.filter { seenItems.insert($0).inserted }
            clean.append(folder)
        }
        return ContainerFolderLayout(folders: clean)
    }

    /// "3 containers", "1 container" or "Empty" for a folder row (stacks count by their members).
    public static func countText(containers: Int) -> String {
        guard containers > 0 else { return "Empty" }
        return "\(containers) container\(containers == 1 ? "" : "s")"
    }
}

/// `ContainerFolders.json` in Låda's Application Support folder, next to (never inside)
/// `VMFolders.json`.
public struct ContainerFolderStore: Sendable {
    public let url: URL

    public init(url: URL = ContainerFolderStore.defaultURL()) {
        self.url = url
    }

    public static func defaultURL() -> URL {
        VMFolderStore.defaultURL().deletingLastPathComponent().appendingPathComponent("ContainerFolders.json")
    }

    public func load(now: Date = Date()) -> (layout: ContainerFolderLayout, problem: String?) {
        let loaded = FolderFile.load(ContainerFolderLayout.self, from: url, label: "container folders",
                                     empty: ContainerFolderLayout(), now: now)
        return (loaded.layout.sanitized(), loaded.problem)
    }

    public func save(_ layout: ContainerFolderLayout) throws {
        try FolderFile.save(layout, to: url)
    }
}

/// The folders the Containers list shows. Live: saved in `ContainerFolders.json` after every
/// change; mock (`store` nil): kept in memory, so tests and snapshots never touch the user's file.
@MainActor
@Observable
public final class ContainerFolderModel {
    public let store: ContainerFolderStore?
    public private(set) var layout: ContainerFolderLayout
    /// Why the saved folders couldn't be read at launch, for Activity.
    public let loadProblem: String?
    /// The last refused name, in plain words; nil after any change that worked.
    public private(set) var refusal: String?
    /// The last failed save; nil once a save works again. Kept apart from `refusal` so clearing a
    /// refused name never hides that the folders aren't being saved.
    public private(set) var saveProblem: String?
    /// What the list shows: a save failure and a refused name, in that order.
    public var problem: String? {
        let parts = [saveProblem, refusal].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }
    /// The items that can go into a folder now (containers outside stacks, and stacks); moves of
    /// any other id into a folder are ignored. Nil accepts every id.
    @ObservationIgnored public var knownItems: (() -> Set<String>)?

    public init(store: ContainerFolderStore?) {
        self.store = store
        let loaded = store?.load() ?? (layout: ContainerFolderLayout(), problem: nil)
        self.layout = loaded.layout
        self.loadProblem = loaded.problem
    }

    private func change(_ body: (inout ContainerFolderLayout) throws -> Void) -> Bool {
        var updated = layout
        do {
            try body(&updated)
        } catch {
            refusal = error.localizedDescription
            return false
        }
        refusal = nil
        guard updated != layout else { return true }
        layout = updated
        do {
            try store?.save(updated)
            saveProblem = nil
        } catch {
            saveProblem = "Couldn't save the container folders: \(error.localizedDescription)"
        }
        return true
    }

    @discardableResult
    public func addFolder(named name: String) -> ContainerFolder? {
        var added: ContainerFolder?
        _ = change { added = try $0.addFolder(named: name) }
        return added
    }

    @discardableResult
    public func rename(_ id: UUID, to name: String) -> Bool {
        change { try $0.rename(id, to: name) }
    }

    public func deleteFolder(_ id: UUID) {
        _ = change { $0.deleteFolder(id) }
    }

    public func setCollapsed(_ id: UUID, _ collapsed: Bool) {
        _ = change { $0.setCollapsed(id, collapsed) }
    }

    /// Into a folder: only items that exist now (a drop can carry any id, and a stack member never
    /// leaves its stack). Out to the top level: always.
    public func move(_ item: String, to folder: UUID?) {
        if folder != nil, let known = knownItems?(), !known.contains(item) { return }
        _ = change { $0.move(item, to: folder) }
    }

    public func forget(_ items: Set<String>) {
        _ = change { $0.forget(items) }
    }

    public func removeMissingItems(in folder: UUID, listed: [String], known: Set<String>) {
        _ = change { $0.removeMissingItems(in: folder, listed: listed, known: known) }
    }

    /// Clears a refused name (the prompt opened again or was cancelled); a save failure stays.
    public func clearRefusal() {
        refusal = nil
    }
}
