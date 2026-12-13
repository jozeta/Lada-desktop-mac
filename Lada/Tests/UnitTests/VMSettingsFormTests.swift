import XCTest
@testable import Lada

// MARK: - Shared form (wizard Network + Options steps, VM Settings tab)

final class VMOptionsFormTests: XCTestCase {
    private let lab = VMNetwork(name: "lab", subnet: "192.168.70.0/24", internetAccess: true)

    private func env(privateNetworks: Bool = true, nested: Bool = true, networks: [VMNetwork]? = nil,
                     macs: [String: String] = [:], disabled: String? = nil) -> VMFormEnvironment {
        VMFormEnvironment(networks: networks ?? [lab],
                          privateNetworksUnsupportedReason: privateNetworks ? nil : "Private VM networks need macOS 26 or later.",
                          privateNetworkDisabledReason: disabled,
                          nestedVirtualizationSupported: nested, macAddressesInUse: macs)
    }

    private func linuxConfig() -> VMConfig {
        VMConfig(id: UUID(), name: "dev", kind: .linux, cpus: 2, memoryMB: 4096, diskGB: 64, shares: [], rosetta: false,
                 clipboard: true, installerPath: "/images/u.iso", displayWidth: 1920, displayHeight: 1200)
    }

    func testNewVMDefaults() {
        let form = VMOptionsForm()
        XCTAssertEqual(form.networkMode, .nat)
        XCTAssertFalse(form.customMAC)
        XCTAssertEqual(form.displayWidth, 1920)
        XCTAssertEqual(form.displayHeight, 1200)
        XCTAssertEqual(form.hiDPI, false, "new VMs set the density explicitly")
        XCTAssertTrue(form.audioOutput)
        XCTAssertFalse(form.audioInput)
        XCTAssertFalse(form.startAtLaunch)
        XCTAssertFalse(form.nestedVirtualization)
        XCTAssertFalse(form.serialLog)
        XCTAssertEqual(form.diskAllocation, .sparse)
        XCTAssertNil(form.networkProblem(env: env()))
        XCTAssertNil(form.optionsProblem(kind: .linux, env: env()))
    }

    func testPrivateNetworkNeedsAChosenExistingNetwork() {
        var form = VMOptionsForm()
        form.networkMode = .privateNetwork
        XCTAssertEqual(form.networkProblem(env: env()), "Choose a VM network.")
        XCTAssertEqual(form.networkProblem(env: env(networks: [])), "Create a VM network first, or choose NAT.")
        form.privateNetworkID = UUID()
        XCTAssertEqual(form.networkProblem(env: env()), "Choose a VM network.", "a deleted network isn't a choice")
        form.privateNetworkID = lab.id
        XCTAssertNil(form.networkProblem(env: env()))
        XCTAssertEqual(form.network, .privateNetwork(lab.id))
    }

    func testPrivateNetworkHiddenBeforeMacOS26AndDisabledByOneFlag() {
        var form = VMOptionsForm()
        form.networkMode = .privateNetwork
        form.privateNetworkID = lab.id
        XCTAssertEqual(env(privateNetworks: false).privateNetworkAvailability, .hidden("Private VM networks need macOS 26 or later."))
        XCTAssertEqual(form.networkProblem(env: env(privateNetworks: false)), "Private VM networks need macOS 26 or later.")
        let blocked = env(disabled: "macOS didn't allow Låda to create private networks.")
        XCTAssertEqual(blocked.privateNetworkAvailability, .disabled("macOS didn't allow Låda to create private networks."))
        XCTAssertEqual(form.networkProblem(env: blocked), "macOS didn't allow Låda to create private networks.")
        XCTAssertEqual(env().privateNetworkAvailability, .available)
        XCTAssertNil(VMOptionsForm.privateNetworkDisabledReason, "on by default; one flag turns it grey")
    }

    func testNoneAndNATMapToTheConfig() {
        var form = VMOptionsForm()
        form.networkMode = .none
        XCTAssertEqual(form.network, VMNetworkChoice.none)
        form.networkMode = .nat
        form.privateNetworkID = lab.id
        XCTAssertEqual(form.network, .nat, "the remembered network only counts in private mode")
    }

