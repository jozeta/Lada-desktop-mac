import Darwin
import Foundation

// Apple's Virtualization framework has no snapshot API. A Låda snapshot is an APFS clone
// (copy-on-write, clonefile(2)) of the VM's disk, NVRAM / auxiliary storage, identity files and
// settings, plus the saved memory state (`saveMachineStateTo`) when it was taken while the VM ran.
// Snapshots live in the bundle's `Snapshots/<UUID>/` folders; `Snapshots/snapshots.json` holds the
// tree (each snapshot's parent) and which snapshot the current state descends from.

// MARK: - Model

public struct VMSnapshot: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    /// The snapshot this one was taken after; nil for one taken from the base (no earlier snapshot).
    public var parentID: UUID?
    public var name: String
    public var note: String
    public let createdAt: Date
    /// Taken while the VM ran (or had a saved state): reverting restores the memory too.
    public let hasState: Bool

    public init(id: UUID, parentID: UUID?, name: String, note: String, createdAt: Date, hasState: Bool) {
        self.id = id
        self.parentID = parentID
        self.name = name
        self.note = note
        self.createdAt = createdAt
        self.hasState = hasState
    }
}

/// A VM's snapshots as a tree: parents by id, and where the current state hangs ("You are here").
public struct VMSnapshotTree: Codable, Equatable, Sendable {
    public var version: Int
    /// In the order they were taken.
    public var snapshots: [VMSnapshot]
    /// The snapshot the VM's current state descends from (the last one taken or reverted to);
    /// nil when it descends from the base.
    public var currentParentID: UUID?

    public init(snapshots: [VMSnapshot] = [], currentParentID: UUID? = nil) {
        self.version = 1
        self.snapshots = snapshots
        self.currentParentID = currentParentID
    }

    public var isEmpty: Bool { snapshots.isEmpty }

    public func snapshot(_ id: UUID) -> VMSnapshot? { snapshots.first { $0.id == id } }

    /// Direct children (nil: the snapshots taken from the base), oldest first.
    public func children(of id: UUID?) -> [VMSnapshot] {
        snapshots.filter { $0.parentID == id }.sorted { $0.createdAt < $1.createdAt }
    }

    public var roots: [VMSnapshot] { children(of: nil) }

    /// Parent, grandparent, … up to a root (stops at a cycle).
    public func ancestors(of id: UUID) -> [UUID] {
        var result: [UUID] = []
        var seen: Set<UUID> = [id]
        var next = snapshot(id)?.parentID
        while let current = next, !seen.contains(current) {
            result.append(current)
            seen.insert(current)
            next = snapshot(current)?.parentID
        }
        return result
    }

    /// Adds a snapshot of the current state under `currentParentID`, and moves the current state
    /// under it.
    @discardableResult
    public mutating func adding(name: String, note: String, date: Date, hasState: Bool, id: UUID) -> VMSnapshot {
        let snapshot = VMSnapshot(id: id, parentID: currentParentID, name: name, note: note, createdAt: date, hasState: hasState)
        snapshots.append(snapshot)
        currentParentID = id
        return snapshot
    }

    /// Removes one snapshot: its children (and the current state, if it hung there) move to its parent.
    public mutating func remove(_ id: UUID) {
        guard let removed = snapshot(id) else { return }
        snapshots.removeAll { $0.id == id }
        for index in snapshots.indices where snapshots[index].parentID == id {
            snapshots[index].parentID = removed.parentID
        }
        if currentParentID == id { currentParentID = removed.parentID }
    }

    /// The tree with repeated ids dropped, parents that don't exist (or form a cycle) cut to the
    /// base, and a current state under a missing snapshot moved to the base. Applied on every read.
    public func sanitized() -> VMSnapshotTree {
        var seen: Set<UUID> = []
        var clean = VMSnapshotTree(snapshots: snapshots.filter { seen.insert($0.id).inserted }, currentParentID: currentParentID)
        clean.version = version
        let ids = Set(clean.snapshots.map(\.id))
        for index in clean.snapshots.indices {
            if let parent = clean.snapshots[index].parentID, !ids.contains(parent) || parent == clean.snapshots[index].id {
                clean.snapshots[index].parentID = nil
            }
        }
        // Cut each cycle at the edge that closes it (a snapshot leading into a cycle keeps its parent).
        for index in clean.snapshots.indices {
            var visited: Set<UUID> = [clean.snapshots[index].id]
            var last = clean.snapshots[index].id
            var next = clean.snapshots[index].parentID
            while let current = next {
                if visited.contains(current) {
                    if let closing = clean.snapshots.firstIndex(where: { $0.id == last }) {
                        clean.snapshots[closing].parentID = nil
                    }
                    break
                }
                visited.insert(current)
                last = current
                next = clean.snapshot(current)?.parentID
            }
        }
        if let current = clean.currentParentID, !ids.contains(current) { clean.currentParentID = nil }
        return clean
    }

