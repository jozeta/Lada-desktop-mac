import XCTest
@testable import Lada

// MARK: - Config coding

final class VMConfigSettingsTests: XCTestCase {
    /// A `config.json` as Låda 1.23 wrote it: none of the network, display, audio, startup or
    /// advanced keys.
    private let legacyJSON = """
    {"clipboard":true,"cpus":4,"diskGB":64,"displayHeight":1200,"displayWidth":1920,
     "id":"7A1F0C55-2B1E-4B7A-9C11-0000000000AA","installerPath":"/Users/demo/ubuntu.iso",
     "kind":"linux","memoryMB":4096,"name":"old-vm","rosetta":false,"shares":[]}
    """

    func testOldConfigDecodesWithTodaysBehaviour() throws {
        let config = try JSONDecoder().decode(VMConfig.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(config.network, .nat)
        XCTAssertNil(config.macAddress)
        XCTAssertNil(config.displayHiDPI)
        XCTAssertEqual(config.display.pixelsPerInch, 80, "old macOS VMs keep the density Låda always used")
        XCTAssertFalse(config.audioOutput, "old VMs had no sound device")
        XCTAssertFalse(config.audioInput)
        XCTAssertFalse(config.startAtLaunch)
        XCTAssertTrue(config.attachInstaller)
        XCTAssertFalse(config.nestedVirtualization)
        XCTAssertFalse(config.serialLog)
        XCTAssertEqual(config.diskAllocation, .sparse)
    }

    func testNewConfigDefaultsTurnTheSpeakerOn() {
        let config = VMConfigTests.linux()
        XCTAssertTrue(config.audioOutput)
        XCTAssertFalse(config.audioInput)
        XCTAssertEqual(config.network, .nat)
        XCTAssertTrue(config.attachInstaller)
    }

    func testEveryNewFieldRoundTrips() throws {
        var config = VMConfigTests.linux()
        config.network = .privateNetwork(UUID())
        config.macAddress = "02:11:22:33:44:55"
        config.displayHiDPI = true
        config.audioOutput = false
        config.audioInput = true
        config.startAtLaunch = true
        config.attachInstaller = false
        config.nestedVirtualization = true
        config.serialLog = true
        config.diskAllocation = .full
        let decoded = try JSONDecoder().decode(VMConfig.self, from: JSONEncoder().encode(config))
        XCTAssertEqual(decoded, config)
        for choice in [VMNetworkChoice.nat, .none] {
            config.network = choice
            XCTAssertEqual(try JSONDecoder().decode(VMConfig.self, from: JSONEncoder().encode(config)).network, choice)
        }
    }

    func testUnknownNetworkModeIsRefusedNotTurnedIntoNAT() {
        let json = legacyJSON.replacingOccurrences(of: "\"kind\":\"linux\"", with: "\"kind\":\"linux\",\"network\":\"bridged\"")
        XCTAssertThrowsError(try JSONDecoder().decode(VMConfig.self, from: Data(json.utf8)))
    }

    func testDisplayDensity() {
        XCTAssertEqual(VMDisplay(width: 1920, height: 1200, hiDPI: true).pixelsPerInch, 220)
        XCTAssertEqual(VMDisplay(width: 1920, height: 1200, hiDPI: false).pixelsPerInch, 110)
        var config = VMConfigTests.macOS()
        config.display = VMDisplay(width: 2560, height: 1600, hiDPI: true)
        XCTAssertEqual(config.displayWidth, 2560)
        XCTAssertEqual(config.displayHeight, 1600)
        XCTAssertEqual(config.displayHiDPI, true)
    }
}

// MARK: - Builder mapping

final class VMDevicePlanTests: XCTestCase {
    private let full = VMHostSupport(nestedVirtualization: true, privateNetworks: true)
    private let old = VMHostSupport(nestedVirtualization: false, privateNetworks: false)

