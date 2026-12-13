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

    func testBundlesSharingAnIDAreKeptApartByFolder() throws {
        let original = VMConfigTests.linux(name: "original")
        let bundle = try makeBundle(original)
        // A Finder duplicate: "<UUID> copy.ladavm" with the same config.json.
        let finderCopy = root.appendingPathComponent("\(original.id.uuidString) copy.\(VMBundle.fileExtension)", isDirectory: true)
        try FileManager.default.copyItem(at: bundle.url, to: finderCopy)
        // A hand-restored bundle: a UUID folder whose config names another VM.
        let otherID = UUID()
        let renamed = VMBundle.url(for: otherID, in: root)
        try FileManager.default.copyItem(at: bundle.url, to: renamed)

        let entries = VMBundleScanner.scan(root: root)
        XCTAssertEqual(entries.count, 3)
        XCTAssertEqual(Set(entries.map(\.id)).count, 3, "ids must be unique")
        let good = try XCTUnwrap(entries.first { $0.id == original.id })
        XCTAssertEqual(good.url.standardizedFileURL, bundle.url.standardizedFileURL)
        XCTAssertNil(good.damageReason)

        let copyEntry = try XCTUnwrap(entries.first { $0.url.lastPathComponent == finderCopy.lastPathComponent })
        XCTAssertNotNil(copyEntry.damageReason)
        XCTAssertNil(copyEntry.config, "a damaged copy must not be usable")
        let renamedEntry = try XCTUnwrap(entries.first { $0.id == otherID })
        XCTAssertNotNil(renamedEntry.damageReason)
        XCTAssertNil(renamedEntry.config)
        // Stable across scans, so selection survives a refresh.
        XCTAssertEqual(VMBundleScanner.scan(root: root).map(\.id).sorted { $0.uuidString < $1.uuidString },
                       entries.map(\.id).sorted { $0.uuidString < $1.uuidString })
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

    func testRefreshKeepsADownloadInProgress() throws {
        let mac = VMConfigTests.macOS()
        try makeBundle(mac)
        let entries = VMBundleScanner.scan(root: root)
        let entry = try XCTUnwrap(entries.first)
        var downloading = VMSummary(entry: entry)
        downloading.state = .downloading
        downloading.progress = 0.42
        let merged = try XCTUnwrap(LiveVirtualMachineService.merge(entries: entries, previous: [downloading], liveIDs: []).first)
        XCTAssertEqual(merged.state, .downloading)
        XCTAssertEqual(merged.progress, 0.42)

        var stopped = VMSummary(entry: entry)
        stopped.note = "kept"
        let plain = try XCTUnwrap(LiveVirtualMachineService.merge(entries: entries, previous: [stopped], liveIDs: []).first)
        XCTAssertEqual(plain.state, .stopped)
        XCTAssertEqual(plain.note, "kept")
    }

    func testRefreshKeepsWhenARunningVMStarted() throws {
        let config = VMConfigTests.linux()
        try makeBundle(config)
        let entries = VMBundleScanner.scan(root: root)
        var running = VMSummary(entry: try XCTUnwrap(entries.first))
        running.state = .running
        running.startedAt = Date(timeIntervalSince1970: 1234)
        let live = try XCTUnwrap(LiveVirtualMachineService.merge(entries: entries, previous: [running], liveIDs: [config.id]).first)
        XCTAssertEqual(live.startedAt, Date(timeIntervalSince1970: 1234))
        let gone = try XCTUnwrap(LiveVirtualMachineService.merge(entries: entries, previous: [running], liveIDs: []).first)
        XCTAssertNil(gone.startedAt, "no instance any more: no start time")
    }

    func testAQuickInstallThatStoppedEarlySaysSoAfterARelaunch() throws {
        var config = VMConfigTests.linux()
        config.installerPath = "/tmp/installer.iso"
        config.quickInstallSeed = true
        let bundle = try makeBundle(config)
        try Data("seed".utf8).write(to: bundle.quickInstallSeedURL)
        // Never started: no status disk, nothing to say.
        XCTAssertNil(try XCTUnwrap(LiveVirtualMachineService.merge(entries: VMBundleScanner.scan(root: root), previous: [], liveIDs: []).first).note)
        // The installer ran and stopped without its marker; Låda quit and starts again (no previous summary).
        try QuickInstallStatusDisk.prepare(at: bundle.quickInstallStatusURL)
        let fresh = try XCTUnwrap(LiveVirtualMachineService.merge(entries: VMBundleScanner.scan(root: root), previous: [], liveIDs: []).first)
        XCTAssertEqual(fresh.note, VMQuickInstallNote.stoppedEarly)
        // The installer finished but Låda didn't see the guest stop: says the next start finishes it.
        let handle = try FileHandle(forWritingTo: bundle.quickInstallStatusURL)
        try handle.write(contentsOf: Data("LADA-QI-DONE-\(config.id.uuidString.lowercased())\n".utf8))
        try handle.close()
        let done = try XCTUnwrap(LiveVirtualMachineService.merge(entries: VMBundleScanner.scan(root: root), previous: [], liveIDs: []).first)
        XCTAssertEqual(done.note, VMQuickInstallNote.finishedPending)
        // Running now: no such note.
        XCTAssertNil(try XCTUnwrap(LiveVirtualMachineService.merge(entries: VMBundleScanner.scan(root: root), previous: [], liveIDs: [config.id]).first).note)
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

    func testShareNamesNeverCollideWithAFolderAlreadyNamedLikeASuffix() {
        let names = VMConfigurationBuilder.shareNames(for: [
            VMShare(path: "/a/data", readOnly: false),
            VMShare(path: "/b/data", readOnly: false),
            VMShare(path: "/c/data-2", readOnly: false),
            VMShare(path: "/d/data-2", readOnly: false),
            VMShare(path: "/e/data", readOnly: false)
        ])
        XCTAssertEqual(names.count, 5)
        XCTAssertEqual(Set(names).count, 5, "\(names)")
        XCTAssertEqual(names.first, "data")
    }

    func testShareNamesSuffixedFolderFirstStillUnique() {
        let names = VMConfigurationBuilder.shareNames(for: [
            VMShare(path: "/c/data-2", readOnly: false),
            VMShare(path: "/a/data", readOnly: false),
            VMShare(path: "/b/data", readOnly: false)
        ])
        XCTAssertEqual(Set(names).count, 3, "\(names)")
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
        } catch let error as LadaError {
            XCTAssertTrue(error.explanation.hasPrefix("Can't save"), error.explanation)
        }
        try await service.start(id: config.id)
        do {
            try await service.delete(id: config.id)
            XCTFail("Deleting a running VM should fail")
        } catch let error as LadaError {
            XCTAssertTrue(error.explanation.hasPrefix("Can't delete"), error.explanation)
        }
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

final class ProgressThrottleTests: XCTestCase {
    func testPublishesOnlyMeaningfulSteps() {
        var throttle = ProgressThrottle()
        let t0 = Date(timeIntervalSince1970: 1000)
        XCTAssertTrue(throttle.shouldPublish(0.0, at: t0), "the first value is published")
        XCTAssertFalse(throttle.shouldPublish(0.001, at: t0.addingTimeInterval(0.01)))
        XCTAssertFalse(throttle.shouldPublish(0.004, at: t0.addingTimeInterval(0.1)))
        XCTAssertTrue(throttle.shouldPublish(0.005, at: t0.addingTimeInterval(0.11)), "a 0.5% step is published")
        XCTAssertFalse(throttle.shouldPublish(0.006, at: t0.addingTimeInterval(0.2)))
        XCTAssertTrue(throttle.shouldPublish(0.007, at: t0.addingTimeInterval(0.4)), "a change after 0.25 s is published")
        XCTAssertFalse(throttle.shouldPublish(0.007, at: t0.addingTimeInterval(5)), "no change, no publish")
        XCTAssertTrue(throttle.shouldPublish(1.0, at: t0.addingTimeInterval(5.01)), "completion is always published")
    }

    func testAHundredThousandChunksBecomeAFewHundredUpdates() {
        var throttle = ProgressThrottle()
        let start = Date(timeIntervalSince1970: 0)
        var published = 0
        for i in 0...100_000 where throttle.shouldPublish(Double(i) / 100_000, at: start.addingTimeInterval(Double(i) * 0.0001)) {
            published += 1
        }
        XCTAssertLessThanOrEqual(published, 202)
        XCTAssertGreaterThan(published, 100)
    }
}

@MainActor
final class RestoreImageDownloadTests: XCTestCase {
    func testDownloadShowsOnTheVMAndIsSharedByConcurrentCallers() async throws {
        let service = MockVirtualMachineService()
        service.downloadDuration = .milliseconds(200)
        let a = VMConfigTests.macOS(name: "mac-a")
        let b = VMConfigTests.macOS(name: "mac-b")
        try await service.create(a)
        try await service.create(b)

        let first = Task { try await service.downloadLatestRestoreImage(for: a.id) }
        while service.machine(a.id)?.state != .downloading { await Task.yield() }
        XCTAssertNotNil(service.machine(a.id)?.progress)
        // Starting or installing while downloading is refused.
        do {
            try await service.start(id: a.id)
            XCTFail("start during a download should fail")
        } catch {}
        let second = try await service.downloadLatestRestoreImage(for: b.id)
        let firstURL = try await first.value
        XCTAssertEqual(firstURL, second)
        XCTAssertEqual(service.downloadsStarted, 1, "concurrent callers share one download")
        XCTAssertEqual(service.machine(a.id)?.state, .stopped)
        XCTAssertEqual(service.machine(b.id)?.state, .stopped)
        XCTAssertNil(service.machine(a.id)?.progress)
    }
}

@MainActor
final class LiveVirtualMachineFileTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("lada-vm-live-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    /// The Quick Install volume is deleted on disk: by Finish Installation and before a duplicate.
    func testQuickInstallSeedIsDeletedOnDisk() async throws {
        let service = LiveVirtualMachineService(root: root, networks: MockVMNetworkService())
        var config = VMConfigTests.linux()
        config.quickInstallSeed = true
        try await service.create(config)
        let bundle = VMBundle(url: VMBundle.url(for: config.id, in: root))
        try Data("seed".utf8).write(to: bundle.quickInstallSeedURL)

        let copyID = try await service.duplicate(id: config.id, newName: "copy")
        let copy = VMBundle(url: try XCTUnwrap(service.machine(copyID)).bundleURL)
        XCTAssertFalse(FileManager.default.fileExists(atPath: copy.quickInstallSeedURL.path))
        XCTAssertFalse(try copy.readConfig().quickInstallSeed)
        XCTAssertTrue(FileManager.default.fileExists(atPath: bundle.quickInstallSeedURL.path), "the original keeps its seed")

        try await service.detachInstaller(id: config.id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: bundle.quickInstallSeedURL.path))
        let after = try bundle.readConfig()
        XCTAssertFalse(after.quickInstallSeed)
        XCTAssertNil(after.installerPath)
    }

    func testRefreshWithDuplicateIDsDoesNotTrap() async throws {
        let service = LiveVirtualMachineService(root: root, networks: MockVMNetworkService())
        let config = VMConfigTests.linux()
        try await service.create(config)
        let url = VMBundle.url(for: config.id, in: root)
        try FileManager.default.copyItem(at: url, to: root.appendingPathComponent("\(config.id.uuidString) copy.ladavm"))
        service.refresh()
        service.refresh()
        XCTAssertEqual(service.machines.count, 2)
        XCTAssertEqual(Set(service.machines.map(\.id)).count, 2)
        XCTAssertEqual(service.machine(config.id)?.bundleURL.standardizedFileURL, url.standardizedFileURL)
    }

    func testCreateWritesBundleAndRejectsProblems() async throws {
        let service = LiveVirtualMachineService(root: root, networks: MockVMNetworkService())
        var bad = VMConfigTests.linux()
        bad.installerPath = nil
        do {
            try await service.create(bad)
            XCTFail("a config with a problem must not be created")
        } catch {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: VMBundle.url(for: bad.id, in: root).path))

        let config = VMConfigTests.linux()
        try await service.create(config)
        let bundle = VMBundle(url: VMBundle.url(for: config.id, in: root))
        XCTAssertEqual(try bundle.readConfig(), config)
        XCTAssertTrue(FileManager.default.fileExists(atPath: bundle.diskURL.path))
    }

    func testDuplicateDropsIdentityAndSavedState() async throws {
        let service = LiveVirtualMachineService(root: root, networks: MockVMNetworkService())
        let config = VMConfigTests.linux()
        try await service.create(config)
        let source = VMBundle(url: VMBundle.url(for: config.id, in: root))
        for url in [source.saveFileURL, source.macAddressURL, source.machineIdentifierURL] {
            try Data([1]).write(to: url)
        }
        let copyID = try await service.duplicate(id: config.id, newName: "copy")
        let copy = VMBundle(url: VMBundle.url(for: copyID, in: root))
        XCTAssertEqual(try copy.readConfig().id, copyID)
        XCTAssertEqual(try copy.readConfig().name, "copy")
        for url in [copy.saveFileURL, copy.macAddressURL, copy.machineIdentifierURL] {
            XCTAssertFalse(FileManager.default.fileExists(atPath: url.path), url.lastPathComponent)
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.saveFileURL.path), "the original keeps its state")
        XCTAssertEqual(service.machine(config.id)?.hasSavedState, true)
    }

    func testDetachIsRefusedWhileAStateIsSaved() async throws {
        let service = LiveVirtualMachineService(root: root, networks: MockVMNetworkService())
        let config = VMConfigTests.linux()
        try await service.create(config)
        try Data([1]).write(to: VMBundle(url: VMBundle.url(for: config.id, in: root)).saveFileURL)
        service.refresh()
        do {
            try await service.detachInstaller(id: config.id)
            XCTFail("detaching would make the saved state unrestorable")
        } catch {}
        XCTAssertNotNil(service.machine(config.id)?.config?.installerPath)
    }
}

