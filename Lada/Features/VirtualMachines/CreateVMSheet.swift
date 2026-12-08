import SwiftUI

/// The New Virtual Machine wizard: System (kind, installer image, name) → Resources → Sharing →
/// Review, with the steps in a list on the left. There's no CLI command to preview, so it ends with
/// a summary of what it will create instead. The rules live in `VMWizardModel`.
struct CreateVMSheet: View {
    @ObservedObject var appState: AppState
    let onCancel: () -> Void
    let onCreate: (VMConfig, VMImageChoice) -> Void

    @State private var model: VMWizardModel
    @State private var draftID = UUID()

    init(appState: AppState, model: VMWizardModel = VMWizardModel(), onCancel: @escaping () -> Void,
         onCreate: @escaping (VMConfig, VMImageChoice) -> Void) {
        self.appState = appState
        self.onCancel = onCancel
        self.onCreate = onCreate
        _model = State(initialValue: model)
    }

    private var caps: HostCapabilities? { appState.hostCapabilities }
    private var existingNames: Set<String> { Set(appState.virtualMachines.machines.map(\.name)) }
    private var accent: Color { NordicTheme.accent(for: appState.preferences.accentThemeChoice) }
    private var isLastStep: Bool { model.step == .review }

    var body: some View {
        sheet
            .onAppear {
                appState.refreshHostCapabilities()
                model.clamp(to: caps)
            }
            .onChange(of: model.kind) { _, _ in model.clamp(to: caps) }
    }

    private var backAction: (() -> Void)? {
        model.step == .system ? nil : { back() }
    }

    private var sheet: NordicSheet<StepContent> {
        NordicSheet(
            icon: .virtualMachines,
            title: "New Virtual Machine",
            subtitle: "Step \(model.step.rawValue + 1) of \(VMWizardModel.Step.allCases.count) · \(model.step.title)",
            primaryTitle: isLastStep ? (model.kind == .macOS ? "Create and Install" : "Create") : "Next",
            problem: model.problem(for: model.step, caps: caps, existingNames: existingNames),
            width: 780,
            onCancel: onCancel,
            onPrimary: primary
        ) {
            StepContent(content: stepContent)
        }
        .wizard(sidebar: stepList, onBack: backAction,
                primaryID: AccessibilityID.vmCreateNext, backID: AccessibilityID.vmCreateBack)
    }

    /// Wraps the current step so the sheet's content type stays nameable.
    struct StepContent: View {
        let content: AnyView
        var body: some View { content }
    }

    private var stepContent: AnyView {
        AnyView(VStack(alignment: .leading, spacing: NordicTheme.Spacing.l) {
            switch model.step {
            case .system: systemStep
            case .resources: resourcesStep
            case .sharing: sharingStep
            case .review: reviewStep
            }
        })
    }

    private func primary() {
        guard isLastStep else {
            if let next = VMWizardModel.Step(rawValue: model.step.rawValue + 1) { model.goTo(next) }
            return
        }
        guard let image = model.image else { return }
        onCreate(model.config(id: draftID, installerPath: installerPath(for: image)), image)
    }

    private func back() {
        if let previous = VMWizardModel.Step(rawValue: model.step.rawValue - 1) { model.goTo(previous) }
    }

    /// A Linux image already in the library is attached by path; a catalog image gets its path
    /// once it has downloaded.
    private func installerPath(for image: VMImageChoice) -> String? {
        let images = appState.vmImages
        switch image {
        case .library(let id):
            return images.library.first { $0.id == id }.map { images.fileURL(for: $0).path }
        case .catalog(let id):
            return images.libraryEntry(forCatalogID: id).map { images.fileURL(for: $0).path }
        }
    }

    // MARK: Step list