    func testCustomMACIsValidated() {
        var form = VMOptionsForm()
        form.customMAC = true
        form.macAddress = ""
        XCTAssertEqual(form.problem(for: .macAddress, kind: .linux, env: env()),
                       "Enter the MAC address as six pairs of hex digits, like 02:1a:2b:3c:4d:5e.")
        form.macAddress = "01:00:5e:00:00:01"
        XCTAssertEqual(form.networkProblem(env: env()),
                       "That's a multicast MAC address (its first byte is odd); use a unicast one, like 02:1a:2b:3c:4d:5e.")
        form.macAddress = "02:1A:2B:3C:4D:5E"
        XCTAssertEqual(form.networkProblem(env: env(macs: ["web": "02:1a:2b:3c:4d:5e"])),
                       "“web” already uses 02:1a:2b:3c:4d:5e; each virtual machine needs its own MAC address.")
        XCTAssertNil(form.networkProblem(env: env()))
        var config = linuxConfig()
        form.apply(to: &config)
        XCTAssertEqual(config.macAddress, "02:1a:2b:3c:4d:5e", "stored normalized")
        form.customMAC = false
        form.apply(to: &config)
        XCTAssertNil(config.macAddress, "automatic")
    }

    func testACustomMACIsIgnoredWithoutANetwork() {
        var form = VMOptionsForm()
        form.customMAC = true
        form.macAddress = "not a mac"
        form.networkMode = .none
        XCTAssertNil(form.networkProblem(env: env()), "no network device, no MAC to check")
        var config = linuxConfig()
        form.apply(to: &config)
        XCTAssertNil(config.macAddress)
    }

    func testDisplayPresetsAndCustomBounds() {
        var form = VMOptionsForm()
        XCTAssertEqual(form.displayPreset, "1920 × 1200")
        form.choosePreset("2560 × 1600")
        XCTAssertEqual(form.displayWidth, 2560)
        XCTAssertEqual(form.displayHeight, 1600)
        form.displayWidth = 2000
        XCTAssertNil(form.displayPreset, "a size no preset has is Custom")
        form.displayWidth = 7000
        XCTAssertEqual(form.problem(for: .display, kind: .linux, env: env()), "Use a display of at most 6016 × 3384.")
        XCTAssertEqual(form.optionsProblem(kind: .linux, env: env()), "Use a display of at most 6016 × 3384.")
        form.displayWidth = 600
        XCTAssertEqual(form.problem(for: .display, kind: .linux, env: env()), "Use a display of at least 640 × 480.")
    }

    func testNestedVirtualizationOnlyWhereSupported() {
        var form = VMOptionsForm()
        form.nestedVirtualization = true
        XCTAssertNil(form.optionsProblem(kind: .linux, env: env()))
        XCTAssertNotNil(env(nested: false).nestedUnavailableReason)
        XCTAssertEqual(form.problem(for: .nestedVirtualization, kind: .linux, env: env(nested: false)), env(nested: false).nestedUnavailableReason)
        XCTAssertNil(env().nestedUnavailableReason)
        var mac = linuxConfig()
        mac.kind = .macOS
        form.apply(to: &mac)
        XCTAssertFalse(mac.nestedVirtualization, "macOS guests never get it")
        XCTAssertNil(form.problem(for: .nestedVirtualization, kind: .macOS, env: env(nested: false)), "ignored for macOS")
    }

    func testApplyMapsEveryField() {
        var form = VMOptionsForm()
        form.networkMode = .privateNetwork
        form.privateNetworkID = lab.id
        form.choosePreset("2560 × 1600")
        form.hiDPI = true
        form.audioOutput = false
        form.audioInput = true
        form.startAtLaunch = true
        form.attachInstaller = false
        form.nestedVirtualization = true
        form.serialLog = true
        form.diskAllocation = .full
        var config = linuxConfig()
        form.apply(to: &config)
        XCTAssertEqual(config.network, .privateNetwork(lab.id))
        XCTAssertEqual(config.displayWidth, 2560)
        XCTAssertEqual(config.displayHeight, 1600)
        XCTAssertNil(config.displayHiDPI, "Linux scales itself")
        XCTAssertFalse(config.audioOutput)
        XCTAssertTrue(config.audioInput)
        XCTAssertTrue(config.startAtLaunch)
        XCTAssertFalse(config.attachInstaller)
        XCTAssertTrue(config.nestedVirtualization)
        XCTAssertTrue(config.serialLog)
        XCTAssertEqual(config.diskAllocation, .full)
        config.kind = .macOS
        form.apply(to: &config)
        XCTAssertEqual(config.displayHiDPI, true)
    }

