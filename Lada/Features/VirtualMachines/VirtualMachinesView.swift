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

    public init(appState: AppState) {
        self.appState = appState
    }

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
                            VStack(spacing: 4) {
                                ForEach(machines) { vm in row(vm) }
                            }
                            .accessibilityIdentifier(AccessibilityID.vmList)
                        }
                    }
                    .padding(14)
                }
            }
            .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)

            if let id = appState.selectedVirtualMachineID, let vm = machines.first(where: { $0.id == id }) {
                VMDetailView(appState: appState, vm: vm, onConfigure: { configureID = vm.id })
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
        .onChange(of: machines.map(\.id)) { _, _ in selectFirstIfNeeded() }
        .sheet(isPresented: $showCreateSheet) {
            CreateVMSheet(appState: appState, model: createModel, onCancel: { showCreateSheet = false }) { config, image, start in
                showCreateSheet = false
                create(config, image: image, startAfterCreate: start)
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
            appState.selectedVirtualMachineID = machines.first?.id
        }
    }

    private func headerBar(count: Int) -> some View {
        HStack(spacing: 12) {
            Text(verbatim: "Virtual Machines (\(count))")
                .font(NordicTheme.subtitleFont)
                .foregroundStyle(NordicTheme.primaryText)
            Spacer()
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
        .contextMenu {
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
    private func create(_ config: VMConfig, image: VMImageChoice, startAfterCreate: Bool) {
        appState.selectedVirtualMachineID = config.id
        Task {
            await VMActions.run(appState, "Create VM \(config.name)") {
                try await appState.vmCreation.create(config, image: image, startAfterCreate: startAfterCreate)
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
