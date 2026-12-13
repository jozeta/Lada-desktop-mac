import Foundation

/// The New Virtual Machine wizard's choices and per-step validation, kept free of views so every
/// rule can be tested. Memory is chosen in GB; `config` converts it to `memoryMB`.
struct VMWizardModel: Equatable {
    enum Step: Int, CaseIterable, Comparable {
        case system, resources, network, sharing, options, review

        var title: String {
            switch self {
            case .system: return "System"
            case .resources: return "Resources"
            case .network: return "Network"
            case .sharing: return "Sharing"
            case .options: return "Options"
            case .review: return "Review"
            }
        }

        static func < (lhs: Step, rhs: Step) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    private(set) var step: Step = .system
    /// The furthest step reached: every step before it is completed and can be clicked again.
    private(set) var furthest: Step = .system

    /// Changing the kind drops an image of the other kind (each image installs one kind) and raises
    /// memory and disk to what a macOS guest needs.
    var kind: VMKind = .linux {
        didSet {
            guard kind != oldValue else { return }
            image = nil
            if kind == .macOS {
                memoryGB = max(memoryGB, 8)
                diskGB = max(diskGB, 80)
            }
        }
    }
    var name = ""
    var image: VMImageChoice?
    var cpus = 4
    var memoryGB = 4
    var diskGB = 64
    var shares: [VMShare] = []
    var rosetta = false
    var clipboard = true
    /// Network, display, audio, startup and advanced choices (shared with the VM Settings tab).
    var options = VMOptionsForm()
    /// Start a Linux VM once its installer is attached; not stored in the VM.
    var startAfterCreate = true
    var quickInstall = QuickInstallDraft()

    /// Quick Install is on and the chosen image supports it.
    func usesQuickInstall(_ env: VMFormEnvironment) -> Bool {
        kind == .linux && quickInstall.enabled && env.quickInstall?.type != nil
    }

    /// macOS always installs as soon as its image is ready, so the option is Linux-only.
    var effectiveStartAfterCreate: Bool { kind == .macOS || startAfterCreate }

    // MARK: Limits

    /// The framework allows more vCPUs than the Mac has cores; more than the cores only slows things.
    static func maxCPUs(_ caps: HostCapabilities?) -> Int {
        max(1, min(caps?.maxVMCPUs ?? .max, caps?.processorCount ?? ProcessInfo.processInfo.processorCount))
    }

    static func maxMemoryGB(_ caps: HostCapabilities?) -> Int {
        max(2, Int((caps?.maxVMMemoryBytes ?? ProcessInfo.processInfo.physicalMemory) / 1_073_741_824))
    }

    var minimumMemoryGB: Int { kind == .macOS ? 2 : 1 }
    var minimumDiskGB: Int { kind == .macOS ? VMConfigurationBuilder.macOSMinimumDiskGB : VMConfigurationBuilder.linuxMinimumDiskGB }

    /// Keeps CPUs and memory within what this Mac allows.
    mutating func clamp(to caps: HostCapabilities?) {
        cpus = min(max(cpus, 1), Self.maxCPUs(caps))
        memoryGB = min(max(memoryGB, minimumMemoryGB), Self.maxMemoryGB(caps))
    }

    // MARK: Validation

    /// What keeps `step` from being finished, in plain words, or nil. Review reports the first
    /// problem of any step, so Create is only enabled when everything is valid. A Mac that can't
    /// run VMs reports its blocker on every step.
    func problem(for step: Step, caps: HostCapabilities?, existingNames: Set<String>,
                 env: VMFormEnvironment = VMFormEnvironment()) -> String? {
        if let blocker = caps?.vmBlocker { return blocker }
        switch step {
        case .system:
            if kind == .macOS, let feature = caps?.feature("macOSGuests"), !feature.isAvailable { return feature.detail }
            // In the order the fields are shown: Name, then the image.
            if let problem = VMConfigurationBuilder.nameProblem(name, existingNames: existingNames.sorted()) { return problem }
            if image == nil { return "Choose an installer image." }
            if usesQuickInstall(env) {
                return QuickInstallValidation.usernameProblem(quickInstall.username)
                    ?? QuickInstallValidation.passwordProblem(quickInstall.password, confirm: quickInstall.confirm)
            }
            return nil
        case .resources:
            let maxCPUs = Self.maxCPUs(caps)
            let maxMemory = Self.maxMemoryGB(caps)
            if cpus < 1 { return "Give it at least 1 CPU." }
            if cpus > maxCPUs { return "This Mac allows at most \(maxCPUs) vCPUs per virtual machine." }
            if memoryGB < minimumMemoryGB { return "\(kind.displayName) needs at least \(minimumMemoryGB) GB of memory." }
            if memoryGB > maxMemory { return "This Mac allows at most \(maxMemory) GB of memory per virtual machine." }
            if diskGB < minimumDiskGB { return "Give the disk at least \(minimumDiskGB) GB." }
            return nil
        case .network:
            return options.networkProblem(env: env)
        case .sharing:
            if kind == .linux && rosetta && caps?.rosetta != .installed {
                return "Install Rosetta in the This Mac panel first, or turn Rosetta off."
            }
            for share in shares where !share.path.hasPrefix("/") {
                return "Shared folder “\(share.path)” isn't a full path."
            }
            return nil
        case .options:
            if let problem = options.optionsProblem(kind: kind, env: env) { return problem }
            return VMBundle.diskSpaceProblem(sizeGB: diskGB, allocation: options.diskAllocation, availableBytes: env.availableBytes)
        case .review:
            for earlier in Step.allCases where earlier != .review {
                if let problem = problem(for: earlier, caps: caps, existingNames: existingNames, env: env) { return problem }
            }
            return nil
        }
    }

