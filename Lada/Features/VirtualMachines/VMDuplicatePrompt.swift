import SwiftUI

/// Duplicating a VM, shared by the VM page's menu, the VM list's context menu and the VM Overview.
@MainActor
enum VMDuplicate {
    /// Why the VM can't be duplicated now, in plain words; nil when it can.
    static func blockedReason(for vm: VMSummary?) -> String? {
        guard let vm else { return "That virtual machine no longer exists." }
        guard vm.config != nil else { return "Its settings (config.json) can't be read, so it can't be copied." }
        // Its files may be a mix of two states: a copy would start from them without the marker.
        if let problem = VMSnapshotRules.interruptedRevertProblem(vm) { return problem }
        guard vm.state == .stopped else { return "Shut down \(vm.name) to duplicate it." }
        return nil
    }

    /// "<name> copy", numbered when that name is taken.
    static func suggestedName(for name: String, existingNames: [String]) -> String {
        // Case is ignored, like the name check.
        let taken = Set(existingNames.map { $0.lowercased() })
        let base = "\(name) copy"
        guard taken.contains(base.lowercased()) else { return base }
        var number = 2
        while taken.contains("\(base) \(number)".lowercased()) { number += 1 }
        return "\(base) \(number)"
    }

    /// Duplicates the VM (logged in Activity) and selects the copy.
    static func run(appState: AppState, id: UUID, name: String) async {
        let service = appState.virtualMachines
        let original = service.machine(id)?.name ?? "VM"
        await VMActions.run(appState, "Duplicate VM \(original)") {
            let copy = try await appState.duplicateVirtualMachine(id: id, newName: name)
            appState.selectedVirtualMachineID = copy
            return "Duplicated “\(original)” as “\(name)”."
        }
    }
}

/// Asks for the copy's name for the VM whose id is set, then duplicates it.
struct VMDuplicatePromptModifier: ViewModifier {
    @ObservedObject var appState: AppState
    @Binding var id: UUID?
    @State private var name = ""
    /// Kept while the alert closes, so its title doesn't fall back to a placeholder.
    @State private var vmName = ""

    func body(content: Content) -> some View {
        content
            .alert("Duplicate “\(vmName)”", isPresented: Binding(get: { id != nil }, set: { if !$0 { id = nil } })) {
                TextField("Name", text: $name)
                    .accessibilityIdentifier(AccessibilityID.vmDuplicateName)
                Button("Duplicate") {
                    guard let target = id else { return }
                    let chosen = name
                    id = nil
                    Task { await VMDuplicate.run(appState: appState, id: target, name: chosen) }
                }
                Button("Cancel", role: .cancel) { id = nil }
            } message: {
                Text("The copy shares unchanged disk blocks with the original (an APFS clone), so it takes almost no space at first.")
            }
            .onChange(of: id) { _, newID in
                guard let newID, let vm = appState.virtualMachines.machine(newID) else { return }
                vmName = vm.name
                name = VMDuplicate.suggestedName(for: vm.name, existingNames: appState.virtualMachines.machines.map(\.name))
            }
    }
}

extension View {
    func vmDuplicatePrompt(appState: AppState, id: Binding<UUID?>) -> some View {
        modifier(VMDuplicatePromptModifier(appState: appState, id: id))
    }
}
