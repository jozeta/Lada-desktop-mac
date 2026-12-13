import Foundation
import Observation

/// A folder in the Virtual Machines list: a name, its VMs in the order shown, and whether it is
/// collapsed. One level only; a VM is in at most one folder.
public struct VMFolder: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public var name: String
    public var vmIDs: [UUID]
    public var collapsed: Bool

    public init(id: UUID = UUID(), name: String, vmIDs: [UUID] = [], collapsed: Bool = false) {
        self.id = id
        self.name = name
        self.vmIDs = vmIDs
        self.collapsed = collapsed
    }
}

/// The folders and the order of the VMs outside them. VMs Låda doesn't know (deleted outside
/// Låda) are ignored when the list is built; VMs not mentioned here show at the top level in the
/// VM service's order, after the ones the user placed.
public struct VMFolderLayout: Codable, Equatable, Sendable {
    public static let maxNameLength = 64

    public var folders: [VMFolder] = []
    /// The top-level VMs the user placed, in order.
    public var topLevelOrder: [UUID] = []

    public init(folders: [VMFolder] = [], topLevelOrder: [UUID] = []) {
        self.folders = folders
        self.topLevelOrder = topLevelOrder
    }

    public struct NameError: Error, LocalizedError, Equatable {
        public let message: String
        public var errorDescription: String? { message }
    }

    /// What's wrong with a folder name, in plain words, or nil (`excluding`: the folder being renamed).
    public static func problem(name: String, excluding: UUID?, folders: [VMFolder]) -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "Give the folder a name." }
        if trimmed.count > maxNameLength { return "Use at most \(maxNameLength) characters for the folder name." }
        if folders.contains(where: { $0.id != excluding && $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            return "A folder named “\(trimmed)” already exists."
        }
        return nil
    }

    /// "New Folder", or "New Folder 2", 3… when that is taken.
    public func suggestedName() -> String {
        var name = "New Folder"
        var number = 2
        while Self.problem(name: name, excluding: nil, folders: folders) != nil {
            name = "New Folder \(number)"
            number += 1
        }
        return name
    }

    @discardableResult
    public mutating func addFolder(named name: String) throws -> VMFolder {
        if let problem = Self.problem(name: name, excluding: nil, folders: folders) { throw NameError(message: problem) }
        let folder = VMFolder(name: name.trimmingCharacters(in: .whitespacesAndNewlines))
        folders.append(folder)
        return folder
    }

    public mutating func rename(_ id: UUID, to name: String) throws {
        guard let index = folders.firstIndex(where: { $0.id == id }) else { return }
        if let problem = Self.problem(name: name, excluding: id, folders: folders) { throw NameError(message: problem) }
        folders[index].name = name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The folder goes; its VMs move to the top level (after the ones placed there).
    public mutating func deleteFolder(_ id: UUID) {
        folders.removeAll { $0.id == id }
    }

    public mutating func setCollapsed(_ id: UUID, _ collapsed: Bool) {
        guard let index = folders.firstIndex(where: { $0.id == id }) else { return }
        folders[index].collapsed = collapsed
    }

    public func folder(of vm: UUID) -> VMFolder? {
        folders.first { $0.vmIDs.contains(vm) }
    }

    /// Moves a VM into a folder (`folder` nil: the top level), before `before` when that VM is
    /// there, otherwise at the end. `looseOrder` is the top level as shown, so a reorder there
    /// keeps the VMs the user hasn't placed where they are. An unknown folder changes nothing.
    public mutating func move(_ vm: UUID, to folder: UUID?, before: UUID? = nil, looseOrder: [UUID] = []) {
        guard before != vm else { return }
        if let folder, !folders.contains(where: { $0.id == folder }) { return }
        for index in folders.indices { folders[index].vmIDs.removeAll { $0 == vm } }
        topLevelOrder.removeAll { $0 == vm }
        if let folder, let index = folders.firstIndex(where: { $0.id == folder }) {
            Self.insert(vm, before: before, into: &folders[index].vmIDs)
        } else {
            var order = looseOrder.isEmpty ? topLevelOrder : looseOrder.filter { $0 != vm }
            if let before, !order.contains(before) { order.append(before) }
            Self.insert(vm, before: before, into: &order)
            topLevelOrder = order
        }
    }

    private static func insert(_ vm: UUID, before: UUID?, into list: inout [UUID]) {
        if let before, let position = list.firstIndex(of: before) {
            list.insert(vm, at: position)
        } else {
            list.append(vm)
        }
    }

    /// Removes deleted VMs. Returns whether anything changed.
    @discardableResult
    public mutating func forget(_ vms: Set<UUID>) -> Bool {
        let before = self
        for index in folders.indices { folders[index].vmIDs.removeAll { vms.contains($0) } }
        topLevelOrder.removeAll { vms.contains($0) }
        return self != before
    }

    /// The items by folder (in each folder's order) and the rest at the top level.
    public func grouped<Item: Identifiable>(_ items: [Item]) -> (folders: [(folder: VMFolder, items: [Item])], loose: [Item])
        where Item.ID == UUID {
        let byID = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let grouped = folders.map { folder in (folder: folder, items: folder.vmIDs.compactMap { byID[$0] }) }
        let inFolders = Set(folders.flatMap(\.vmIDs))
        let placed = topLevelOrder.filter { !inFolders.contains($0) }.compactMap { byID[$0] }
        let placedIDs = Set(placed.map(\.id))
        let rest = items.filter { !inFolders.contains($0.id) && !placedIDs.contains($0.id) }
        return (grouped, placed + rest)
    }

    /// A hand-edited file made consistent: one folder per id, each VM once and in one folder
    /// (the first that lists it), the top level without duplicates or VMs that are in a folder.
    public func sanitized() -> VMFolderLayout {
        var seenFolders: Set<UUID> = []
        var seenVMs: Set<UUID> = []
        var clean: [VMFolder] = []
        for var folder in folders where seenFolders.insert(folder.id).inserted {
            folder.vmIDs = folder.vmIDs.filter { seenVMs.insert($0).inserted }
            clean.append(folder)
        }
        let top = topLevelOrder.filter { seenVMs.insert($0).inserted }
        return VMFolderLayout(folders: clean, topLevelOrder: top)
    }

    /// "3 VMs · 1 running", "1 VM" or "Empty" for a folder row.
    public static func countText(total: Int, running: Int) -> String {
        guard total > 0 else { return "Empty" }
        let count = "\(total) VM\(total == 1 ? "" : "s")"
        return running > 0 ? "\(count) · \(running) running" : count
    }
}

