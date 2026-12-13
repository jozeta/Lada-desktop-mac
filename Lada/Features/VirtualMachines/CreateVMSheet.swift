import SwiftUI

/// The New Virtual Machine wizard: System (kind, installer image, name) → Resources → Network →
/// Sharing → Options → Review, with the steps in a list on the left. There's no CLI command to preview, so it ends with
/// a summary of what it will create instead. The rules live in `VMWizardModel`.
struct CreateVMSheet: View {
    @ObservedObject var appState: AppState
    let onCancel: () -> Void
    /// The settings, the image, Start after creating and the Quick Install files (password hashed).
    let onCreate: (VMConfig, VMImageChoice, Bool, QuickInstallSeed?) -> Void

    @State private var model: VMWizardModel
    @State private var draftID = UUID()
    /// Read once when the sheet opens (other VMs' MAC files), and when a full-size disk is chosen.
    @State private var macAddressesInUse: [String: String] = [:]
    @State private var freeBytes: Int64?
    @State private var showNewNetwork = false
    /// Why the Quick Install files couldn't be made (shown instead of creating).
    @State private var quickInstallFailure: String?

    init(appState: AppState, model: VMWizardModel = VMWizardModel(), onCancel: @escaping () -> Void,
         onCreate: @escaping (VMConfig, VMImageChoice, Bool, QuickInstallSeed?) -> Void) {
        self.appState = appState
        self.onCancel = onCancel
        self.onCreate = onCreate
        _model = State(initialValue: model)
    }

    private var caps: HostCapabilities? { appState.hostCapabilities }
    private var existingNames: Set<String> { Set(appState.virtualMachines.machines.map(\.name)) }
    private var accent: Color { NordicTheme.accent(for: appState.preferences.accentThemeChoice) }
    private var isLastStep: Bool { model.step == .review }

    private var env: VMFormEnvironment {
        var env = VMFormEnvironment.current(appState, excluding: nil, macAddresses: macAddressesInUse)
        env.availableBytes = freeBytes
        env.quickInstall = quickInstallSupport
        return env
    }

    private var quickInstallSupport: QuickInstallSupport {
        QuickInstallSupport.support(for: model.image, kind: model.kind, library: appState.vmImages.library,
                                    customTypes: appState.quickInstallProfiles.customImageTypes)
    }

    /// The profile the VM will use: the one picked, else the default for the image's type.
    private func quickInstallProfile(_ type: QuickInstallType) -> QuickInstallProfile {
        let store = appState.quickInstallProfiles
        if let id = model.quickInstall.profileID, let picked = store.profile(id), picked.type == type { return picked }
        return store.defaultProfile(for: type)
    }

    var body: some View {
        sheet
            .onAppear {
                appState.refreshHostCapabilities()
                model.clamp(to: caps)
                macAddressesInUse = appState.virtualMachines.macAddressesInUse(excluding: nil)
                if model.options.diskAllocation == .full { readFreeSpace() }
            }
            .onChange(of: model.kind) { _, _ in model.clamp(to: caps) }
            .onChange(of: model.quickInstall) { _, _ in quickInstallFailure = nil }
            .onChange(of: model.step) { _, _ in quickInstallFailure = nil }
            .onChange(of: model.options.diskAllocation) { _, allocation in
                if allocation == .full { readFreeSpace() }
            }
            .sheet(isPresented: $showNewNetwork) {
                VMNetworkEditorSheet(appState: appState) { network in
                    showNewNetwork = false
                    if let network { model.options.privateNetworkID = network.id }
                }
            }
    }

    private func readFreeSpace() {
        freeBytes = VMBundle.availableBytes(at: VMBundle.defaultRoot())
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
            problem: quickInstallFailure ?? model.problem(for: model.step, caps: caps, existingNames: existingNames, env: env),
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
            case .network: networkStep
            case .sharing: sharingStep
            case .options: optionsStep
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
        var config = model.config(id: draftID, installerPath: installerPath(for: image))
        var seed: QuickInstallSeed?
        if model.usesQuickInstall(env), let type = quickInstallSupport.type {
            do {
                let publicKey = try appState.quickInstallPublicKey()
                seed = try QuickInstallPlanner.seed(vmID: config.id, vmName: config.name, username: model.quickInstall.username,
                                                    password: model.quickInstall.password, profile: quickInstallProfile(type),
                                                    publicKey: publicKey,
                                                    defaults: appState.quickInstallHostDefaults())
                // Låda logs in as this user with its key (stats, Terminal, Files).
                config.guestAccess = VMGuestAccess(user: model.quickInstall.username, port: 22, authorizedKey: publicKey)
            } catch {
                quickInstallFailure = "Quick Install: \(error.localizedDescription)"
                return
            }
        }
        onCreate(config, image, model.effectiveStartAfterCreate, seed)
    }

