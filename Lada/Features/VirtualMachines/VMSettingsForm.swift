import Foundation

/// What the Network and Options fields depend on outside the form: the private VM networks, what
/// this Mac supports, other VMs' MAC addresses and the free space for a full-size disk.
struct VMFormEnvironment: Equatable {
    /// Private VM networks: usable, shown greyed out with a reason, or hidden with a reason.
    enum Availability: Equatable {
        case available
        case disabled(String)
        case hidden(String)

        var reason: String? {
            switch self {
            case .available: return nil
            case .disabled(let reason), .hidden(let reason): return reason
            }
        }
    }

    var networks: [VMNetwork] = []
    /// Why this Mac can't use private VM networks (before macOS 26); nil when it can.
    var privateNetworksUnsupportedReason: String?
    /// Why private VM networks are greyed out on a Mac that supports them; see
    /// `VMOptionsForm.privateNetworkDisabledReason`.
    var privateNetworkDisabledReason: String? = VMOptionsForm.privateNetworkDisabledReason
    var nestedVirtualizationSupported = false
    /// Other VMs' names → MAC addresses.
    var macAddressesInUse: [String: String] = [:]
    /// Free space where VM bundles live; nil when unknown (a full-size disk is then refused).
    var availableBytes: Int64?
    /// New VMs: whether the chosen installer image supports Quick Install (nil = not asked).
    var quickInstall: QuickInstallSupport?

    var privateNetworkAvailability: Availability {
        if let reason = privateNetworksUnsupportedReason { return .hidden(reason) }
        if let reason = privateNetworkDisabledReason { return .disabled(reason) }
        return .available
    }

    /// Why the nested virtualization option is hidden, or nil when this Mac supports it.
    var nestedUnavailableReason: String? {
        nestedVirtualizationSupported ? nil : "Nested virtualization needs an M3 chip or later and macOS 15 or later."
    }
}

/// The Network and Options settings of a VM, shared by the New Virtual Machine wizard and the VM's
/// Settings tab: plain values for the controls, the rules in plain words, and `apply(to:)` to write
/// them into a `VMConfig`.
struct VMOptionsForm: Equatable {
    /// Private VM networks are offered on macOS 26 and later. Set a reason here to show them
    /// greyed out with it instead (for example when macOS refuses to create vmnet networks).
    static let privateNetworkDisabledReason: String? = nil

    enum NetworkMode: String, CaseIterable, Identifiable {
        case nat, privateNetwork, none

        var id: String { rawValue }

        var title: String {
            switch self {
            case .nat: return "NAT"
            case .privateNetwork: return "Private VM network"
            case .none: return "None"
            }
        }
    }

    enum Field: Hashable {
        case network, macAddress, display, nestedVirtualization
    }

    static let displayPresets: [(name: String, width: Int, height: Int)] = [
        ("1280 × 800", 1280, 800), ("1920 × 1200", 1920, 1200), ("2560 × 1600", 2560, 1600)
    ]

    var networkMode: NetworkMode = .nat
    /// The VM network chosen in private mode (kept while another mode is picked).
    var privateNetworkID: UUID?
    var customMAC = false
    var macAddress = ""
    var displayWidth = 1920
    var displayHeight = 1200
    /// macOS guests: Retina or not; nil only for macOS VMs made before the option (80 ppi).
    var hiDPI: Bool? = false
    var audioOutput = true
    var audioInput = false
    var startAtLaunch = false
    var attachInstaller = true
    var nestedVirtualization = false
    var serialLog = false
    var diskAllocation: VMDiskAllocation = .sparse

    /// A new VM's defaults.
    init() {}

    /// An existing VM's settings, so `apply(to:)` of an untouched form changes nothing.
    init(config: VMConfig) {
        switch config.network {
        case .nat: networkMode = .nat
        case .none: networkMode = .none
        case .privateNetwork(let id):
            networkMode = .privateNetwork
            privateNetworkID = id
        }
        customMAC = config.macAddress != nil
        macAddress = config.macAddress ?? ""
        displayWidth = config.displayWidth
        displayHeight = config.displayHeight
        hiDPI = config.displayHiDPI
        audioOutput = config.audioOutput
        audioInput = config.audioInput
        startAtLaunch = config.startAtLaunch
        attachInstaller = config.attachInstaller
        nestedVirtualization = config.nestedVirtualization
        serialLog = config.serialLog
        diskAllocation = config.diskAllocation
    }