    // MARK: Layout for a left-to-right tree

    public struct LayoutNode: Equatable, Sendable {
        public enum Kind: Hashable, Sendable {
            /// The VM as it was before the first snapshot.
            case base
            case snapshot(UUID)
            /// The VM's current state ("You are here").
            case current
        }

        public let kind: Kind
        public let parent: Kind?
        /// 0 for the base, then one column per generation.
        public let column: Int
        /// Each leaf gets its own row; a parent sits on its first child's row.
        public let row: Int
    }

    /// The base, every snapshot and the current state, placed on a grid: the base in column 0,
    /// children to the right of their parent, children in the order they were taken (the current
    /// state after its siblings).
    public func layout() -> [LayoutNode] {
        var nodes: [LayoutNode] = []
        var nextRow = 0

        func childKinds(of kind: LayoutNode.Kind) -> [LayoutNode.Kind] {
            let parentID: UUID?
            switch kind {
            case .base: parentID = nil
            case .snapshot(let id): parentID = id
            case .current: return []
            }
            var kinds = children(of: parentID).map { LayoutNode.Kind.snapshot($0.id) }
            if currentParentID == parentID { kinds.append(.current) }
            return kinds
        }

        @discardableResult
        func place(_ kind: LayoutNode.Kind, parent: LayoutNode.Kind?, column: Int) -> Int {
            let index = nodes.count
            nodes.append(LayoutNode(kind: kind, parent: parent, column: column, row: -1))
            let kids = childKinds(of: kind)
            var row: Int
            if kids.isEmpty {
                row = nextRow
                nextRow += 1
            } else {
                row = Int.max
                for child in kids { row = min(row, place(child, parent: kind, column: column + 1)) }
            }
            nodes[index] = LayoutNode(kind: kind, parent: parent, column: column, row: row)
            return row
        }

        place(.base, parent: nil, column: 0)
        return nodes
    }
}

/// What to do with the VM's current state when reverting: the caller always chooses, so it's never
/// lost silently.
public enum VMCurrentStateChoice: Equatable, Sendable {
    /// Take a snapshot of the current state first (with this name and note), then revert.
    case snapshotFirst(name: String, note: String)
    /// Throw away the changes since the last snapshot (and any saved state).
    case discard
}

/// A clone made from a snapshot.
public struct VMCloneResult: Equatable, Sendable {
    public let id: UUID
    /// The volume can't make APFS clones and the caller allowed a full copy, which was made.
    public let usedFullCopy: Bool
}

// MARK: - Rules

/// When snapshot actions are allowed, in plain words (shared by the services and the UI).
public enum VMSnapshotRules {
    public static let maximumNameLength = 80
    public static let maximumNoteLength = 2000

    public static func nameProblem(_ raw: String) -> String? {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty { return "Give the snapshot a name." }
        if name.count > maximumNameLength { return "Use a name of at most \(maximumNameLength) characters." }
        if name.contains(where: \.isNewline) { return "Keep the name on one line." }
        return nil
    }

    public static func noteProblem(_ note: String) -> String? {
        note.count > maximumNoteLength ? "Keep the note under \(maximumNoteLength) characters." : nil
    }

    private static func usableProblem(_ vm: VMSummary) -> String? {
        if let reason = vm.damageReason { return "“\(vm.name)” is damaged: \(reason)" }
        if vm.config == nil { return "“\(vm.name)” has no settings." }
        if let reason = vm.snapshotsDamageReason { return reason }
        return nil
    }

