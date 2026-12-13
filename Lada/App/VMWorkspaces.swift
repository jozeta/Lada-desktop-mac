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

    public func workspace(for id: UUID) -> VMWorkspace {
        if let existing = workspaces[id] { return existing }
        let workspace = VMWorkspace(vmID: id, tab: lastUsedTab)
        workspaces[id] = workspace
        return workspace
    }

    public func select(_ tab: VMWorkspace.Tab, for id: UUID) {
        workspace(for: id).tab = tab
        lastUsedTab = tab
    }

    /// Ends the shells of VMs that stopped or are gone; forgets the gone ones.
    public func reconcile(with machines: [VMSummary]) {
        let byID = Dictionary(machines.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for (id, workspace) in workspaces {
            guard let vm = byID[id] else {
                workspace.terminal.terminateSession()
                workspaces[id] = nil
                continue
            }
            if vm.state != .running { workspace.terminal.terminateSession() }
        }
    }
}