    /// The chosen network; private mode without a chosen network has none (it's a problem).
    var network: VMNetworkChoice? {
        switch networkMode {
        case .nat: return .nat
        case .none: return VMNetworkChoice.none
        case .privateNetwork: return privateNetworkID.map(VMNetworkChoice.privateNetwork)
        }
    }

    // MARK: Display

    /// The preset matching the size, or nil (Custom).
    var displayPreset: String? {
        Self.displayPresets.first { $0.width == displayWidth && $0.height == displayHeight }?.name
    }

    mutating func choosePreset(_ name: String) {
        guard let preset = Self.displayPresets.first(where: { $0.name == name }) else { return }
        displayWidth = preset.width
        displayHeight = preset.height
    }

    /// What the macOS guest's screen looks like at the chosen density.
    var retinaHint: String {
        switch hiDPI {
        case .some(true): return "Sharp text at 220 ppi; the screen looks like \(displayWidth / 2) × \(displayHeight / 2)."
        case .some(false): return "110 ppi; the screen looks like \(displayWidth) × \(displayHeight)."
        case .none: return "\(VMDisplay.legacyPixelsPerInch) ppi, as Låda used before this option existed."
        }
    }

    // MARK: Rules

    /// What's wrong with one field, in plain words, or nil.
    func problem(for field: Field, kind: VMKind, env: VMFormEnvironment) -> String? {
        switch field {
        case .network:
            guard networkMode == .privateNetwork else { return nil }
            if let reason = env.privateNetworkAvailability.reason { return reason }
            if env.networks.isEmpty { return "Create a VM network first, or choose NAT." }
            guard let id = privateNetworkID, env.networks.contains(where: { $0.id == id }) else { return "Choose a VM network." }
            return nil
        case .macAddress:
            // Without a network device there is no MAC address to check (or store).
            guard customMAC, networkMode != .none else { return nil }
            return ValidationUtils.macAddressProblem(macAddress, usedBy: env.macAddressesInUse)
        case .display:
            return VMConfigurationBuilder.displayProblem(width: displayWidth, height: displayHeight)
        case .nestedVirtualization:
            guard kind == .linux, nestedVirtualization else { return nil }
            return env.nestedUnavailableReason
        }
    }

    /// The Network step's first problem.
    func networkProblem(env: VMFormEnvironment) -> String? {
        problem(for: .network, kind: .linux, env: env) ?? problem(for: .macAddress, kind: .linux, env: env)
    }

    /// The Options step's first problem (the free space for a full-size disk is the wizard's check).
    func optionsProblem(kind: VMKind, env: VMFormEnvironment) -> String? {
        problem(for: .display, kind: kind, env: env) ?? problem(for: .nestedVirtualization, kind: kind, env: env)
    }

    // MARK: Result

    func apply(to config: inout VMConfig) {
        config.network = network ?? VMNetworkChoice.none
        if customMAC && networkMode != .none {
            let trimmed = macAddress.trimmingCharacters(in: .whitespacesAndNewlines)
            config.macAddress = ValidationUtils.normalizedMACAddress(trimmed) ?? trimmed
        } else {
            config.macAddress = nil
        }
        config.displayWidth = displayWidth
        config.displayHeight = displayHeight
        config.displayHiDPI = config.kind == .macOS ? hiDPI : nil
        config.audioOutput = audioOutput
        config.audioInput = audioInput
        config.startAtLaunch = startAtLaunch
        config.attachInstaller = attachInstaller
        config.nestedVirtualization = config.kind == .linux && nestedVirtualization
        config.serialLog = serialLog
        config.diskAllocation = diskAllocation
    }
}

/// The VM page's Settings tab: the wizard's choices for an existing VM, editable while it is
/// stopped. A saved state allows only the name and Start at launch (restoring needs the same
/// hardware); the engine's `updateProblem` has the final word.
struct VMSettingsFormModel: Equatable {
    enum Access: Equatable {
        case editable
        /// Stopped with a saved state.
        case savedState
        /// Running, paused, starting, installing…
        case readOnly