    func testLegacyConfigPlansTodaysDevices() throws {
        var config = VMConfigTests.macOS()
        config.audioOutput = false
        config.displayHiDPI = nil
        let plan = try VMConfigurationBuilder.plan(for: config, host: old)
        XCTAssertEqual(plan.network, .nat)
        XCTAssertNil(plan.customMACAddress)
        XCTAssertEqual(plan.display, .mac(width: 1920, height: 1200, pixelsPerInch: 80))
        XCTAssertFalse(plan.audioOutput)
        XCTAssertFalse(plan.audioInput)
        XCTAssertFalse(plan.nestedVirtualization)
        XCTAssertFalse(plan.serialLog)
    }

    func testLinuxPlanMapsEveryField() throws {
        var config = VMConfigTests.linux()
        let net = UUID()
        config.network = .privateNetwork(net)
        config.macAddress = "02:AA:bb:cc:dd:ee"
        config.audioInput = true
        config.nestedVirtualization = true
        config.serialLog = true
        config.displayHiDPI = true   // the guest scales Linux; ignored
        let plan = try VMConfigurationBuilder.plan(for: config, host: full)
        XCTAssertEqual(plan.network, .privateNetwork(net))
        XCTAssertEqual(plan.customMACAddress, "02:aa:bb:cc:dd:ee")
        XCTAssertEqual(plan.display, .virtio(width: 1920, height: 1200))
        XCTAssertTrue(plan.audioOutput)
        XCTAssertTrue(plan.audioInput)
        XCTAssertTrue(plan.nestedVirtualization)
        XCTAssertTrue(plan.serialLog)
        XCTAssertEqual(plan.installerPath, config.installerPath)
    }

    func testInstallerIsLeftOutWhenNotAttached() throws {
        var config = VMConfigTests.linux()
        config.attachInstaller = false
        XCTAssertNil(try VMConfigurationBuilder.plan(for: config, host: full).installerPath)
    }

    func testNoNetworkAndMacDensity() throws {
        var config = VMConfigTests.macOS()
        config.network = .none
        config.displayHiDPI = false
        let plan = try VMConfigurationBuilder.plan(for: config, host: full)
        XCTAssertEqual(plan.network, .none)
        XCTAssertEqual(plan.display, .mac(width: 1920, height: 1200, pixelsPerInch: 110))
    }

    func testUnsupportedOptionsAreRefusedWithAReason() {
        var config = VMConfigTests.linux()
        config.network = .privateNetwork(UUID())
        XCTAssertThrowsError(try VMConfigurationBuilder.plan(for: config, host: old)) { error in
            XCTAssertTrue((error as? LadaError)?.explanation.contains("macOS 26") == true, "\(error)")
        }
        config.network = .nat
        config.nestedVirtualization = true
        XCTAssertThrowsError(try VMConfigurationBuilder.plan(for: config, host: old))
        var mac = VMConfigTests.macOS()
        mac.nestedVirtualization = true
        XCTAssertThrowsError(try VMConfigurationBuilder.plan(for: mac, host: full), "nested virtualization is Linux only")
    }

    func testProblemCoversNewFields() {
        var config = VMConfigTests.linux()
        config.macAddress = "01:00:5e:00:00:01"
        XCTAssertNotNil(VMConfigurationBuilder.problem(for: config, existingNames: []))
        config.macAddress = nil
        config.displayWidth = 8000
        XCTAssertNotNil(VMConfigurationBuilder.problem(for: config, existingNames: []))
        config.displayWidth = 1920
        XCTAssertNil(VMConfigurationBuilder.problem(for: config, existingNames: []))
        var mac = VMConfigTests.macOS()
        mac.nestedVirtualization = true
        XCTAssertNotNil(VMConfigurationBuilder.problem(for: mac, existingNames: []))
    }