/// Duplicate from the VM page's menu, the VM list's context menu and the VM Overview row menu.
@MainActor
final class VMDuplicateTests: XCTestCase {
    private func makeState() -> (AppState, MockVirtualMachineService) {
        let vms = MockVirtualMachineService.withSampleMachines()
        let state = AppState(preferences: AppPreferences(), injectedService: MockContainerRuntimeService(),
                             virtualMachineService: vms)
        return (state, vms)
    }

    func testOnlyAStoppedReadableVMCanBeDuplicated() throws {
        let (_, vms) = makeState()
        let stopped = try XCTUnwrap(vms.machines.first { $0.state == .stopped })
        let running = try XCTUnwrap(vms.machines.first { $0.state == .running })
        XCTAssertNil(VMDuplicate.blockedReason(for: stopped))
        XCTAssertEqual(VMDuplicate.blockedReason(for: running), "Shut down \(running.name) to duplicate it.")
        var damaged = stopped
        damaged.config = nil
        XCTAssertNotNil(VMDuplicate.blockedReason(for: damaged))
        XCTAssertNotNil(VMDuplicate.blockedReason(for: nil))
    }

    func testSuggestedNameIsFree() {
        XCTAssertEqual(VMDuplicate.suggestedName(for: "web", existingNames: ["web"]), "web copy")
        XCTAssertEqual(VMDuplicate.suggestedName(for: "web", existingNames: ["web", "web copy"]), "web copy 2")
        XCTAssertEqual(VMDuplicate.suggestedName(for: "web", existingNames: ["web", "web copy", "web copy 2"]), "web copy 3")
    }

    func testDuplicateSelectsTheCopyAndRemeasuresDiskUsage() async throws {
        let (state, vms) = makeState()
        let source = try XCTUnwrap(vms.machines.first { $0.state == .stopped })
        let measured = ProbeLog()
        state.vmBundleDiskProbe = { bundles in await measured.add(bundles.count); return Int64(bundles.count) }

        await VMDuplicate.run(appState: state, id: source.id, name: "copy-of-mac")

        let copy = try XCTUnwrap(vms.machines.first { $0.name == "copy-of-mac" })
        XCTAssertEqual(state.selectedVirtualMachineID, copy.id)
        let counts = await measured.counts
        XCTAssertEqual(counts.last, vms.machines.count, "disk usage was not re-measured after the change")
        XCTAssertEqual(state.vmBundleDiskBytes, Int64(vms.machines.count))
    }
}

private actor ProbeLog {
    private(set) var counts: [Int] = []
    func add(_ count: Int) { counts.append(count) }
}
