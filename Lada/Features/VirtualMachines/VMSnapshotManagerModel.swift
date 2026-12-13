import CoreGraphics
import Foundation

/// Where each node of a VM's snapshot tree goes on screen: the grid from
/// `VMSnapshotTree.layout()` (Base on the left, one column per generation, one row per leaf)
/// turned into frames, plus the connecting lines.
struct VMSnapshotTreeGeometry: Equatable {
    typealias Kind = VMSnapshotTree.LayoutNode.Kind

    struct Node: Equatable {
        let kind: Kind
        let parent: Kind?
        let column: Int
        let row: Int
        let frame: CGRect
    }

    struct Edge: Equatable {
        let from: CGPoint
        let to: CGPoint
        /// The line to "You are here" (drawn dashed: the current state isn't a snapshot).
        let toCurrent: Bool
    }

    static let nodeSize = CGSize(width: 150, height: 54)
    static let columnGap: CGFloat = 36
    static let rowGap: CGFloat = 16
    static let padding: CGFloat = 18

    let nodes: [Node]
    let edges: [Edge]
    /// The canvas size that holds every node with padding.
    let size: CGSize

    init(tree: VMSnapshotTree) {
        let size = Self.nodeSize
        let placed = tree.layout().map { node in
            Node(kind: node.kind, parent: node.parent, column: node.column, row: node.row,
                 frame: CGRect(x: Self.padding + CGFloat(node.column) * (size.width + Self.columnGap),
                               y: Self.padding + CGFloat(node.row) * (size.height + Self.rowGap),
                               width: size.width, height: size.height))
        }
        let byKind = Dictionary(placed.map { ($0.kind, $0.frame) }, uniquingKeysWith: { first, _ in first })
        nodes = placed
        edges = placed.compactMap { node in
            guard let parent = node.parent, let from = byKind[parent] else { return nil }
            return Edge(from: CGPoint(x: from.maxX, y: from.midY), to: CGPoint(x: node.frame.minX, y: node.frame.midY),
                        toCurrent: node.kind == .current)
        }
        let maxX = placed.map(\.frame.maxX).max() ?? 0
        let maxY = placed.map(\.frame.maxY).max() ?? 0
        self.size = CGSize(width: maxX + Self.padding, height: maxY + Self.padding)
    }

    func node(_ kind: Kind) -> Node? { nodes.first { $0.kind == kind } }

    enum Direction { case left, right, up, down }

    /// Keyboard selection: left to the parent, right to the first child, up and down to the
    /// neighbour in the same column. Stays put at an edge.
    func move(from kind: Kind, _ direction: Direction) -> Kind {
        guard let current = node(kind) else { return .current }
        switch direction {
        case .left:
            return current.parent ?? kind
        case .right:
            return nodes.filter { $0.parent == kind }.min { $0.row < $1.row }?.kind ?? kind
        case .up:
            return nodes.filter { $0.column == current.column && $0.row < current.row }.max { $0.row < $1.row }?.kind ?? kind
        case .down:
            return nodes.filter { $0.column == current.column && $0.row > current.row }.min { $0.row < $1.row }?.kind ?? kind
        }
    }
}

/// Words, availability and suggestions for the Snapshot Manager (pure, so tests check them).
enum VMSnapshotManagerText {
    typealias Kind = VMSnapshotTree.LayoutNode.Kind

    static func date(_ date: Date) -> String {
        date.formatted(date: .abbreviated, time: .shortened)
    }

    /// Short enough for a tree node: "13 Dec, 10:24".
    static func shortDate(_ date: Date) -> String {
        date.formatted(.dateTime.day().month(.abbreviated).hour().minute())
    }

