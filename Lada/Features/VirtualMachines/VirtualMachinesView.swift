import SwiftUI

/// Linux and macOS virtual machines on Apple's Virtualization framework.
public struct VirtualMachinesView: View {
    @ObservedObject var appState: AppState
    @State private var showCreateSheet = false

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
                VMDetailView(appState: appState, vm: vm)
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
        }
        .onChange(of: machines.map(\.id)) { _, _ in selectFirstIfNeeded() }
        .sheet(isPresented: $showCreateSheet) {
            CreateVMSheet(appState: appState, onCancel: { showCreateSheet = false }) { config, source in
                showCreateSheet = false
                create(config, source: source)
            }
        }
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
                if vm.needsInstall && !vm.state.isActive { NordicStatusBadge(label: "Needs install", tone: .warning) }
                if vm.hasSavedState && vm.state == .stopped { NordicStatusBadge(label: "Saved", tone: .accent, showDot: false) }
                NordicStatusBadge(label: stateLabel(vm), tone: tone(vm.state))
            }
        }
    }

    static func stateLabel(_ vm: VMSummary) -> String {
        if let p = vm.progress, vm.state == .installing || vm.state == .downloading {
            return "\(vm.state.displayName) \(Int((p * 100).rounded()))%"
        }
        return vm.state.displayName
    }

    static func tone(_ state: VMState) -> OperationalBadgeTone {
        switch state {
        case .running: return .positive
        case .paused, .saving, .stopping, .starting: return .warning
        case .installing, .downloading: return .accent
        case .stopped: return .neutral
        }
    }

    private func create(_ config: VMConfig, source: MacOSRestoreSource?) {
        Task {
            await appState.performOperation(category: "Virtual Machines", title: "Create VM \(config.name)", refreshAfter: false) {
                try await service.create(config)
                return "Created \(config.kind.displayName) virtual machine “\(config.name)”."
            }
            guard service.machine(config.id) != nil else { return }
            appState.selectedVirtualMachineID = config.id
            if config.kind == .macOS, let source {
                await VMActions.installMacOS(appState: appState, vm: config.id, name: config.name, source: source)
            }
        }
    }
}

/// Where a macOS installation comes from.
enum MacOSRestoreSource: Equatable {
    case latestFromApple
    case file(URL)
}

/// VM operations shared by the list, the detail view and the display window, all logged in Activity.
@MainActor
enum VMActions {
    static func run(_ appState: AppState, _ title: String, _ body: () async throws -> String) async {
        await appState.performOperation(category: "Virtual Machines", title: title, refreshAfter: false, operation: body)
    }

    static func installMacOS(appState: AppState, vm id: UUID, name: String, source: MacOSRestoreSource) async {
        let service = appState.virtualMachines
        await run(appState, "Install macOS in \(name)") {
            let ipsw: URL
            switch source {
            case .file(let url):
                ipsw = url
            case .latestFromApple:
                appState.restoreImageDownloads[id] = 0
                defer { appState.restoreImageDownloads[id] = nil }
                ipsw = try await service.downloadLatestRestoreImage { fraction in
                    appState.restoreImageDownloads[id] = fraction
                }
            }
            try await service.installMacOS(id: id, ipsw: ipsw) { _ in }
            return "Installed macOS from \(ipsw.lastPathComponent) in “\(name)”."
        }
    }
}