    func testDisplayProblemBounds() {
        XCTAssertNil(VMConfigurationBuilder.displayProblem(width: 640, height: 480))
        XCTAssertNil(VMConfigurationBuilder.displayProblem(width: 6016, height: 3384))
        XCTAssertNotNil(VMConfigurationBuilder.displayProblem(width: 639, height: 480))
        XCTAssertNotNil(VMConfigurationBuilder.displayProblem(width: 6017, height: 1000))
        XCTAssertNotNil(VMConfigurationBuilder.displayProblem(width: 1920, height: 3385))
    }
}

// MARK: - MAC and CIDR validation

final class VMNetworkValidationTests: XCTestCase {
    func testMACAddressProblems() {
        XCTAssertNil(ValidationUtils.macAddressProblem("02:11:22:33:44:55"))
        XCTAssertNil(ValidationUtils.macAddressProblem("02-11-22-33-44-AA"))
        XCTAssertNil(ValidationUtils.macAddressProblem("00:1c:42:00:00:01"), "universally administered is allowed")
        XCTAssertNotNil(ValidationUtils.macAddressProblem("02:11:22:33:44"))
        XCTAssertNotNil(ValidationUtils.macAddressProblem("zz:11:22:33:44:55"))
        XCTAssertNotNil(ValidationUtils.macAddressProblem("00:00:00:00:00:00"))
        XCTAssertNotNil(ValidationUtils.macAddressProblem("01:00:5e:00:00:01"), "multicast")
        XCTAssertNotNil(ValidationUtils.macAddressProblem("ff:ff:ff:ff:ff:ff"), "broadcast")
    }

    func testDuplicateMACIsRefusedWithTheOtherVMsName() {
        let problem = ValidationUtils.macAddressProblem("02-11-22-33-44-AA", usedBy: ["ubuntu-dev": "02:11:22:33:44:aa"])
        XCTAssertTrue(problem?.contains("ubuntu-dev") == true, problem ?? "nil")
        XCTAssertNil(ValidationUtils.macAddressProblem("02:11:22:33:44:ab", usedBy: ["ubuntu-dev": "02:11:22:33:44:aa"]))
    }

    func testNormalizedMAC() {
        XCTAssertEqual(ValidationUtils.normalizedMACAddress(" 02-AA-bb-CC-dd-EE "), "02:aa:bb:cc:dd:ee")
        XCTAssertNil(ValidationUtils.normalizedMACAddress("02:aa"))
    }

