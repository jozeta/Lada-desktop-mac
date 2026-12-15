import SwiftUI

public struct ContainersView: View {
    @ObservedObject var appState: AppState

    @State private var stateFilter: StateFilter = .all
    @State private var sortOrder: [KeyPathComparator<ContainerListRow>] = [
        .init(\.sortName, order: .forward)
    ]
    @State private var containerPendingDeletion: ContainerModel?
    @State private var confirmPruneStopped: Bool = false
    /// Remove Missing Items when the runtime listed no container at all (it may still be starting).
    @State private var confirmRemoveAllMissing: MissingFolderItems?
    /// The table's selection: rows picked with a click, ⌘/⇧-click or the checkboxes. One row drives
    /// the inspector as before (`appState.selectedContainerID`); two or more switch to bulk actions.
    @State private var selection: Set<String> = []
    @State private var confirmBulkDelete = false
    /// The New Folder / Rename prompt, and the text in its field.
    /// Kept while the prompt closes, so its title and button don't change on the way out.
    @State private var folderPrompt: ContainerFolderPrompt = .new
    @State private var showFolderPrompt = false
    @State private var folderNameText = ""

    // MARK: - Stack group cells

    private func stackNameCell(_ stack: ContainerStackGroup) -> some View {
        HStack(spacing: 7) {
            LadaIcon(.stacks, size: 14)
                .foregroundStyle(NordicTheme.accent(for: appState.preferences.accentThemeChoice))
            Text(stack.name)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(NordicTheme.primaryText)
                .help("Stack \(stack.name)")
        }
    }

    private func stackStatusCell(_ stack: ContainerStackGroup) -> some View {
        NordicStatusBadge(
            label: "\(stack.runningCount)/\(stack.members.count) running",
            tone: stack.runningCount == stack.members.count ? .positive : (stack.runningCount > 0 ? .warning : .neutral)
        )
    }

    private func stackImageCell(_ stack: ContainerStackGroup) -> some View {
        Text("\(stack.members.count) container\(stack.members.count == 1 ? "" : "s")")
            .font(.system(size: 12))
            .foregroundStyle(NordicTheme.secondaryText)
    }

    private func stackPortsCell(_ stack: ContainerStackGroup) -> some View {
        let ports = stack.members.flatMap { $0.configuration.publishedPorts.map { "\($0.hostPort)" } }
        return Text(ports.isEmpty ? "—" : ports.joined(separator: ", "))
            .font(.system(size: 12).monospacedDigit())
            .foregroundStyle(NordicTheme.secondaryText)
            .lineLimit(1)
    }

    // MARK: - Row actions

    /// Four fixed columns on every row: terminal · start · stop · delete. Each icon always shows
    /// (greyed out when it doesn't apply), so every start icon sits straight above the next one,
    /// and the same for stop, terminal and delete.
    private func containerActionsCell(_ container: ContainerModel) -> some View {
        let isRunning = container.state == .running
        let isStarting = appState.startingContainerIDs.contains(container.id)
        return HStack(spacing: Self.actionSpacing) {
            ActionSlot {
                actionButton("apple.terminal",
                             tint: isRunning ? NordicTheme.accent(for: appState.preferences.accentThemeChoice) : NordicTheme.secondaryText,
                             help: isRunning ? "Open Real Terminal Connected to Container" : "Start & Open Terminal") {
                    if isRunning {
                        appState.openExternalTerminalForContainer(id: container.id)
                    } else {
                        Task {
                            await appState.startContainerWithVerification(id: container.id)
                            if appState.containers.first(where: { $0.id == container.id })?.state == .running {
                                appState.openExternalTerminalForContainer(id: container.id)
                            }
                        }
                    }
                }
            }
            ActionSlot {
                if isStarting {
                    ProgressView().controlSize(.mini)
                } else {
                    actionButton("play.fill", tint: NordicTheme.statusGreen, enabled: !isRunning,
                                 help: isRunning ? "Already running" : "Start Container") {
                        Task { await appState.startContainerWithVerification(id: container.id) }
                    }
                }
            }
            ActionSlot {
                actionButton("stop.fill", tint: NordicTheme.primaryText, enabled: isRunning,
                             help: isRunning ? "Stop Container" : "Not running") {
                    Task {
                        await appState.performOperation(
                            category: "Containers",
                            title: "Stop \(container.id)",
                            redactedCommand: "container stop \(container.id)"
                        ) {
                            try await appState.stopContainer(id: container.id)
                            return "Stopped '\(container.id)'."
                        }
                    }
                }
            }
            ActionSlot {
                actionButton("trash", tint: NordicTheme.statusRed, help: "Delete Container") {
                    containerPendingDeletion = container
                }
            }
        }
    }