    func testFormRoundTripsAConfigUnchanged() {
        var old = linuxConfig()
        old.kind = .macOS
        old.installerPath = nil
        old.audioOutput = false // as decoded from a 1.23 bundle
        XCTAssertNil(old.displayHiDPI)
        let form = VMOptionsForm(config: old)
        XCTAssertNil(form.hiDPI, "an old macOS VM keeps Låda's earlier density until changed")
        var copy = old
        form.apply(to: &copy)
        XCTAssertEqual(copy, old)

        var custom = linuxConfig()
        custom.network = .privateNetwork(lab.id)
        custom.macAddress = "02:00:00:00:00:07"
        custom.displayWidth = 1440
        custom.displayHeight = 900
        let customForm = VMOptionsForm(config: custom)
        XCTAssertEqual(customForm.networkMode, .privateNetwork)
        XCTAssertTrue(customForm.customMAC)
        XCTAssertEqual(customForm.macAddress, "02:00:00:00:00:07")
        var customCopy = custom
        customForm.apply(to: &customCopy)
        XCTAssertEqual(customCopy, custom)
    }

    func testRetinaHintSaysWhatTheGuestLooksLike() {
        var form = VMOptionsForm()
        form.choosePreset("2560 × 1600")
        form.hiDPI = true
        XCTAssertEqual(form.retinaHint, "Sharp text at 220 ppi; the screen looks like 1280 × 800.")
        form.hiDPI = false
        XCTAssertEqual(form.retinaHint, "110 ppi; the screen looks like 2560 × 1600.")
        form.hiDPI = nil
        XCTAssertEqual(form.retinaHint, "80 ppi, as Låda used before this option existed.")
    }
}

// MARK: - Wizard

final class VMWizardNetworkOptionsTests: XCTestCase {
    private let lab = VMNetwork(name: "lab", subnet: "192.168.70.0/24", internetAccess: true)

    private func caps(nested: Bool = true) -> HostCapabilities {
        HostCapabilities(
            chip: "Apple M3", isAppleSilicon: true, macOSMajor: 26, macOSMinor: 2, macOSPatch: 0,
            processorCount: 8, physicalMemoryBytes: 16 * 1_073_741_824,
            virtualizationSupported: true, hasVirtualizationEntitlement: true,
            nestedVirtualizationSupported: nested, rosetta: .installed,
            maxVMCPUs: 8, maxVMMemoryBytes: 12 * 1_073_741_824, runtimeVersion: nil)
    }

    private func env(available: Int64? = 500 * 1_073_741_824) -> VMFormEnvironment {
        VMFormEnvironment(networks: [lab], privateNetworksUnsupportedReason: nil, nestedVirtualizationSupported: true,
                          availableBytes: available)
    }

    private func ready() -> VMWizardModel {
        var model = VMWizardModel()
        model.name = "dev"
        model.image = .catalog("ubuntu-26.04-desktop")
        return model
    }

    func testStepsInOrder() {
        XCTAssertEqual(VMWizardModel.Step.allCases.map(\.title), ["System", "Resources", "Network", "Sharing", "Options", "Review"])
    }

    func testNetworkStepBlocksOnItsProblems() {
        var model = ready()
        XCTAssertNil(model.problem(for: .network, caps: caps(), existingNames: [], env: env()))
        model.options.networkMode = .privateNetwork
        XCTAssertEqual(model.problem(for: .network, caps: caps(), existingNames: [], env: env()), "Choose a VM network.")
        model.goTo(.resources)
        model.goTo(.network)
        XCTAssertFalse(model.canAdvance(caps: caps(), existingNames: [], env: env()))
        XCTAssertFalse(model.canGoTo(.sharing, caps: caps(), existingNames: [], env: env()))
        model.options.privateNetworkID = lab.id
        XCTAssertTrue(model.canGoTo(.sharing, caps: caps(), existingNames: [], env: env()))
        XCTAssertNil(model.problem(for: .review, caps: caps(), existingNames: [], env: env()))
    }