    func testCIDROverlap() {
        XCTAssertTrue(ValidationUtils.ipv4CIDRsOverlap("192.168.64.0/24", "192.168.64.128/25"))
        XCTAssertTrue(ValidationUtils.ipv4CIDRsOverlap("10.0.0.0/8", "10.20.0.0/16"))
        XCTAssertFalse(ValidationUtils.ipv4CIDRsOverlap("192.168.64.0/24", "192.168.65.0/24"))
        XCTAssertFalse(ValidationUtils.ipv4CIDRsOverlap("192.168.64.0/24", "garbage"))
        XCTAssertTrue(ValidationUtils.isIPv4NetworkAddress("192.168.70.0/24"))
        XCTAssertFalse(ValidationUtils.isIPv4NetworkAddress("192.168.70.5/24"))
    }
}

// MARK: - VM network store

final class VMNetworkStoreTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("lada-vmnet-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private var url: URL { folder.appendingPathComponent("VMNetworks.json") }

    func testSubnetProblems() {
        let lab = VMNetwork(id: UUID(), name: "lab", subnet: "192.168.70.0/24", internetAccess: false)
        func problem(_ name: String, _ subnet: String, excluding: UUID? = nil, containers: [String] = []) -> String? {
            VMNetworkStore.problem(name: name, subnet: subnet, excluding: excluding, existing: [lab], containerSubnets: containers)
        }
        XCTAssertNil(problem("dev", "192.168.71.0/24"))
        XCTAssertNotNil(problem("", "192.168.71.0/24"))
        XCTAssertNotNil(problem("LAB", "192.168.71.0/24"), "names are unique without case")
        XCTAssertNotNil(problem("dev", "192.168.71.0"), "not a CIDR")
        XCTAssertNotNil(problem("dev", "192.168.71.9/24"), "not the network address")
        XCTAssertNotNil(problem("dev", "8.8.8.0/24"), "not a private range")
        XCTAssertNotNil(problem("dev", "192.168.70.0/25"), "overlaps another VM network")
        XCTAssertNotNil(problem("dev", "192.168.64.0/24", containers: ["192.168.64.0/24"]), "overlaps a container network")
        XCTAssertNotNil(problem("dev", "10.0.0.0/30"), "too small")
        XCTAssertNil(problem("lab", "192.168.70.0/24", excluding: lab.id), "editing itself")
        let text = problem("dev", "192.168.64.0/24", containers: ["192.168.64.0/24"]) ?? ""
        XCTAssertTrue(text.contains("container network"), text)
    }

    @MainActor
    func testServiceCRUDPersists() throws {
        let service = LiveVMNetworkService(store: VMNetworkStore(url: url))
        XCTAssertTrue(service.networks.isEmpty)
        let lab = try service.add(name: "lab", subnet: "192.168.70.0/24", internetAccess: false, containerSubnets: [])
        XCTAssertThrowsError(try service.add(name: "lab2", subnet: "192.168.70.0/24", internetAccess: true, containerSubnets: []))
        var changed = lab
        changed.internetAccess = true
        changed.name = "lab-net"
        try service.update(changed, containerSubnets: [])

        let reloaded = LiveVMNetworkService(store: VMNetworkStore(url: url))
        XCTAssertEqual(reloaded.networks, [changed])
        XCTAssertNil(reloaded.loadProblem)

        XCTAssertThrowsError(try reloaded.remove(id: lab.id, usedBy: ["ubuntu-dev"])) { error in
            XCTAssertTrue((error as? LadaError)?.explanation.contains("ubuntu-dev") == true)
        }
        try reloaded.remove(id: lab.id, usedBy: [])
        XCTAssertTrue(LiveVMNetworkService(store: VMNetworkStore(url: url)).networks.isEmpty)
    }

    @MainActor
    func testDamagedFileIsReportedAndStartsEmpty() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("{ nope".utf8).write(to: url)
        let service = LiveVMNetworkService(store: VMNetworkStore(url: url))
        XCTAssertTrue(service.networks.isEmpty)
        XCTAssertNotNil(service.loadProblem)
    }

    /// vmnet takes the gateway (the subnet's first host) and the mask, never the network address:
    /// with x.x.x.0 the VM starts and its network drops a moment later.
    func testVmnetGetsTheGatewayAddressAndMask() throws {
        let slash24 = try XCTUnwrap(VMNetworkStore.vmnetSubnet("192.168.70.0/24"))
        XCTAssertEqual(IPv4.string(slash24.gateway), "192.168.70.1")
        XCTAssertEqual(IPv4.string(slash24.mask), "255.255.255.0")
        let slash16 = try XCTUnwrap(VMNetworkStore.vmnetSubnet("10.20.0.0/16"))
        XCTAssertEqual(IPv4.string(slash16.gateway), "10.20.0.1")
        XCTAssertEqual(IPv4.string(slash16.mask), "255.255.0.0")
        let slash29 = try XCTUnwrap(VMNetworkStore.vmnetSubnet("172.16.5.8/29"))
        XCTAssertEqual(IPv4.string(slash29.gateway), "172.16.5.9")
        XCTAssertEqual(IPv4.string(slash29.mask), "255.255.255.248")
        XCTAssertNil(VMNetworkStore.vmnetSubnet("192.168.70.0"))
        let slash30 = try XCTUnwrap(VMNetworkStore.vmnetSubnet("192.168.70.4/30"))
        XCTAssertEqual(IPv4.string(slash30.gateway), "192.168.70.5", "a /30 still has a first host")
        XCTAssertEqual(IPv4.string(slash30.mask), "255.255.255.252")
        XCTAssertNil(VMNetworkStore.vmnetSubnet("192.168.70.0/31"), "no usable host")
        XCTAssertNil(VMNetworkStore.vmnetSubnet("192.168.70.1/32"), "no usable host")
        for tiny in ["192.168.70.4/30", "192.168.70.0/31", "192.168.70.1/32"] {
            XCTAssertEqual(VMNetworkStore.subnetProblem(tiny, excluding: nil, existing: [], containerSubnets: []),
                           "Use a subnet from /16 to /29.", tiny)
        }
        XCTAssertNil(VMNetworkStore.nameProblem("lab", excluding: nil, existing: []))
        XCTAssertNil(VMNetworkStore.subnetProblem("192.168.70.0/24", excluding: nil, existing: [], containerSubnets: []))
        XCTAssertEqual(VMNetworkStore.nameProblem(" ", excluding: nil, existing: []), "Give the network a name.")
        XCTAssertEqual(VMNetwork(name: "lab", subnet: "192.168.70.0/24", internetAccess: true).gateway, "192.168.70.1")
        XCTAssertNil(VMNetwork(name: "lab", subnet: "192.168.70.0/24", internetAccess: false).gateway, "host-only: no router")
    }