/// `VMFolders.json` next to the VM bundles in Application Support.
public struct VMFolderStore: Sendable {
    public let url: URL

    public init(url: URL = VMFolderStore.defaultURL()) {
        self.url = url
    }

    public static func defaultURL() -> URL {
        VMBundle.defaultRoot().deletingLastPathComponent().appendingPathComponent("VMFolders.json")
    }

    /// A missing file is no folders. A damaged one is moved aside to
    /// `VMFolders.damaged-<time>.json` (so the next save can't overwrite it) and the list starts
    /// without folders, with a problem in plain words that says where the file went.
    public func load(now: Date = Date()) -> (layout: VMFolderLayout, problem: String?) {
        guard FileManager.default.fileExists(atPath: url.path) else { return (VMFolderLayout(), nil) }
        do {
            return (try JSONDecoder().decode(VMFolderLayout.self, from: Data(contentsOf: url)).sanitized(), nil)
        } catch {
            let reason = error.localizedDescription
            let stamp = now.formatted(Date.VerbatimFormatStyle(
                format: "\(year: .defaultDigits)\(month: .twoDigits)\(day: .twoDigits)-\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased))\(minute: .twoDigits)\(second: .twoDigits)",
                timeZone: .current, calendar: Calendar(identifier: .gregorian)))
            let aside = url.deletingLastPathComponent().appendingPathComponent("VMFolders.damaged-\(stamp).json")
            let shown = aside.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")
            do {
                try FileManager.default.moveItem(at: url, to: aside)
                return (VMFolderLayout(), "The VM folders (\(url.lastPathComponent)) couldn't be read (\(reason)), so the list starts without folders. The damaged file was kept as \(shown).")
            } catch {
                return (VMFolderLayout(), "The VM folders (\(url.lastPathComponent)) couldn't be read (\(reason)) or moved aside (\(error.localizedDescription)), so the list starts without folders and the file is left as it is.")
            }
        }
    }

    public func save(_ layout: VMFolderLayout) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(layout).write(to: url, options: .atomic)
    }
}

/// The folders the Virtual Machines list and VM Overview show. Live: saved in `VMFolders.json`
/// after every change; mock (`store` nil): kept in memory, so tests and snapshots never touch the
/// user's file.
@MainActor
@Observable
public final class VMFolderModel {
    public let store: VMFolderStore?
    public private(set) var layout: VMFolderLayout
    /// Why the saved folders couldn't be read at launch, for Activity.
    public let loadProblem: String?
    /// The last rename/add refusal or save failure, in plain words; nil after a change that worked.
    public private(set) var problem: String?
    /// The VMs that exist now; moves of any other id are ignored. Nil accepts every id.
    @ObservationIgnored public var knownVMs: (() -> Set<UUID>)?

    public init(store: VMFolderStore?) {
        self.store = store
        let loaded = store?.load() ?? (layout: VMFolderLayout(), problem: nil)
        self.layout = loaded.layout
        self.loadProblem = loaded.problem
    }

    private func change(_ body: (inout VMFolderLayout) throws -> Void) -> Bool {
        var updated = layout
        do {
            try body(&updated)
        } catch {
            problem = error.localizedDescription
            return false
        }
        guard updated != layout else {
            problem = nil
            return true
        }
        layout = updated
        do {
            try store?.save(updated)
            problem = nil
        } catch {
            problem = "Couldn't save the VM folders: \(error.localizedDescription)"
        }
        return true
    }

    @discardableResult
    public func addFolder(named name: String) -> VMFolder? {
        var added: VMFolder?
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

    /// Only VMs that exist are moved (a drop can carry any id); `before` and `looseOrder` are
    /// limited to them too.
    public func move(_ vm: UUID, to folder: UUID?, before: UUID? = nil, looseOrder: [UUID] = []) {
        let known = knownVMs?()
        if let known, !known.contains(vm) { return }
        let before = before.flatMap { id in known.map { $0.contains(id) ? id : nil } ?? id }
        let order = known.map { set in looseOrder.filter { set.contains($0) } } ?? looseOrder
        _ = change { $0.move(vm, to: folder, before: before, looseOrder: order) }
    }

    public func forget(_ vms: Set<UUID>) {
        _ = change { $0.forget(vms) }
    }

    public func clearProblem() {
        problem = nil
    }
}