    func testOptionsStepChecksDisplayAndFullDiskSpace() {
        var model = ready()
        model.diskGB = 64
        model.options.diskAllocation = .full
        XCTAssertNil(model.problem(for: .options, caps: caps(), existingNames: [], env: env()))
        XCTAssertEqual(model.problem(for: .options, caps: caps(), existingNames: [], env: env(available: 20 * 1_073_741_824)),
                       "A full-size 64 GB disk needs 64 GB free; only 20 GB is free. Use a smaller or sparse disk, or free up space.")
        model.options.diskAllocation = .sparse
        XCTAssertNil(model.problem(for: .options, caps: caps(), existingNames: [], env: env(available: nil)), "sparse needs no check")
        model.options.displayHeight = 4000
        XCTAssertEqual(model.problem(for: .options, caps: caps(), existingNames: [], env: env()), "Use a display of at most 6016 × 3384.")
        XCTAssertEqual(model.problem(for: .review, caps: caps(), existingNames: [], env: env()), "Use a display of at most 6016 × 3384.")
    }

    func testNestedNeedsTheMacToSupportIt() {
        var model = ready()
        model.options.nestedVirtualization = true
        var noNested = env()
        noNested.nestedVirtualizationSupported = false
        XCTAssertEqual(model.problem(for: .options, caps: caps(nested: false), existingNames: [], env: noNested), noNested.nestedUnavailableReason)
    }

    func testConfigMapsEveryNewField() {
        var model = ready()
        model.options.networkMode = .privateNetwork
        model.options.privateNetworkID = lab.id
        model.options.customMAC = true
        model.options.macAddress = "02:AA:BB:CC:DD:EE"
        model.options.choosePreset("1280 × 800")
        model.options.audioInput = true
        model.options.startAtLaunch = true
        model.options.nestedVirtualization = true
        model.options.serialLog = true
        model.options.diskAllocation = .full
        let config = model.config(id: UUID(), installerPath: "/images/u.iso")
        XCTAssertEqual(config.network, .privateNetwork(lab.id))
        XCTAssertEqual(config.macAddress, "02:aa:bb:cc:dd:ee")
        XCTAssertEqual(config.displayWidth, 1280)
        XCTAssertEqual(config.displayHeight, 800)
        XCTAssertNil(config.displayHiDPI)
        XCTAssertTrue(config.audioOutput)
        XCTAssertTrue(config.audioInput)
        XCTAssertTrue(config.startAtLaunch)
        XCTAssertTrue(config.attachInstaller, "a new Linux VM boots its installer")
        XCTAssertTrue(config.nestedVirtualization)
        XCTAssertTrue(config.serialLog)
        XCTAssertEqual(config.diskAllocation, .full)
    }

    func testNewMacOSVMGetsAnExplicitDensity() {
        var model = VMWizardModel()
        model.kind = .macOS
        XCTAssertEqual(model.config(id: UUID(), installerPath: nil).displayHiDPI, false)
        model.options.hiDPI = true
        XCTAssertEqual(model.config(id: UUID(), installerPath: nil).displayHiDPI, true)
    }

    func testStartAfterCreateDefaultsOnAndIsLinuxOnly() {
        var model = ready()
        XCTAssertTrue(model.startAfterCreate)
        model.startAfterCreate = false
        XCTAssertFalse(model.effectiveStartAfterCreate)
        model.kind = .macOS
        XCTAssertTrue(model.effectiveStartAfterCreate, "macOS installs either way")
    }
}

// MARK: - VM Settings tab

final class VMSettingsFormModelTests: XCTestCase {
    private func config(kind: VMKind = .linux, installer: String? = "/images/u.iso") -> VMConfig {
        VMConfig(id: UUID(), name: "dev", kind: kind, cpus: 2, memoryMB: 4096, diskGB: 64, shares: [], rosetta: false,
                 clipboard: true, installerPath: installer, displayWidth: 1920, displayHeight: 1200)
    }

    private func summary(_ config: VMConfig, state: VMState = .stopped, saved: Bool = false) -> VMSummary {
        VMSummary(id: config.id, config: config, bundleURL: URL(fileURLWithPath: "/tmp/x.ladavm"), state: state, hasSavedState: saved)
    }

    private let env = VMFormEnvironment(networks: [], privateNetworksUnsupportedReason: nil, nestedVirtualizationSupported: true)