        enum Field { case name, startAtLaunch, hardware }

        func allows(_ field: Field) -> Bool {
            switch self {
            case .editable: return true
            case .savedState: return field != .hardware
            case .readOnly: return false
            }
        }

        var note: String? {
            switch self {
            case .editable: return nil
            case .savedState:
                return "It has a saved state, so only the name and Start at launch can change. Start it and shut it down to change the rest."
            case .readOnly: return "Stop the VM to change these settings. Guest Access changes at any time."
            }
        }
    }

    /// Why Configure… can't open for this VM (gone, or its settings unreadable), or nil.
    static func configureBlockedReason(for vm: VMSummary?) -> String? {
        guard let vm else { return "That virtual machine no longer exists." }
        guard vm.config != nil else { return "Its settings (config.json) can't be read, so there is nothing to configure." }
        return nil
    }

    static func access(for vm: VMSummary) -> Access {
        guard vm.canChangeSettings else { return .readOnly }
        return vm.hasSavedState ? .savedState : .editable
    }

    let original: VMConfig
    var name: String
    var cpus: Int
    var memoryMB: Int
    var shares: [VMShare]
    var rosetta: Bool
    var clipboard: Bool
    var options: VMOptionsForm

    init(config: VMConfig) {
        original = config
        name = config.name
        cpus = config.cpus
        memoryMB = config.memoryMB
        shares = config.shares
        rosetta = config.rosetta
        clipboard = config.clipboard
        options = VMOptionsForm(config: config)
    }

    var memoryGB: Int {
        get { memoryMB / 1024 }
        set { memoryMB = newValue * 1024 }
    }

    var kind: VMKind { original.kind }

    func config() -> VMConfig {
        var config = original
        config.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        config.cpus = cpus
        config.memoryMB = memoryMB
        config.shares = shares
        config.rosetta = kind == .linux && rosetta
        config.clipboard = kind == .linux && clipboard
        options.apply(to: &config)
        return config
    }

    var hasChanges: Bool { config() != original }

    func fieldProblem(_ field: VMOptionsForm.Field, env: VMFormEnvironment) -> String? {
        options.problem(for: field, kind: kind, env: env)
    }

    /// What blocks saving, in plain words, or nil.
    func problem(access: Access, caps: HostCapabilities?, existingNames: Set<String>, env: VMFormEnvironment) -> String? {
        if access == .readOnly { return Access.readOnly.note }
        let changed = config()
        if let problem = original.updateProblem(changed, hasSavedState: access == .savedState) { return problem }
        if let problem = VMConfigurationBuilder.nameProblem(changed.name, existingNames: existingNames.sorted()) { return problem }
        // Only the name or Start when Låda opens changed: nothing to check against this Mac.
        var hardware = changed
        hardware.name = original.name
        hardware.startAtLaunch = original.startAtLaunch
        if hardware == original { return nil }
        if changed.cpus != original.cpus, changed.cpus > VMWizardModel.maxCPUs(caps) {
            return "This Mac allows at most \(VMWizardModel.maxCPUs(caps)) vCPUs per virtual machine."
        }
        if changed.memoryMB != original.memoryMB {
            let minimum = kind == .macOS ? 2 : 1
            if memoryGB < minimum { return "\(kind.displayName) needs at least \(minimum) GB of memory." }
            if memoryGB > VMWizardModel.maxMemoryGB(caps) {
                return "This Mac allows at most \(VMWizardModel.maxMemoryGB(caps)) GB of memory per virtual machine."
            }
        }
        if kind == .linux && changed.rosetta && !original.rosetta && caps.map({ $0.rosetta != .installed }) == true {
            return "Install Rosetta in the This Mac panel first, or turn Rosetta off."
        }
        return options.networkProblem(env: env)
            ?? options.optionsProblem(kind: kind, env: env)
            ?? VMConfigurationBuilder.problem(for: changed, existingNames: existingNames.sorted(), requireInstaller: false)
    }
}

/// Settings → VM Images → VM Networks: which VMs use a network, and whether it may be deleted.
enum VMNetworksCardModel {
    enum Deletion: Equatable {
        case confirm
        /// Refused, with the VMs that use it named.
        case inUse(String)
    }

