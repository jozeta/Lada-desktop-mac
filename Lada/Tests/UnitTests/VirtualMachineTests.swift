import XCTest
@testable import Lada

final class VMConfigTests: XCTestCase {
    static func linux(name: String = "ubuntu-dev") -> VMConfig {
        VMConfig(id: UUID(), name: name, kind: .linux, cpus: 4, memoryMB: 4096, diskGB: 64,
                 shares: [VMShare(path: "/Users/zeta/Projects", readOnly: false), VMShare(path: "/Users/zeta/Downloads", readOnly: true)],
                 rosetta: true, clipboard: true, installerPath: "/Users/zeta/Downloads/ubuntu-24.04-arm64.iso",
                 displayWidth: 1920, displayHeight: 1200)
    }

    static func macOS(name: String = "sequoia") -> VMConfig {
        VMConfig(id: UUID(), name: name, kind: .macOS, cpus: 4, memoryMB: 8192, diskGB: 80, shares: [],
                 rosetta: false, clipboard: false, installerPath: nil, displayWidth: 1920, displayHeight: 1200)
    }

    func testConfigRoundTripsThroughJSON() throws {
        let config = Self.linux()
        let data = try JSONEncoder().encode(config)
        XCTAssertEqual(try JSONDecoder().decode(VMConfig.self, from: data), config)
        let mac = Self.macOS()
        XCTAssertEqual(try JSONDecoder().decode(VMConfig.self, from: JSONEncoder().encode(mac)), mac)
    }
}

final class VMBundleScanTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("lada-vm-scan-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func makeBundle(_ config: VMConfig, disk: Bool = true) throws -> VMBundle {
        let bundle = VMBundle(url: VMBundle.url(for: config.id, in: root))
        try bundle.create(config)
        if disk { try VMBundle.createSparseDisk(at: bundle.diskURL, sizeGB: config.diskGB) }
        return bundle
    }

    func testScanListsValidBundlesAndMarksDamagedOnes() throws {
        let good = VMConfigTests.linux(name: "good")
        try makeBundle(good)

        let noDisk = VMConfigTests.linux(name: "no-disk")
        try makeBundle(noDisk, disk: false)

        let corruptID = UUID()
        let corrupt = VMBundle(url: VMBundle.url(for: corruptID, in: root))
        try FileManager.default.createDirectory(at: corrupt.url, withIntermediateDirectories: true)
        try Data("{ not json".utf8).write(to: corrupt.configURL)
        try VMBundle.createSparseDisk(at: corrupt.diskURL, sizeGB: 1)

        // Not a bundle: ignored.
        try Data("x".utf8).write(to: root.appendingPathComponent("notes.txt"))

        let entries = VMBundleScanner.scan(root: root)
        XCTAssertEqual(entries.count, 3)

        let goodEntry = try XCTUnwrap(entries.first { $0.id == good.id })
        XCTAssertEqual(goodEntry.config, good)
        XCTAssertNil(goodEntry.damageReason)

        let noDiskEntry = try XCTUnwrap(entries.first { $0.id == noDisk.id })
        XCTAssertNotNil(noDiskEntry.damageReason)
        XCTAssertTrue(noDiskEntry.damageReason?.contains("disk") ?? false)
        XCTAssertEqual(noDiskEntry.displayName, "no-disk")

        let corruptEntry = try XCTUnwrap(entries.first { $0.id == corruptID })
        XCTAssertNil(corruptEntry.config)
        XCTAssertTrue(corruptEntry.damageReason?.contains("settings") ?? false)
        XCTAssertEqual(corruptEntry.displayName, corruptID.uuidString)
    }

    func testScanOfMissingFolderIsEmpty() {
        XCTAssertTrue(VMBundleScanner.scan(root: root.appendingPathComponent("nope")).isEmpty)
    }

    func testMacOSBundleWithoutHardwareModelNeedsInstall() throws {
        let mac = VMConfigTests.macOS()
        let bundle = try makeBundle(mac)
        XCTAssertTrue(try XCTUnwrap(VMBundleScanner.scan(root: root).first).needsInstall)
        try Data([1, 2, 3]).write(to: bundle.hardwareModelURL)
        XCTAssertFalse(try XCTUnwrap(VMBundleScanner.scan(root: root).first).needsInstall)
    }

    func testSparseDiskHasLogicalSizeButNoAllocation() throws {
        let url = root.appendingPathComponent("Disk.img")
        try VMBundle.createSparseDisk(at: url, sizeGB: 8)
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .totalFileAllocatedSizeKey])
        XCTAssertEqual(values.fileSize, 8 * 1_073_741_824)
        XCTAssertLessThan(values.totalFileAllocatedSize ?? 0, 1_048_576)
    }

    func testSavedStateIsDetected() throws {
        let config = VMConfigTests.linux()
        let bundle = try makeBundle(config)
        XCTAssertFalse(try XCTUnwrap(VMBundleScanner.scan(root: root).first).hasSavedState)
        try Data([0]).write(to: bundle.saveFileURL)
        XCTAssertTrue(try XCTUnwrap(VMBundleScanner.scan(root: root).first).hasSavedState)
    }
}