    @MainActor
    func testMockServiceTracksLeases() throws {
        let service = MockVMNetworkService()
        let net = try service.add(name: "lab", subnet: "192.168.70.0/24", internetAccess: true, containerSubnets: [])
        let vm = UUID()
        _ = try service.acquire(networkID: net.id, for: vm)
        XCTAssertEqual(service.activeNetworkIDs, [net.id])
        var edited = net
        edited.subnet = "192.168.71.0/24"
        XCTAssertThrowsError(try service.update(edited, containerSubnets: []), "in use: subnet can't change")
        XCTAssertThrowsError(try service.acquire(networkID: UUID(), for: UUID()), "unknown network")
        service.release(vm: vm)
        XCTAssertTrue(service.activeNetworkIDs.isEmpty)
        try service.update(edited, containerSubnets: [])
    }
}

// MARK: - Start at launch

final class VMLaunchSelectionTests: XCTestCase {
    private func summary(_ config: VMConfig, _ state: VMState = .stopped, needsInstall: Bool = false, damaged: Bool = false) -> VMSummary {
        VMSummary(id: config.id, config: config, bundleURL: URL(fileURLWithPath: "/tmp/\(config.id).ladavm"), state: state,
                  needsInstall: needsInstall, damageReason: damaged ? "broken" : nil)
    }

    private func config(_ name: String, _ kind: VMKind, launch: Bool = true) -> VMConfig {
        var c = kind == .linux ? VMConfigTests.linux(name: name) : VMConfigTests.macOS(name: name)
        c.startAtLaunch = launch
        return c
    }

    func testPicksStoppedUsableVMsMarkedForLaunch() {
        let a = config("a-linux", .linux)
        let b = config("b-off", .linux, launch: false)
        let c = config("c-running", .linux)
        var d = config("d-waiting", .linux)
        d.pendingImageID = "ubuntu-24.04"
        let e = config("e-mac-not-installed", .macOS)
        let f = config("f-damaged", .linux)
        let selection = VMLaunchSelection.make(machines: [
            summary(a), summary(b), summary(c, .running), summary(d, .interruptedDownload),
            summary(e, needsInstall: true), summary(f, damaged: true)
        ], blockedReason: nil)
        XCTAssertEqual(selection.start, [a.id])
        XCTAssertEqual(Set(selection.skipped.map(\.name)), ["d-waiting", "e-mac-not-installed", "f-damaged"])
    }

    func testRespectsTheTwoMacOSLimit() {
        let running = config("m0", .macOS, launch: false)
        let m1 = config("m1", .macOS), m2 = config("m2", .macOS), m3 = config("m3", .macOS)
        let selection = VMLaunchSelection.make(machines: [summary(running, .running), summary(m1), summary(m2), summary(m3)],
                                               blockedReason: nil)
        XCTAssertEqual(selection.start, [m1.id])
        XCTAssertEqual(selection.skipped.map(\.name), ["m2", "m3"])
        XCTAssertTrue(selection.skipped.allSatisfy { $0.reason.contains("two macOS") })
    }

