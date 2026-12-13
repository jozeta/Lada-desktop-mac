import SwiftUI

/// The containers of one stack, grouped in the Containers list.
public struct ContainerStackGroup: Equatable, Sendable {
    public let name: String
    public let members: [ContainerModel]
    public var runningCount: Int { members.filter { $0.state == .running }.count }
}

/// A user folder in the Containers list with the rows it shows (already filtered and sorted).
public struct ContainerFolderGroup: Equatable, Sendable {
    public let folder: ContainerFolder
    public let rows: [ContainerListRow]

    /// Every container the folder shows, stacks counted by their members.
    public var containers: [ContainerModel] {
        rows.flatMap { row -> [ContainerModel] in
            switch row {
            case .container(let c): return [c]
            case .stack(let g): return g.members
            case .folder: return []
            }
        }
    }
}

/// A row in the Containers list: a single container, a collapsible stack group, or a user folder
/// holding containers and stacks.
public enum ContainerListRow: Identifiable, Equatable, Sendable {
    case container(ContainerModel)
    case stack(ContainerStackGroup)
    case folder(ContainerFolderGroup)

    static let stackPrefix = "stack:"
    static let folderPrefix = "folder:"

    /// A container's own ID, `stack:<name>` or `folder:<UUID>` (selection uses the same IDs).
    /// Container names can't contain a colon, so the three never collide.
    public var id: String {
        switch self {
        case .container(let c): return c.id
        case .stack(let g): return Self.stackPrefix + g.name
        case .folder(let f): return Self.folderPrefix + f.folder.id.uuidString
        }
    }

    public static func isFolderID(_ id: String) -> Bool {
        id.hasPrefix(folderPrefix)
    }

    /// Every row the table shows, top to bottom: folder rows, the rows in open folders, and the
    /// members of stacks that aren't collapsed (`collapsedStacks`, by stack name).
    public static func visibleRowIDs(in rows: [ContainerListRow], collapsedStacks: Set<String>) -> [String] {
        rows.flatMap { row -> [String] in
            switch row {
            case .container(let c):
                return [c.id]
            case .stack(let g):
                return [row.id] + (collapsedStacks.contains(g.name) ? [] : g.members.map(\.id))
            case .folder(let f):
                return [row.id] + (f.folder.collapsed ? [] : visibleRowIDs(in: f.rows, collapsedStacks: collapsedStacks))
            }
        }
    }

    /// The first row the table shows that isn't a folder: inside open folders, never inside
    /// collapsed ones.
    public static func firstVisibleItemID(in rows: [ContainerListRow]) -> String? {
        for row in rows {
            if case .folder(let group) = row {
                if !group.folder.collapsed, let first = group.rows.first { return first.id }
            } else {
                return row.id
            }
        }
        return nil
    }

    public var container: ContainerModel? {
        if case .container(let c) = self { return c }
        return nil
    }

    // Sort keys for the table columns.
    public var sortName: String {
        switch self {
        case .container(let c): return c.id
        case .stack(let g): return g.name
        case .folder(let f): return f.folder.name
        }
    }

    public var sortState: String {
        switch self {
        case .container(let c): return c.rawState
        case .stack(let g): return g.runningCount > 0 ? "running" : "stopped"
        case .folder(let f): return f.containers.contains { $0.state == .running } ? "running" : "stopped"
        }
    }

    public var sortImage: String {
        switch self {
        case .container(let c): return c.shortImageReference
        case .stack(let g): return "\(g.members.count) containers"
        case .folder(let f): return "\(f.containers.count) containers"
        }
    }
}

/// Shown in the inspector when a stack row is selected in the Containers list.
struct StackGroupSummaryView: View {
    @ObservedObject var appState: AppState
    let group: ContainerStackGroup

    private var accent: Color { NordicTheme.accent(for: appState.preferences.accentThemeChoice) }
    private var isOpenInStacks: Bool { !appState.stacks.isEmpty && appState.stacks.parsed.projectName == group.name }

    var body: some View {
        VStack(spacing: 0) {
            NordicDetailHeader(
                title: group.name,
                subtitle: "Stack · \(group.runningCount) of \(group.members.count) containers running",
                badge: NordicStatusBadge(
                    label: group.runningCount == group.members.count ? "Running" : (group.runningCount > 0 ? "Partly running" : "Stopped"),
                    tone: group.runningCount == group.members.count ? .positive : (group.runningCount > 0 ? .warning : .neutral)
                )
            ) {
                if group.runningCount < group.members.count {
                    Button {
                        Task { await Self.startAll(group, appState: appState) }
                    } label: {
                        Label("Start All", systemImage: "play.fill")
                    }
                    .controlSize(.small)
                }
                if group.runningCount > 0 {
                    Button {
                        Task { await Self.stopAll(group, appState: appState) }
                    } label: {
                        Label("Stop All", systemImage: "stop.fill")
                    }
                    .controlSize(.small)
                }
                Button {
                    if !isOpenInStacks { appState.stacks.reopen(stack: group.name) }
                    appState.selectedSection = .stacks
                } label: {
                    Label("Open in Stacks", systemImage: "square.stack.3d.up")
                }
                .controlSize(.small)
                .disabled(!isOpenInStacks && appState.stacks.deployedCompose(for: group.name) == nil)
                .help(isOpenInStacks || appState.stacks.deployedCompose(for: group.name) != nil
                      ? "Open this stack's compose file in Stacks to edit it"
                      : "This stack was not started from this Mac's Stacks screen, so its compose file is unknown")
            }
            ScrollView {
                VStack(alignment: .leading, spacing: NordicTheme.Spacing.s) {
                    Text("Containers in this stack")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(NordicTheme.secondaryText)
                    ForEach(group.members) { member in
                        Button {
                            appState.selectedContainerID = member.id
                        } label: {
                            HStack(spacing: NordicTheme.Spacing.s) {
                                LadaIcon(.containers, size: 14)
                                    .foregroundStyle(member.state == .running ? NordicTheme.statusGreen : NordicTheme.secondaryText)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(member.configuration.labels["com.lada.compose.service"] ?? member.id)
                                        .font(.system(size: 12.5, weight: .semibold))
                                        .foregroundStyle(NordicTheme.primaryText)
                                    Text("\(member.shortImageReference) · container \(member.id)")
                                        .font(.system(size: 11))
                                        .foregroundStyle(NordicTheme.secondaryText)
                                }
                                Spacer()
                                NordicStatusBadge(containerState: member.state)
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(NordicTheme.secondaryText)
                            }
                            .padding(NordicTheme.Spacing.m)
                            .nordicSurface()
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help("Inspect \(member.id)")
                    }
                }
                .padding(NordicTheme.Spacing.l)
            }
        }
        .background(Color.clear)
    }

    /// Dependencies first, failures collected (see `AppState.startContainers`).
    static func startAll(_ group: ContainerStackGroup, appState: AppState) async {
        await appState.startContainers(ids: group.members.filter { $0.state != .running }.map(\.id))
    }

    /// Stops every running member, carrying on past one that fails to stop.
    static func stopAll(_ group: ContainerStackGroup, appState: AppState) async {
        await appState.stopContainers(ids: group.members.filter { $0.state == .running }.map(\.id))
    }
}