final class VMConfigurationBuilderTests: XCTestCase {
    private let limits = VMResourceLimits(minCPUs: 1, maxCPUs: 8, minMemoryBytes: 128 * 1_048_576, maxMemoryBytes: 16 * 1_073_741_824)

    func testResourcesAreMappedWithinHostMaximums() throws {
        var config = VMConfigTests.linux()
        config.cpus = 16
        config.memoryMB = 32_768
        let resources = try VMConfigurationBuilder.resources(for: config, limits: limits)
        XCTAssertEqual(resources.cpus, 8)
        XCTAssertEqual(resources.memoryBytes, 16 * 1_073_741_824)

        config.cpus = 2
        config.memoryMB = 2048
        let small = try VMConfigurationBuilder.resources(for: config, limits: limits)
        XCTAssertEqual(small.cpus, 2)
        XCTAssertEqual(small.memoryBytes, 2048 * 1_048_576)
    }

    func testZeroCPUsIsRejected() {
        var config = VMConfigTests.linux()
        config.cpus = 0
        XCTAssertThrowsError(try VMConfigurationBuilder.resources(for: config, limits: limits)) { error in
            XCTAssertTrue((error as? LadaError)?.explanation.contains("CPU") ?? false)
        }
    }

    func testMacOSNeedsAtLeastTwoGigabytes() {
        var mac = VMConfigTests.macOS()
        mac.memoryMB = 1024
        XCTAssertThrowsError(try VMConfigurationBuilder.resources(for: mac, limits: limits)) { error in
            XCTAssertTrue((error as? LadaError)?.explanation.contains("2 GB") ?? false)
        }
        var linux = VMConfigTests.linux()
        linux.memoryMB = 1024
        XCTAssertNoThrow(try VMConfigurationBuilder.resources(for: linux, limits: limits))
    }

    func testProblemsInPlainWords() {
        var config = VMConfigTests.linux()
        XCTAssertNil(VMConfigurationBuilder.problem(for: config, existingNames: []))
        XCTAssertNotNil(VMConfigurationBuilder.problem(for: config, existingNames: ["Ubuntu-Dev"]))
        config.name = "  "
        XCTAssertEqual(VMConfigurationBuilder.problem(for: config, existingNames: []), "Give the virtual machine a name.")
        config.name = "a/b"
        XCTAssertNotNil(VMConfigurationBuilder.problem(for: config, existingNames: []))
        config = VMConfigTests.linux()
        config.installerPath = nil
        XCTAssertEqual(VMConfigurationBuilder.problem(for: config, existingNames: []), "Choose the Linux installer ISO.")
        config = VMConfigTests.linux()
        config.shares = [VMShare(path: "relative/path", readOnly: false)]
        XCTAssertNotNil(VMConfigurationBuilder.problem(for: config, existingNames: []))
    }

    func testShareNamesAreUniqueFolderNames() {
        let names = VMConfigurationBuilder.shareNames(for: [
            VMShare(path: "/Users/a/Projects", readOnly: false),
            VMShare(path: "/Volumes/Data/Projects", readOnly: true),
            VMShare(path: "/Users/a/Music", readOnly: false)
        ])
        XCTAssertEqual(names, ["Projects", "Projects-2", "Music"])
    }