    func testConfigureNeedsReadableSettings() {
        let base = config()
        XCTAssertNil(VMSettingsFormModel.configureBlockedReason(for: summary(base)))
        XCTAssertNil(VMSettingsFormModel.configureBlockedReason(for: summary(base, state: .running)), "read-only, but it opens")
        let damaged = VMSummary(id: UUID(), config: nil, bundleURL: URL(fileURLWithPath: "/tmp/x.ladavm"), damageReason: "config.json is unreadable")
        XCTAssertEqual(VMSettingsFormModel.configureBlockedReason(for: damaged),
                       "Its settings (config.json) can't be read, so there is nothing to configure.")
        XCTAssertEqual(VMSettingsFormModel.configureBlockedReason(for: nil), "That virtual machine no longer exists.")
    }

    func testAccessFollowsTheVMsState() {
        let base = config()
        XCTAssertEqual(VMSettingsFormModel.access(for: summary(base)), .editable)
        XCTAssertEqual(VMSettingsFormModel.access(for: summary(base, state: .waitingForImage("x"))), .editable)
        XCTAssertEqual(VMSettingsFormModel.access(for: summary(base, state: .running)), .readOnly)
        XCTAssertEqual(VMSettingsFormModel.access(for: summary(base, state: .paused)), .readOnly)
        XCTAssertEqual(VMSettingsFormModel.access(for: summary(base, saved: true)), .savedState)
        XCTAssertEqual(VMSettingsFormModel.Access.readOnly.note, "Stop the VM to change these settings. Guest Access changes at any time.")
        XCTAssertNil(VMSettingsFormModel.Access.editable.note)
        XCTAssertNotNil(VMSettingsFormModel.Access.savedState.note)
    }

    func testOnlyNameAndStartAtLaunchUnderASavedState() {
        XCTAssertTrue(VMSettingsFormModel.Access.savedState.allows(.name))
        XCTAssertTrue(VMSettingsFormModel.Access.savedState.allows(.startAtLaunch))
        XCTAssertFalse(VMSettingsFormModel.Access.savedState.allows(.hardware))
        XCTAssertTrue(VMSettingsFormModel.Access.editable.allows(.hardware))
        XCTAssertFalse(VMSettingsFormModel.Access.readOnly.allows(.name))
    }

    func testUnchangedFormHasNoChangesAndNoProblem() {
        let form = VMSettingsFormModel(config: config())
        XCTAssertFalse(form.hasChanges)
        XCTAssertEqual(form.config(), form.original)
        XCTAssertNil(form.problem(access: .editable, caps: nil, existingNames: [], env: env))
    }

    func testEditsMapToTheConfig() {
        var form = VMSettingsFormModel(config: config())
        form.name = " renamed "
        form.cpus = 4
        form.memoryGB = 8
        form.rosetta = true
        form.options.networkMode = .none
        form.options.audioInput = true
        XCTAssertTrue(form.hasChanges)
        let changed = form.config()
        XCTAssertEqual(changed.name, "renamed")
        XCTAssertEqual(changed.cpus, 4)
        XCTAssertEqual(changed.memoryMB, 8192)
        XCTAssertTrue(changed.rosetta)
        XCTAssertEqual(changed.network, VMNetworkChoice.none)
        XCTAssertTrue(changed.audioInput)
        XCTAssertEqual(changed.diskGB, 64)
    }

    func testReadOnlyAndSavedStateRules() {
        var form = VMSettingsFormModel(config: config())
        form.cpus = 4
        XCTAssertEqual(form.problem(access: .readOnly, caps: nil, existingNames: [], env: env), "Stop the VM to change these settings. Guest Access changes at any time.")
        XCTAssertEqual(form.problem(access: .savedState, caps: nil, existingNames: [], env: env),
                       "It has a saved state, which only restores with the same hardware. Start it and shut it down first.")
        var launch = VMSettingsFormModel(config: config())
        launch.options.startAtLaunch = true
        launch.name = "other"
        XCTAssertNil(launch.problem(access: .savedState, caps: nil, existingNames: [], env: env))
    }

