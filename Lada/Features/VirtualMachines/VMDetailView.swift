import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// One virtual machine: lifecycle controls, its settings, guest instructions and library actions.
struct VMDetailView: View {
    @ObservedObject var appState: AppState
    let vm: VMSummary
    /// This VM's tab, SSH shell and Files state (kept in `AppState.vmWorkspaces`).
    @ObservedObject var workspace: VMWorkspace
    /// Opens the Configure sheet (owned by the page, so the list's menu can open it too).
    var onConfigure: () -> Void = {}
    @Environment(\.openWindow) private var openWindow
    @State private var showDeleteConfirm = false
    @State private var duplicateID: UUID?
    @State private var takeSnapshotID: UUID?
    /// The Snapshot Manager, open with this node selected.
    @State private var managerSelection: ManagerRequest?

    struct ManagerRequest: Identifiable {
        let id = UUID()
        let selection: VMSnapshotTree.LayoutNode.Kind?
    }

    private var service: any VirtualMachineService { appState.virtualMachines }
    private var configureBlocked: String? { VMSettingsFormModel.configureBlockedReason(for: vm) }
    private var accent: Color { NordicTheme.accent(for: appState.preferences.accentThemeChoice) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                header
                if let reason = vm.damageReason {
                    damagedPanel(reason)
                } else if let config = vm.config {
                    controls(config)
                    if let note = vm.note { noteBanner(note) }
                    progressPanel
                    tabPicker
                }
            }
            .padding([.horizontal, .top], 16)
            .padding(.bottom, 10)
            if vm.damageReason == nil, let config = vm.config {
                tabContent(config)
            } else {
                Spacer(minLength: 0)
            }
        }
        // Numbers are read only while a VM page or VM Overview is on screen.
        .task { await appState.vmTelemetry.watch() }
        .accessibilityIdentifier(AccessibilityID.vmDetail)
        .confirmationDialog("Move “\(vm.name)” to the Trash?", isPresented: $showDeleteConfirm) {
            Button("Move to Trash", role: .destructive) {
                Task { await VMActions.run(appState, "Delete VM \(vm.name)") {
                    try await appState.deleteVirtualMachine(id: vm.id)
                    return "Moved “\(vm.name)” to the Trash."
                } }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(vm.pendingImageID == nil
                 ? "Its disk and saved state go with it. You can still restore the bundle from the Trash in Finder."
                 : "Its disk goes with it. The image download keeps going and the image stays in the library.")
        }
        .vmDuplicatePrompt(appState: appState, id: $duplicateID)
        .vmTakeSnapshotPrompt(appState: appState, id: $takeSnapshotID)
        .sheet(item: $managerSelection) { request in
            VMSnapshotManagerSheet(appState: appState, id: vm.id, initialSelection: request.selection,
                                   onClose: { managerSelection = nil })
        }
    }

    // MARK: Tabs

    private var tabPicker: some View {
        Picker("Section", selection: Binding(get: { workspace.tab }, set: { appState.vmWorkspaces.select($0, for: vm.id) })) {
            ForEach(VMWorkspace.Tab.allCases) { tab in Text(tab.rawValue).tag(tab) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .accessibilityIdentifier(AccessibilityID.vmTabPicker)
    }

    @ViewBuilder
    private func tabContent(_ config: VMConfig) -> some View {
        switch workspace.tab {
        case .overview:
            scrolling { VMOverviewTab(appState: appState, telemetry: appState.vmTelemetry, vm: vm, config: config, onConfigure: onConfigure) }
        case .terminal:
            VMTerminalTab(appState: appState, telemetry: appState.vmTelemetry, workspace: workspace, vm: vm, onConfigure: onConfigure)
        case .files:
            VMFilesTab(appState: appState, telemetry: appState.vmTelemetry, workspace: workspace, vm: vm, onConfigure: onConfigure)
        case .logs:
            VMLogsTab(workspace: workspace, vm: vm, config: config, onConfigure: onConfigure)
        case .settings:
            scrolling {
                settingsPanel(config)
                guestAccessPanel(config)
                guestPanel(config)
            }
        case .snapshots:
            scrolling {
                if !vm.needsInstall && vm.pendingImageID == nil {
                    VMSnapshotsSection(appState: appState, vm: vm, onTake: { takeSnapshotID = vm.id },
                                       onOpenManager: { managerSelection = ManagerRequest(selection: $0) })
                } else {
                    Text("Snapshots are available once the VM is installed.")
                        .font(.system(size: 12))
                        .foregroundStyle(NordicTheme.secondaryText)
                }
            }
        }
    }

    private func scrolling<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) { content() }
                .padding([.horizontal, .bottom], 16)
                .padding(.top, 4)
        }
    }

    /// How Låda reaches the guest over SSH (Configure → Guest Access changes it).
    private func guestAccessPanel(_ config: VMConfig) -> some View {
        let access = config.guestAccess
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                NordicSectionHeader("Guest Access", info: "Låda reaches the guest over SSH with its own key for the guest numbers, Terminal and Files. Quick Install sets this up; for a manual install, set the user and add Låda's public key to that user's ~/.ssh/authorized_keys.")
                Spacer()
                Button("Configure…", action: onConfigure)
                    .buttonStyle(.borderless)
                    .font(.system(size: 11.5))
                    .disabled(configureBlocked != nil)
                    .accessibilityIdentifier(AccessibilityID.vmGuestAccessConfigure)
            }
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                gridRow("User", access.map { $0.user.isEmpty ? "Not set" : $0.user } ?? "Not set")
                gridRow("Port", "\(access?.port ?? 22)")
                gridRow("Key", access?.authorizedKey != nil ? "Låda's key, added by Quick Install" : "Add Låda's public key in the guest")
                VMGuestStatusRow(telemetry: appState.vmTelemetry, vmID: vm.id)
            }
            .font(.system(size: 12))
        }
        .padding(14)
        .nordicSurface()
    }

    // MARK: Header and controls

    private var header: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous).fill(accent.opacity(0.16))
                LadaIcon(.virtualMachines, size: 20).foregroundStyle(accent)
            }
            .frame(width: 40, height: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(vm.name).font(.system(size: 16, weight: .semibold)).textSelection(.enabled)
                Text(VirtualMachinesView.subtitle(vm)).font(.system(size: 12)).foregroundStyle(NordicTheme.secondaryText)
            }
            Spacer()
            VirtualMachinesView.stateChips(vm)
        }
    }

    @ViewBuilder
    private func controls(_ config: VMConfig) -> some View {
        HStack(spacing: 8) {
            switch vm.state {
            case .waitingForImage, .downloading where vm.pendingImageID != nil:
                pendingControls
            case .stopped:
                if vm.needsInstall {
                    installMenu
                } else {
                    Button {
                        Task {
                            await VMActions.run(appState, "Start VM \(vm.name)") {
                                try await service.start(id: vm.id)
                                return vm.hasSavedState ? "Resumed “\(vm.name)”." : "Started “\(vm.name)”."
                            }
                            if service.virtualMachine(for: vm.id) != nil { openWindow(id: VMDisplayWindow.windowID, value: vm.id) }
                        }
                    } label: {
                        Label(vm.hasSavedState ? "Resume" : "Start", systemImage: "play.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(accent)
                    .accessibilityIdentifier(AccessibilityID.vmStartButton)
                }
            case .running, .paused:
                Button { openWindow(id: VMDisplayWindow.windowID, value: vm.id) } label: {
                    Label("Open Display", systemImage: "macwindow")
                }
                .buttonStyle(.borderedProminent)
                .tint(accent)
                .accessibilityIdentifier(AccessibilityID.vmOpenDisplay)
                VMPauseButton(appState: appState, vm: vm)
                VMStopMenu(appState: appState, vm: vm)
            default:
                ProgressView().controlSize(.small)
                Text(vm.state.displayName + "…").font(.system(size: 12)).foregroundStyle(NordicTheme.secondaryText)
                if vm.state == .stopping || vm.state == .starting || vm.state == .saving {
                    VMStopMenu(appState: appState, vm: vm)
                }
            }
            Spacer()
            Button(action: onConfigure) {
                Label("Configure…", systemImage: "slider.horizontal.3")
            }
            .disabled(configureBlocked != nil)
            .help(configureBlocked ?? (vm.canChangeSettings ? "Change CPUs, memory, network, sharing and options"
                                                            : "See the settings; stop the VM to change them"))
            .accessibilityIdentifier(AccessibilityID.vmConfigureButton)
            Menu {
                Button("Take Snapshot…") { takeSnapshotID = vm.id }
                    .disabled(VMSnapshotRules.takeProblem(vm) != nil)
                    .help(VMSnapshotRules.takeProblem(vm) ?? "Keep the current state so you can return to it")
                    .accessibilityIdentifier(AccessibilityID.vmMenuTakeSnapshot)
                Button("Snapshot Manager…") { managerSelection = ManagerRequest(selection: nil) }
                    .disabled(vm.config == nil || vm.needsInstall || vm.pendingImageID != nil)
                    .accessibilityIdentifier(AccessibilityID.vmMenuSnapshotManager)
                Divider()
                Button("Duplicate…") { duplicateID = vm.id }
                .disabled(VMDuplicate.blockedReason(for: vm) != nil)
                .help(VMDuplicate.blockedReason(for: vm) ?? "Copy this VM under a new name")
                .accessibilityIdentifier(AccessibilityID.vmDuplicate)
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([vm.bundleURL]) }
                    .accessibilityIdentifier(AccessibilityID.vmShowInFinder)
                Divider()
                Button("Move to Trash…", role: .destructive) { showDeleteConfirm = true }
                    .disabled(!vm.canDelete)
                    .accessibilityIdentifier(AccessibilityID.vmDelete)
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("More actions")
        }
        .controlSize(.regular)
    }

    // MARK: Waiting for an image

    private var pendingImageName: String {
        guard let id = vm.pendingImageID else { return "" }
        return appState.vmImages.catalog.first { $0.id == id }?.displayName ?? id
    }

    @ViewBuilder
    private var pendingControls: some View {
        if case .waitingForImage = vm.state {
            Button {
                Task { await appState.vmCreation.retry(id: vm.id) }
            } label: {
                Label("Retry", systemImage: "arrow.clockwise")
            }
            .buttonStyle(.borderedProminent)
            .tint(accent)
            .accessibilityIdentifier(AccessibilityID.vmRetryImage)
        } else if let catalogID = vm.pendingImageID {
            let others = VMCreationCoordinator.othersWaiting(on: catalogID, besides: vm.id, in: service.machines)
            Button(role: .destructive) {
                appState.vmImages.cancelDownload(catalogID: catalogID)
            } label: {
                Label(others == 0 ? "Cancel Download"
                      : "Cancel Download (also used by \(others) other VM\(others == 1 ? "" : "s"))",
                      systemImage: "xmark.circle")
            }
            .accessibilityIdentifier(AccessibilityID.vmCancelImageDownload)
        }
        Button(role: .destructive) { showDeleteConfirm = true } label: {
            Label("Delete", systemImage: "trash")
        }
        .accessibilityIdentifier(AccessibilityID.vmPendingDelete)
    }

    private var installMenu: some View {
        Menu {
            Button("Download the Latest macOS from Apple") { install(nil) }
            Button("Choose a Restore Image (.ipsw)…") {
                if let url = Self.pickFile(types: [UTType(filenameExtension: "ipsw") ?? .data], title: "Choose a macOS Restore Image") {
                    install(url)
                }
            }
        } label: {
            Label("Install macOS", systemImage: "arrow.down.circle")
        }
        .fixedSize()
        .accessibilityIdentifier(AccessibilityID.vmInstallMacOS)
    }

    private func install(_ ipsw: URL?) {
        Task { await VMActions.installMacOS(appState: appState, vm: vm.id, name: vm.name, ipsw: ipsw) }
    }

    // MARK: Panels

    private func noteBanner(_ note: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "info.circle").foregroundStyle(accent)
            Text(note).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .nordicChip()
    }

    @ViewBuilder
    private var progressPanel: some View {
        if case .waitingForImage(let reason) = vm.state {
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: "Waiting for \(pendingImageName)").font(.system(size: 12, weight: .semibold))
                Text(reason).font(.system(size: 12)).foregroundStyle(NordicTheme.secondaryText)
                Text("It installs or starts once the image is downloaded. Retry continues the download.")
                    .font(.system(size: 11)).foregroundStyle(NordicTheme.secondaryText)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .nordicSurface()
            .accessibilityIdentifier(AccessibilityID.vmPendingImage)
        } else if vm.state == .downloading, vm.pendingImageID != nil {
            progressRow("Downloading \(pendingImageName)", vm.progress ?? 0)
                .accessibilityIdentifier(AccessibilityID.vmPendingImage)
        } else if vm.state == .downloading {
            progressRow("Downloading macOS from Apple", vm.progress ?? 0)
        }
        if vm.state == .installing {
            progressRow("Installing macOS", vm.progress ?? 0)
        }
    }

    private func progressRow(_ title: String, _ value: Double) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: "\(title): \(Int((value * 100).rounded()))%").font(.system(size: 12, weight: .semibold))
            ProgressView(value: value).tint(accent)
        }
        .padding(12)
        .nordicSurface()
    }

    private func settingsPanel(_ config: VMConfig) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                NordicSectionHeader("Settings", info: "Stored in the VM's bundle (config.json). The Virtualization framework caps CPUs and memory at what this Mac allows. Configure… changes them while the VM is stopped.")
                Spacer()
                Button("Configure…", action: onConfigure)
                    .buttonStyle(.borderless)
                    .font(.system(size: 11.5))
                    .disabled(configureBlocked != nil)
                    .help(configureBlocked ?? "Change this VM's settings")
                    .accessibilityIdentifier(AccessibilityID.vmConfigureSettingsButton)
            }
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                gridRow("Kind", config.kind.displayName)
                gridRow("CPUs", "\(config.cpus) vCPU")
                gridRow("Memory", HostCapabilities.gigabytes(UInt64(config.memoryMB) * 1_048_576))
                gridRow("Disk", VMSettingsSummary.disk(config))
                gridRow("Display", VMSettingsSummary.display(config))
                gridRow("Network", VMSettingsSummary.network(config, networks: appState.vmNetworks.networks))
                if config.network != .none {
                    gridRow("MAC address", config.macAddress ?? "Automatic")
                }
                gridRow("Audio", VMSettingsSummary.audio(config))
                gridRow("Startup", VMSettingsSummary.startup(config, startAfterCreate: nil))
                gridRow("Advanced", VMSettingsSummary.advanced(config))
                if config.kind == .linux {
                    gridRow("Rosetta", config.rosetta ? "On" : "Off")
                    gridRow("Clipboard", config.clipboard ? "Shared (needs spice-vdagent in the guest)" : "Not shared")
                }
                gridRow("Bundle", vm.bundleURL.path)
            }
            .font(.system(size: 12))
            if config.kind == .linux {
                Divider()
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Installer").font(.system(size: 12, weight: .semibold))
                        Text(config.installerPath ?? "Detached")
                            .font(NordicTheme.monoFontSmall)
                            .foregroundStyle(NordicTheme.secondaryText)
                            .textSelection(.enabled)
                        if config.quickInstallSeed {
                            Text("Quick Install volume attached. Låda removes it when the installer reports that it finished, or click Finish Installation once Linux is installed.")
                                .font(.system(size: 11))
                                .foregroundStyle(NordicTheme.secondaryText)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Spacer()
                    if config.quickInstallSeed, vm.state == .stopped, !vm.hasSavedState,
                       vm.note?.contains(VMQuickInstallNote.stoppedEarly) == true {
                        Button("Start Installer Again") {
                            Task {
                                await VMActions.run(appState, "Start installer of \(vm.name)") {
                                    try await service.start(id: vm.id)
                                    return "Started the installer of “\(vm.name)” again."
                                }
                                if service.virtualMachine(for: vm.id) != nil { openWindow(id: VMDisplayWindow.windowID, value: vm.id) }
                            }
                        }
                        .help("Boot the installer with the Quick Install volume again.")
                        .accessibilityIdentifier(AccessibilityID.vmStartInstallerAgain)
                    }
                    if config.installerPath != nil {
                        Button(config.quickInstallSeed ? "Finish Installation" : "Detach Installer") {
                            let quick = config.quickInstallSeed
                            Task { await VMActions.run(appState, quick ? "Finish installation of \(vm.name)" : "Detach installer from \(vm.name)") {
                                try await service.detachInstaller(id: vm.id)
                                return quick
                                    ? "Detached the installer from “\(vm.name)” and deleted its Quick Install volume."
                                    : "Detached the installer from “\(vm.name)”."
                            } }
                        }
                        .disabled(vm.state != .stopped || vm.hasSavedState)
                        .help(vm.state != .stopped ? "Shut the VM down first."
                              : (vm.hasSavedState ? "Its saved state needs the installer. Start it and shut it down first." : "Boot from the disk from now on."))
                        .accessibilityIdentifier(AccessibilityID.vmDetachInstaller)
                    }
                }
            }
            if !config.shares.isEmpty {
                Divider()
                Text("Shared folders").font(.system(size: 12, weight: .semibold))
                ForEach(Array(config.shares.enumerated()), id: \.offset) { _, share in
                    HStack {
                        LadaIcon(.hostFolder, size: 13).foregroundStyle(NordicTheme.secondaryText)
                        Text(share.path).font(NordicTheme.monoFontSmall).textSelection(.enabled)
                        Spacer()
                        Text(share.readOnly ? "Read-only" : "Read-write").font(.system(size: 11)).foregroundStyle(NordicTheme.secondaryText)
                    }
                }
            }
        }
        .padding(14)
        .nordicSurface()
    }

    @ViewBuilder
    private func guestPanel(_ config: VMConfig) -> some View {
        switch config.kind {
        case .linux:
            let lines = VMGuestCommands.linux(for: config)
            if !lines.isEmpty {
                let text = lines.joined(separator: "\n")
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        NordicSectionHeader("In the guest", info: "Run these in the Linux guest's terminal to mount the shared folders (tag “lada”) and register Rosetta (tag “rosetta”). Add them to /etc/fstab to keep them across reboots.")
                        Spacer()
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(text, forType: .string)
                        } label: {
                            Label("Copy", systemImage: "doc.on.doc").font(.system(size: 11))
                        }
                        .buttonStyle(.borderless)
                        .accessibilityIdentifier(AccessibilityID.vmCopyGuestCommands)
                    }
                    Text(text)
                        .font(NordicTheme.monoFontSmall)
                        .textSelection(.enabled)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .nordicChip()
                }
                .padding(14)
                .nordicSurface()
            }
        case .macOS:
            if !config.shares.isEmpty {
                Text("Shared folders appear in the guest under /Volumes/My Shared Files (macOS 13 or later guests).")
                    .font(.system(size: 12))
                    .foregroundStyle(NordicTheme.secondaryText)
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .nordicSurface()
            }
        }
    }

    private func damagedPanel(_ reason: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("This virtual machine is damaged", systemImage: "exclamationmark.triangle.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(NordicTheme.statusRed)
            Text(reason).font(.system(size: 12))
            Text(vm.bundleURL.path).font(NordicTheme.monoFontSmall).foregroundStyle(NordicTheme.secondaryText).textSelection(.enabled)
            HStack {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([vm.bundleURL]) }
                    .accessibilityIdentifier(AccessibilityID.vmShowInFinder)
                Button("Move to Trash…", role: .destructive) { showDeleteConfirm = true }
                    .accessibilityIdentifier(AccessibilityID.vmDelete)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .nordicSurface()
    }

    private func gridRow(_ label: String, _ value: String) -> some View {
        Self.gridRow(label, value)
    }

    static func gridRow(_ label: String, _ value: String) -> some View {
        GridRow {
            Text(label).foregroundStyle(NordicTheme.secondaryText)
            Text(value).font(NordicTheme.monoFontSmall).textSelection(.enabled)
        }
    }

    static func pickFile(types: [UTType], title: String, directories: Bool = false) -> URL? {
        let panel = NSOpenPanel()
        panel.title = title
        panel.canChooseFiles = !directories
        panel.canChooseDirectories = directories
        panel.allowsMultipleSelection = false
        if !directories { panel.allowedContentTypes = types }
        return panel.runModal() == .OK ? panel.url : nil
    }
}

