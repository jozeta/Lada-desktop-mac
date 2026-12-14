import Foundation

/// Multi-selection helpers for the Containers and Images lists.
public enum BulkSelection {
    /// The container IDs a list selection covers, in list order and without duplicates. A stack
    /// row stands for all of its members; a member can also be picked on its own.
    public static func containerIDs(in selection: Set<String>, rows: [ContainerListRow]) -> [String] {
        var ids: [String] = []
        var seen = Set<String>()
        for row in rows {
            switch row {
            case .container(let container):
                if selection.contains(container.id), seen.insert(container.id).inserted { ids.append(container.id) }
            case .stack(let group):
                let wholeStack = selection.contains(row.id)
                for member in group.members where wholeStack || selection.contains(member.id) {
                    if seen.insert(member.id).inserted { ids.append(member.id) }
                }
            case .folder:
                continue
            }
        }
        return ids
    }

    /// The arrow key behind a selection change (nil: a click, type-select or anything else).
    public enum Arrow: Sendable { case up, down }

    /// Folder rows group rows and aren't selected themselves. The selection to use instead of
    /// `new` when it holds a folder row. After an arrow key the folder is stepped over: the nearest
    /// row past it in the arrow's direction in `visibleRowIDs` (the table's rows top to bottom)
    /// replaces it, so arrows move through folder headers, and ⇧-arrow extends past them. Anything
    /// else (a click, a double-click to rename, type-select) drops the folder: what else was picked
    /// stays, and a folder alone keeps the earlier selection. No row that way: the folder is just
    /// dropped. Nil when `new` holds no folder.
    public static func withoutFolderRows(old: Set<String>, new: Set<String>, visibleRowIDs: [String],
                                         arrow: Arrow?) -> Set<String>? {
        let folders = new.filter(ContainerListRow.isFolderID)
        guard !folders.isEmpty else { return nil }
        let rows = new.subtracting(folders)
        guard let arrow else { return rows.isEmpty ? old : rows }
        // ⇧-arrow shrinking the selection back over a folder: the folder just goes.
        // (Compared on the rows the table shows: a collapsed stack's members aren't among them.)
        let visible = Set(visibleRowIDs)
        if !rows.isEmpty, rows.isStrictSubset(of: old.intersection(visible)) { return rows }
        var result = rows
        // The nearest row that way that isn't selected yet (the table may extend from the folder
        // again, whichever row it keeps as its anchor).
        let isNew: (String) -> Bool = { !ContainerListRow.isFolderID($0) && !rows.contains($0) }
        for folder in folders {
            guard let index = visibleRowIDs.firstIndex(of: folder) else { continue }
            let past = arrow == .down
                ? visibleRowIDs[(index + 1)...].first(where: isNew)
                : visibleRowIDs[..<index].last(where: isNew)
            if let past { result.insert(past) }
        }
        return result.isEmpty ? old : result
    }

    /// Keeps only the IDs that still exist (rows and stack members), so a selection never points
    /// at a deleted or filtered-out item.
    public static func pruned(_ selection: Set<String>, rows: [ContainerListRow]) -> Set<String> {
        var valid = Set<String>()
        for row in rows {
            valid.insert(row.id)
            if case .stack(let group) = row { valid.formUnion(group.members.map(\.id)) }
        }
        return selection.intersection(valid)
    }

    /// Applies a selection change to stack groups: selecting a stack row selects its members,
    /// deselecting it deselects them, and deselecting one member drops the stack's own selection
    /// (it's no longer all selected). A collapsed stack (`collapsedStacks`, by name) that stays
    /// selected keeps its members: the table doesn't show them, so it never reports them.
    public static func cascade(from old: Set<String>, to new: Set<String>, rows: [ContainerListRow],
                               collapsedStacks: Set<String> = []) -> Set<String> {
        var result = new
        for row in rows {
            guard case .stack(let group) = row else { continue }
            let members = Set(group.members.map(\.id))
            let wasSelected = old.contains(row.id), isSelected = new.contains(row.id)
            if isSelected && !wasSelected {
                result.formUnion(members)
            } else if !isSelected && wasSelected {
                result.subtract(members)
            } else if isSelected && collapsedStacks.contains(group.name) {
                result.formUnion(members)
            } else if isSelected && !members.isSubset(of: new) {
                result.remove(row.id)
            }
        }
        return result
    }

    /// The stack row when the selection is exactly one stack and its members, which is still a
    /// single selection (the inspector shows the stack, not bulk actions).
    public static func soleStack(in selection: Set<String>, rows: [ContainerListRow]) -> String? {
        for row in rows {
            guard case .stack(let group) = row, selection.contains(row.id) else { continue }
            return selection == Set(group.members.map(\.id)).union([row.id]) ? row.id : nil
        }
        return nil
    }

    /// Runs `perform` for every item, carrying on after a failure, and reports what happened.
    /// Runs on the caller's actor (`#isolation`), so main-actor callers can pass closures that touch
    /// app state.
    public static func run(_ items: [String], isolation: isolated (any Actor)? = #isolation,
                           perform: (String) async throws -> Void) async -> Outcome {
        var outcome = Outcome()
        for item in items {
            do {
                try await perform(item)
                outcome.succeeded.append(item)
            } catch let error as LadaError {
                outcome.failed.append(Failure(item: item, reason: error.explanation))
            } catch {
                outcome.failed.append(Failure(item: item, reason: error.localizedDescription))
            }
        }
        return outcome
    }

    public struct Failure: Equatable, Sendable {
        public let item: String
        public let reason: String
    }

    public struct Outcome: Equatable, Sendable {
        public var succeeded: [String] = []
        public var failed: [Failure] = []

        /// "Stopped 3 containers." or "Stopped 2 of 3 containers. web: <reason>".
        public func summary(verb: String, noun: String) -> String {
            let total = succeeded.count + failed.count
            let plural = total == 1 ? noun : noun + "s"
            if failed.isEmpty { return "\(verb) \(total) \(plural)." }
            let reasons = failed.map { "\($0.item): \($0.reason)" }.joined(separator: "\n")
            return "\(verb) \(succeeded.count) of \(total) \(plural).\n\(reasons)"
        }
    }
}