    func canAdvance(caps: HostCapabilities?, existingNames: Set<String>, env: VMFormEnvironment = VMFormEnvironment()) -> Bool {
        problem(for: step, caps: caps, existingNames: existingNames, env: env) == nil
    }

    // MARK: Navigation

    func isCompleted(_ target: Step) -> Bool { target < furthest }

    /// Moves to a step reached before, or to the next one. Anything further ahead is ignored.
    mutating func goTo(_ target: Step) {
        guard target <= furthest || target.rawValue == step.rawValue + 1 else { return }
        step = target
        furthest = max(furthest, target)
    }

    /// Whether the step list may jump to `target`: back always, ahead only to a step reached
    /// before (or the next one) and only past steps that are valid.
    func canGoTo(_ target: Step, caps: HostCapabilities?, existingNames: Set<String>,
                 env: VMFormEnvironment = VMFormEnvironment()) -> Bool {
        if target <= step { return true }
        guard target <= furthest || target.rawValue == step.rawValue + 1 else { return false }
        return Step.allCases.filter { $0 >= step && $0 < target }
            .allSatisfy { problem(for: $0, caps: caps, existingNames: existingNames, env: env) == nil }
    }

    // MARK: Result

    /// "Downloads 17.8 GB first, then installs macOS" when the chosen image isn't in the library
    /// yet (or its file is gone); the size only when the catalog reports one.
    func downloadNote(catalog: [VMImageCatalogEntry], library: [VMImageLibraryEntry],
                      isMissing: (VMImageLibraryEntry) -> Bool) -> String? {
        guard case .catalog(let catalogID)? = image else { return nil }
        if let stored = VMImageLibraryEntry.matching(catalogID: catalogID, catalog: catalog, library: library),
           !isMissing(stored) { return nil }
        guard let entry = catalog.first(where: { $0.id == catalogID }) else { return nil }
        let what = entry.sizeBytes.map(Self.sizeText) ?? "the image"
        let then = entry.kind == .macOS ? "installs macOS" : "starts the installer"
        return "Downloads \(what) first, then \(then)"
    }

    func config(id: UUID, installerPath: String?) -> VMConfig {
        var config = VMConfig(id: id, name: name.trimmingCharacters(in: .whitespacesAndNewlines), kind: kind,
                              cpus: cpus, memoryMB: memoryGB * 1024, diskGB: diskGB, shares: shares,
                              rosetta: kind == .linux && rosetta, clipboard: kind == .linux && clipboard,
                              installerPath: kind == .linux ? installerPath : nil,
                              displayWidth: options.displayWidth, displayHeight: options.displayHeight)
        var choices = options
        // A new VM boots its installer; the density is set explicitly for every new macOS VM.
        choices.attachInstaller = true
        choices.hiDPI = choices.hiDPI ?? false
        choices.apply(to: &config)
        return config
    }

    /// Decimal gigabytes with one decimal, as the image hosts report sizes ("17.8 GB").
    static func sizeText(_ bytes: Int64) -> String {
        String(format: "%.1f GB", Double(bytes) / 1_000_000_000)
    }
}

/// The wizard's Quick Install fields. The password lives only here, in memory, until it is hashed
/// when the VM is created; descriptions never show it.
struct QuickInstallDraft: Equatable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    var enabled = false
    var username = ""
    var password = ""
    var confirm = ""
    /// nil = the default profile for the image's type.
    var profileID: UUID?

    var description: String { "QuickInstallDraft(enabled: \(enabled), username: \(username), password: <hidden>)" }
    var debugDescription: String { description }
    var customMirror: Mirror { Mirror(self, children: ["enabled": enabled, "username": username]) }
}