    /// The same four columns for a stack row: start the stopped members, stop the running ones.
    private func stackActionsCell(_ stack: ContainerStackGroup) -> some View {
        HStack(spacing: Self.actionSpacing) {
            ActionSlot { Color.clear }
            ActionSlot {
                actionButton("play.fill", tint: NordicTheme.statusGreen, enabled: stack.runningCount < stack.members.count,
                             help: "Start every container in this stack") {
                    Task { await StackGroupSummaryView.startAll(stack, appState: appState) }
                }
            }
            ActionSlot {
                actionButton("stop.fill", tint: NordicTheme.primaryText, enabled: stack.runningCount > 0,
                             help: "Stop every container in this stack") {
                    Task { await StackGroupSummaryView.stopAll(stack, appState: appState) }
                }
            }
            ActionSlot { Color.clear }
        }
    }

    /// The right-click menu: acts on the clicked row, or on the whole selection when it is part of it.
    @ViewBuilder
    private func rowContextMenu(for ids: Set<String>) -> some View {
        let targets = BulkSelection.containerIDs(in: ids, rows: listRows)
            .compactMap { id in appState.containers.first { $0.id == id } }
        let running = targets.filter { $0.state == .running }.map(\.id)
        let stopped = targets.filter { $0.state != .running }.map(\.id)
        if !targets.isEmpty {
            Button("Start") { Task { await appState.startContainers(ids: stopped) } }
                .disabled(stopped.isEmpty)
                .accessibilityIdentifier(AccessibilityID.containerMenuStart)
            Button("Stop") { Task { await appState.stopContainers(ids: running) } }
                .disabled(running.isEmpty)
                .accessibilityIdentifier(AccessibilityID.containerMenuStop)
            Menu("Kill") {
                KillSignalMenuItems { signal in
                    Task { await appState.killContainers(ids: running, signal: signal.rawValue) }
                }
            }
            .disabled(running.isEmpty)
            .accessibilityIdentifier(AccessibilityID.containerMenuKill)
            if let only = targets.first, targets.count == 1 {
                Divider()
                Button("Save as Image…") { appState.saveAsImageContainerID = only.id }
                    .disabled(!appState.capabilities.containerCommit.isEnabledByDefault)
                    .accessibilityIdentifier(AccessibilityID.containerMenuSaveAsImage)
                Button("Inspect…") { appState.inspectTarget = InspectTarget(kind: .container, resourceID: only.id) }
                    .accessibilityIdentifier(AccessibilityID.containerMenuInspect)
                Divider()
                Button("Delete…", role: .destructive) { containerPendingDeletion = only }
                    .accessibilityIdentifier(AccessibilityID.containerMenuDelete)
            }
        }
    }

