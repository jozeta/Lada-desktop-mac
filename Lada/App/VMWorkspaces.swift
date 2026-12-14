import Foundation

/// What you were doing on one VM's page (tab, SSH shell, Files folder, log search): kept in
/// `AppState`, so it survives switching VMs and sections. The shell ends when the VM stops.
@MainActor
public final class VMWorkspace: ObservableObject {
    public enum Tab: String, CaseIterable, Identifiable {
        case overview = "Overview"
        case terminal = "Terminal"
        case files = "Files"
        case logs = "Logs"
        case settings = "Settings"
        case snapshots = "Snapshots"

        public var id: String { rawValue }
    }

    public let vmID: UUID
    @Published public var tab: Tab
    public let terminal = PTYTerminalSession()
    public let files = ContainerFilesState()
    public let logs = ContainerLogsState()

    init(vmID: UUID, tab: Tab) {
        self.vmID = vmID
        self.tab = tab
    }
}

@MainActor
public final class VMWorkspaceStore: ObservableObject {
    private var workspaces: [UUID: VMWorkspace] = [:]
    private(set) var lastUsedTab: VMWorkspace.Tab = .overview

    public init() {}

    /// The VMs with a workspace.
    var ids: Set<UUID> { Set(workspaces.keys) }
    /// The VMs and states of the last reconcile (a progress tick alone changes nothing here).
    private var lastStates: [UUID: VMState]?
    /// How many reconciles did any work (tests).
    private(set) var reconciles = 0

    /// Only a VM that really stopped (or never runs) loses its shell: a paused VM, or one saving
    /// a snapshot, goes on with it.
    static func endsShell(_ state: VMState) -> Bool { !state.isActive }

    /// VMs deleted in Låda: a page still drawn for one gets a workspace that isn't kept.
    private var deleted: Set<UUID> = []
    /// The unkept workspace of the last deleted VM whose page was drawn, so a page drawn again gets
    /// the same object (only one: an older one is let go). Its shell is never started (the VM is
    /// gone), and nothing here publishes changes while a view is drawn.
    private var orphan: VMWorkspace?

    public func workspace(for id: UUID) -> VMWorkspace {
        if let existing = workspaces[id] { return existing }
        let workspace = VMWorkspace(vmID: id, tab: lastUsedTab)
        guard !deleted.contains(id) else {
            if let orphan, orphan.vmID == id { return orphan }
            orphan = workspace
            return workspace
        }
        workspaces[id] = workspace
        // The next reconcile checks it, even if no VM changed state.
        lastStates = nil
        return workspace
    }

    public func select(_ tab: VMWorkspace.Tab, for id: UUID) {
        workspace(for: id).tab = tab
        lastUsedTab = tab
    }

    /// The VM was deleted in Låda: its shell ends and its workspace goes now.
    public func forgetDeleted(_ id: UUID) {
        deleted.insert(id)
        workspaces.removeValue(forKey: id)?.terminal.terminateSession()
    }

    /// Ends the shells of VMs that stopped or are gone; forgets the gone ones.
    public func reconcile(with machines: [VMSummary]) {
        let byID = Dictionary(machines.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        // A deleted VM listed again (put back from the Trash) is an ordinary VM again.
        deleted.subtract(byID.keys)
        // A deleted VM listed again (put back from the Trash) gets a kept workspace.
        if let id = orphan?.vmID, byID[id] != nil { orphan = nil }
        let states = byID.mapValues(\.state)
        guard states != lastStates else { return }
        lastStates = states
        reconciles += 1
        for (id, workspace) in workspaces {
            guard let vm = byID[id] else {
                workspace.terminal.terminateSession()
                workspaces[id] = nil
                continue
            }
            if Self.endsShell(vm.state) { workspace.terminal.terminateSession() }
        }
    }
}
