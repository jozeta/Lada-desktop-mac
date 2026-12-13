import SwiftUI

/// Linux and macOS virtual machines on Apple's Virtualization framework.
public struct VirtualMachinesView: View {
    @ObservedObject var appState: AppState
    @State private var showCreateSheet = false
    /// The wizard's starting choices; set when the VM Library hands over an image.
    @State private var createModel = VMWizardModel()
    /// The VM whose Configure sheet is open.
    @State private var configureID: UUID?
    /// The VM whose Duplicate prompt is open (from the list's context menu).
    @State private var duplicateID: UUID?
    /// The VM whose Take Snapshot sheet is open (from the list's context menu).
    @State private var takeSnapshotID: UUID?
    /// The folder whose name is being edited, and the text in its field.
    @State private var renamingFolderID: UUID?
    @State private var renameText = ""
    /// What a dragged VM is over: a folder, the top level, or a VM it would go before.
    @State private var dropTarget: DropTarget?

    public enum DropTarget: Hashable {
        case folder(UUID)
        case topLevel
        case beforeVM(UUID)
    }

    public init(appState: AppState, renamingFolderID: UUID? = nil, dropTarget: DropTarget? = nil) {
        self.appState = appState
        // Snapshots show a rename or a drop in progress.
        _renamingFolderID = State(initialValue: renamingFolderID)
        _renameText = State(initialValue: renamingFolderID.flatMap { id in
            appState.vmFolders.layout.folders.first { $0.id == id }?.name } ?? "")
        _dropTarget = State(initialValue: dropTarget)
    }

    private var folders: VMFolderModel { appState.vmFolders }

    private var service: any VirtualMachineService { appState.virtualMachines }

