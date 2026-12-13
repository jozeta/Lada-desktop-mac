import SwiftUI
@preconcurrency import Virtualization

/// The window that shows a running VM's display (`WindowGroup(id: "vm-display", for: UUID.self)`).
struct VMDisplayWindow: View {
    static let windowID = "vm-display"

    @ObservedObject var appState: AppState
    let id: UUID
    @State private var takeSnapshotID: UUID?
    @State private var configureID: UUID?

    var body: some View {
        let service = appState.virtualMachines
        let vm = service.machine(id)
        Group {
            if let vm, vm.state == .running || vm.state == .paused || vm.state == .stopping,
               let machine = service.virtualMachine(for: id) {
                VMDisplayView(virtualMachine: machine)
                    .accessibilityIdentifier(AccessibilityID.vmDisplay)
                    .overlay {
                        if vm.state == .paused {
                            Label("Paused", systemImage: "pause.circle")
                                .font(.system(size: 14, weight: .semibold))
                                .padding(12)
                                .nordicChip()
                        }
                    }
            } else {
                NordicEmptyState(
                    icon: .virtualMachines,
                    title: vm.map { "\($0.name) isn't running" } ?? "Virtual machine not found",
                    description: vm == nil
                        ? "It may have been deleted."
                        : "Start it from the Virtual Machines section; its display appears here.",
                    primaryActionTitle: vm?.state == .stopped && vm?.needsInstall == false && vm?.isDamaged == false ? "Start" : nil,
                    onPrimaryAction: {
                        guard let vm else { return }
                        let resuming = vm.hasSavedState
                        Task { await VMActions.run(appState, "Start VM \(vm.name)") {
                            try await service.start(id: id)
                            return resuming ? "Resumed “\(vm.name)”." : "Started “\(vm.name)”."
                        } }
                    }
                )
                .nordicPageBackground()
            }
        }
        .frame(minWidth: 640, minHeight: 400)
        .navigationTitle(vm?.name ?? "Virtual Machine")
        .vmTakeSnapshotPrompt(appState: appState, id: $takeSnapshotID)
        .vmConfigureSheet(appState: appState, id: $configureID)
        .toolbar {
            if let vm {
                ToolbarItemGroup {
                    VMDisplayToolbarItems(appState: appState, vm: vm,
                                          onConfigure: { configureID = vm.id },
                                          onTakeSnapshot: { takeSnapshotID = vm.id })
                }
            }
        }
    }
}

/// The display window's toolbar (compact: `.unifiedCompact` window style, small controls):
/// Configure…, Take Snapshot and USB, then Pause/Resume and the stop menu while the VM runs.
struct VMDisplayToolbarItems: View {
    @ObservedObject var appState: AppState
    let vm: VMSummary
    let onConfigure: () -> Void
    let onTakeSnapshot: () -> Void

    var body: some View {
        let active = vm.state == .running || vm.state == .paused
        Group {
            Button(action: onConfigure) { Label("Configure…", systemImage: "slider.horizontal.3") }
                .disabled(vm.config == nil)
                .help(active ? "Settings (read-only while it runs)" : "Settings")
                .accessibilityIdentifier(AccessibilityID.vmDisplayConfigure)
            if active {
                Button(action: onTakeSnapshot) { Label("Take Snapshot", systemImage: "camera") }
                    .disabled(VMSnapshotRules.takeProblem(vm) != nil)
                    .help(VMSnapshotRules.takeProblem(vm) ?? "Take a snapshot (keeps the memory too)")
                    .accessibilityIdentifier(AccessibilityID.vmDisplayTakeSnapshot)
                VMUSBMenu(appState: appState, vm: vm)
                VMPauseButton(appState: appState, vm: vm)
                VMStopMenu(appState: appState, vm: vm)
            }
        }
        .controlSize(.small)
    }
}

/// `VZVirtualMachineView` in SwiftUI. It takes the keyboard (including system shortcuts such as
/// ⌘Tab) while focused and resizes the guest display with the window when the guest supports it.
struct VMDisplayView: NSViewRepresentable {
    let virtualMachine: VZVirtualMachine

    func makeNSView(context: Context) -> VZVirtualMachineView {
        let view = VZVirtualMachineView()
        view.capturesSystemKeys = true
        view.automaticallyReconfiguresDisplay = true
        view.virtualMachine = virtualMachine
        return view
    }

    func updateNSView(_ view: VZVirtualMachineView, context: Context) {
        if view.virtualMachine !== virtualMachine {
            view.virtualMachine = virtualMachine
        }
    }
}