    /// Names of the VMs set to use the network, sorted.
    static func usedBy(_ networkID: UUID, machines: [VMSummary]) -> [String] {
        machines.filter { $0.config?.network.privateNetworkID == networkID }.map(\.name)
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    static func deletion(of network: VMNetwork, machines: [VMSummary]) -> Deletion {
        let names = usedBy(network.id, machines: machines)
        guard !names.isEmpty else { return .confirm }
        let list = names.count == 1 ? names[0] : names.dropLast().joined(separator: ", ") + " and " + (names.last ?? "")
        let them = names.count == 1 ? "it" : "them"
        let their = names.count == 1 ? "its" : "their"
        return .inUse("“\(network.name)” is used by \(list). Switch \(them) to NAT or another network in \(their) settings first.")
    }

    /// What New VM Network will create, one "Label: value" line each.
    static func summary(name: String, subnet: String, internetAccess: Bool) -> [String] {
        let trimmed = subnet.trimmingCharacters(in: .whitespacesAndNewlines)
        var lines = ["Name: \(name.trimmingCharacters(in: .whitespacesAndNewlines))", "Subnet: \(trimmed)"]
        if let host = VMNetworkStore.vmnetSubnet(trimmed).map({ IPv4.string($0.gateway) }) {
            lines.append(internetAccess ? "This Mac: \(host) (the VMs' gateway)" : "This Mac: \(host)")
        }
        lines.append(internetAccess ? "Internet: Shared through this Mac" : "Internet: None (VMs and this Mac only)")
        return lines
    }

    /// The first free /24 from 192.168.70.0 up, for the New VM Network sheet to start from.
    static func suggestedSubnet(existing: [VMNetwork], containerSubnets: [String]) -> String {
        let taken = existing.map(\.subnet) + containerSubnets
        for third in 70...254 {
            let candidate = "192.168.\(third).0/24"
            if !taken.contains(where: { ValidationUtils.ipv4CIDRsOverlap(candidate, $0) }) { return candidate }
        }
        return "10.70.0.0/24"
    }
}

/// One-line descriptions of a VM's settings, for the wizard's Review step and the VM page.
enum VMSettingsSummary {
    static func network(_ config: VMConfig, networks: [VMNetwork]) -> String {
        switch config.network {
        case .nat: return "NAT (shared with this Mac)"
        case .none: return "None (offline)"
        case .privateNetwork(let id):
            guard let network = networks.first(where: { $0.id == id }) else { return "A private VM network that no longer exists" }
            return "\(network.name) · \(network.subnet) · \(network.modeName)"
        }
    }

    static func display(_ config: VMConfig) -> String {
        let size = "\(config.displayWidth) × \(config.displayHeight)"
        guard config.kind == .macOS else { return size }
        let ppi = config.display.pixelsPerInch
        return config.displayHiDPI == true ? "\(size) · Retina (\(ppi) ppi)" : "\(size) · \(ppi) ppi"
    }

    static func disk(_ config: VMConfig) -> String {
        config.diskAllocation == .sparse ? "\(config.diskGB) GB (grows as the guest writes)"
                                         : "\(config.diskGB) GB (full size, reserved on this Mac)"
    }

    static func audio(_ config: VMConfig) -> String {
        switch (config.audioOutput, config.audioInput) {
        case (true, true): return "Speaker and microphone"
        case (true, false): return "Speaker"
        case (false, true): return "Microphone"
        case (false, false): return "None"
        }
    }

    /// `startAfterCreate`: the wizard's choice; nil on the VM page.
    static func startup(_ config: VMConfig, startAfterCreate: Bool?) -> String {
        switch (startAfterCreate == true, config.startAtLaunch) {
        case (true, true): return "After creating, and when Låda opens"
        case (true, false): return "After creating"
        case (false, true): return "When Låda opens"
        case (false, false): return "Start it yourself"
        }
    }

    static func advanced(_ config: VMConfig) -> String {
        var parts: [String] = []
        if config.kind == .linux && config.nestedVirtualization { parts.append("Nested virtualization") }
        if config.serialLog { parts.append(parts.isEmpty ? "Console log" : "console log") }
        return parts.isEmpty ? "None" : parts.joined(separator: ", ")
    }
}