    /// Set when a revert stopped half-way: what to do, in plain words.
    public static func interruptedRevertProblem(_ vm: VMSummary) -> String? {
        guard let id = vm.interruptedRevertID else { return nil }
        let target = vm.snapshots.snapshot(id).map { "“\($0.name)”" } ?? "a snapshot that no longer exists"
        return "Reverting “\(vm.name)” to \(target) was interrupted, so its files may be mixed. Revert it to a snapshot again, or keep its current files, before starting it."
    }

    /// The confirmation for keeping the files an interrupted revert left behind.
    public static func keepCurrentFilesWarning(_ vm: VMSummary) -> String {
        "Låda stopped while it was replacing the files of “\(vm.name)”, so its disk, boot storage and settings may come from two different states. "
            + "Keeping them lets it start again, but the guest may find a damaged disk or fail to boot. Reverting to a snapshot is the safe way back."
    }

    /// Why a snapshot can't be taken now, or nil. Stopped (with or without a saved state), running
    /// or paused VMs can be snapshotted.
    public static func takeProblem(_ vm: VMSummary) -> String? {
        if let problem = usableProblem(vm) { return problem }
        if vm.pendingImageID != nil { return "“\(vm.name)” is waiting for its installer image." }
        if vm.needsInstall { return "macOS isn't installed in “\(vm.name)” yet, so there is nothing to snapshot." }
        if let problem = interruptedRevertProblem(vm) { return problem }
        if !vm.usbDrives.isEmpty {
            return "Eject the USB drives from “\(vm.name)” first: a snapshot can't keep them attached."
        }
        if !vm.passthroughDevices.isEmpty {
            return "Detach the USB devices from “\(vm.name)” first: a snapshot can't keep them attached."
        }
        switch vm.state {
        case .stopped, .running, .paused: return nil
        default: return "Wait until “\(vm.name)” is no longer \(vm.state.displayName.lowercased())."
        }
    }

    /// Why the VM can't be reverted now, or nil: only a stopped VM (a saved one counts) can.
    /// `keepingCurrent`: the current state is to be kept as a snapshot first, which is refused
    /// while an interrupted revert may have left mixed files (a revert that discards them is the way out).
    public static func revertProblem(_ vm: VMSummary, keepingCurrent: Bool = false) -> String? {
        if let problem = usableProblem(vm) { return problem }
        guard vm.state == .stopped else { return "Shut down or save “\(vm.name)” before reverting it to a snapshot." }
        if keepingCurrent, vm.interruptedRevertID != nil {
            return "After an interrupted revert the files of “\(vm.name)” may be mixed, so they can't be kept as a snapshot. Revert and discard them instead."
        }
        return nil
    }

    /// Why this snapshot can't be deleted now, or nil. The snapshot an interrupted revert was
    /// restoring stays until the VM is reverted again: it is the way back to consistent files.
    public static func deleteProblem(_ vm: VMSummary, snapshotID: UUID) -> String? {
        if let reason = vm.snapshotsDamageReason { return reason }
        if vm.interruptedRevertID == snapshotID {
            return "An interrupted revert was restoring this snapshot. Revert “\(vm.name)” to it (or another snapshot) first."
        }
        return nil
    }

    /// What a revert throws away unless the current state is kept as a snapshot first.
    public static func revertLoses(_ vm: VMSummary) -> String {
        if vm.interruptedRevertID != nil {
            return "The files an interrupted revert left behind are replaced; they may be mixed, so they can't be kept as a snapshot."
        }
        let since = vm.snapshots.currentParentID.flatMap { vm.snapshots.snapshot($0) }.map { "since “\($0.name)”" } ?? "since its base"
        return vm.hasSavedState
            ? "Changes to “\(vm.name)” \(since), and its saved state, are lost unless you take a snapshot of the current state first."
            : "Changes to “\(vm.name)” \(since) are lost unless you take a snapshot of the current state first."
    }

    /// Why a snapshot of this VM can't be cloned into a new VM, or nil (snapshots don't change, so
    /// the VM may be running).
    public static func cloneProblem(_ vm: VMSummary) -> String? {
        usableProblem(vm)
    }
}

// MARK: - Cloning files

