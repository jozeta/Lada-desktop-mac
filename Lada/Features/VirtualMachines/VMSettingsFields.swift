import AppKit
import SwiftUI

/// The Network fields of the New Virtual Machine wizard and the VM Settings tab: NAT, a private VM
/// network or none, and the MAC address. Problems from `VMOptionsForm` appear under their field.
struct VMNetworkFields: View {
    @Binding var options: VMOptionsForm
    let kind: VMKind
    let env: VMFormEnvironment
    var isEditable = true
    /// The automatic MAC address the VM already has (Settings tab), shown instead of "generated".
    var automaticMAC: String?
    let onNewNetwork: () -> Void

    private var modes: [VMOptionsForm.NetworkMode] {
        // Hidden private networks stay listed while the VM is set to one, so it can be switched away.
        if case .hidden = env.privateNetworkAvailability, options.networkMode != .privateNetwork {
            return [.nat, .none]
        }
        return VMOptionsForm.NetworkMode.allCases
    }

    var body: some View {
        NordicFormField(title: "Network", hint: modeHint) {
            Picker("Network", selection: $options.networkMode) {
                ForEach(modes) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .disabled(!isEditable)
            .accessibilityIdentifier(AccessibilityID.vmFormNetworkMode)
            if case .disabled(let reason) = env.privateNetworkAvailability, options.networkMode != .privateNetwork {
                VMFieldNote(text: "Private VM network: \(reason)", tone: .info)
            } else if case .hidden(let reason) = env.privateNetworkAvailability, options.networkMode != .privateNetwork {
                VMFieldNote(text: reason, tone: .info)
            }
        }
        if options.networkMode == .privateNetwork {
            privateNetworkField
        }
        macField
    }

    private var modeHint: String {
        switch options.networkMode {
        case .nat: return "Apple's shared NAT: the guest reaches the internet and the Mac; nothing outside reaches the guest."
        case .privateNetwork: return "VMs on the same private network reach each other and the Mac."
        case .none: return "No network device at all: the guest is offline."
        }
    }

    @ViewBuilder
    private var privateNetworkField: some View {
        let disabled = env.privateNetworkAvailability != .available
        NordicFormField(title: "VM network", hint: networkHint) {
            HStack(spacing: 8) {
                if env.networks.isEmpty {
                    Text("No VM networks yet.").font(.system(size: 12)).foregroundStyle(NordicTheme.secondaryText)
                } else {
                    Picker("VM network", selection: $options.privateNetworkID) {
                        Text("Choose…").tag(UUID?.none)
                        ForEach(env.networks) { network in
                            Text(verbatim: "\(network.name) · \(network.subnet)").tag(UUID?.some(network.id))
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                    .accessibilityIdentifier(AccessibilityID.vmFormPrivateNetwork)
                }
                Button("New VM Network…", action: onNewNetwork)
                    .accessibilityIdentifier(AccessibilityID.vmFormNewNetwork)
            }
            .disabled(!isEditable || disabled)
            if let problem = options.problem(for: .network, kind: kind, env: env) {
                VMFieldNote(text: problem, tone: .problem)
            }
        }
    }

    private var networkHint: String {
        guard let id = options.privateNetworkID, let network = env.networks.first(where: { $0.id == id }) else {
            return "Låda creates the network when the first VM on it starts."
        }
        return network.internetAccess
            ? "\(network.subnet), with internet access (shared through this Mac)."
            : "\(network.subnet), host-only: VMs on it and this Mac, no internet."
    }

    @ViewBuilder
    private var macField: some View {
        NordicFormField(title: "MAC address", hint: options.customMAC
                        ? "Locally administered addresses (second hex digit 2, 6, a or e) can't clash with real hardware."
                        : (automaticMAC.map { "Currently \($0)." } ?? "Generated once and kept with the VM.")) {
            Picker("MAC address", selection: $options.customMAC) {
                Text("Automatic").tag(false)
                Text("Custom").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .disabled(!isEditable || options.networkMode == .none)
            .accessibilityIdentifier(AccessibilityID.vmFormMACMode)
            if options.customMAC {
                TextField("02:1a:2b:3c:4d:5e", text: $options.macAddress)
                    .textFieldStyle(.roundedBorder)
                    .font(NordicTheme.monoFontSmall)
                    .frame(maxWidth: 220)
                    .disabled(!isEditable || options.networkMode == .none)
                    .accessibilityIdentifier(AccessibilityID.vmFormMACAddress)
                if let problem = options.problem(for: .macAddress, kind: kind, env: env) {
                    VMFieldNote(text: problem, tone: .problem)
                }
            }
        }
    }
}

/// The Options fields: display, audio, startup and advanced. `startAfterCreate` is the wizard's;
/// `canEditStartAtLaunch` and `canEditHardware` follow the VM's state in the Settings tab.
struct VMOptionsFields: View {
    @Binding var options: VMOptionsForm
    let kind: VMKind
    let env: VMFormEnvironment
    var canEditHardware = true
    var canEditStartAtLaunch = true
    /// The wizard's Start after creating (nil in the Settings tab).
    var startAfterCreate: Binding<Bool>?
    /// The Settings tab of a Linux VM that still has its installer.
    var showsAttachInstaller = false
    /// The wizard chooses the disk allocation; afterwards it is shown, not changed.
    var canChooseDiskAllocation = true
    /// The Settings tab: the console log file, when there is one.
    var consoleLogURL: URL?

    var body: some View {
        NordicFormSection(title: "Display") { display }
        NordicFormSection(title: "Audio") { audio }
        NordicFormSection(title: "Startup") { startup }
        NordicFormSection(title: "Advanced") { advanced }
    }

    // MARK: Display

    @ViewBuilder
    private var display: some View {
        let presets = VMOptionsForm.displayPresets.map(\.name)
        NordicFormField(title: "Size", hint: "From \(VMDisplay.minimumWidth) × \(VMDisplay.minimumHeight) to \(VMDisplay.maximumWidth) × \(VMDisplay.maximumHeight). The window resizes the guest display when the guest supports it.") {
            NordicChoiceChips(options: presets + ["Custom"], selected: options.displayPreset ?? "Custom") { choice in
                guard canEditHardware, choice != "Custom" else { return }
                options.choosePreset(choice)
            }
            .disabled(!canEditHardware)
            HStack(spacing: 6) {
                TextField("Width", value: $options.displayWidth, format: .number.grouping(.never))
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 80)
                    .accessibilityIdentifier(AccessibilityID.vmFormDisplayWidth)
                Text(verbatim: "×").foregroundStyle(NordicTheme.secondaryText)
                TextField("Height", value: $options.displayHeight, format: .number.grouping(.never))
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 80)
                    .accessibilityIdentifier(AccessibilityID.vmFormDisplayHeight)
                Text("pixels").font(.system(size: 11)).foregroundStyle(NordicTheme.secondaryText)
            }
            .disabled(!canEditHardware)
            if let problem = options.problem(for: .display, kind: kind, env: env) {
                VMFieldNote(text: problem, tone: .problem)
            }
        }
        if kind == .macOS {
            VMSwitchRow(title: "Retina (HiDPI)", detail: options.retinaHint,
                        isOn: Binding(get: { options.hiDPI ?? false }, set: { options.hiDPI = $0 }))
                .disabled(!canEditHardware)
                .accessibilityIdentifier(AccessibilityID.vmFormRetina)
        } else {
            Text("Linux scales its own display; set the scale in the guest's display settings.")
                .font(.system(size: 11))
                .foregroundStyle(NordicTheme.secondaryText)
        }
    }

    // MARK: Audio

    @ViewBuilder
    private var audio: some View {
        VMSwitchRow(title: "Speaker", detail: "The guest plays sound through this Mac.", isOn: $options.audioOutput)
            .disabled(!canEditHardware)
            .accessibilityIdentifier(AccessibilityID.vmFormSpeaker)
        VMSwitchRow(title: "Microphone",
                    detail: "The guest can record from this Mac's microphone. macOS asks for permission the first time it starts.",
                    isOn: $options.audioInput)
            .disabled(!canEditHardware)
            .accessibilityIdentifier(AccessibilityID.vmFormMicrophone)
    }

    // MARK: Startup

    @ViewBuilder
    private var startup: some View {
        if let startAfterCreate {
            if kind == .linux {
                VMSwitchRow(title: "Start after creating", detail: "Starts the installer and opens its window as soon as the image is ready.",
                            isOn: startAfterCreate)
                    .accessibilityIdentifier(AccessibilityID.vmFormStartAfterCreate)
            } else {
                Text("macOS installs as soon as its restore image is ready; start it from its page afterwards.")
                    .font(.system(size: 11))
                    .foregroundStyle(NordicTheme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        VMSwitchRow(title: "Start when Låda opens", detail: "Starts in the background each time Låda opens.", isOn: $options.startAtLaunch)
            .disabled(!canEditStartAtLaunch)
            .accessibilityIdentifier(AccessibilityID.vmFormStartAtLaunch)
        if showsAttachInstaller {
            VMSwitchRow(title: "Attach the installer",
                        detail: "On: boots the installer ISO. Off: boots from the disk and keeps the installer for later.",
                        isOn: $options.attachInstaller)
                .disabled(!canEditHardware)
                .accessibilityIdentifier(AccessibilityID.vmFormAttachInstaller)
        }
    }

    // MARK: Advanced

    @ViewBuilder
    private var advanced: some View {
        if kind == .linux {
            if env.nestedVirtualizationSupported || options.nestedVirtualization {
                VMSwitchRow(title: "Nested virtualization", detail: "The guest can run its own virtual machines (KVM).",
                            isOn: $options.nestedVirtualization)
                    .disabled(!canEditHardware)
                    .accessibilityIdentifier(AccessibilityID.vmFormNested)
                if let problem = options.problem(for: .nestedVirtualization, kind: kind, env: env) {
                    VMFieldNote(text: problem, tone: .problem)
                }
            } else if let reason = env.nestedUnavailableReason {
                VMFieldNote(text: reason, tone: .info)
            }
        }
        VMSwitchRow(title: "Console log", detail: "Keeps the guest's serial console output in console.log in the VM's bundle (up to 5 MB).",
                    isOn: $options.serialLog)
            .disabled(!canEditHardware)
            .accessibilityIdentifier(AccessibilityID.vmFormSerialLog)
        if let consoleLogURL, FileManager.default.fileExists(atPath: consoleLogURL.path) {
            Button {
                NSWorkspace.shared.open(consoleLogURL)
            } label: {
                Label("Show Log", systemImage: "doc.text")
            }
            .controlSize(.small)
            .accessibilityIdentifier(AccessibilityID.vmShowConsoleLog)
        }
        NordicFormField(title: "Disk allocation", hint: options.diskAllocation == .sparse
                        ? "Sparse: the disk uses space on this Mac as the guest writes."
                        : "Full size: every block is reserved when the VM is created, so the guest never runs out of space on the Mac.") {
            if canChooseDiskAllocation {
                Picker("Disk allocation", selection: $options.diskAllocation) {
                    Text("Sparse").tag(VMDiskAllocation.sparse)
                    Text("Full size").tag(VMDiskAllocation.full)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .accessibilityIdentifier(AccessibilityID.vmFormDiskAllocation)
            } else {
                Text(options.diskAllocation == .sparse ? "Sparse (can't change after creating)" : "Full size (can't change after creating)")
                    .font(.system(size: 12))
            }
        }
    }
}

/// A switch with a title and a line of detail.
struct VMSwitchRow: View {
    let title: String
    let detail: String
    @Binding var isOn: Bool

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 12.5, weight: .semibold))
                Text(detail).font(.system(size: 11)).foregroundStyle(NordicTheme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Toggle(title, isOn: $isOn)
                .toggleStyle(.switch)
                .labelsHidden()
        }
        .frame(maxWidth: 560, alignment: .leading)
        .accessibilityElement(children: .contain)
    }
}

/// A plain-words line under a field: what's wrong (amber) or why an option is missing.
struct VMFieldNote: View {
    enum Tone { case problem, info }
    let text: String
    let tone: Tone

    var body: some View {
        Label {
            Text(text).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: tone == .problem ? "exclamationmark.circle" : "info.circle")
        }
        .font(.system(size: 11))
        .foregroundStyle(tone == .problem ? NordicTheme.statusAmber : NordicTheme.secondaryText)
    }
}

/// New VM Network: name, subnet and internet access, checked against the other VM networks and
/// the `container` networks. VMs only; no command runs, so it ends with a summary.
struct VMNetworkEditorSheet: View {
    @ObservedObject var appState: AppState
    let onDone: (VMNetwork?) -> Void

    @State private var name = ""
    @State private var subnet = ""
    @State private var internetAccess = true
    @State private var failure: String?

    private var service: any VMNetworkService { appState.vmNetworks }
    private var containerSubnets: [String] { appState.networks.map(\.ipv4Subnet).filter { !$0.isEmpty } }

    var body: some View {
        NordicSheet(
            icon: .networks,
            title: "New VM Network",
            subtitle: "A private network for virtual machines. VMs on it reach each other and this Mac.",
            primaryTitle: "Create",
            problem: failure ?? service.problem(name: name, subnet: subnet, excluding: nil, containerSubnets: containerSubnets),
            primaryID: AccessibilityID.vmNetworkCreateConfirm,
            width: 520,
            minHeight: 380,
            idealHeight: 460,
            onCancel: { onDone(nil) },
            onPrimary: create
        ) {
            NordicFormField(title: "Name", hint: "Shown in Låda only.") {
                TextField("lab", text: $name)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 280)
                    .accessibilityIdentifier(AccessibilityID.vmNetworkName)
                if !name.isEmpty, let problem = VMNetworkStore.nameProblem(name, excluding: nil, existing: service.networks) {
                    VMFieldNote(text: problem, tone: .problem)
                }
            }
            NordicFormField(title: "IPv4 subnet",
                            hint: "A private range from /\(VMNetworkStore.prefixLengths.lowerBound) to /\(VMNetworkStore.prefixLengths.upperBound) that no other VM or container network uses. This Mac takes the first host address (x.x.x.1), the VMs' gateway.") {
                TextField("192.168.70.0/24", text: $subnet)
                    .textFieldStyle(.roundedBorder)
                    .font(NordicTheme.monoFontSmall)
                    .frame(maxWidth: 220)
                    .accessibilityIdentifier(AccessibilityID.vmNetworkSubnet)
                if let problem = VMNetworkStore.subnetProblem(subnet, excluding: nil, existing: service.networks,
                                                              containerSubnets: containerSubnets) {
                    VMFieldNote(text: problem, tone: .problem)
                }
            }
            VMSwitchRow(title: "Internet access",
                        detail: internetAccess ? "Shared: the VMs reach the internet through this Mac."
                                               : "Host-only: the VMs reach each other and this Mac, nothing else.",
                        isOn: $internetAccess)
                .accessibilityIdentifier(AccessibilityID.vmNetworkInternet)
            VStack(alignment: .leading, spacing: 4) {
                Text("WILL CREATE")
                    .font(NordicTheme.sectionHeaderFont)
                    .tracking(0.6)
                    .foregroundStyle(NordicTheme.secondaryText)
                ForEach(VMNetworksCardModel.summary(name: name, subnet: subnet, internetAccess: internetAccess), id: \.self) { line in
                    Text(line).font(.system(size: 12)).foregroundStyle(NordicTheme.primaryText)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .nordicChip()
            .accessibilityIdentifier(AccessibilityID.vmNetworkSummary)
        }
        .onAppear {
            if subnet.isEmpty {
                subnet = VMNetworksCardModel.suggestedSubnet(existing: service.networks, containerSubnets: containerSubnets)
            }
        }
        .onChange(of: name) { _, _ in failure = nil }
        .onChange(of: subnet) { _, _ in failure = nil }
    }

    private func create() {
        do {
            let network = try service.add(name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                                          subnet: subnet.trimmingCharacters(in: .whitespacesAndNewlines),
                                          internetAccess: internetAccess, containerSubnets: containerSubnets)
            onDone(network)
        } catch {
            failure = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }
}

extension VMFormEnvironment {
    /// The environment from the app's live state. `excluding` is the VM being edited. `macAddresses`
    /// are other VMs' addresses when the caller already read them (reading them opens each VM's
    /// MACAddress file, so views read them once); nil reads them now. The free space stays unknown:
    /// callers read it when a full-size disk is chosen.
    @MainActor
    static func current(_ appState: AppState, excluding id: UUID?, macAddresses: [String: String]? = nil) -> VMFormEnvironment {
        let networks = appState.vmNetworks
        return VMFormEnvironment(
            networks: networks.networks.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending },
            privateNetworksUnsupportedReason: networks.supportsPrivateNetworks ? nil : (networks.unsupportedReason ?? "Private VM networks need macOS 26 or later."),
            // Before the capabilities are probed, ask the framework itself rather than assume no.
            nestedVirtualizationSupported: appState.hostCapabilities?.nestedVirtualizationSupported
                ?? VMHostSupport.current.nestedVirtualization,
            macAddressesInUse: macAddresses ?? appState.virtualMachines.macAddressesInUse(excluding: id),
            availableBytes: nil)
    }
}

/// Shared folders, Rosetta and the clipboard (Linux), for the wizard's Sharing step and the
/// Configure sheet.
struct VMSharingFields: View {
    let kind: VMKind
    @Binding var shares: [VMShare]
    @Binding var rosetta: Bool
    @Binding var clipboard: Bool
    let rosettaDetail: String
    let sharesHint: String

    var body: some View {
        NordicFormField(title: "Shared folders", hint: sharesHint) {
            ForEach(Array(shares.enumerated()), id: \.offset) { index, share in
                HStack {
                    Text(share.path).font(NordicTheme.monoFontSmall).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Toggle("Read-only", isOn: Binding(get: { shares[index].readOnly }, set: { shares[index].readOnly = $0 }))
                        .toggleStyle(.checkbox)
                        .accessibilityIdentifier(AccessibilityID.vmCreateShareReadOnly)
                    Button { shares.remove(at: index) } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.borderless)
                        .help("Stop sharing this folder")
                }
            }
            if shares.isEmpty {
                Text("No folders shared.").font(.system(size: 12)).foregroundStyle(NordicTheme.secondaryText)
            }
            Button {
                if let url = VMDetailView.pickFile(types: [], title: "Choose a Folder to Share", directories: true),
                   !shares.contains(where: { $0.path == url.path }) {
                    shares.append(VMShare(path: url.path, readOnly: false))
                }
            } label: {
                Label("Add Folder…", systemImage: "plus")
            }
            .accessibilityIdentifier(AccessibilityID.vmCreateAddShare)
        }
        if kind == .linux {
            VMSwitchRow(title: "Rosetta", detail: rosettaDetail, isOn: $rosetta)
                .accessibilityIdentifier(AccessibilityID.vmCreateRosetta)
            VMSwitchRow(title: "Share the clipboard",
                        detail: "Copy and paste between the Mac and the guest. The guest needs spice-vdagent (most desktop distributions include it).",
                        isOn: $clipboard)
                .accessibilityIdentifier(AccessibilityID.vmCreateClipboard)
        }
    }
}