    public var body: some View {
        let machines = service.machines
        HSplitView {
            VStack(spacing: 0) {
                headerBar(count: machines.count)
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        ThisMacCard(appState: appState, compact: true)
                        if machines.isEmpty {
                            NordicEmptyState(
                                icon: .virtualMachines,
                                title: "No Virtual Machines",
                                description: "Run a full Linux or macOS system in a window, on Apple's Virtualization framework. Virtual machines run while Låda is open.",
                                primaryActionTitle: "Create Virtual Machine",
                                onPrimaryAction: { showCreateSheet = true }
                            )
                            .frame(minHeight: 320)
                        } else {
                            machineList(machines)
                        }
                    }
                    .padding(14)
                }
            }
            .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)

            if let id = appState.selectedVirtualMachineID, let vm = machines.first(where: { $0.id == id }) {
                VMDetailView(appState: appState, vm: vm, workspace: appState.vmWorkspaces.workspace(for: vm.id),
                             onConfigure: { configureID = vm.id })
                    .id(vm.id)
                    .frame(minWidth: 460, idealWidth: 560, maxWidth: .infinity, maxHeight: .infinity)
            } else {
                NordicEmptyState(
                    icon: .virtualMachines,
                    title: "Select a Virtual Machine",
                    description: "Choose a virtual machine to start it, open its display, save its state or change its installer."
                )
                .frame(minWidth: 400, idealWidth: 460, maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onAppear {
            service.refresh()
            selectFirstIfNeeded()
            consumePendingNewVM()
        }
        .onChange(of: appState.pendingNewVM) { _, _ in consumePendingNewVM() }
        .onChange(of: showCreateSheet) { _, shown in
            if !shown { createModel = VMWizardModel() }
        }
        // Folders lose a VM only when Låda deletes it (`AppState.deleteVirtualMachine`): a VM
        // missing from one scan (an unreadable folder) keeps its place.
        .onChange(of: machines.map(\.id)) { _, _ in selectFirstIfNeeded() }
        .sheet(isPresented: $showCreateSheet) {
            CreateVMSheet(appState: appState, model: createModel, onCancel: { showCreateSheet = false }) { config, image, start, seed in
                showCreateSheet = false
                create(config, image: image, startAfterCreate: start, quickInstall: seed)
            }
        }
        .vmConfigureSheet(appState: appState, id: $configureID)
        .vmDuplicatePrompt(appState: appState, id: $duplicateID)
        .vmTakeSnapshotPrompt(appState: appState, id: $takeSnapshotID)
    }

    /// Opens the wizard with the image "Use for New VM…" chose on the VM Library page.
    private func consumePendingNewVM() {
        guard let pending = appState.pendingNewVM else { return }
        appState.pendingNewVM = nil
        var model = VMWizardModel()
        model.kind = pending.kind
        model.image = pending.image
        createModel = model
        showCreateSheet = true
    }

    private func selectFirstIfNeeded() {
        let machines = service.machines
        if appState.selectedVirtualMachineID == nil || !machines.contains(where: { $0.id == appState.selectedVirtualMachineID }) {
            // The first VM the list shows: not one hidden in a collapsed folder.
            let grouped = folders.layout.grouped(machines)
            let visible = grouped.folders.filter { !$0.folder.collapsed }.flatMap(\.items) + grouped.loose
            appState.selectedVirtualMachineID = (visible.first ?? machines.first)?.id
        }
    }

    private func headerBar(count: Int) -> some View {
        HStack(spacing: 12) {
            Text(verbatim: "Virtual Machines (\(count))")
                .font(NordicTheme.subtitleFont)
                .foregroundStyle(NordicTheme.primaryText)
            Spacer()
            Button {
                newFolder()
            } label: {
                Label("New Folder", systemImage: "folder.badge.plus")
            }
            .controlSize(.small)
            .help("Add a folder to group virtual machines; drag VMs onto it")
            .accessibilityIdentifier(AccessibilityID.vmNewFolder)
            Button {
                showCreateSheet = true
            } label: {
                Label("Create Virtual Machine", systemImage: "plus")
            }
            .buttonStyle(.borderedProminent)
            .tint(NordicTheme.accent(for: appState.preferences.accentThemeChoice))
            .controlSize(.small)
            .accessibilityIdentifier(AccessibilityID.vmCreateButton)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .nordicBar()
        .overlay(alignment: .bottom) { Divider().overlay(NordicTheme.borderSubtle) }
    }

    // MARK: Folders

    private func machineList(_ machines: [VMSummary]) -> some View {
        let grouped = folders.layout.grouped(machines)
        let looseOrder = grouped.loose.map(\.id)
        let accent = NordicTheme.accent(for: appState.preferences.accentThemeChoice)
        return VStack(spacing: 4) {
            if let problem = folders.problem {
                Label(problem, systemImage: "exclamationmark.triangle")
                    .font(.system(size: 11.5))
                    .foregroundStyle(NordicTheme.statusRed)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier(AccessibilityID.vmFolderProblem)
            }
            ForEach(grouped.folders, id: \.folder.id) { entry in
                folderHeader(entry.folder, items: entry.items, accent: accent)
                if !entry.folder.collapsed {
                    ForEach(entry.items) { vm in
                        row(vm, folder: entry.folder.id, looseOrder: looseOrder)
                            .padding(.leading, 18)
                    }
                }
            }
            if !grouped.folders.isEmpty {
                VMTopLevelHeader(count: grouped.loose.count, accent: accent, isTargeted: dropTarget == .topLevel)
                    .padding(.top, 4)
                    .dropDestination(for: VMDragItem.self) { items, _ in
                        guard let id = items.first?.id else { return false }
                        folders.move(id, to: nil, looseOrder: looseOrder)
                        return true
                    } isTargeted: { setTarget(.topLevel, $0) }
            }
            ForEach(grouped.loose) { vm in row(vm, folder: nil, looseOrder: looseOrder) }
        }
        .accessibilityIdentifier(AccessibilityID.vmList)
    }

    private func folderHeader(_ folder: VMFolder, items: [VMSummary], accent: Color) -> some View {
        VMFolderHeader(
            folder: folder, total: items.count, running: items.filter { $0.state.isActive }.count,
            accent: accent, isTargeted: dropTarget == .folder(folder.id), renameText: $renameText,
            isRenaming: renamingFolderID == folder.id,
            onToggle: { folders.setCollapsed(folder.id, !folder.collapsed) },
            onCommitRename: { commitRename(folder) },
            onCancelRename: { renamingFolderID = nil; folders.clearProblem() })
            .onTapGesture(count: 2) { startRename(folder) }
            .dropDestination(for: VMDragItem.self) { items, _ in
                guard let id = items.first?.id else { return false }
                folders.move(id, to: folder.id)
                return true
            } isTargeted: { setTarget(.folder(folder.id), $0) }
            .contextMenu {
                Button("Rename…") { startRename(folder) }
                    .accessibilityIdentifier(AccessibilityID.vmFolderRename)
                Button("Delete Folder") { folders.deleteFolder(folder.id) }
                    .help("The folder goes; its VMs move out of it, nothing else changes")
                    .accessibilityIdentifier(AccessibilityID.vmFolderDelete)
            }
    }

    private func setTarget(_ target: DropTarget, _ targeted: Bool) {
        if targeted {
            dropTarget = target
        } else if dropTarget == target {
            dropTarget = nil
        }
    }

    private func newFolder() {
        guard let folder = folders.addFolder(named: folders.layout.suggestedName()) else { return }
        startRename(folder)
    }

    private func startRename(_ folder: VMFolder) {
        renameText = folder.name
        renamingFolderID = folder.id
    }

    private func commitRename(_ folder: VMFolder) {
        guard renamingFolderID == folder.id else { return }
        if renameText == folder.name || folders.rename(folder.id, to: renameText) {
            renamingFolderID = nil
        }
    }

    @ViewBuilder
    private func moveMenu(_ vm: VMSummary, current: UUID?) -> some View {
        let all = folders.layout.folders
        if !all.isEmpty {
            Menu("Move to Folder") {
                ForEach(all) { folder in
                    Button(folder.name) { folders.move(vm.id, to: folder.id) }
                        .disabled(folder.id == current)
                        .accessibilityIdentifier(AccessibilityID.vmListMoveToFolderItem)
                }
            }
            .accessibilityIdentifier(AccessibilityID.vmListMoveToFolder)
        }
        if current != nil {
            Button("Remove from Folder") { folders.move(vm.id, to: nil) }
                .accessibilityIdentifier(AccessibilityID.vmListRemoveFromFolder)
        }
    }

    private func row(_ vm: VMSummary, folder: UUID?, looseOrder: [UUID]) -> some View {
        let accent = NordicTheme.accent(for: appState.preferences.accentThemeChoice)
        return row(vm)
            .overlay(alignment: .top) {
                // Where the dragged VM goes: before this one.
                if dropTarget == .beforeVM(vm.id) {
                    Capsule().fill(accent).frame(height: 2).offset(y: -3)
                }
            }
            .draggable(VMDragItem(id: vm.id)) {
                Label(vm.name, systemImage: "desktopcomputer")
                    .padding(6)
                    .nordicChip()
            }
            .dropDestination(for: VMDragItem.self) { items, _ in
                guard let id = items.first?.id else { return false }
                folders.move(id, to: folder, before: vm.id, looseOrder: looseOrder)
                return true
            } isTargeted: { setTarget(.beforeVM(vm.id), $0) }
            .contextMenu {
                rowMenu(vm)
                Divider()
                moveMenu(vm, current: folder)
            }
    }

    private func row(_ vm: VMSummary) -> some View {
        let selected = appState.selectedVirtualMachineID == vm.id
        let accent = NordicTheme.accent(for: appState.preferences.accentThemeChoice)
        return Button {
            appState.selectedVirtualMachineID = vm.id
        } label: {
            HStack(spacing: 10) {
                LadaIcon(.virtualMachines, size: 16).foregroundStyle(accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text(vm.name).font(.system(size: 12.5, weight: .semibold)).lineLimit(1)
                    Text(Self.subtitle(vm)).font(.system(size: 11)).foregroundStyle(NordicTheme.secondaryText).lineLimit(1)
                }
                Spacer()
                Self.stateChips(vm)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(minHeight: 44)
            .background(RoundedRectangle(cornerRadius: 8).fill(selected ? accent.opacity(0.14) : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func rowMenu(_ vm: VMSummary) -> some View {
            Button("Configure…") { configureID = vm.id }
                .disabled(VMSettingsFormModel.configureBlockedReason(for: vm) != nil)
                .help(VMSettingsFormModel.configureBlockedReason(for: vm) ?? "Change this VM's settings")
                .accessibilityIdentifier(AccessibilityID.vmListConfigure)
            Button("Duplicate…") { duplicateID = vm.id }
                .disabled(VMDuplicate.blockedReason(for: vm) != nil)
                .help(VMDuplicate.blockedReason(for: vm) ?? "Copy this VM under a new name")
                .accessibilityIdentifier(AccessibilityID.vmListDuplicate)
            Button("Take Snapshot…") { takeSnapshotID = vm.id }
                .disabled(VMSnapshotRules.takeProblem(vm) != nil)
                .help(VMSnapshotRules.takeProblem(vm) ?? "Keep the current state so you can return to it")
                .accessibilityIdentifier(AccessibilityID.vmListTakeSnapshot)
    }

    static func subtitle(_ vm: VMSummary) -> String {
        guard let config = vm.config else { return "Unreadable settings" }
        return "\(config.kind.displayName) · \(config.cpus) vCPU · \(HostCapabilities.gigabytes(UInt64(config.memoryMB) * 1_048_576)) · \(config.diskGB) GB disk"
    }

    @ViewBuilder
    static func stateChips(_ vm: VMSummary) -> some View {
        HStack(spacing: 4) {
            if vm.isDamaged {
                NordicStatusBadge(label: "Damaged", tone: .critical)
            } else {
                if vm.needsInstall && !vm.state.isActive && vm.pendingImageID == nil { NordicStatusBadge(label: "Needs install", tone: .warning) }
                if vm.hasSavedState && vm.state == .stopped { NordicStatusBadge(label: "Saved", tone: .accent, showDot: false) }
                NordicStatusBadge(label: stateLabel(vm), tone: tone(vm.state))
            }
        }
    }

    static func stateLabel(_ vm: VMSummary) -> String {
        if let p = vm.progress, vm.state == .installing || vm.state == .downloading {
            return "\(vm.state.displayName) \(Int((p * 100).rounded()))%"
        }
        if case .waitingForImage(let reason) = vm.state { return "\(vm.state.displayName): \(reason)" }
        return vm.state.displayName
    }

    static func tone(_ state: VMState) -> OperationalBadgeTone {
        switch state {
        case .running: return .positive
        case .paused, .saving, .stopping, .starting: return .warning
        case .installing, .downloading: return .accent
        case .stopped: return .neutral
        case .waitingForImage: return .warning
        }
    }

    /// The sheet is already closed: creating waits for the whole download and the install or first
    /// start, so it runs here and reports to Activity like the other VM actions.
    private func create(_ config: VMConfig, image: VMImageChoice, startAfterCreate: Bool, quickInstall: QuickInstallSeed?) {
        appState.selectedVirtualMachineID = config.id
        Task {
            await VMActions.run(appState, "Create VM \(config.name)") {
                try await appState.vmCreation.create(config, image: image, startAfterCreate: startAfterCreate, quickInstall: quickInstall)
                // A cancelled download isn't an error: the VM waits for its image, with Retry.
                return appState.vmCreation.activitySummary(for: config)
            }
            if service.machine(config.id) == nil { selectFirstIfNeeded() }
        }
    }
}

/// VM operations shared by the list, the detail view and the display window, all logged in Activity.
@MainActor
enum VMActions {
    /// Before Save State and Stop: true when nothing writable would be unplugged, or the user
    /// agreed to eject the writable USB drives and disconnect USB devices (`VMUSBRules.saveConfirmation`).
    @MainActor
    static func confirmSave(_ vm: VMSummary) -> Bool {
        // A refused save (`VMUSBRules.saveProblem`) unplugs nothing: its error says why, no question first.
        guard VMUSBRules.saveProblem(vm) == nil, let question = VMUSBRules.saveConfirmation(vm) else { return true }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = question
        alert.informativeText = "Saving the state unplugs the virtual machine's USB drives and devices."
        alert.addButton(withTitle: vm.passthroughDevices.isEmpty ? "Eject and Save" : "Disconnect and Save")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    static func run(_ appState: AppState, _ title: String, _ body: () async throws -> String) async {
        await appState.performOperation(category: "Virtual Machines", title: title, refreshAfter: false, operation: body)
        // The VM service updates its own list; what Låda measures about the VMs follows here.
        await appState.refreshVMDiskUsage()
    }

    /// Installs macOS from a restore image file, or (`ipsw` nil) from the newest one Apple offers this Mac.
    static func installMacOS(appState: AppState, vm id: UUID, name: String, ipsw file: URL?) async {
        let service = appState.virtualMachines
        await run(appState, "Install macOS in \(name)") {
            let ipsw: URL
            if let file {
                ipsw = file
            } else {
                ipsw = try await service.downloadLatestRestoreImage(for: id)
            }
            try await service.installMacOS(id: id, ipsw: ipsw) { _ in }
            return "Installed macOS from \(ipsw.lastPathComponent) in “\(name)”."
        }
    }
}
