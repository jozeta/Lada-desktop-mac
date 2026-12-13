import SwiftUI

/// The editor's text fields for a profile: empty means "the default", lists are one per line
/// (keys) or separated by spaces or commas (packages).
struct QuickInstallEditorFields: Equatable {
    var name = ""
    var hostnamePattern = ""
    var timeZone = ""
    var locale = ""
    var keyboard = ""
    var allowPasswordSSH = false
    var authorizedKeys = ""
    var extraPackages = ""
    var installUpdates = true
    var diskLayout: QuickInstallDiskLayout = .lvm
    var extraConfig = ""

    init() {}

    init(_ profile: QuickInstallProfile) {
        name = profile.name
        hostnamePattern = profile.hostnamePattern
        timeZone = profile.timeZone ?? ""
        locale = profile.locale ?? ""
        keyboard = profile.keyboard ?? ""
        allowPasswordSSH = profile.allowPasswordSSH
        authorizedKeys = profile.authorizedKeys.joined(separator: "\n")
        extraPackages = profile.extraPackages.joined(separator: " ")
        installUpdates = profile.installUpdates
        diskLayout = profile.diskLayout
        extraConfig = profile.extraConfig
    }

    /// `base` with these fields applied (id, type and built-in stay).
    func applied(to base: QuickInstallProfile) -> QuickInstallProfile {
        func optional(_ text: String) -> String? {
            let trimmed = text.trimmingCharacters(in: .whitespaces)
            return trimmed.isEmpty ? nil : trimmed
        }
        var profile = base
        profile.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let pattern = hostnamePattern.trimmingCharacters(in: .whitespaces)
        profile.hostnamePattern = pattern.isEmpty ? "{name}" : pattern
        profile.timeZone = optional(timeZone)
        profile.locale = optional(locale)
        profile.keyboard = optional(keyboard)
        profile.allowPasswordSSH = allowPasswordSSH
        profile.authorizedKeys = authorizedKeys.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        profile.extraPackages = extraPackages.components(separatedBy: CharacterSet(charactersIn: ", \n\t"))
            .filter { !$0.isEmpty }
        profile.installUpdates = installUpdates
        profile.diskLayout = diskLayout
        profile.extraConfig = extraConfig
        return profile
    }
}

/// Settings → Quick Install: the install profiles (two built-ins and your own), one default per
/// type, an editor for every setting and a preview of the generated file.
struct QuickInstallSettingsView: View {
    @ObservedObject var appState: AppState
    @State private var selectedID: UUID = QuickInstallProfile.ubuntuID
    @State private var fields = QuickInstallEditorFields()
    @State private var loadedID: UUID?
    @State private var showPreview: Bool
    @State private var failure: String?
    @State private var pendingDelete: QuickInstallProfile?
    /// A profile picked, or a new one asked for, while the open one has unsaved changes (asks
    /// before they're dropped).
    @State private var pendingSwitch: PendingSwitch?

    private enum PendingSwitch: Equatable {
        case select(UUID)
        case add(QuickInstallType)
    }

    init(appState: AppState, selectedID: UUID = QuickInstallProfile.ubuntuID, showPreview: Bool = false) {
        self.appState = appState
        _selectedID = State(initialValue: selectedID)
        _showPreview = State(initialValue: showPreview)
        if let profile = appState.quickInstallProfiles.profile(selectedID) {
            _fields = State(initialValue: QuickInstallEditorFields(profile))
            _loadedID = State(initialValue: selectedID)
        }
    }

