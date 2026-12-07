import SwiftUI
import UniformTypeIdentifiers

/// Create a Linux VM (from an installer ISO) or a macOS VM (from Apple's latest restore image or a
/// local .ipsw). There's no CLI command to preview, so the sheet ends with a summary of what it
/// will create instead.
struct CreateVMSheet: View {
    @ObservedObject var appState: AppState
    let onCancel: () -> Void
    let onCreate: (VMConfig, MacOSRestoreSource?) -> Void

    @State private var kind: VMKind = .linux
    @State private var name = ""
    @State private var cpus = 4
    @State private var memoryGB = 4
    @State private var diskGB = 64
    @State private var display = "1920 × 1200"
    @State private var installerPath: String?
    @State private var restoreFile: URL?
    @State private var useLatestRestoreImage = true
    @State private var shares: [VMShare] = []
    @State private var rosetta = false
    @State private var clipboard = true

    private static let displays: [String: (Int, Int)] = ["1280 × 800": (1280, 800), "1920 × 1200": (1920, 1200), "2560 × 1600": (2560, 1600)]
    private static let displayOrder = ["1280 × 800", "1920 × 1200", "2560 × 1600"]

    private var caps: HostCapabilities? { appState.hostCapabilities }
    /// The framework allows more vCPUs than the Mac has cores; more than the cores only slows things.
    private var maxCPUs: Int { max(1, min(caps?.maxVMCPUs ?? .max, caps?.processorCount ?? ProcessInfo.processInfo.processorCount)) }
    private var maxMemoryGB: Int {
        max(2, Int((caps?.maxVMMemoryBytes ?? ProcessInfo.processInfo.physicalMemory) / 1_073_741_824))
    }

    private var config: VMConfig {
        let size = Self.displays[display] ?? (1920, 1200)
        return VMConfig(id: draftID, name: name.trimmingCharacters(in: .whitespacesAndNewlines), kind: kind,
                        cpus: cpus, memoryMB: memoryGB * 1024, diskGB: diskGB, shares: shares,
                        rosetta: kind == .linux && rosetta, clipboard: kind == .linux && clipboard,
                        installerPath: kind == .linux ? installerPath : nil,
                        displayWidth: size.0, displayHeight: size.1)
    }

    @State private var draftID = UUID()

    private var problem: String? {
        if let blocker = caps?.vmBlocker { return blocker }
        if kind == .macOS && caps?.feature("macOSGuests")?.isAvailable == false { return "macOS virtual machines need a Mac with Apple silicon." }
        if let problem = VMConfigurationBuilder.problem(for: config, existingNames: appState.virtualMachines.machines.map(\.name)) { return problem }
        if kind == .macOS && !useLatestRestoreImage && restoreFile == nil { return "Choose the macOS restore image (.ipsw)." }
        if kind == .linux && rosetta && caps?.rosetta != .installed { return "Install Rosetta in the This Mac panel first, or turn Rosetta off." }
        return nil
    }