    private var quickInstallSummary: String {
        guard model.usesQuickInstall(env), let type = quickInstallSupport.type else { return "Off" }
        return "User \(model.quickInstall.username), profile “\(quickInstallProfile(type).name)”"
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
        let enabled = model.canGoTo(step, caps: caps, existingNames: existingNames, env: env)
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
        NordicFormField(title: "Name", hint: model.usesQuickInstall(env)
                        ? "Shown in Låda; Quick Install also makes it the guest's host name (letters, digits and hyphens)."
                        : model.image == nil && model.kind == .linux
                        ? "Shown in Låda. With Quick Install it is also the guest's host name (letters, digits and hyphens)."
                        : "Shown in Låda only; the guest picks its own host name.") {
            TextField(model.kind == .macOS ? "macos-test" : "ubuntu-dev", text: $model.name)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 320)
                .accessibilityIdentifier(AccessibilityID.vmCreateName)
        }
        NordicFormField(title: model.kind == .macOS ? "Restore image" : "Installer image",
                        hint: model.kind == .macOS
                        ? "Only versions this Mac can run. Images download from Apple and stay in the image library."
                        : "Attached read-only as a USB drive; detach it after installing. Images stay in the image library.") {
            VMWizardImageList(appState: appState, kind: model.kind, selection: $model.image)
        }
        if model.image != nil {
            let support = quickInstallSupport
            let store = appState.quickInstallProfiles
            VMQuickInstallFields(draft: $model.quickInstall, support: support,
                                 profiles: support.type.map { store.profiles(of: $0) } ?? [],
                                 defaultProfileID: support.type.map { store.defaultProfile(for: $0).id },
                                 notes: support.type.map { type in
                                     let profile = quickInstallProfile(type)
                                     return profile.locale == nil || profile.keyboard == nil ? appState.quickInstallHostDefaults().notes : []
                                 } ?? [])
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
            NordicFormField(title: "Disk", hint: "Choose sparse or full size in Options.") {
                Stepper(value: $model.diskGB, in: model.minimumDiskGB...2048, step: 8) {
                    Text(verbatim: "\(model.diskGB) GB").monospacedDigit()
                }
                .accessibilityIdentifier(AccessibilityID.vmCreateDisk)
            }
        }
    }

    // MARK: Network

    @ViewBuilder
    private var networkStep: some View {
        VMNetworkFields(options: $model.options, kind: model.kind, env: env, onNewNetwork: { showNewNetwork = true })
    }

    // MARK: Options

    @ViewBuilder
    private var optionsStep: some View {
        VMOptionsFields(options: $model.options, kind: model.kind, env: env, startAfterCreate: $model.startAfterCreate)
        if let problem = VMBundle.diskSpaceProblem(sizeGB: model.diskGB, allocation: model.options.diskAllocation, availableBytes: freeBytes),
           model.options.diskAllocation == .full {
            VMFieldNote(text: problem, tone: .problem)
        }
    }

    // MARK: Sharing

    @ViewBuilder
    private var sharingStep: some View {
        VMSharingFields(kind: model.kind, shares: $model.shares, rosetta: $model.rosetta, clipboard: $model.clipboard,
                        rosettaDetail: caps?.feature("rosetta")?.detail ?? "Run x86-64 programs in the guest.",
                        sharesHint: model.kind == .macOS
                            ? "They appear in the guest under /Volumes/My Shared Files."
                            : "Mount them in the guest with the commands Låda shows after creating (tag “lada”).")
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
                summaryRow("Disk", VMSettingsSummary.disk(config))
                summaryRow("Display", VMSettingsSummary.display(config))
                summaryRow("Shared folders", config.shares.isEmpty ? "None" : config.shares.map(\.path).joined(separator: "\n"))
                if config.kind == .linux {
                    summaryRow("Quick Install", quickInstallSummary)
                    summaryRow("Rosetta", config.rosetta ? "On" : "Off")
                    summaryRow("Clipboard", config.clipboard ? "Shared" : "Not shared")
                }
                summaryRow("Network", VMSettingsSummary.network(config, networks: appState.vmNetworks.networks))
                if config.network != .none {
                    summaryRow("MAC address", config.macAddress ?? "Automatic")
                }
                summaryRow("Audio", VMSettingsSummary.audio(config))
                summaryRow("Startup", VMSettingsSummary.startup(config, startAfterCreate: model.effectiveStartAfterCreate))
                summaryRow("Advanced", VMSettingsSummary.advanced(config))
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
}
