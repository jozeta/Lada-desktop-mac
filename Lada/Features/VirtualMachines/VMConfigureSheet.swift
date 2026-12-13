import SwiftUI

/// Configure…: an existing VM's settings in the wizard's sections (Resources, Network, Sharing,
/// Options), with Save. Stopped VMs can change everything but the disk; a saved state allows only
/// the name and Start when Låda opens; a running VM shows its settings read-only. The rules live in
/// `VMSettingsFormModel`; the engine's `updateConfig` checks them again.
struct VMConfigureSheet: View {
    @ObservedObject var appState: AppState
    let vm: VMSummary
    let onClose: () -> Void

    @State private var form: VMSettingsFormModel
    @State private var macAddressesInUse: [String: String] = [:]
    @State private var automaticMAC: String?
    @State private var showNewNetwork = false
    @State private var saving = false
    @State private var failure: String?

    init(appState: AppState, vm: VMSummary, config: VMConfig, onClose: @escaping () -> Void) {
        self.appState = appState
        self.vm = vm
        self.onClose = onClose
        _form = State(initialValue: VMSettingsFormModel(config: config))
    }

    private var service: any VirtualMachineService { appState.virtualMachines }
    private var caps: HostCapabilities? { appState.hostCapabilities }
    /// The live state: the VM may start or stop while the sheet is open.
    private var access: VMSettingsFormModel.Access {
        VMSettingsFormModel.access(for: service.machine(vm.id) ?? vm)
    }
    private var existingNames: Set<String> { Set(service.machines.filter { $0.id != vm.id }.map(\.name)) }

    private var env: VMFormEnvironment {
        VMFormEnvironment.current(appState, excluding: vm.id, macAddresses: macAddressesInUse)
    }

    private var problem: String? {
        if let failure { return failure }
        guard access != .readOnly, form.hasChanges else { return nil }
        return form.problem(access: access, caps: caps, existingNames: existingNames, env: env)
    }

    private var canSave: Bool { access != .readOnly && form.hasChanges }

    var body: some View {
        NordicSheet(
            icon: .virtualMachines,
            title: "Configure “\(vm.name)”",
            subtitle: "\(form.kind.displayName) · stored in the VM's bundle (config.json)",
            primaryTitle: canSave ? "Save" : "Done",
            problem: problem,
            progress: saving ? "Saving…" : nil,
            primaryID: AccessibilityID.vmConfigureSave,
            width: 680,
            minHeight: 560,
            idealHeight: 720,
            onCancel: onClose,
            onPrimary: primary
        ) {
            if let note = access.note {
                HStack(spacing: 8) {
                    Image(systemName: access == .readOnly ? "lock" : "info.circle").foregroundStyle(NordicTheme.statusAmber)
                    Text(note).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .nordicChip()
                .accessibilityIdentifier(AccessibilityID.vmConfigureNote)
            }
            NordicFormSection(title: "General") {
                NordicFormField(title: "Name", hint: "Shown in Låda only; the guest picks its own host name.") {
                    TextField("Name", text: $form.name)
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 320)
                        .disabled(!access.allows(.name))
                        .accessibilityIdentifier(AccessibilityID.vmSettingsName)
                }
            }
            NordicFormSection(title: "Resources") { resources }
            NordicFormSection(title: "Network") {
                VMNetworkFields(options: $form.options, kind: form.kind, env: env, isEditable: access.allows(.hardware),
                                automaticMAC: automaticMAC, onNewNetwork: { showNewNetwork = true })
            }
            NordicFormSection(title: "Sharing") {
                VMSharingFields(kind: form.kind, shares: $form.shares, rosetta: $form.rosetta, clipboard: $form.clipboard,
                                rosettaDetail: caps?.feature("rosetta")?.detail ?? "Run x86-64 programs in the guest.",
                                sharesHint: form.kind == .macOS
                                    ? "They appear in the guest under /Volumes/My Shared Files."
                                    : "Mount them in the guest with the commands on the VM's page (tag “lada”).")
                    .disabled(!access.allows(.hardware))
            }
            VMOptionsFields(options: $form.options, kind: form.kind, env: env,
                            canEditHardware: access.allows(.hardware), canEditStartAtLaunch: access.allows(.startAtLaunch),
                            showsAttachInstaller: form.kind == .linux && form.original.installerPath != nil,
                            canChooseDiskAllocation: false, consoleLogURL: VMBundle(url: vm.bundleURL).consoleLogURL)
        }
        .onAppear {
            appState.refreshHostCapabilities()
            macAddressesInUse = service.macAddressesInUse(excluding: vm.id)
            automaticMAC = service.macAddresses()[vm.id]
        }
        .onChange(of: form) { _, _ in failure = nil }
        .sheet(isPresented: $showNewNetwork) {
            VMNetworkEditorSheet(appState: appState) { network in
                showNewNetwork = false
                if let network { form.options.privateNetworkID = network.id }
            }
        }
        .accessibilityIdentifier(AccessibilityID.vmConfigureSheet)
    }