    /// "1.2 GB of its own" with what is shared, or nil when it wasn't measured.
    static func size(_ size: VMStorageSize?) -> String? {
        guard let size else { return nil }
        let allocated = ByteCountFormatter.string(fromByteCount: size.allocatedBytes, countStyle: .file)
        guard let own = size.privateBytes else { return "\(allocated) allocated" }
        let ownText = ByteCountFormatter.string(fromByteCount: own, countStyle: .file)
        return own < size.allocatedBytes
            ? "\(ownText) of its own (\(allocated) allocated, the rest shared through APFS clones)"
            : "\(ownText) of its own"
    }

    /// "Snapshot 3": the first number not used by a snapshot of this VM.
    static func suggestedSnapshotName(_ tree: VMSnapshotTree) -> String {
        let taken = Set(tree.snapshots.map { $0.name.lowercased() })
        var number = tree.snapshots.count + 1
        while taken.contains("snapshot \(number)") { number += 1 }
        return "Snapshot \(number)"
    }

    /// "<vm> (<snapshot>)", made unique and kept to the 64 characters a VM name allows.
    static func suggestedCloneName(vm: String, snapshot: String, existingNames: [String]) -> String {
        let cleaned = snapshot.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        var base = "\(vm) (\(cleaned))"
        if base.count > 58 { base = String(base.prefix(57)) + "…)" }
        let taken = Set(existingNames.map { $0.lowercased() })
        guard taken.contains(base.lowercased()) else { return base }
        var number = 2
        while taken.contains("\(base) \(number)".lowercased()) { number += 1 }
        return "\(base) \(number)"
    }

    /// The delete confirmation's message: what goes and what stays.
    static func deleteMessage(_ snapshot: VMSnapshot, in tree: VMSnapshotTree) -> String {
        let children = tree.children(of: snapshot.id).count
        let parent = snapshot.parentID.flatMap { tree.snapshot($0)?.name }.map { "“\($0)”" } ?? "Base"
        var text = "Its files are deleted"
        text += snapshot.hasState ? ", including the memory state. " : ". "
        if children > 0 {
            text += "The \(children == 1 ? "snapshot" : "\(children) snapshots") taken after it \(children == 1 ? "is" : "are") kept and now follow\(children == 1 ? "s" : "") \(parent). "
        }
        text += "The virtual machine itself doesn't change, and VMs cloned from this snapshot keep working."
        return text
    }

    /// The clone sheet's summary of what the new VM gets and how space is shared.
    static func cloneSummary(_ snapshot: VMSnapshot, vmName: String, size: VMStorageSize?) -> String {
        var text = "A new, stopped virtual machine from “\(snapshot.name)” of “\(vmName)”: its disk and boot storage are APFS clones, "
            + "so they share their blocks with the snapshot and only what either side changes later takes new space. "
            + "It gets its own id, MAC address and machine identity, no saved state and no snapshots."
        if snapshot.hasState { text += " The snapshot's memory state isn't copied: the clone starts with a normal boot." }
        if let size {
            text += " The snapshot holds \(ByteCountFormatter.string(fromByteCount: size.allocatedBytes, countStyle: .file)) of allocated blocks (measured)."
        }
        return text
    }

    /// Why each action can't run for the selected node, or nil when it can.
    struct Availability: Equatable {
        var take: String?
        var revert: String?
        var delete: String?
        var rename: String?
        var clone: String?
    }

    static func availability(selection: Kind?, vm: VMSummary) -> Availability {
        let pick = "Select a snapshot in the tree."
        var result = Availability(take: VMSnapshotRules.takeProblem(vm))
        guard case .snapshot(let id) = selection, vm.snapshots.snapshot(id) != nil else {
            result.revert = pick
            result.delete = pick
            result.rename = pick
            result.clone = pick
            return result
        }
        result.revert = VMSnapshotRules.revertProblem(vm)
        result.delete = VMSnapshotRules.deleteProblem(vm, snapshotID: id)
        result.rename = vm.snapshotsDamageReason
        result.clone = VMSnapshotRules.cloneProblem(vm)
        return result
    }
}