    func testDuplicateNameAndOldOversizedDisplayAreShownOnTheirFields() {
        var big = config(kind: .macOS, installer: nil)
        big.displayWidth = 7680
        big.displayHeight = 4320
        var form = VMSettingsFormModel(config: big)
        XCTAssertEqual(form.fieldProblem(.display, env: env), "Use a display of at most 6016 × 3384.")
        XCTAssertEqual(form.problem(access: .editable, caps: nil, existingNames: [], env: env), "Use a display of at most 6016 × 3384.")
        form.options.choosePreset("2560 × 1600")
        XCTAssertNil(form.fieldProblem(.display, env: env))
        form.name = "Web"
        XCTAssertEqual(form.problem(access: .editable, caps: nil, existingNames: ["web"], env: env), "A virtual machine called Web already exists.")
    }

    func testRenamingIgnoresHardwareTheHostCantCheck() {
        var nested = config()
        nested.nestedVirtualization = true
        var form = VMSettingsFormModel(config: nested)
        let unknownHost = VMFormEnvironment(networks: [], privateNetworksUnsupportedReason: nil, nestedVirtualizationSupported: false)
        form.name = "renamed"
        form.options.startAtLaunch = true
        XCTAssertNil(form.problem(access: .editable, caps: nil, existingNames: [], env: unknownHost),
                     "only the name and Start when Låda opens changed: nothing to check against the hardware")
        form.cpus = 3
        XCTAssertEqual(form.problem(access: .editable, caps: nil, existingNames: [], env: unknownHost), unknownHost.nestedUnavailableReason)
    }

    func testDetachedInstallerDoesNotBlockEditing() {
        var form = VMSettingsFormModel(config: config(installer: nil))
        form.cpus = 3
        XCTAssertNil(form.problem(access: .editable, caps: nil, existingNames: [], env: env))
    }

    @MainActor
    func testMockServiceSavesALinuxVMWithoutItsInstaller() async throws {
        let service = MockVirtualMachineService()
        let base = config(installer: "/images/u.iso")
        try await service.create(base)
        try await service.detachInstaller(id: base.id)
        var form = VMSettingsFormModel(config: try XCTUnwrap(service.machine(base.id)?.config))
        form.cpus = 3
        try await service.updateConfig(form.config())
        XCTAssertEqual(service.machine(base.id)?.config?.cpus, 3)
    }
}

// MARK: - Settings → VM Networks

final class VMNetworksCardModelTests: XCTestCase {
    private func vm(_ name: String, network: VMNetworkChoice) -> VMSummary {
        let config = VMConfig(id: UUID(), name: name, kind: .linux, cpus: 2, memoryMB: 2048, diskGB: 16, shares: [], rosetta: false,
                              clipboard: false, installerPath: nil, displayWidth: 1280, displayHeight: 800, network: network)
        return VMSummary(id: config.id, config: config, bundleURL: URL(fileURLWithPath: "/tmp/\(name).ladavm"))
    }

    func testUsedByNamesTheVMsSorted() {
        let lab = VMNetwork(name: "lab", subnet: "192.168.70.0/24", internetAccess: true)
        let machines = [vm("web", network: .privateNetwork(lab.id)), vm("db", network: .privateNetwork(lab.id)),
                        vm("other", network: .nat)]
        XCTAssertEqual(VMNetworksCardModel.usedBy(lab.id, machines: machines), ["db", "web"])
    }

    func testDeleteIsRefusedWhileVMsUseIt() {
        let lab = VMNetwork(name: "lab", subnet: "192.168.70.0/24", internetAccess: true)
        let machines = [vm("web", network: .privateNetwork(lab.id)), vm("db", network: .privateNetwork(lab.id))]
        XCTAssertEqual(VMNetworksCardModel.deletion(of: lab, machines: machines),
                       .inUse("“lab” is used by db and web. Switch them to NAT or another network in their settings first."))
        XCTAssertEqual(VMNetworksCardModel.deletion(of: lab, machines: [vm("one", network: .privateNetwork(lab.id))]),
                       .inUse("“lab” is used by one. Switch it to NAT or another network in its settings first."))
        XCTAssertEqual(VMNetworksCardModel.deletion(of: lab, machines: [vm("web", network: .nat)]), .confirm)
    }

    @MainActor
    func testMockServiceRefusesRemovalWhileUsed() throws {
        let service = MockVMNetworkService()
        let lab = try service.add(name: "lab", subnet: "192.168.70.0/24", internetAccess: true, containerSubnets: [])
        XCTAssertThrowsError(try service.remove(id: lab.id, usedBy: ["web"]))
        try service.remove(id: lab.id, usedBy: [])
        XCTAssertTrue(service.networks.isEmpty)
    }