    func testLinuxGuestMountCommands() {
        let lines = VMGuestCommands.linux(for: VMConfigTests.linux())
        XCTAssertTrue(lines.contains("sudo mount -t virtiofs lada /mnt/lada"))
        XCTAssertTrue(lines.contains { $0.contains("mount -t virtiofs rosetta") })
        XCTAssertTrue(lines.contains { $0.contains("update-binfmts") })

        var plain = VMConfigTests.linux()
        plain.shares = []
        plain.rosetta = false
        XCTAssertTrue(VMGuestCommands.linux(for: plain).isEmpty)
    }

    func testErrorsInPlainWords() {
        XCTAssertEqual(VMErrors.missingEntitlement.explanation,
                       "This build isn't signed for virtualization. Run Scripts/sign-debug.sh or use the release app.")
        XCTAssertTrue(VMErrors.limitExceeded.explanation.contains("two macOS"))
    }
}

@MainActor
final class MockVirtualMachineServiceTests: XCTestCase {
    func testStateMachineWithSaveAndRestore() async throws {
        let service = MockVirtualMachineService()
        let config = VMConfigTests.linux()
        try await service.create(config)
        XCTAssertEqual(service.machines.first?.state, .stopped)

        try await service.start(id: config.id)
        XCTAssertEqual(service.machine(config.id)?.state, .running)

        try await service.saveAndStop(id: config.id)
        XCTAssertEqual(service.machine(config.id)?.state, .stopped)
        XCTAssertEqual(service.machine(config.id)?.hasSavedState, true)

        try await service.start(id: config.id)
        XCTAssertEqual(service.machine(config.id)?.state, .running)
        XCTAssertEqual(service.machine(config.id)?.hasSavedState, false)
        XCTAssertEqual(service.machine(config.id)?.note, "Restored from the saved state.")

        try await service.pause(id: config.id)
        XCTAssertEqual(service.machine(config.id)?.state, .paused)
        try await service.resume(id: config.id)
        XCTAssertEqual(service.machine(config.id)?.state, .running)

        try await service.stop(id: config.id)
        XCTAssertEqual(service.machine(config.id)?.state, .stopped)
    }

    func testInvalidTransitionsThrow() async throws {
        let service = MockVirtualMachineService()
        let config = VMConfigTests.linux()
        try await service.create(config)
        do {
            try await service.saveAndStop(id: config.id)
            XCTFail("Saving a stopped VM should fail")
        } catch {}
        try await service.start(id: config.id)
        do {
            try await service.delete(id: config.id)
            XCTFail("Deleting a running VM should fail")
        } catch {}
    }

    func testDuplicateGetsNewIDAndName() async throws {
        let service = MockVirtualMachineService()
        let config = VMConfigTests.linux()
        try await service.create(config)
        let copyID = try await service.duplicate(id: config.id, newName: "ubuntu-dev copy")
        XCTAssertNotEqual(copyID, config.id)
        XCTAssertEqual(service.machine(copyID)?.name, "ubuntu-dev copy")
        XCTAssertEqual(service.machines.count, 2)
    }

    func testThirdMacOSVMHitsTheLimit() async throws {
        let service = MockVirtualMachineService()
        var ids: [UUID] = []
        for n in 0..<3 {
            let mac = VMConfigTests.macOS(name: "mac-\(n)")
            try await service.create(mac)
            service.markInstalled(mac.id)
            ids.append(mac.id)
        }
        try await service.start(id: ids[0])
        try await service.start(id: ids[1])
        do {
            try await service.start(id: ids[2])
            XCTFail("A third macOS VM should hit the limit")
        } catch let error as LadaError {
            XCTAssertEqual(error, VMErrors.limitExceeded)
        }
    }

    func testDetachInstallerAndDelete() async throws {
        let service = MockVirtualMachineService()
        let config = VMConfigTests.linux()
        try await service.create(config)
        try await service.detachInstaller(id: config.id)
        XCTAssertNil(service.machine(config.id)?.config?.installerPath)
        try await service.delete(id: config.id)
        XCTAssertTrue(service.machines.isEmpty)
    }
}
