import SwiftUI
@preconcurrency import Virtualization

/// The window that shows a running VM's display (`WindowGroup(id: "vm-display", for: UUID.self)`).
struct VMDisplayWindow: View {
    static let windowID = "vm-display"

    @ObservedObject var appState: AppState
    let id: UUID
    @State private var takeSnapshotID: UUID?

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
        .toolbar {
            if let vm, vm.state == .running || vm.state == .paused {
                ToolbarItemGroup {
                    Button { takeSnapshotID = vm.id } label: { Label("Take Snapshot", systemImage: "camera") }
                        .disabled(VMSnapshotRules.takeProblem(vm) != nil)
                        .help(VMSnapshotRules.takeProblem(vm) ?? "Take a snapshot (keeps the memory too)")
                        .accessibilityIdentifier(AccessibilityID.vmDisplayTakeSnapshot)
                    VMPauseButton(appState: appState, vm: vm)
                    VMStopMenu(appState: appState, vm: vm)
                }
            }
        }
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