    func testNothingStartsWhileBlocked() {
        let a = config("a", .linux)
        let selection = VMLaunchSelection.make(machines: [summary(a)], blockedReason: "Updating")
        XCTAssertTrue(selection.start.isEmpty)
        XCTAssertEqual(selection.skipped.first?.reason, "Updating")
    }
}

// MARK: - Disk allocation and serial log

final class VMDiskAndLogTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("lada-vmdisk-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    func testFullSizeDiskNeedsTheFreeSpace() {
        let gb: Int64 = 1_073_741_824
        XCTAssertNil(VMBundle.diskSpaceProblem(sizeGB: 64, allocation: .sparse, availableBytes: 1 * gb))
        XCTAssertNil(VMBundle.diskSpaceProblem(sizeGB: 64, allocation: .full, availableBytes: 100 * gb))
        let problem = VMBundle.diskSpaceProblem(sizeGB: 64, allocation: .full, availableBytes: 20 * gb)
        XCTAssertTrue(problem?.contains("64 GB") == true, problem ?? "nil")
        XCTAssertTrue(problem?.contains("20 GB") == true, problem ?? "nil")
        XCTAssertNotNil(VMBundle.diskSpaceProblem(sizeGB: 64, allocation: .full, availableBytes: nil), "unknown free space: refused")
    }

    func testPreallocatedDiskIsAllocated() throws {
        let url = folder.appendingPathComponent("Disk.img")
        try VMBundle.createDisk(at: url, bytes: 4 * 1_048_576, allocation: .full)
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .totalFileAllocatedSizeKey])
        XCTAssertEqual(values.fileSize, 4 * 1_048_576)
        XCTAssertGreaterThanOrEqual(values.totalFileAllocatedSize ?? 0, 4 * 1_048_576)

        let sparse = folder.appendingPathComponent("Sparse.img")
        try VMBundle.createDisk(at: sparse, bytes: 4 * 1_048_576, allocation: .sparse)
        let sparseValues = try sparse.resourceValues(forKeys: [.fileSizeKey, .totalFileAllocatedSizeKey])
        XCTAssertEqual(sparseValues.fileSize, 4 * 1_048_576)
        XCTAssertLessThan(sparseValues.totalFileAllocatedSize ?? 0, 4 * 1_048_576)
    }

    func testCappedLogKeepsTheNewestOutput() throws {
        let url = folder.appendingPathComponent("console.log")
        let log = try CappedLogFile(url: url, limit: 100)
        log.append(Data(String(repeating: "a", count: 60).utf8))
        log.append(Data(String(repeating: "b", count: 60).utf8))
        log.close()
        let text = try String(contentsOf: url, encoding: .utf8)
        XCTAssertLessThanOrEqual(text.utf8.count, 100)
        XCTAssertTrue(text.hasSuffix(String(repeating: "b", count: 50)), text)
        // A new session appends to what's there, still capped.
        let again = try CappedLogFile(url: url, limit: 100)
        again.append(Data(String(repeating: "c", count: 10).utf8))
        again.close()
        let after = try String(contentsOf: url, encoding: .utf8)
        XCTAssertTrue(after.hasSuffix("cccccccccc"))
        XCTAssertLessThanOrEqual(after.utf8.count, 100)
    }
}

// MARK: - Services

@MainActor
final class VMSettingsServiceTests: XCTestCase {
    func testMockUpdateConfigRefusesWhileRunningAndChecksMACs() async throws {
        let service = MockVirtualMachineService()
        var a = VMConfigTests.linux(name: "a")
        a.macAddress = "02:00:00:00:00:01"
        let b = VMConfigTests.linux(name: "b")
        try await service.create(a)
        try await service.create(b)
        var changed = b
        changed.macAddress = "02:00:00:00:00:01"
        do {
            try await service.updateConfig(changed)
            XCTFail("duplicate MAC accepted")
        } catch {}
        changed.macAddress = "02:00:00:00:00:02"
        changed.startAtLaunch = true
        try await service.updateConfig(changed)
        XCTAssertEqual(service.machine(b.id)?.config?.startAtLaunch, true)
        XCTAssertEqual(service.macAddresses()[b.id], "02:00:00:00:00:02")

        try await service.start(id: b.id)
        do {
            try await service.updateConfig(b)
            XCTFail("changed a running VM")
        } catch {}
    }