    /// A borderless icon button; disabled ones stay in place, faded, so the columns never shift.
    private func actionButton(_ symbol: String, tint: Color, enabled: Bool = true, help: String,
                              action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).foregroundStyle(tint)
        }
        .buttonStyle(.borderless)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.25)
        .help(help)
    }

    private static let actionsWidth: CGFloat = 4 * 18 + 3 * actionSpacing + 6
    private static let actionSpacing: CGFloat = 4

    // MARK: - Selection

    private func toggleSelection(_ id: String) {
        if selection.contains(id) { selection.remove(id) } else { selection.insert(id) }
    }

    private func checkbox(for row: ContainerListRow, title: String) -> some View {
        SelectionCheckbox(isOn: selection.contains(row.id), title: title) { toggleSelection(row.id) }
    }

    /// The containers the selection covers (a stack row counts as all its members).
    private var selectedContainers: [ContainerModel] {
        let ids = BulkSelection.containerIDs(in: selection, rows: listRows)
        return ids.compactMap { id in appState.containers.first { $0.id == id } }
    }

    /// Several rows, other than one stack with its own containers (that still opens the stack).
    private var isBulkSelection: Bool {
        selection.count > 1 && BulkSelection.soleStack(in: selection, rows: listRows) == nil
    }

    private func selectAll() {
        selection = Set(listRows.map(\.id))
    }

    @ViewBuilder
    private var bulkActions: some View {
        let targets = selectedContainers
        let stopped = targets.filter { $0.state != .running }.map(\.id)
        let running = targets.filter { $0.state == .running }.map(\.id)
        Button {
            Task { await appState.startContainers(ids: stopped) }
        } label: {
            Label("Start\(stopped.isEmpty ? "" : " \(stopped.count)")", systemImage: "play.fill")
        }
        .controlSize(.small)
        .disabled(stopped.isEmpty)
        .help("Start the selected containers that aren't running")
        .accessibilityIdentifier(AccessibilityID.containerBulkStart)

        Button {
            Task { await appState.stopContainers(ids: running) }
        } label: {
            Label("Stop\(running.isEmpty ? "" : " \(running.count)")", systemImage: "stop.fill")
        }
        .controlSize(.small)
        .disabled(running.isEmpty)
        .help("Stop the selected running containers")
        .accessibilityIdentifier(AccessibilityID.containerBulkStop)

        Menu {
            KillSignalMenuItems { signal in
                Task { await appState.killContainers(ids: running, signal: signal.rawValue) }
            }
        } label: {
            Label("Kill\(running.isEmpty ? "" : " \(running.count)")", systemImage: "bolt.fill")
        }
        .controlSize(.small)
        .fixedSize()
        .disabled(running.isEmpty)
        .help("Send a signal to the selected running containers")
        .accessibilityIdentifier(AccessibilityID.containerBulkKill)

        Button(role: .destructive) {
            confirmBulkDelete = true
        } label: {
            Label("Delete \(targets.count)…", systemImage: "trash")
        }
        .controlSize(.small)
        .disabled(targets.isEmpty)
        .help("Delete the selected containers")
        .accessibilityIdentifier(AccessibilityID.containerBulkDelete)
    }

    // MARK: - Folders

    private var accent: Color { NordicTheme.accent(for: appState.preferences.accentThemeChoice) }

    /// A container or stack row, draggable into a folder; dropping on it moves the dragged rows to
    /// where it is (`folder`, or the top level). Stack members stay in their stack: they aren't
    /// draggable, and a drop on one goes to the stack's place.
    @TableRowBuilder<ContainerListRow>
    private func itemRow(_ row: ContainerListRow, folder: UUID?) -> some TableRowContent<ContainerListRow> {
        if case .stack(let stack) = row {
            DisclosureTableRow(row, isExpanded: expandedBinding(for: stack.name)) {
                ForEach(stack.members) { member in
                    TableRow(ContainerListRow.container(member))
                        .dropDestination(for: ContainerDragItem.self) { drop($0, into: folder) }
                }
            }
            .draggable(ContainerDragItem(id: row.id))
            .dropDestination(for: ContainerDragItem.self) { drop($0, into: folder) }
        } else {
            TableRow(row)
                .draggable(ContainerDragItem(id: row.id))
                .dropDestination(for: ContainerDragItem.self) { drop($0, into: folder) }
        }
    }

    private func drop(_ items: [ContainerDragItem], into folder: UUID?) {
        for item in items { folders.move(item.id, to: folder) }
    }

    private func folderExpandedBinding(_ folder: ContainerFolder) -> Binding<Bool> {
        Binding(
            get: { !(folders.layout.folders.first { $0.id == folder.id }?.collapsed ?? folder.collapsed) },
            set: { expanded in folders.setCollapsed(folder.id, !expanded) }
        )
    }

    /// "1/3 running" like a stack row; nothing for an empty folder.
    @ViewBuilder
    private func folderStatusCell(_ group: ContainerFolderGroup) -> some View {
        let total = group.containers.count
        let running = group.containers.filter { $0.state == .running }.count
        if total > 0 {
            NordicStatusBadge(label: "\(running)/\(total) running",
                              tone: running == total ? .positive : (running > 0 ? .warning : .neutral))
        } else {
            // Something to double-click on an empty folder's row too.
            Color.clear
        }
    }

    private func folderNameCell(_ folder: ContainerFolder) -> some View {
        ContainerFolderNameCell(folder: folder, accent: accent) { startRename(folder) }
    }

    /// The folder when the right-click is on one folder row (the table passes the clicked row,
    /// which is never selected).
    private func soleFolder(in ids: Set<String>) -> ContainerFolder? {
        guard ids.count == 1, let id = ids.first, ContainerListRow.isFolderID(id) else { return nil }
        return folders.layout.folders.first { ContainerListRow.folderPrefix + $0.id.uuidString == id }
    }

    /// The direction a navigation key moves the table (↑, Page Up, Home: up; ↓, Page Down, End:
    /// down), or nil for any other event.
    static func arrowKey(_ event: NSEvent?) -> BulkSelection.Arrow? {
        guard let event, event.type == .keyDown else { return nil }
        return arrowKey(event.specialKey)
    }

    static func arrowKey(_ key: NSEvent.SpecialKey?) -> BulkSelection.Arrow? {
        switch key {
        case .upArrow?, .pageUp?, .home?: return .up
        case .downArrow?, .pageDown?, .end?: return .down
        default: return nil
        }
    }

    /// Takes `items` out of the folder if still missing (`known`: a fresh list's items; nil lists
    /// again), with an Activity entry.
    private func removeMissing(_ items: [String], from folder: ContainerFolder, known: Set<String>?) async {
        await appState.performOperation(category: "Containers", title: "Remove Missing Items from “\(folder.name)”",
                                        refreshAfter: false) {
            let removed = try await appState.removeMissingFolderItems(in: folder.id, listed: items, known: known)
            return removed == 0 ? "Nothing was missing any more." : "Took \(removed) missing \(removed == 1 ? "item" : "items") out of “\(folder.name)”."
        }
    }

    /// A folder item's id in plain words ("stack shop" for a stack's id).
    static func folderItemName(_ id: String) -> String {
        id.hasPrefix(ContainerListRow.stackPrefix) ? "stack " + id.dropFirst(ContainerListRow.stackPrefix.count) : id
    }

    @ViewBuilder
    private func folderContextMenu(_ folder: ContainerFolder) -> some View {
        Button("Rename…") { startRename(folder) }
            .accessibilityIdentifier(AccessibilityID.containerFolderRename)
        Button("Delete Folder") { folders.deleteFolder(folder.id) }
            .help("The folder goes; its containers and stacks move out of it, nothing else changes")
            .accessibilityIdentifier(AccessibilityID.containerFolderDelete)
        // Containers removed outside Låda keep their entry; this lets them go. Only offered while the
        // runtime runs, so a runtime that is down never makes items look missing; the click asks
        // the runtime again and takes out only what the menu listed and is still missing.
        if appState.systemStatus.state == .running {
            let missing = folders.layout.missingItems(in: folder.id, known: appState.containerFolderItems)
            if !missing.isEmpty {
                Button("Remove Missing Items (\(missing.count))") {
                    Task {
                        // A runtime that lists nothing at all may still be starting: ask first.
                        let known = try? await appState.freshContainerFolderItems()
                        if known?.isEmpty == true {
                            confirmRemoveAllMissing = MissingFolderItems(folder: folder, items: missing)
                        } else {
                            await removeMissing(missing, from: folder, known: known)
                        }
                    }
                }
                .help("Takes out \(missing.map(Self.folderItemName).joined(separator: ", ")): no container or stack by that name exists now")
                .accessibilityIdentifier(AccessibilityID.containerFolderRemoveMissing)
            }
        }
    }

    /// Move to Folder / Remove from Folder for the rows that can go in a folder (containers outside
    /// stacks, and whole stacks).
    @ViewBuilder
    private func moveToFolderMenu(for ids: Set<String>) -> some View {
        let movable = ids.intersection(appState.containerFolderItems).sorted()
        let all = folders.layout.folders.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        if !movable.isEmpty, !all.isEmpty {
            let current = Set(movable.map { folders.layout.folder(of: $0)?.id })
            Divider()
            Menu("Move to Folder") {
                ForEach(all) { folder in
                    Button(folder.name) { for id in movable { folders.move(id, to: folder.id) } }
                        .disabled(current == [folder.id])
                        .accessibilityIdentifier(AccessibilityID.containerMenuMoveToFolderItem)
                }
            }
            .accessibilityIdentifier(AccessibilityID.containerMenuMoveToFolder)
            if current.contains(where: { $0 != nil }) {
                Button("Remove from Folder") { for id in movable { folders.move(id, to: nil) } }
                    .accessibilityIdentifier(AccessibilityID.containerMenuRemoveFromFolder)
            }
        }
    }

    /// Above the table while there are folders: a save or name problem, and the drop target for
    /// taking rows out of their folders.
    @ViewBuilder
    private var folderBars: some View {
        if let problem = folders.problem {
            Label(problem, systemImage: "exclamationmark.triangle")
                .font(.system(size: 11.5))
                .foregroundStyle(NordicTheme.statusRed)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14)
                .padding(.top, 6)
                .accessibilityIdentifier(AccessibilityID.containerFolderProblem)
        }
        if !folders.layout.folders.isEmpty {
            ContainerTopLevelDropBar(accent: accent) { folders.move($0, to: nil) }
                .padding(.horizontal, 10)
                .padding(.top, 6)
        }
    }

    private func newFolder() {
        openFolderPrompt(.new, name: folders.layout.suggestedName())
    }

    private func startRename(_ folder: ContainerFolder) {
        openFolderPrompt(.rename(folder.id), name: folder.name)
    }

    private func openFolderPrompt(_ kind: ContainerFolderPrompt, name: String) {
        // An earlier refusal is old news once the prompt opens again.
        folders.clearRefusal()
        folderNameText = name
        folderPrompt = kind
        showFolderPrompt = true
    }

    /// A refused name leaves things as they were; the reason shows above the table.
    private func commitFolderPrompt() {
        switch folderPrompt {
        case .new:
            if folders.addFolder(named: folderNameText) != nil {
                // A new folder is empty: with a filter on it wouldn't show.
                stateFilter = .all
            }
        case .rename(let id):
            folders.rename(id, to: folderNameText)
        }
        showFolderPrompt = false
    }

    public enum StateFilter: String, CaseIterable, Identifiable {
        case all = "All"
        case running = "Running"
        case stopped = "Stopped"
        case createdOrExited = "Created / Exited"
        case unknown = "Unknown"

        public var id: String { rawValue }
    }

    /// "Unknown" is only offered while some container is actually in that state.
    private var visibleFilters: [StateFilter] {
        StateFilter.allCases.filter { $0 != .unknown || stateFilter == .unknown || appState.containers.contains { $0.state == .unknown } }
    }

    public init(appState: AppState, stateFilter: StateFilter = .all) {
        self.appState = appState
        // Snapshots open with a filter on.
        _stateFilter = State(initialValue: stateFilter)
    }

    private var folders: ContainerFolderModel { appState.containerFolders }

    private var filteredContainers: [ContainerModel] {
        appState.containers
            .filter { c in
                switch stateFilter {
                case .all: break
                case .running: if c.state != .running { return false }
                case .stopped: if c.state != .stopped && c.state != .stopping { return false }
                case .createdOrExited: if c.state != .created && c.state != .exited { return false }
                case .unknown: if c.state != .unknown { return false }
                }
                return true
            }
    }

    /// Stack members grouped under their stack (by the `com.lada.compose.project` label Låda sets
    /// when it starts a stack); everything else as single rows. Groups and members are sorted.
    private var listRows: [ContainerListRow] {
        var groups: [String: [ContainerModel]] = [:]
        var singles: [ContainerListRow] = []
        for c in filteredContainers {
            if let stack = c.composeProject {
                groups[stack, default: []].append(c)
            } else {
                singles.append(.container(c))
            }
        }
        let stackRows = groups.map { name, members in
            ContainerListRow.stack(ContainerStackGroup(
                name: name,
                members: members.map(ContainerListRow.container).sorted(using: sortOrder).compactMap(\.container)
            ))
        }
        return (stackRows + singles).sorted(using: sortOrder)
    }

    /// What the table shows: the folders (by name, each with its rows in the table's sort order),
    /// then the rows outside them. Empty folders show unless a filter is on.
    private var tableRows: [ContainerListRow] {
        let grouped = folders.layout.grouped(listRows, hideEmptyFolders: stateFilter != .all)
        return grouped.folders.map { ContainerListRow.folder(ContainerFolderGroup(folder: $0.folder, rows: $0.items)) }
            + grouped.loose
    }

    private func isValidSelection(_ id: String?) -> Bool {
        guard let id else { return false }
        if id.hasPrefix(ContainerListRow.stackPrefix) {
            return listRows.contains { $0.id == id }
        }
        return filteredContainers.contains { $0.id == id }
    }

    private func expandedBinding(for stack: String) -> Binding<Bool> {
        Binding(
            get: { !appState.collapsedContainerStacks.contains(stack) },
            set: { expanded in
                if expanded { appState.collapsedContainerStacks.remove(stack) } else { appState.collapsedContainerStacks.insert(stack) }
            }
        )
    }

    private var selectedContainer: ContainerModel? {
        guard let id = appState.selectedContainerID else { return nil }
        return appState.containers.first { $0.id == id }
    }

    public var body: some View {
        HSplitView {
            // Left / Top: Container Table
            VStack(spacing: 0) {
                // Filter & Action Bar
                if isBulkSelection {
                    BulkSelectionBar(count: selectedContainers.count, noun: "container",
                                     onSelectAll: selection.count < listRows.count ? { selectAll() } : nil,
                                     onClear: { selection = [] }) { bulkActions }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .frame(minHeight: 40)
                    .nordicBar()
                    .overlay(alignment: .bottom) { Divider().overlay(NordicTheme.borderSubtle) }
                    .accessibilityIdentifier(AccessibilityID.containerSelectionBar)
                } else {
                HStack(spacing: 10) {
                    // Segmented when it fits, a compact menu when the inspector narrows the table.
                    ViewThatFits(in: .horizontal) {
                        Picker("Filter", selection: $stateFilter) {
                            ForEach(visibleFilters) { f in
                                Text(f.rawValue).tag(f)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .fixedSize()

                        Picker("Filter", selection: $stateFilter) {
                            ForEach(visibleFilters) { f in
                                Text(f.rawValue).tag(f)
                            }
                        }
                        .pickerStyle(.menu)
                        .labelsHidden()
                        .fixedSize()
                    }
                    .layoutPriority(-1)

                    Spacer()

                    Button {
                        newFolder()
                    } label: {
                        Label("New Folder", systemImage: "folder.badge.plus")
                    }
                    .controlSize(.small)
                    .fixedSize()
                    .disabled(appState.containers.isEmpty)
                    .help("Add a folder to group containers and stacks; drag rows onto it")
                    .accessibilityIdentifier(AccessibilityID.containerNewFolder)

                    Button("Prune Stopped…") {
                        confirmPruneStopped = true
                    }
                    .controlSize(.small)
                    .fixedSize()
                    .disabled(!appState.containers.contains { $0.state != .running })

                    Button {
                        appState.presentCreateContainer(with: nil)
                    } label: {
                        Label("New Container…", systemImage: "plus")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(NordicTheme.accent(for: appState.preferences.accentThemeChoice))
                    .controlSize(.small)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .nordicBar()
                .overlay(alignment: .bottom) {
                    Divider().overlay(NordicTheme.borderSubtle)
                }
                }

                if !filteredContainers.isEmpty {
                    folderBars
                }

                if filteredContainers.isEmpty {
                    NordicEmptyState(
                        icon: .containers,
                        title: appState.containers.isEmpty ? "No Containers Found" : "No Matching Containers",
                        description: appState.containers.isEmpty
                            ? "Create and run a Linux container from any OCI-compatible image."
                            : "Adjust the status filter or search query to see containers.",
                        primaryActionTitle: "Create Container…",
                        onPrimaryAction: {
                            appState.presentCreateContainer(with: nil)
                        }
                    )
                } else {
                    Table(of: ContainerListRow.self, selection: $selection, sortOrder: $sortOrder) {
                        TableColumn("Name", value: \.sortName) { row in
                            switch row {
                            case .container(let container):
                            HStack(spacing: 7) {
                                checkbox(for: row, title: container.id)
                                LadaIcon(.containers, size: 14)
                                    .foregroundStyle(container.state == .running ? NordicTheme.statusGreen : NordicTheme.secondaryText)
                                // Inside a stack group, the service name (db, web…) reads better than
                                // the full container name, which stays in the tooltip.
                                Text(container.composeProject != nil ? (container.configuration.labels["com.lada.compose.service"] ?? container.id) : container.id)
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(NordicTheme.primaryText)
                                    .help(container.id)
                            }
                            case .stack(let stack):
                                HStack(spacing: 7) {
                                    checkbox(for: row, title: "stack \(stack.name)")
                                    stackNameCell(stack)
                                }
                            case .folder(let group):
                                folderNameCell(group.folder)
                            }
                        }
                        .width(min: 130, ideal: 160)

                        TableColumn("Status", value: \.sortState) { row in
                            switch row {
                            case .container(let container):
                            NordicStatusBadge(containerState: container.state)
                            case .stack(let stack):
                                stackStatusCell(stack)
                            case .folder(let group):
                                folderStatusCell(group)
                                    .folderCellRenames { startRename(group.folder) }
                            }
                        }
                        .width(min: 90, ideal: 95)

                        TableColumn("Image", value: \.sortImage) { row in
                            switch row {
                            case .container(let container):
                            Text(container.shortImageReference)
                                .font(.system(size: 12))
                                .foregroundStyle(NordicTheme.secondaryText)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .help(container.imageReference)
                            case .stack(let stack):
                                stackImageCell(stack)
                            case .folder(let group):
                                Text(ContainerFolderLayout.countText(containers: group.containers.count))
                                    .font(.system(size: 12))
                                    .foregroundStyle(NordicTheme.secondaryText)
                                    .lineLimit(1)
                                    .folderCellRenames { startRename(group.folder) }
                            }
                        }
                        .width(min: 110, ideal: 150)

                        TableColumn("Ports") { row in
                            switch row {
                            case .container(let container):
                            HStack(spacing: 5) {
                                if container.state == .running, let firstPort = container.configuration.publishedPorts.first {
                                    let probe = appState.portHealthMap[firstPort.hostPort]
                                    Circle()
                                        .fill(
                                            (probe?.state == .healthyHTTP || probe?.state == .listeningTCP)
                                                ? NordicTheme.statusGreen
                                                : NordicTheme.statusAmber
                                        )
                                        .frame(width: 6, height: 6)
                                        .help(probe?.tooltipDescription ?? "Port \(firstPort.hostPort)")
                                }
                                Text(container.configuration.publishedPorts.isEmpty ? "—" : container.configuration.publishedPorts.map { "\($0.hostPort) → \($0.containerPort)" }.joined(separator: ", "))
                                    .font(.system(size: 12).monospacedDigit())
                                    .foregroundStyle(NordicTheme.secondaryText)
                                    .lineLimit(1)
                                    .help(container.primaryIPv4.map { "IP \($0)" } ?? "")
                            }
                            case .stack(let stack):
                                stackPortsCell(stack)
                            case .folder(let group):
                                Color.clear.folderCellRenames { startRename(group.folder) }
                            }
                        }
                        .width(min: 90, ideal: 110)

                        TableColumn("Actions") { row in
                            switch row {
                            case .container(let container):
                                containerActionsCell(container)
                            case .stack(let stack):
                                stackActionsCell(stack)
                            case .folder(let group):
                                Color.clear.folderCellRenames { startRename(group.folder) }
                            }
                        }
                        .width(Self.actionsWidth)
                    } rows: {
                        ForEach(tableRows) { row in
                            if case .folder(let group) = row {
                                DisclosureTableRow(row, isExpanded: folderExpandedBinding(group.folder)) {
                                    ForEach(group.rows) { child in
                                        itemRow(child, folder: group.folder.id)
                                    }
                                }
                                .dropDestination(for: ContainerDragItem.self) { drop($0, into: group.folder.id) }
                            } else {
                                itemRow(row, folder: nil)
                            }
                        }
                    }
                    .contextMenu(forSelectionType: String.self) { ids in
                        if let folder = soleFolder(in: ids) {
                            folderContextMenu(folder)
                        } else {
                            rowContextMenu(for: ids)
                            moveToFolderMenu(for: ids)
                        }
                    }
                    // No striped filler rows below the last container: a calmer, flat list.
                    .nordicTransparentTable()
                    .background(Color.clear)
                    .accessibilityIdentifier(AccessibilityID.containerTable)
                }
            }
            .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)

            // Right / Bottom: Contextual Container Detail Panel
            if isBulkSelection {
                BulkSelectionPanel(
                    icon: .containers,
                    noun: "container",
                    items: selectedContainers.map {
                        BulkSelectionItem(id: $0.id, title: $0.id, detail: "\($0.state.rawValue.capitalized) · \($0.shortImageReference)",
                              isActive: $0.state == .running)
                    }
                ) { bulkActions }
                .frame(minWidth: 460, idealWidth: 540, maxWidth: .infinity, maxHeight: .infinity)
            } else if let selected = selectedContainer {
                ContainerDetailView(appState: appState, container: selected)
                    .frame(minWidth: 460, idealWidth: 540, maxWidth: .infinity, maxHeight: .infinity)
            } else if let id = appState.selectedContainerID, id.hasPrefix(ContainerListRow.stackPrefix),
                      case .stack(let group)? = listRows.first(where: { $0.id == id }) {
                StackGroupSummaryView(appState: appState, group: group)
                    .frame(minWidth: 460, idealWidth: 540, maxWidth: .infinity, maxHeight: .infinity)
            } else {
                NordicEmptyState(
                    icon: .containers,
                    title: "Select a Container",
                    description: "Pick a container to see its details, logs, terminal, files and network."
                )
                .frame(minWidth: 440, idealWidth: 520, maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.clear)
            }
        }
        .onAppear {
            if !isValidSelection(appState.selectedContainerID) {
                appState.selectedContainerID = ContainerListRow.firstVisibleItemID(in: tableRows)
            }
            selection = appState.selectedContainerID.map { [$0] } ?? []
        }
        .onChange(of: appState.containers) { _, _ in
            let kept = BulkSelection.pruned(selection, rows: listRows)
            if kept != selection { selection = kept }
            if !isBulkSelection, !isValidSelection(appState.selectedContainerID) {
                appState.selectedContainerID = ContainerListRow.firstVisibleItemID(in: tableRows)
            }
        }
        // A single selected row drives the inspector; with several, the bulk panel takes over.
        .onChange(of: selection) { oldValue, newValue in
            // Folder rows group rows; they aren't selected themselves.
            let visible = ContainerListRow.visibleRowIDs(in: tableRows, collapsedStacks: appState.collapsedContainerStacks)
            if let rows = BulkSelection.withoutFolderRows(old: oldValue, new: newValue, visibleRowIDs: visible,
                                                          arrow: Self.arrowKey(NSApplication.shared.currentEvent)) {
                selection = rows
                return
            }
            // Selecting a stack selects its containers too (and deselecting it, them).
            let cascaded = BulkSelection.cascade(from: oldValue, to: newValue, rows: listRows,
                                                 collapsedStacks: appState.collapsedContainerStacks)
            if cascaded != newValue {
                selection = cascaded
                return
            }
            if let stack = BulkSelection.soleStack(in: newValue, rows: listRows) {
                if appState.selectedContainerID != stack { appState.selectedContainerID = stack }
            } else if newValue.count == 1, let only = newValue.first, appState.selectedContainerID != only {
                appState.selectedContainerID = only
            } else if newValue.isEmpty, appState.selectedContainerID != nil {
                appState.selectedContainerID = nil
            }
        }
        // Selections made elsewhere (search, Dashboard, Stacks) replace the table's selection.
        .onChange(of: appState.selectedContainerID) { _, newValue in
            if let id = newValue, !selection.contains(id) {
                selection = [id]
            } else if newValue == nil, !isBulkSelection {
                selection = []
            }
        }
        .alert(folderPrompt == .new ? "New Folder" : "Rename Folder", isPresented: $showFolderPrompt) {
            TextField("Folder name", text: $folderNameText)
                .accessibilityIdentifier(AccessibilityID.containerFolderNameField)
            Button(folderPrompt == .new ? "Create" : "Rename") { commitFolderPrompt() }
            Button("Cancel", role: .cancel) {
                folders.clearRefusal()
                showFolderPrompt = false
            }
        } message: {
            Text("Drag containers and stacks onto a folder to put them in it.")
        }
        .confirmationDialog(
            "Delete \(selectedContainers.count) Containers?",
            isPresented: $confirmBulkDelete
        ) {
            let targets = selectedContainers
            let runningCount = targets.filter { $0.state == .running }.count
            Button(runningCount > 0 ? "Delete, Force-Stopping \(runningCount) Running" : "Delete \(targets.count) Containers",
                   role: .destructive) {
                let ids = targets.map(\.id)
                selection = []
                Task { await appState.deleteContainers(ids: ids) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            let targets = selectedContainers
            Text("Deletes \(targets.map(\.id).joined(separator: ", ")) and their container disks. Host bind mounts and named volumes are kept.")
        }
        .confirmationDialog(
            "Delete Container '\(containerPendingDeletion?.id ?? "")'?",
            isPresented: Binding(
                get: { containerPendingDeletion != nil },
                set: { if !$0 { containerPendingDeletion = nil } }
            ),
            presenting: containerPendingDeletion
        ) { target in
            Button(target.state == .running ? "Force Delete Running Container" : "Delete Container", role: .destructive) {
                Task {
                    await appState.performOperation(
                        category: "Containers",
                        title: "Delete Container \(target.id)",
                        redactedCommand: "container delete \(target.state == .running ? "--force " : "")\(target.id)"
                    ) {
                        try await appState.deleteContainer(id: target.id, force: target.state == .running)
                        return "Deleted container '\(target.id)'."
                    }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { target in
            Text("Deleting '\(target.id)' removes its container rootfs disk image. Host bind mounts and named volumes will not be deleted.")
        }
        .confirmationDialog(
            "The Runtime Lists No Containers",
            isPresented: Binding(get: { confirmRemoveAllMissing != nil }, set: { if !$0 { confirmRemoveAllMissing = nil } }),
            presenting: confirmRemoveAllMissing
        ) { pending in
            Button("Remove \(pending.items.count) \(pending.items.count == 1 ? "Item" : "Items")", role: .destructive) {
                // Listed again at the click: entries whose containers showed up meanwhile stay.
                Task { await removeMissing(pending.items, from: pending.folder, known: nil) }
            }
            .accessibilityIdentifier(AccessibilityID.containerFolderRemoveMissingConfirm)
            Button("Cancel", role: .cancel) {}
        } message: { pending in
            Text("If the runtime has just started, its containers may not be listed yet. Remove every entry of “\(pending.folder.name)” anyway? No container is touched.")
        }
        .confirmationDialog(
            "Prune All Stopped Containers?",
            isPresented: $confirmPruneStopped
        ) {
            Button("Prune Stopped Containers", role: .destructive) {
                Task {
                    await appState.performOperation(
                        category: "Containers",
                        title: "Prune Stopped Containers",
                        redactedCommand: "container prune"
                    ) {
                        try await appState.pruneStoppedContainers()
                    }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This runs `container prune` and permanently deletes all stopped containers to reclaim disk space.")
        }
    }
}

/// The entries Remove Missing Items would take out of a folder, waiting for a confirmation.
struct MissingFolderItems: Identifiable {
    let folder: ContainerFolder
    let items: [String]
    var id: UUID { folder.id }
}