    private var store: QuickInstallProfileStore { appState.quickInstallProfiles }
    private var selected: QuickInstallProfile? { store.profile(selectedID) }
    private var edited: QuickInstallProfile? { selected.map { fields.applied(to: $0) } }
    private var problem: String? { edited.flatMap { QuickInstallValidation.profileProblem($0) } }
    private var hasChanges: Bool { edited != selected }
    private var hostDefaults: QuickInstallHostDefaults { appState.quickInstallHostDefaults() }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    NordicSectionHeader(
                        "Quick Install",
                        subtitle: "Stored in ~/Library/Application Support/Lada/QuickInstallProfiles.json",
                        info: "New Linux VMs can install themselves: you enter a username and password in the wizard, and the rest comes from a profile here. Låda writes the profile's config file to a small volume next to the installer (CIDATA for Ubuntu's autoinstall, OEMDRV for kickstart), adds its own SSH key and turns on the SSH server.")
                    Spacer()
                    addMenu
                }
                HStack(alignment: .top, spacing: 14) {
                    profileList
                    if selected != nil { editor } else { Spacer() }
                }
                if let failure = failure ?? store.loadProblem {
                    VMFieldNote(text: failure, tone: .problem)
                }
            }
            .padding(14)
            .nordicSurface()
            if showPreview, let edited, problem == nil {
                previewCard(edited)
            }
        }
        .onAppear { load(selectedID) }
        .onChange(of: selectedID) { _, id in load(id) }
        .confirmationDialog("Delete “\(pendingDelete?.name ?? "")”?",
                            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
                            titleVisibility: .visible, presenting: pendingDelete) { profile in
            Button("Delete", role: .destructive) { delete(profile) }
                .accessibilityIdentifier(AccessibilityID.quickInstallConfirmDelete)
        } message: { _ in
            Text("VMs already created keep the settings they were made with.")
        }
        .confirmationDialog("Discard the changes to “\(selected?.name ?? "")”?",
                            isPresented: Binding(get: { pendingSwitch != nil }, set: { if !$0 { pendingSwitch = nil } }),
                            titleVisibility: .visible, presenting: pendingSwitch) { pending in
            Button("Discard Changes", role: .destructive) {
                pendingSwitch = nil
                switch pending {
                case .select(let id):
                    loadedID = nil
                    selectedID = id
                    load(id)
                case .add(let type):
                    add(type)
                }
            }
            .accessibilityIdentifier(AccessibilityID.quickInstallDiscardChanges)
        } message: { _ in
            Text("They haven't been saved.")
        }
    }

    private func select(_ id: UUID) {
        guard id != selectedID else { return }
        if hasChanges { pendingSwitch = .select(id) } else { selectedID = id }
    }

    private func add(_ type: QuickInstallType) {
        run {
            let id = try store.add(name: "New \(type.title) profile", type: type).id
            selectedID = id
            load(id)
        }
    }

    private func load(_ id: UUID) {
        guard loadedID != id, let profile = store.profile(id) else { return }
        fields = QuickInstallEditorFields(profile)
        loadedID = id
        failure = nil
    }

    // MARK: List

    private var addMenu: some View {
        Menu {
            ForEach(QuickInstallType.allCases) { type in
                Button("New \(type.title) Profile") {
                    if hasChanges { pendingSwitch = .add(type) } else { add(type) }
                }
            }
        } label: {
            Label("Add Profile", systemImage: "plus")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .controlSize(.small)
        .accessibilityIdentifier(AccessibilityID.quickInstallAdd)
    }

    private var profileList: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(QuickInstallType.allCases) { type in
                VStack(alignment: .leading, spacing: 2) {
                    Text(type.title.uppercased())
                        .font(NordicTheme.sectionHeaderFont)
                        .tracking(0.6)
                        .foregroundStyle(NordicTheme.secondaryText)
                    ForEach(store.profiles(of: type)) { profile in
                        profileRow(profile, isDefault: store.defaultProfile(for: type).id == profile.id)
                    }
                }
            }
        }
        .frame(width: 230, alignment: .leading)
        .accessibilityIdentifier(AccessibilityID.quickInstallProfileList)
    }

    private func profileRow(_ profile: QuickInstallProfile, isDefault: Bool) -> some View {
        let current = profile.id == selectedID
        return Button {
            select(profile.id)
        } label: {
            HStack(spacing: 6) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(profile.name)
                        .font(.system(size: 12.5, weight: current ? .semibold : .regular))
                        .foregroundStyle(NordicTheme.primaryText)
                        .lineLimit(1)
                    Text([profile.isBuiltIn ? "Built-in" : "Custom", isDefault ? "Default" : nil].compactMap { $0 }.joined(separator: " · "))
                        .font(.system(size: 10.5))
                        .foregroundStyle(isDefault ? NordicTheme.statusGreen : NordicTheme.secondaryText)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(current ? NordicTheme.accent(for: appState.preferences.accentThemeChoice).opacity(0.14) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .frame(minHeight: 32)
        .accessibilityAddTraits(current ? .isSelected : [])
        .accessibilityIdentifier(AccessibilityID.quickInstallProfileRow(profile.id))
    }

    // MARK: Editor

    @ViewBuilder
    private var editor: some View {
        if let selected {
            VStack(alignment: .leading, spacing: 10) {
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                    textRow("Name", text: $fields.name, prompt: "Profile name", id: AccessibilityID.quickInstallName)
                    textRow("Hostname", text: $fields.hostnamePattern, prompt: "{name}",
                            hint: "{name} is the VM's name in letters, digits and hyphens.", id: AccessibilityID.quickInstallHostname)
                    textRow("Time zone", text: $fields.timeZone, prompt: hostDefaults.timeZone,
                            hint: "Empty: this Mac's time zone when the VM is created (now \(hostDefaults.timeZone)).",
                            id: AccessibilityID.quickInstallTimeZone)
                    textRow("Locale", text: $fields.locale, prompt: hostDefaults.locale,
                            hint: "Empty: this Mac's language (now \(hostDefaults.locale)).", id: AccessibilityID.quickInstallLocale)
                    textRow("Keyboard", text: $fields.keyboard, prompt: hostDefaults.keyboard,
                            hint: "Empty: this Mac's keyboard layout (now \(hostDefaults.keyboard)).", id: AccessibilityID.quickInstallKeyboard)
                    GridRow {
                        Text("Disk").font(.system(size: 12))
                        Picker("Disk", selection: $fields.diskLayout) {
                            ForEach(QuickInstallDiskLayout.allCases) { Text($0.title).tag($0) }
                        }
                        .labelsHidden()
                        .fixedSize()
                        .accessibilityIdentifier(AccessibilityID.quickInstallDisk)
                    }
                    textRow("Packages", text: $fields.extraPackages, prompt: "git htop",
                            hint: selected.type == .kickstart ? "Package or @group names, separated by spaces." : "Package names, separated by spaces.",
                            id: AccessibilityID.quickInstallPackages)
                }
                ForEach(hostDefaults.notes, id: \.self) { note in
                    VMFieldNote(text: note, tone: .info)
                }
                Toggle("Install updates during setup", isOn: $fields.installUpdates).toggleStyle(.checkbox)
                    .accessibilityIdentifier(AccessibilityID.quickInstallUpdates)
                Toggle("Allow password login over SSH (Låda's key and the keys below always work)", isOn: $fields.allowPasswordSSH)
                    .toggleStyle(.checkbox)
                    .accessibilityIdentifier(AccessibilityID.quickInstallPasswordSSH)
                textBlock("Authorized SSH keys", text: $fields.authorizedKeys, height: 54,
                          hint: "One public key per line. Låda's own key is always added.", id: AccessibilityID.quickInstallKeys)
                textBlock("Extra config", text: $fields.extraConfig, height: 90,
                          hint: selected.type == .autoinstall
                            ? "Autoinstall keys (YAML, spaces only) added under autoinstall:, such as late-commands:. Låda's own keys can't be set here."
                            : "Kickstart lines appended to ks.cfg, such as a %post … %end section.",
                          id: AccessibilityID.quickInstallExtraConfig)
                if let problem {
                    VMFieldNote(text: problem, tone: .problem)
                }
                actions(selected)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func textRow(_ title: String, text: Binding<String>, prompt: String, hint: String? = nil, id: String) -> some View {
        GridRow {
            Text(title).font(.system(size: 12))
            VStack(alignment: .leading, spacing: 2) {
                TextField(prompt, text: text)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 320)
                    .accessibilityIdentifier(id)
                if let hint {
                    Text(hint).font(.system(size: 10.5)).foregroundStyle(NordicTheme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: 320, alignment: .leading)
                }
            }
        }
    }

    private func textBlock(_ title: String, text: Binding<String>, height: CGFloat, hint: String, id: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.system(size: 12))
            TextEditor(text: text)
                .font(NordicTheme.monoFontSmall)
                .scrollContentBackground(.hidden)
                .padding(6)
                .frame(height: height)
                .background(NordicTheme.codeSurface)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .accessibilityLabel(title)
                .accessibilityIdentifier(id)
            Text(hint).font(.system(size: 10.5)).foregroundStyle(NordicTheme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func actions(_ profile: QuickInstallProfile) -> some View {
        let isDefault = store.defaultProfile(for: profile.type).id == profile.id
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button("Save") { run { if let edited { try store.save(edited) } } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!hasChanges || problem != nil)
                    .accessibilityIdentifier(AccessibilityID.quickInstallSave)
                Button("Revert") { fields = QuickInstallEditorFields(profile) }
                    .disabled(!hasChanges)
                    .accessibilityIdentifier(AccessibilityID.quickInstallRevert)
                Spacer()
                Button(showPreview ? "Hide Generated File" : "Show Generated File") { showPreview.toggle() }
                    .disabled(problem != nil)
                    .accessibilityIdentifier(AccessibilityID.quickInstallPreview)
            }
            HStack(spacing: 8) {
                // The copy takes the fields as edited; the original keeps its saved settings.
                Button("Duplicate") { run { selectedID = try store.duplicate(profile.id, using: edited).id } }
                    .disabled(problem != nil)
                    .accessibilityIdentifier(AccessibilityID.quickInstallDuplicate)
                Button("Make Default") { run { try store.setDefault(profile.id, for: profile.type) } }
                    .disabled(isDefault)
                    .help("New VMs whose installer reads \(profile.type.title) use this profile unless you pick another.")
                    .accessibilityIdentifier(AccessibilityID.quickInstallMakeDefault)
                if profile.isBuiltIn {
                    Button("Reset") {
                        run {
                            try store.reset(profile.id)
                            if let reset = store.profile(profile.id) { fields = QuickInstallEditorFields(reset) }
                        }
                    }
                    .disabled(store.profile(profile.id) == QuickInstallProfile.builtIn(profile.type))
                    .help("Put Låda's settings back.")
                    .accessibilityIdentifier(AccessibilityID.quickInstallReset)
                } else {
                    Button("Delete", role: .destructive) { pendingDelete = profile }
                        .accessibilityIdentifier(AccessibilityID.quickInstallDelete)
                }
            }
        }
        .controlSize(.small)
    }

    private func previewCard(_ profile: QuickInstallProfile) -> some View {
        let text: String
        do {
            let request = QuickInstallRequest(vmID: UUID(uuidString: "00000000-0000-4000-8000-000000000000") ?? UUID(), vmName: "my-vm",
                                              username: "user", passwordHash: "$6$previewsalt$" + String(repeating: "x", count: 86),
                                              ladaPublicKey: QuickInstallSample.publicKey, profile: profile)
            text = QuickInstallGenerator.preview(try QuickInstallGenerator.seed(for: request, defaults: hostDefaults))
        } catch {
            text = error.localizedDescription
        }
        return VStack(alignment: .leading, spacing: 8) {
            NordicSectionHeader("Generated File", subtitle: "For a VM named my-vm with the user “user”; the password hash is hidden and Låda's key is a placeholder.")
            ScrollView(.horizontal) {
                Text(verbatim: text)
                    .font(NordicTheme.monoFontSmall)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: true, vertical: true)
                    .padding(10)
            }
            .background(NordicTheme.codeSurface)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .padding(14)
        .nordicSurface()
    }

    private func delete(_ profile: QuickInstallProfile) {
        pendingDelete = nil
        run {
            try store.delete(profile.id)
            selectedID = QuickInstallProfile.builtIn(profile.type).id
        }
    }

    private func run(_ body: () throws -> Void) {
        failure = nil
        do { try body() } catch { failure = error.localizedDescription }
    }
}

/// Settings → VM Images → Quick Install for custom ISOs: the config type each custom installer
/// reads (off by default, as Låda can't know).
struct QuickInstallCustomImagesCard: View {
    @ObservedObject var appState: AppState
    @State private var failure: String?

    var body: some View {
        let custom = appState.vmImages.library.filter { $0.kind == .linux && $0.catalogID == nil }
        let store = appState.quickInstallProfiles
        VStack(alignment: .leading, spacing: 10) {
            NordicSectionHeader(
                "Quick Install for Custom ISOs",
                subtitle: "Turn it on only for installers that read that config from an attached volume.",
                info: "Ubuntu Server ISOs read autoinstall from a CIDATA volume; Fedora Server, Rocky and AlmaLinux ISOs read ks.cfg from an OEMDRV volume. Others need a boot option Låda can't set.")
            if custom.isEmpty {
                Text("No custom Linux ISOs in the library. Add one with Add Image… above.")
                    .font(.system(size: 12))
                    .foregroundStyle(NordicTheme.secondaryText)
            } else {
                ForEach(custom) { entry in
                    HStack {
                        Text(entry.displayName).font(.system(size: 12.5)).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Picker("Quick Install type", selection: Binding(get: { store.customImageTypes[entry.id] },
                                                                         set: { type in
                            failure = nil
                            do { try store.setType(type, forCustomImage: entry.id) } catch { failure = error.localizedDescription }
                        })) {
                            Text("Off").tag(QuickInstallType?.none)
                            ForEach(QuickInstallType.allCases) { Text($0.title).tag(Optional($0)) }
                        }
                        .labelsHidden()
                        .frame(maxWidth: 260)
                        .accessibilityIdentifier(AccessibilityID.quickInstallCustomImageType)
                    }
                    .frame(minHeight: 32)
                }
            }
            if let failure {
                VMFieldNote(text: failure, tone: .problem)
            }
        }
        .padding(14)
        .nordicSurface()
    }
}