/// Pause / Resume, shared by the detail view and the display window.
struct VMPauseButton: View {
    @ObservedObject var appState: AppState
    let vm: VMSummary

    var body: some View {
        let paused = vm.state == .paused
        Button {
            Task {
                await VMActions.run(appState, "\(paused ? "Resume" : "Pause") VM \(vm.name)") {
                    if paused { try await appState.virtualMachines.resume(id: vm.id) } else { try await appState.virtualMachines.pause(id: vm.id) }
                    return paused ? "Resumed “\(vm.name)”." : "Paused “\(vm.name)”."
                }
            }
        } label: {
            Label(paused ? "Resume" : "Pause", systemImage: paused ? "play.fill" : "pause.fill")
        }
        .accessibilityIdentifier(AccessibilityID.vmPauseButton)
    }
}

/// Save State / Shut Down / Force Stop.
struct VMStopMenu: View {
    @ObservedObject var appState: AppState
    let vm: VMSummary

    var body: some View {
        let service = appState.virtualMachines
        Menu {
            Button("Save State and Stop") {
                guard VMActions.confirmSave(service.machine(vm.id) ?? vm) else { return }
                let current = service.machine(vm.id) ?? vm
                let hadDrives = !current.usbDrives.isEmpty
                let hadDevices = !current.passthroughDevices.isEmpty
                Task { await VMActions.run(appState, "Save VM \(vm.name)") {
                    try await service.saveAndStop(id: vm.id)
                    return "Saved the state of “\(vm.name)”; Start resumes it." + (hadDrives ? " Its USB drives were ejected first." : "")
                        + (hadDevices ? " Its USB devices were disconnected first." : "")
                } }
            }
            .disabled(!(vm.state == .running || vm.state == .paused))
            Button("Shut Down") {
                Task { await VMActions.run(appState, "Shut down VM \(vm.name)") {
                    try await service.stop(id: vm.id)
                    return "Asked “\(vm.name)” to shut down."
                } }
            }
            .disabled(!(vm.state == .running || vm.state == .paused))
            Divider()
            Button("Force Stop", role: .destructive) {
                Task { await VMActions.run(appState, "Force stop VM \(vm.name)") {
                    try await service.forceStop(id: vm.id)
                    return "Force-stopped “\(vm.name)”."
                } }
            }
        } label: {
            Label("Stop", systemImage: "stop.fill")
        }
        .fixedSize()
        .help("Save the state, ask the guest to shut down, or force it off")
        .accessibilityIdentifier(AccessibilityID.vmStopMenu)
    }
}

/// The Guest Access panel's Status row: observes the telemetry, so it changes with the connection.
private struct VMGuestStatusRow: View {
    @ObservedObject var telemetry: VMTelemetry
    let vmID: UUID

    var body: some View {
        VMDetailView.gridRow("Status", telemetry.guestState(for: vmID).title)
    }
}