    func testNewNetworkSummary() {
        XCTAssertEqual(VMNetworksCardModel.summary(name: " lab ", subnet: "192.168.70.0/24", internetAccess: true),
                       [("Name", "lab"), ("Subnet", "192.168.70.0/24"), ("This Mac", "192.168.70.1 (the VMs' gateway)"),
                        ("Internet", "Shared through this Mac")].map { "\($0.0): \($0.1)" })
        XCTAssertEqual(VMNetworksCardModel.summary(name: "iso", subnet: "10.20.0.0/24", internetAccess: false),
                       ["Name: iso", "Subnet: 10.20.0.0/24", "This Mac: 10.20.0.1", "Internet: None (VMs and this Mac only)"])
        XCTAssertEqual(VMNetworksCardModel.summary(name: "x", subnet: "nope", internetAccess: true),
                       ["Name: x", "Subnet: nope", "Internet: Shared through this Mac"])
    }

    func testSuggestedSubnetAvoidsTakenRanges() {
        let taken = [VMNetwork(name: "a", subnet: "192.168.70.0/24", internetAccess: true)]
        XCTAssertEqual(VMNetworksCardModel.suggestedSubnet(existing: taken, containerSubnets: ["192.168.71.0/24"]), "192.168.72.0/24")
        XCTAssertEqual(VMNetworksCardModel.suggestedSubnet(existing: [], containerSubnets: []), "192.168.70.0/24")
    }
}

// MARK: - Summary lines (Review step, VM page)

final class VMSettingsSummaryTests: XCTestCase {
    private func config() -> VMConfig {
        VMConfig(id: UUID(), name: "dev", kind: .linux, cpus: 2, memoryMB: 4096, diskGB: 64, shares: [], rosetta: false,
                 clipboard: true, installerPath: nil, displayWidth: 1920, displayHeight: 1200)
    }

    func testNetworkLines() {
        let lab = VMNetwork(name: "lab", subnet: "192.168.70.0/24", internetAccess: false)
        var vm = config()
        XCTAssertEqual(VMSettingsSummary.network(vm, networks: []), "NAT (shared with this Mac)")
        vm.network = .none
        XCTAssertEqual(VMSettingsSummary.network(vm, networks: []), "None (offline)")
        vm.network = .privateNetwork(lab.id)
        XCTAssertEqual(VMSettingsSummary.network(vm, networks: [lab]), "lab · 192.168.70.0/24 · Host-only")
        XCTAssertEqual(VMSettingsSummary.network(vm, networks: []), "A private VM network that no longer exists")
    }

    func testDisplayAudioStartupAdvancedLines() {
        var vm = config()
        XCTAssertEqual(VMSettingsSummary.display(vm), "1920 × 1200")
        vm.kind = .macOS
        vm.displayHiDPI = true
        XCTAssertEqual(VMSettingsSummary.display(vm), "1920 × 1200 · Retina (220 ppi)")
        vm.displayHiDPI = nil
        XCTAssertEqual(VMSettingsSummary.display(vm), "1920 × 1200 · 80 ppi")
        XCTAssertEqual(VMSettingsSummary.audio(vm), "Speaker")
        vm.audioInput = true
        XCTAssertEqual(VMSettingsSummary.audio(vm), "Speaker and microphone")
        vm.audioOutput = false
        vm.audioInput = false
        XCTAssertEqual(VMSettingsSummary.audio(vm), "None")
        XCTAssertEqual(VMSettingsSummary.startup(vm, startAfterCreate: nil), "Start it yourself")
        vm.startAtLaunch = true
        XCTAssertEqual(VMSettingsSummary.startup(vm, startAfterCreate: true), "After creating, and when Låda opens")
        XCTAssertEqual(VMSettingsSummary.advanced(vm), "None")
        vm.kind = .linux
        vm.nestedVirtualization = true
        vm.serialLog = true
        XCTAssertEqual(VMSettingsSummary.advanced(vm), "Nested virtualization, console log")
        XCTAssertEqual(VMSettingsSummary.disk(vm), "64 GB (grows as the guest writes)")
        vm.diskAllocation = .full
        XCTAssertEqual(VMSettingsSummary.disk(vm), "64 GB (full size, reserved on this Mac)")
    }
}