/// Makes copy-on-write clones of single files; a seam so tests can act out a volume without clones.
public struct VMFileCloner: Sendable {
    public var clone: @Sendable (_ source: URL, _ destination: URL) throws -> Void
    /// A full, block-for-block copy (only when the caller allowed one).
    public var fullCopy: @Sendable (_ source: URL, _ destination: URL) throws -> Void

    public init(clone: @escaping @Sendable (URL, URL) throws -> Void,
                fullCopy: @escaping @Sendable (URL, URL) throws -> Void) {
        self.clone = clone
        self.fullCopy = fullCopy
    }

    /// clonefile(2): APFS only. ENOTSUP (not APFS) and EXDEV (another volume) become
    /// `VMErrors.cloneUnsupported`; nothing is ever copied in full behind the caller's back.
    public static let live = VMFileCloner(clone: { source, destination in
        guard Darwin.clonefile(source.path, destination.path, UInt32(CLONE_NOFOLLOW)) == 0 else {
            throw VMFileCloner.error(errno: errno, source: source)
        }
    }, fullCopy: { source, destination in
        guard copyfile(source.path, destination.path, nil, copyfile_flags_t(COPYFILE_DATA | COPYFILE_DATA_SPARSE | COPYFILE_SECURITY)) == 0 else {
            throw VMErrors.failure("Couldn't copy \(source.lastPathComponent): \(String(cString: strerror(errno))).",
                                   remedy: "Free up space and try again.")
        }
    })

    /// For tests: every clone fails as clonefile(2) would with `errno`; full copies work.
    public static func refusing(errno code: Int32) -> VMFileCloner {
        VMFileCloner(clone: { source, _ in throw VMFileCloner.error(errno: code, source: source) },
                     fullCopy: live.fullCopy)
    }

    static func error(errno code: Int32, source: URL) -> Error {
        switch code {
        case ENOTSUP, EXDEV:
            return VMErrors.cloneUnsupported(code == EXDEV
                ? "The files aren't on the same volume, so they can't share blocks."
                : "The volume holding Låda's virtual machines isn't APFS, so it can't make space-saving clones.")
        case ENOSPC:
            return VMErrors.failure("There isn't enough free space to clone \(source.lastPathComponent).",
                                    remedy: "Free up space and try again.")
        default:
            return VMErrors.failure("Couldn't clone \(source.lastPathComponent): \(String(cString: strerror(code))).")
        }
    }
}

// MARK: - Files on disk

/// The snapshot files of one bundle. Not tied to an actor: the services call it on the main actor
/// (clones are instant); sizes are measured off it.
public struct VMSnapshotStore: Sendable {
    public let bundle: VMBundle
    public var cloner: VMFileCloner = .live

    /// The bundle's files a snapshot keeps (each one that exists). `SaveFile.vzvmsave` is handled
    /// separately; `console.log`, the snapshots themselves and anything else stay out.
    public static let capturedFileNames = ["Disk.img", "NVRAM", "AuxiliaryStorage", "HardwareModel",
                                           "MachineIdentifier", "MACAddress", "config.json"]
    static let saveFileName = "SaveFile.vzvmsave"
    /// What a clone to a new VM takes from a snapshot: the disk and boot storage, not the identity.
    static let clonedFileNames = ["Disk.img", "NVRAM", "AuxiliaryStorage", "HardwareModel"]

    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    public init(bundle: VMBundle) { self.bundle = bundle }