    private var stepList: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(VMWizardModel.Step.allCases, id: \.self) { step in
                stepButton(step)
            }
            Spacer()
        }
        .padding(.vertical, NordicTheme.Spacing.m)
        .padding(.horizontal, NordicTheme.Spacing.s)
        .frame(width: 168)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(NordicTheme.sidebarBackground.opacity(0.5))
    }

    private func stepButton(_ step: VMWizardModel.Step) -> some View {
        let current = model.step == step
        let done = model.isCompleted(step) && !current
        let enabled = model.canGoTo(step, caps: caps, existingNames: existingNames)
        return Button {
            model.goTo(step)
        } label: {
            HStack(spacing: 8) {
                ZStack {
                    Circle().fill(current ? accent : (done ? NordicTheme.statusGreen.opacity(0.18) : Color.primary.opacity(0.08)))
                    if done {
                        Image(systemName: "checkmark").font(.system(size: 9, weight: .bold)).foregroundStyle(NordicTheme.statusGreen)
                    } else {
                        Text(verbatim: "\(step.rawValue + 1)").font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(current ? Color.white : NordicTheme.secondaryText)
                    }
                }
                .frame(width: 20, height: 20)
                Text(step.title)
                    .font(.system(size: 12.5, weight: current ? .semibold : .regular))
                    .foregroundStyle(current ? NordicTheme.primaryText : (done ? NordicTheme.primaryText : NordicTheme.secondaryText))
                Spacer()
            }
            .padding(.horizontal, 8)
            .frame(height: 32)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(current ? accent.opacity(0.14) : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityAddTraits(current ? .isSelected : [])
        .accessibilityIdentifier("\(AccessibilityID.vmCreateStep).\(step.rawValue)")
    }

    // MARK: System

    @ViewBuilder
    private var systemStep: some View {
        NordicFormField(title: "Kind", hint: model.kind == .macOS
                        ? "macOS guests need Apple silicon. At most two can run at the same time."
                        : "ARM64 Linux, installed from the distribution's ISO.") {
            Picker("Kind", selection: $model.kind) {
                ForEach(VMKind.allCases, id: \.self) { Text($0.displayName).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .accessibilityIdentifier(AccessibilityID.vmCreateKind)
        }
        NordicFormField(title: model.kind == .macOS ? "Restore image" : "Installer image",
                        hint: model.kind == .macOS
                        ? "Only versions this Mac can run. Images download from Apple and stay in the image library."
                        : "Attached read-only as a USB drive; detach it after installing. Images stay in the image library.") {
            VMWizardImageList(appState: appState, kind: model.kind, selection: $model.image)
        }
        NordicFormField(title: "Name", hint: "Shown in Låda only; the guest picks its own host name.") {
            TextField(model.kind == .macOS ? "macos-test" : "ubuntu-dev", text: $model.name)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 320)
                .accessibilityIdentifier(AccessibilityID.vmCreateName)
        }
    }

    // MARK: Resources

    @ViewBuilder
    private var resourcesStep: some View {
        let maxCPUs = VMWizardModel.maxCPUs(caps)
        let maxMemory = VMWizardModel.maxMemoryGB(caps)
        HStack(alignment: .top, spacing: NordicTheme.Spacing.xl) {
            NordicFormField(title: "CPUs", hint: "Up to \(maxCPUs), the cores this Mac has.") {
                Stepper(value: $model.cpus, in: 1...maxCPUs) { Text(verbatim: "\(model.cpus) vCPU").monospacedDigit() }
                    .accessibilityIdentifier(AccessibilityID.vmCreateCPUs)
            }
            NordicFormField(title: "Memory", hint: "Up to \(maxMemory) GB.") {
                Stepper(value: $model.memoryGB, in: model.minimumMemoryGB...max(model.minimumMemoryGB, maxMemory)) {
                    Text(verbatim: "\(model.memoryGB) GB").monospacedDigit()
                }
                .accessibilityIdentifier(AccessibilityID.vmCreateMemory)
            }
            NordicFormField(title: "Disk", hint: "Sparse: uses space as the guest writes.") {
                Stepper(value: $model.diskGB, in: model.minimumDiskGB...2048, step: 8) {
                    Text(verbatim: "\(model.diskGB) GB").monospacedDigit()
                }
                .accessibilityIdentifier(AccessibilityID.vmCreateDisk)
            }
        }
        NordicFormField(title: "Display", hint: "The window resizes the guest display when the guest supports it.") {
            NordicChoiceChips(options: VMWizardModel.displayOrder, selected: model.display) { model.display = $0 }
        }
    }

    // MARK: Sharing

    @ViewBuilder
    private var sharingStep: some View {
        NordicFormField(title: "Shared folders", hint: model.kind == .macOS
                        ? "They appear in the guest under /Volumes/My Shared Files."
                        : "Mount them in the guest with the commands Låda shows after creating (tag “lada”).") {
            ForEach(Array(model.shares.enumerated()), id: \.offset) { index, share in
                HStack {
                    Text(share.path).font(NordicTheme.monoFontSmall).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Toggle("Read-only", isOn: Binding(get: { model.shares[index].readOnly }, set: { model.shares[index].readOnly = $0 }))
                        .toggleStyle(.checkbox)
                        .accessibilityIdentifier(AccessibilityID.vmCreateShareReadOnly)
                    Button { model.shares.remove(at: index) } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.borderless)
                        .help("Stop sharing this folder")
                }
            }
            if model.shares.isEmpty {
                Text("No folders shared.").font(.system(size: 12)).foregroundStyle(NordicTheme.secondaryText)
            }
            Button {
                if let url = VMDetailView.pickFile(types: [], title: "Choose a Folder to Share", directories: true),
                   !model.shares.contains(where: { $0.path == url.path }) {
                    model.shares.append(VMShare(path: url.path, readOnly: false))
                }
            } label: {
                Label("Add Folder…", systemImage: "plus")
            }
            .accessibilityIdentifier(AccessibilityID.vmCreateAddShare)
        }
        if model.kind == .linux {
            toggle("Rosetta", detail: caps?.feature("rosetta")?.detail ?? "Run x86-64 programs in the guest.", isOn: $model.rosetta)
                .accessibilityIdentifier(AccessibilityID.vmCreateRosetta)
            toggle("Share the clipboard", detail: "Copy and paste between the Mac and the guest. The guest needs spice-vdagent (most desktop distributions include it).", isOn: $model.clipboard)
                .accessibilityIdentifier(AccessibilityID.vmCreateClipboard)
        }
        Text("Network: NAT. The guest reaches the internet through this Mac.")
            .font(.system(size: 11))
            .foregroundStyle(NordicTheme.secondaryText)
    }

    // MARK: Review

    @ViewBuilder
    private var reviewStep: some View {
        let config = model.config(id: draftID, installerPath: nil)
        VStack(alignment: .leading, spacing: NordicTheme.Spacing.s) {
            Text("WILL CREATE")
                .font(NordicTheme.sectionHeaderFont)
                .tracking(0.6)
                .foregroundStyle(NordicTheme.secondaryText)
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                summaryRow("Name", config.name)
                summaryRow("Kind", config.kind.displayName)
                summaryRow(config.kind == .macOS ? "Restore image" : "Installer", imageName)
                summaryRow("CPUs", "\(config.cpus) vCPU")
                summaryRow("Memory", "\(model.memoryGB) GB")
                summaryRow("Disk", "\(config.diskGB) GB (grows as the guest writes)")
                summaryRow("Display", "\(config.displayWidth) × \(config.displayHeight)")
                summaryRow("Shared folders", config.shares.isEmpty ? "None" : config.shares.map(\.path).joined(separator: "\n"))
                if config.kind == .linux {
                    summaryRow("Rosetta", config.rosetta ? "On" : "Off")
                    summaryRow("Clipboard", config.clipboard ? "Shared" : "Not shared")
                }
                summaryRow("Network", "NAT (shared with this Mac)")
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .nordicSurface()
            if let note = model.downloadNote(catalog: appState.vmImages.catalog, library: appState.vmImages.library,
                                              isMissing: appState.vmImages.isMissing) {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.down.circle").foregroundStyle(accent)
                    Text("\(note). The virtual machine appears in the list at once and continues by itself when the download finishes.")
                        .font(.system(size: 12))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .nordicChip()
                .accessibilityIdentifier(AccessibilityID.vmCreateDownloadNote)
            }
            Text("Bundle").font(.system(size: 12.5, weight: .semibold)).padding(.top, 4)
            Text(verbatim: VMBundle.url(for: draftID, in: VMBundle.defaultRoot()).path)
                .font(NordicTheme.monoFontSmall)
                .textSelection(.enabled)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .nordicChip()
        }
        .accessibilityIdentifier(AccessibilityID.vmCreateSummary)
    }

    private var imageName: String {
        let images = appState.vmImages
        switch model.image {
        case .catalog(let id)?:
            guard let entry = images.catalog.first(where: { $0.id == id }) else { return id }
            return entry.build.map { "\(entry.displayName) (\($0))" } ?? entry.displayName
        case .library(let id)?:
            return images.library.first { $0.id == id }?.displayName ?? "Not in the library any more"
        case nil:
            return "None chosen"
        }
    }

    private func summaryRow(_ label: String, _ value: String) -> some View {
        GridRow {
            Text(label).font(.system(size: 12)).foregroundStyle(NordicTheme.secondaryText)
            Text(value).font(.system(size: 12)).foregroundStyle(NordicTheme.primaryText)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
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