    func testLiveCreateRefusesADuplicateCustomMAC() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lada-vm-mac-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let service = LiveVirtualMachineService(root: root, networks: MockVMNetworkService())
        var a = VMConfigTests.linux(name: "a")
        a.diskGB = 2
        a.macAddress = "02:00:00:00:00:01"
        try await service.create(a)
        XCTAssertEqual(try String(contentsOf: VMBundle.url(for: a.id, in: root).appendingPathComponent("MACAddress"), encoding: .utf8),
                       "02:00:00:00:00:01", "the custom MAC is written where the Network Map reads it")
        var b = VMConfigTests.linux(name: "b")
        b.diskGB = 2
        b.macAddress = "02:00:00:00:00:01"
        do {
            try await service.create(b)
            XCTFail("duplicate MAC accepted")
        } catch {
            XCTAssertTrue((error as? LadaError)?.explanation.contains("“a”") == true, "\(error)")
        }
        var c = VMConfigTests.linux(name: "c")
        c.diskGB = 2
        c.network = .privateNetwork(UUID())
        do {
            try await service.create(c)
            XCTFail("unknown private network accepted")
        } catch {}
    }

    func testDuplicateDropsTheCustomMAC() async throws {
        let service = MockVirtualMachineService()
        var a = VMConfigTests.linux(name: "a")
        a.macAddress = "02:00:00:00:00:01"
        a.diskAllocation = .full
        try await service.create(a)
        let copy = try await service.duplicate(id: a.id, newName: "a copy")
        XCTAssertNil(service.machine(copy)?.config?.macAddress)
        XCTAssertEqual(service.machine(copy)?.config?.diskAllocation, .sparse, "a cloned disk shares its blocks")
    }

    func testLiveUpdateConfigWritesTheMACAndGuardsASavedState() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lada-vm-update-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let service = LiveVirtualMachineService(root: root, networks: MockVMNetworkService())
        var a = VMConfigTests.linux(name: "a")
        a.diskGB = 2
        try await service.create(a)
        let bundle = VMBundle(url: VMBundle.url(for: a.id, in: root))

        var changed = a
        changed.macAddress = "02-00-00-00-00-0A"
        changed.audioInput = true
        try await service.updateConfig(changed)
        XCTAssertEqual(bundle.readMACAddress(), "02:00:00:00:00:0a")
        XCTAssertEqual(try bundle.readConfig().macAddress, "02:00:00:00:00:0a")
        XCTAssertEqual(try bundle.readConfig().audioInput, true)

        var resized = try bundle.readConfig()
        resized.diskGB = 4
        do {
            try await service.updateConfig(resized)
            XCTFail("disk size changed")
        } catch {}

        try Data("state".utf8).write(to: bundle.saveFileURL)
        service.refresh()
        var hardware = try bundle.readConfig()
        hardware.cpus = 2
        do {
            try await service.updateConfig(hardware)
            XCTFail("hardware changed under a saved state")
        } catch {}
        var launch = try bundle.readConfig()
        launch.startAtLaunch = true
        try await service.updateConfig(launch)
        XCTAssertEqual(try bundle.readConfig().startAtLaunch, true)
    }

    func testALostNetworkIsANoteAndAnActivityFailure() async throws {
        let state = AppState(preferences: AppPreferences(), injectedService: MockContainerRuntimeService())
        let vms = try XCTUnwrap(state.virtualMachines as? MockVirtualMachineService)
        let linux = try XCTUnwrap(vms.machines.first { $0.kind == .linux })
        vms.simulateNetworkLoss(id: linux.id, message: "Internal Network Error.")
        XCTAssertEqual(vms.machine(linux.id)?.note, "“\(linux.name)” lost its network: Internal Network Error.")
        let event = try XCTUnwrap(state.activityEvents.first { $0.title == "VM \(linux.name) Lost Its Network" })
        XCTAssertEqual(event.outcome, .failure)
        XCTAssertEqual(event.detail, "“\(linux.name)” lost its network: Internal Network Error.")
    }

    /// Configure… opened while the VM waited for its image; the image was attached before Save.
    func testUpdateConfigKeepsTheImageAttachedMeanwhile() async throws {
        let vms = MockVirtualMachineService()
        var config = VMConfigTests.linux(name: "waiting")
        config.installerPath = nil
        config.pendingImageID = "ubuntu-26.04-desktop"
        try await vms.create(config)
        var edited = try XCTUnwrap(vms.machine(config.id)?.config)
        try await vms.clearPendingImage(id: config.id, installerPath: "/images/u.iso")
        edited.name = "renamed"
        try await vms.updateConfig(edited)
        let saved = try XCTUnwrap(vms.machine(config.id)?.config)
        XCTAssertEqual(saved.name, "renamed")
        XCTAssertNil(saved.pendingImageID)
        XCTAssertEqual(saved.installerPath, "/images/u.iso")
    }

    func testLiveUpdateConfigKeepsTheImageAttachedMeanwhile() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lada-vm-merge-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let service = LiveVirtualMachineService(root: root, networks: MockVMNetworkService())
        var config = VMConfigTests.linux(name: "waiting")
        config.diskGB = 2
        config.installerPath = nil
        config.pendingImageID = "ubuntu-26.04-desktop"
        try await service.create(config)
        var edited = try XCTUnwrap(service.machine(config.id)?.config)
        try await service.clearPendingImage(id: config.id, installerPath: "/images/u.iso")
        edited.cpus = 3
        try await service.updateConfig(edited)
        let saved = try VMBundle(url: VMBundle.url(for: config.id, in: root)).readConfig()
        XCTAssertEqual(saved.cpus, 3)
        XCTAssertNil(saved.pendingImageID)
        XCTAssertEqual(saved.installerPath, "/images/u.iso")
    }

    func testVMsStartAtLaunchOncePerProcess() async throws {
        let vms = MockVirtualMachineService()
        var config = VMConfigTests.linux(name: "autostart")
        config.startAtLaunch = true
        try await vms.create(config)
        let appState = AppState(preferences: AppPreferences(), injectedService: MockContainerRuntimeService(), virtualMachineService: vms)
        await appState.performInitialBootstrap()
        await appState.vmLaunchStartTask?.value
        XCTAssertEqual(vms.machine(config.id)?.state, .running)
        try await vms.forceStop(id: config.id)
        // The main window closed and opened again: its task runs the bootstrap a second time.
        await appState.performInitialBootstrap()
        await appState.vmLaunchStartTask?.value
        XCTAssertEqual(vms.machine(config.id)?.state, .stopped, "a VM the user stopped stays stopped")
        XCTAssertEqual(appState.activityEvents.filter { $0.title == "Started VM autostart at Launch" }.count, 1)
    }

    func testBootstrapDoesNotWaitForVMsStartingAtLaunch() async throws {
        let vms = MockVirtualMachineService()
        var config = VMConfigTests.linux(name: "autostart")
        config.startAtLaunch = true
        try await vms.create(config)
        vms.startDuration = .milliseconds(400)
        let preferences = AppPreferences()
        preferences.hasCompletedFirstLaunchSetup = false
        let appState = AppState(preferences: preferences, injectedService: MockContainerRuntimeService(), virtualMachineService: vms)

        await appState.performInitialBootstrap()
        XCTAssertTrue(appState.showSetupWizard, "the rest of start-up ran")
        XCTAssertNotEqual(vms.machine(config.id)?.state, .running, "bootstrap returned before the VM finished starting")

        await appState.vmLaunchStartTask?.value
        XCTAssertEqual(vms.machine(config.id)?.state, .running)
    }
}