    public func folder(for id: UUID) -> URL {
        bundle.snapshotsFolderURL.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    // MARK: Index

    /// The tree (empty when there are no snapshots). Throws, in plain words, when `snapshots.json`
    /// can't be read: it is never silently replaced.
    public func readTree() throws -> VMSnapshotTree {
        let url = bundle.snapshotsIndexURL
        guard FileManager.default.fileExists(atPath: url.path) else { return VMSnapshotTree() }
        let tree: VMSnapshotTree
        do {
            tree = try Self.decoder.decode(VMSnapshotTree.self, from: Data(contentsOf: url))
        } catch {
            throw VMErrors.failure(Self.damagedIndexReason, remedy: "Move Snapshots/snapshots.json out of the virtual machine's bundle to start a new snapshot list.")
        }
        // A newer Låda's list is never rewritten in this version's format.
        guard tree.version <= Self.indexVersion else {
            throw VMErrors.failure(Self.newerIndexReason, remedy: "Use the newer version of Låda for this virtual machine's snapshots.")
        }
        return tree.sanitized()
    }

    static let indexVersion = 1
    static let damagedIndexReason = "Its snapshot list (Snapshots/snapshots.json) can't be read."
    static let newerIndexReason = "Its snapshot list was written by a newer version of Låda."

    // MARK: Interrupted revert

    /// Written before a revert replaces the bundle's files and removed once it's done: while it
    /// exists, the bundle may hold a mix of two states.
    var interruptedRevertURL: URL { bundle.snapshotsFolderURL.appendingPathComponent(".interrupted-revert") }

    /// The snapshot a revert was replacing the files with when it stopped (Låda quit or crashed), or nil.
    public func interruptedRevert() -> UUID? {
        guard let text = try? String(contentsOf: interruptedRevertURL, encoding: .utf8) else { return nil }
        return UUID(uuidString: text.trimmingCharacters(in: .whitespacesAndNewlines)) ?? UUID(uuid: UUID_NULL)
    }

    /// Keeps the files an interrupted revert left behind: removes the marker (the caller has
    /// confirmed, knowing they may be mixed).
    public func clearInterruptedRevert() throws {
        let url = interruptedRevertURL
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
        _ = try? withRevertLock { removeStagingFolders(olderThan: 0) }
    }

    /// Held while a revert replaces the bundle's files (`flock` on `Snapshots/.lock`), so another
    /// Låda instance's scan leaves its staging folder alone and a second revert is refused.
    var revertLockURL: URL { bundle.snapshotsFolderURL.appendingPathComponent(".lock") }

    func withRevertLock<T>(_ body: () throws -> T) throws -> T {
        try FileManager.default.createDirectory(at: bundle.snapshotsFolderURL, withIntermediateDirectories: true)
        let fd = open(revertLockURL.path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard fd >= 0 else {
            throw VMErrors.failure("Couldn't lock the virtual machine's snapshots (\(String(cString: strerror(errno)))).")
        }
        defer { close(fd) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            throw VMErrors.failure("Another copy of Låda is changing this virtual machine's files right now.",
                                   remedy: "Wait until it has finished, then try again.")
        }
        defer { flock(fd, LOCK_UN) }
        return try body()
    }

    /// Staging folders a revert left behind when Låda stopped mid-way: only when no revert holds
    /// the bundle (another Låda instance may be in the middle of one), and only ones older than
    /// `age`.
    func removeStaleStagingFolders(olderThan age: TimeInterval = 3600, now: Date = Date()) {
        guard FileManager.default.fileExists(atPath: bundle.snapshotsFolderURL.path) else { return }
        _ = try? withRevertLock { removeStagingFolders(olderThan: age, now: now) }
    }

    /// Call with the revert lock held.
    private func removeStagingFolders(olderThan age: TimeInterval, now: Date = Date()) {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(atPath: bundle.snapshotsFolderURL.path) else { return }
        for item in items where item.hasPrefix(".revert-") {
            let url = bundle.snapshotsFolderURL.appendingPathComponent(item)
            let created = (try? fm.attributesOfItem(atPath: url.path)[.creationDate] as? Date) ?? .distantPast
            if age <= 0 || created < now.addingTimeInterval(-age) { try? fm.removeItem(at: url) }
        }
    }

    public func writeTree(_ tree: VMSnapshotTree) throws {
        try FileManager.default.createDirectory(at: bundle.snapshotsFolderURL, withIntermediateDirectories: true)
        try Self.encoder.encode(tree).write(to: bundle.snapshotsIndexURL, options: .atomic)
    }

    // MARK: Take

    /// A new, empty snapshot folder (for a saved state written before `capture`).
    public func prepareFolder(for id: UUID) throws -> URL {
        let url = folder(for: id)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Clones the bundle's files into a snapshot and adds it under the current state. A saved
    /// state already in the folder (written by the live service) is kept; otherwise the bundle's own
    /// saved state, if any, is cloned. On failure the folder is removed and the tree is unchanged.
    public func capture(name: String, note: String, date: Date, id: UUID = UUID()) throws -> VMSnapshot {
        if let problem = VMSnapshotRules.nameProblem(name) ?? VMSnapshotRules.noteProblem(note) { throw VMErrors.failure(problem) }
        // The files may be a mix of two states: never keep them as a snapshot.
        if interruptedRevert() != nil {
            throw VMErrors.failure("After an interrupted revert the virtual machine's files may be mixed, so no snapshot is taken of them.",
                                   remedy: "Revert it to a snapshot again first.")
        }
        var tree = try readTree()
        let fm = FileManager.default
        let target = try prepareFolder(for: id)
        do {
            for fileName in Self.capturedFileNames {
                let source = bundle.url.appendingPathComponent(fileName)
                guard fm.fileExists(atPath: source.path) else { continue }
                Self.flush(source)
                try cloner.clone(source, target.appendingPathComponent(fileName))
            }
            let stateInFolder = target.appendingPathComponent(Self.saveFileName)
            if !fm.fileExists(atPath: stateInFolder.path), fm.fileExists(atPath: bundle.saveFileURL.path) {
                try cloner.clone(bundle.saveFileURL, stateInFolder)
            }
            // Whole seconds: what snapshots.json keeps (ISO 8601), so the returned value matches a re-read.
            let seconds = Date(timeIntervalSince1970: date.timeIntervalSince1970.rounded(.down))
            let snapshot = tree.adding(name: name.trimmingCharacters(in: .whitespacesAndNewlines), note: note, date: seconds,
                                       hasState: fm.fileExists(atPath: stateInFolder.path), id: id)
            try writeTree(tree)
            return snapshot
        } catch {
            try? fm.removeItem(at: target)
            throw error
        }
    }

    /// Writes the file's cached data to disk, so a clone of a disk a paused VM just wrote is complete.
    static func flush(_ url: URL) {
        let fd = open(url.path, O_RDONLY)
        guard fd >= 0 else { return }
        _ = fcntl(fd, F_FULLFSYNC)
        close(fd)
    }

    // MARK: Revert

    /// Replaces the bundle's files with the snapshot's: everything is cloned into a staging folder
    /// first, so a failure changes nothing. The VM's saved state is replaced by the snapshot's
    /// (or removed when it has none). The VM keeps its current name and Start at launch.
    @discardableResult
    public func revert(to id: UUID) throws -> VMSnapshot {
        try withRevertLock { try revertLocked(to: id) }
    }

    private func revertLocked(to id: UUID) throws -> VMSnapshot {
        var tree = try readTree()
        guard let snapshot = tree.snapshot(id) else { throw VMErrors.failure("That snapshot no longer exists.") }
        let fm = FileManager.default
        let source = folder(for: id)
        _ = try requireFiles(of: snapshot)
        removeStagingFolders(olderThan: 0)
        let staging = bundle.snapshotsFolderURL.appendingPathComponent(".revert-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: staging) }
        var staged: [String] = []
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        for fileName in Self.capturedFileNames + [Self.saveFileName] {
            let file = source.appendingPathComponent(fileName)
            guard fm.fileExists(atPath: file.path) else { continue }
            try cloner.clone(file, staging.appendingPathComponent(fileName))
            staged.append(fileName)
        }
        // The VM keeps the name and launch setting it has now.
        let stagedConfigURL = staging.appendingPathComponent("config.json")
        var config = try Self.decoder.decode(VMConfig.self, from: Data(contentsOf: stagedConfigURL))
        if let current = try? bundle.readConfig() {
            config.name = current.name
            config.startAtLaunch = current.startAtLaunch
        }
        // A snapshot taken during a Quick Install expects a seed volume that is gone once the
        // installation finished: the VM then boots without it.
        if config.quickInstallSeed, !fm.fileExists(atPath: bundle.quickInstallSeedURL.path) { config.quickInstallSeed = false }
        try Self.encoder.encode(config).write(to: stagedConfigURL, options: .atomic)

        // Commit: same volume, so each rename is atomic. The marker tells a later scan (and Start)
        // when Låda stopped in the middle.
        try id.uuidString.write(to: interruptedRevertURL, atomically: true, encoding: .utf8)
        if fm.fileExists(atPath: bundle.saveFileURL.path) { try fm.removeItem(at: bundle.saveFileURL) }
        // Files the snapshot has no copy of that belong to one state (a Linux VM's EFI variables,
        // made at first start) go too, so they don't mix with the snapshot's disk.
        for fileName in Self.resetWhenMissing where !staged.contains(fileName) {
            let current = bundle.url.appendingPathComponent(fileName)
            if fm.fileExists(atPath: current.path) { try fm.removeItem(at: current) }
        }
        for fileName in staged {
            let from = staging.appendingPathComponent(fileName)
            let to = bundle.url.appendingPathComponent(fileName)
            guard Darwin.rename(from.path, to.path) == 0 else {
                throw VMErrors.failure("Reverting stopped half-way: \(fileName) couldn't be replaced (\(String(cString: strerror(errno)))).",
                                       remedy: "Revert to the snapshot again.")
            }
        }
        tree.currentParentID = id
        try writeTree(tree)
        try? fm.removeItem(at: interruptedRevertURL)
        return snapshot
    }

    /// Files a revert removes when the snapshot has none (identity files stay: they never change).
    static let resetWhenMissing = ["NVRAM"]

    /// The snapshot's settings, after checking it has every file a VM of its kind boots from.
    private func requireFiles(of snapshot: VMSnapshot) throws -> VMConfig {
        let fm = FileManager.default
        let source = folder(for: snapshot.id)
        func missing(_ name: String) -> LadaError {
            VMErrors.failure("The snapshot “\(snapshot.name)” is missing its \(name).", remedy: "Delete the snapshot.")
        }
        let configURL = source.appendingPathComponent("config.json")
        guard fm.fileExists(atPath: configURL.path) else { throw missing("config.json") }
        let config = try Self.decoder.decode(VMConfig.self, from: Data(contentsOf: configURL))
        let required = config.kind == .macOS ? ["Disk.img", "AuxiliaryStorage", "HardwareModel"] : ["Disk.img"]
        for name in required where !fm.fileExists(atPath: source.appendingPathComponent(name).path) { throw missing(name) }
        return config
    }

    // MARK: Delete, rename

    /// Removes the snapshot from the tree (its children move to its parent), then its files.
    public func delete(_ id: UUID) throws {
        var tree = try readTree()
        guard let snapshot = tree.snapshot(id) else { throw VMErrors.failure("That snapshot no longer exists.") }
        if interruptedRevert() == id {
            throw VMErrors.failure("An interrupted revert was restoring “\(snapshot.name)”, so it is kept until the virtual machine is reverted again.",
                                   remedy: "Revert to it (or another snapshot) first.")
        }
        tree.remove(id)
        try writeTree(tree)
        do {
            try FileManager.default.removeItem(at: folder(for: id))
        } catch {
            throw VMErrors.failure("“\(snapshot.name)” is gone from the snapshot list, but its files couldn't be removed: \(error.localizedDescription)",
                                   remedy: "Remove the folder \(folder(for: id).path) in Finder.")
        }
    }

    public func update(_ id: UUID, name: String, note: String) throws {
        if let problem = VMSnapshotRules.nameProblem(name) ?? VMSnapshotRules.noteProblem(note) { throw VMErrors.failure(problem) }
        var tree = try readTree()
        guard let index = tree.snapshots.firstIndex(where: { $0.id == id }) else { throw VMErrors.failure("That snapshot no longer exists.") }
        tree.snapshots[index].name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        tree.snapshots[index].note = note
        try writeTree(tree)
    }

    // MARK: Clone to a new VM

    /// A new VM bundle in `root` whose disk and boot storage are APFS clones of the snapshot's
    /// (blocks shared until either VM writes them). It gets a new id, the snapshot's settings under
    /// `name`, an automatic MAC address, a new machine identity (macOS: `newMacMachineIdentifier`;
    /// Linux: generated at first start), no saved state and no snapshots. On a volume without
    /// clones it is refused (`VMErrors.cloneUnsupported`) unless `allowFullCopy`.
    public func cloneToNewVM(_ id: UUID, name: String, root: URL, allowFullCopy: Bool = false,
                             newMacMachineIdentifier: () -> Data) throws -> VMCloneResult {
        let tree = try readTree()
        guard let snapshot = tree.snapshot(id) else { throw VMErrors.failure("That snapshot no longer exists.") }
        let fm = FileManager.default
        let source = folder(for: id)
        var config = try requireFiles(of: snapshot)
        config.id = UUID()
        config.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        config.macAddress = nil
        config.diskAllocation = .sparse
        config.startAtLaunch = false
        config.pendingImageID = nil
        // The seed volume is never copied (it names the original VM and holds its password hash).
        config.quickInstallSeed = false
        let target = VMBundle(url: VMBundle.url(for: config.id, in: root))
        var usedFullCopy = false
        do {
            try fm.createDirectory(at: target.url, withIntermediateDirectories: true)
            for fileName in Self.clonedFileNames {
                let file = source.appendingPathComponent(fileName)
                guard fm.fileExists(atPath: file.path) else { continue }
                let destination = target.url.appendingPathComponent(fileName)
                do {
                    try cloner.clone(file, destination)
                } catch let error where allowFullCopy && VMErrors.isCloneUnsupported(error) {
                    try cloner.fullCopy(file, destination)
                    usedFullCopy = true
                }
            }
            if config.kind == .macOS, fm.fileExists(atPath: target.hardwareModelURL.path) {
                try newMacMachineIdentifier().write(to: target.machineIdentifierURL, options: .atomic)
            }
            try target.writeConfig(config)
        } catch {
            try? fm.removeItem(at: target.url)
            if VMErrors.isCloneUnsupported(error) {
                throw VMErrors.cloneUnsupported((error as? LadaError)?.explanation ?? "", fullCopyOffered: true)
            }
            throw error
        }
        return VMCloneResult(id: config.id, usedFullCopy: usedFullCopy)
    }
}

// MARK: - Measured sizes

/// Space on disk, measured (never estimated).
public struct VMStorageSize: Equatable, Sendable {
    /// Allocated blocks of every file (`totalFileAllocatedSize`), shared clone blocks included.
    public let allocatedBytes: Int64
    /// The blocks only these files use (APFS private size): what deleting them would free. Nil when
    /// the volume doesn't report it.
    public let privateBytes: Int64?
}

public enum VMStorageMeasure {
    /// The files in `url` (a folder, recursively, or one file); nil when it doesn't exist.
    public static func measure(_ url: URL) -> VMStorageSize? {
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDirectory) else { return nil }
        var files: [URL] = []
        if isDirectory.boolValue {
            let keys: [URLResourceKey] = [.isRegularFileKey, .totalFileAllocatedSizeKey]
            guard let enumerator = fm.enumerator(at: url, includingPropertiesForKeys: keys) else { return nil }
            for case let file as URL in enumerator where (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true {
                files.append(file)
            }
        } else {
            files = [url]
        }
        var allocated: Int64 = 0
        var own: Int64? = 0
        for file in files {
            let values = try? file.resourceValues(forKeys: [.totalFileAllocatedSizeKey])
            allocated += Int64(values?.totalFileAllocatedSize ?? 0)
            if let current = own, let size = privateSize(file) { own = current + size } else { own = nil }
        }
        return VMStorageSize(allocatedBytes: allocated, privateBytes: own)
    }

    /// `ATTR_CMNEXT_PRIVATESIZE` via getattrlist(2): the bytes not shared with clones.
    static func privateSize(_ url: URL) -> Int64? {
        var request = attrlist()
        request.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        request.commonattr = attrgroup_t(ATTR_CMN_RETURNED_ATTRS)
        request.forkattr = attrgroup_t(ATTR_CMNEXT_PRIVATESIZE)
        // u_int32_t length, attribute_set_t returned, off_t private size.
        var buffer = [UInt8](repeating: 0, count: 64)
        let result = buffer.withUnsafeMutableBytes { raw in
            getattrlist(url.path, &request, raw.baseAddress, raw.count, UInt32(FSOPT_ATTR_CMN_EXTENDED | FSOPT_NOFOLLOW))
        }
        guard result == 0 else { return nil }
        return buffer.withUnsafeBytes { raw -> Int64? in
            let returned = raw.loadUnaligned(fromByteOffset: 4, as: attribute_set_t.self)
            guard returned.forkattr & attrgroup_t(ATTR_CMNEXT_PRIVATESIZE) != 0 else { return nil }
            return Int64(raw.loadUnaligned(fromByteOffset: 4 + MemoryLayout<attribute_set_t>.size, as: off_t.self))
        }
    }
}