    @ViewBuilder
    private var resources: some View {
        let maxCPUs = VMWizardModel.maxCPUs(caps)
        let maxMemory = VMWizardModel.maxMemoryGB(caps)
        let minMemory = form.kind == .macOS ? 2 : 1
        HStack(alignment: .top, spacing: NordicTheme.Spacing.xl) {
            NordicFormField(title: "CPUs", hint: "Up to \(maxCPUs).") {
                Stepper(value: $form.cpus, in: 1...max(maxCPUs, form.cpus)) { Text(verbatim: "\(form.cpus) vCPU").monospacedDigit() }
                    .accessibilityIdentifier(AccessibilityID.vmCreateCPUs)
            }
            NordicFormField(title: "Memory", hint: "Up to \(maxMemory) GB.") {
                Stepper(value: $form.memoryGB, in: minMemory...max(minMemory, maxMemory, form.memoryGB)) {
                    Text(HostCapabilities.gigabytes(UInt64(form.memoryMB) * 1_048_576)).monospacedDigit()
                }
                .accessibilityIdentifier(AccessibilityID.vmCreateMemory)
            }
            NordicFormField(title: "Disk", hint: "Can't change after creating.") {
                Text(VMSettingsSummary.disk(form.original)).font(.system(size: 12))
            }
        }
        .disabled(!access.allows(.hardware))
    }

    private func primary() {
        guard canSave else { return onClose() }
        let config = form.config()
        let name = form.original.name
        saving = true
        Task {
            defer { saving = false }
            do {
                try await service.updateConfig(config)
                appState.recordActivity(category: "Virtual Machines", title: "Configure VM \(config.name)",
                                        detail: "Saved the settings of “\(config.name)”.")
                onClose()
            } catch {
                failure = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                appState.recordActivity(category: "Virtual Machines", title: "Configure VM \(name)",
                                        detail: failure ?? "", outcome: .failure)
            }
        }
    }
}

/// Presents the Configure sheet for the VM whose id is set (VM page, VM Overview, VM list).
struct VMConfigureSheetModifier: ViewModifier {
    @ObservedObject var appState: AppState
    @Binding var id: UUID?

    func body(content: Content) -> some View {
        content.sheet(item: Binding(get: { id.map(ConfigureTarget.init) }, set: { id = $0?.id })) { target in
            if VMSettingsFormModel.configureBlockedReason(for: appState.virtualMachines.machine(target.id)) == nil,
               let vm = appState.virtualMachines.machine(target.id), let config = vm.config {
                VMConfigureSheet(appState: appState, vm: vm, config: config) { id = nil }
            } else {
                // Gone or unreadable (also when it disappears while the sheet is open): close, never
                // leave an empty sheet that can't be dismissed.
                Color.clear.frame(width: 1, height: 1).onAppear { id = nil }
            }
        }
    }

    private struct ConfigureTarget: Identifiable {
        let id: UUID
    }
}

extension View {
    func vmConfigureSheet(appState: AppState, id: Binding<UUID?>) -> some View {
        modifier(VMConfigureSheetModifier(appState: appState, id: id))
    }
}