    var body: some View {
        NordicSheet(
            icon: .virtualMachines,
            title: "Create Virtual Machine",
            subtitle: "A full Linux or macOS system in a window, on Apple's Virtualization framework. It runs while Låda is open.",
            primaryTitle: kind == .macOS ? "Create and Install" : "Create",
            problem: problem,
            width: 620,
            onCancel: onCancel,
            onPrimary: {
                let source: MacOSRestoreSource? = kind == .macOS ? (useLatestRestoreImage ? .latestFromApple : restoreFile.map { .file($0) }) : nil
                onCreate(config, source)
            }
        ) {
            NordicFormSection(title: "System") {
                NordicFormField(title: "Kind", hint: kind == .macOS
                                ? "macOS guests need Apple silicon. At most two can run at the same time."
                                : "ARM64 Linux, installed from the distribution's ISO.") {
                    Picker("Kind", selection: $kind) {
                        ForEach(VMKind.allCases, id: \.self) { Text($0.displayName).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                    .accessibilityIdentifier(AccessibilityID.vmCreateKind)
                }
                NordicFormField(title: "Name", hint: "Shown in Låda only; the guest picks its own host name.") {
                    TextField(kind == .macOS ? "macos-test" : "ubuntu-dev", text: $name)
                        .textFieldStyle(.roundedBorder)
                        .accessibilityIdentifier(AccessibilityID.vmCreateName)
                }
                if kind == .linux {
                    NordicFormField(title: "Installer ISO", hint: "Attached read-only as a USB drive. Detach it after installing.",
                                    info: "Use an ARM64 (aarch64) ISO, such as Ubuntu Server or Desktop for ARM, Fedora or Debian arm64.") {
                        fileRow(installerPath ?? "No ISO chosen") {
                            if let url = VMDetailView.pickFile(types: [UTType(filenameExtension: "iso") ?? .diskImage, .diskImage], title: "Choose a Linux Installer ISO") {
                                installerPath = url.path
                            }
                        }
                        .accessibilityIdentifier(AccessibilityID.vmCreateInstaller)
                    }
                } else {
                    NordicFormField(title: "Restore image", hint: useLatestRestoreImage
                                    ? "Låda asks Apple for the newest macOS this Mac supports and downloads it (about 15 GB) to Application Support/Lada/RestoreImages."
                                    : "A .ipsw file you already have.") {
                        Picker("Restore image", selection: $useLatestRestoreImage) {
                            Text("Latest from Apple").tag(true)
                            Text("Local .ipsw file").tag(false)
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .fixedSize()
                        .accessibilityIdentifier(AccessibilityID.vmCreateRestoreSource)
                        if !useLatestRestoreImage {
                            fileRow(restoreFile?.path ?? "No restore image chosen") {
                                restoreFile = VMDetailView.pickFile(types: [UTType(filenameExtension: "ipsw") ?? .data], title: "Choose a macOS Restore Image")
                            }
                            .accessibilityIdentifier(AccessibilityID.vmCreateInstaller)
                        }
                    }
                }
            }

            NordicFormSection(title: "Resources") {
                HStack(alignment: .top, spacing: NordicTheme.Spacing.xl) {
                    NordicFormField(title: "CPUs", hint: "Up to \(maxCPUs), the cores this Mac has.") {
                        Stepper(value: $cpus, in: 1...maxCPUs) { Text(verbatim: "\(cpus) vCPU").monospacedDigit() }
                            .accessibilityIdentifier(AccessibilityID.vmCreateCPUs)
                    }
                    NordicFormField(title: "Memory", hint: "Up to \(maxMemoryGB) GB.") {
                        Stepper(value: $memoryGB, in: (kind == .macOS ? 2 : 1)...maxMemoryGB) { Text(verbatim: "\(memoryGB) GB").monospacedDigit() }
                            .accessibilityIdentifier(AccessibilityID.vmCreateMemory)
                    }
                    NordicFormField(title: "Disk", hint: "Sparse: uses space as the guest writes.") {
                        Stepper(value: $diskGB, in: (kind == .macOS ? VMConfigurationBuilder.macOSMinimumDiskGB : VMConfigurationBuilder.linuxMinimumDiskGB)...2048, step: 8) {
                            Text(verbatim: "\(diskGB) GB").monospacedDigit()
                        }
                        .accessibilityIdentifier(AccessibilityID.vmCreateDisk)
                    }
                }
                NordicFormField(title: "Display", hint: "The window resizes the guest display when the guest supports it.") {
                    NordicChoiceChips(options: Self.displayOrder, selected: display) { display = $0 }
                }
            }

            NordicFormSection(title: "Sharing") {
                NordicFormField(title: "Shared folders", hint: kind == .macOS
                                ? "They appear in the guest under /Volumes/My Shared Files."
                                : "Mount them in the guest with the commands Låda shows after creating (tag “lada”).") {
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
                    toggle("Rosetta", detail: caps?.feature("rosetta")?.detail ?? "Run x86-64 programs in the guest.", isOn: $rosetta)
                        .accessibilityIdentifier(AccessibilityID.vmCreateRosetta)
                    toggle("Share the clipboard", detail: "Copy and paste between the Mac and the guest. The guest needs spice-vdagent (most desktop distributions include it).", isOn: $clipboard)
                        .accessibilityIdentifier(AccessibilityID.vmCreateClipboard)
                }
                Text("Network: NAT. The guest reaches the internet through this Mac.")
                    .font(.system(size: 11))
                    .foregroundStyle(NordicTheme.secondaryText)
            }

            summary
        }
        .onAppear {
            appState.refreshHostCapabilities()
            cpus = min(cpus, maxCPUs)
            memoryGB = min(memoryGB, maxMemoryGB)
        }
        .onChange(of: kind) { _, newKind in
            if newKind == .macOS {
                memoryGB = min(max(memoryGB, 8), maxMemoryGB)
                diskGB = max(diskGB, 80)
            }
        }
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("WILL CREATE")
                .font(NordicTheme.sectionHeaderFont)
                .tracking(0.6)
                .foregroundStyle(NordicTheme.secondaryText)
            Text(verbatim: VMBundle.url(for: draftID, in: VMBundle.defaultRoot()).path)
                .font(NordicTheme.monoFontSmall)
                .textSelection(.enabled)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .nordicChip()
        }
    }

    private func fileRow(_ text: String, choose: @escaping () -> Void) -> some View {
        HStack {
            Text(text)
                .font(NordicTheme.monoFontSmall)
                .foregroundStyle(NordicTheme.secondaryText)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer()
            Button("Choose…", action: choose)
        }
    }

    private func toggle(_ title: String, detail: String, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 12.5, weight: .semibold))
                Text(detail).font(.system(size: 11)).foregroundStyle(NordicTheme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .toggleStyle(.switch)
    }
}
