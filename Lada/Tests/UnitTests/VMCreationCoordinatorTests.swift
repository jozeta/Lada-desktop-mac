import XCTest
@testable import Lada

@MainActor
final class VMCreationCoordinatorTests: XCTestCase {
    private var vms: MockVirtualMachineService!
    private var images: MockVMImageService!
    private var opened: [UUID] = []
    private var coordinator: VMCreationCoordinator!

    private let ubuntuID = "ubuntu-26.04-desktop"
    private var macOSCatalogID: String { MacOSRestoreCatalog.builtIn[0].id }

    override func setUp() async throws {
        vms = MockVirtualMachineService()
        images = MockVMImageService()
        opened = []
        coordinator = VMCreationCoordinator(vms: vms, images: images) { [weak self] id in self?.opened.append(id) }
    }

    private func linux(_ name: String = "ubuntu-dev") -> VMConfig {
        var config = VMConfigTests.linux(name: name)
        config.installerPath = nil
        return config
    }

    private func waitFor(_ condition: @MainActor () -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
        for _ in 0..<2000 where !condition() { await Task.yield() }
        XCTAssertTrue(condition(), "condition never became true", file: file, line: line)
    }

    func testLibraryLinuxImageAttachesTheFileStartsAndOpensTheDisplay() async throws {
        let entry = try await images.download(catalogID: ubuntuID)
        let config = linux()
        try await coordinator.create(config, image: .library(entry.id))
        let vm = try XCTUnwrap(vms.machine(config.id))
        XCTAssertEqual(vm.config?.installerPath, images.fileURL(for: entry).path)
        XCTAssertNil(vm.config?.pendingImageID)
        XCTAssertEqual(vm.state, .running)
        XCTAssertEqual(opened, [config.id])
    }

    func testCatalogMacOSImageDownloadsThenInstallsFromTheLibraryFile() async throws {
        images.downloadDuration = .milliseconds(200)
        let config = VMConfigTests.macOS()
        let create = Task { try await coordinator.create(config, image: .catalog(macOSCatalogID)) }
        await waitFor { self.vms.machine(config.id)?.state == .downloading }
        XCTAssertEqual(vms.machine(config.id)?.config?.pendingImageID, macOSCatalogID)
        try await create.value

        let entry = try XCTUnwrap(images.libraryEntry(forCatalogID: macOSCatalogID))
        let vm = try XCTUnwrap(vms.machine(config.id))
        XCTAssertEqual(vms.installSources[config.id], images.fileURL(for: entry))
        XCTAssertNil(vm.config?.pendingImageID)
        XCTAssertFalse(vm.needsInstall)
        XCTAssertEqual(vm.state, .stopped)
        XCTAssertEqual(images.downloadsStarted, 1)
    }

    func testFailedDownloadLeavesTheVMWaitingAndNeverStarted() async throws {
        images.downloadFailure = "The server answered 503 for ubuntu-26.04-desktop-arm64.iso."
        let config = linux()
        do {
            try await coordinator.create(config, image: .catalog(ubuntuID))
            XCTFail("a failed download must be reported")
        } catch {}
        let vm = try XCTUnwrap(vms.machine(config.id))
        XCTAssertEqual(vm.state, .waitingForImage("The server answered 503 for ubuntu-26.04-desktop-arm64.iso."))
        XCTAssertEqual(vm.config?.pendingImageID, ubuntuID)
        XCTAssertNil(vm.config?.installerPath)
        XCTAssertTrue(opened.isEmpty)
        do {
            try await vms.start(id: config.id)
            XCTFail("a VM waiting for its image must not start")
        } catch {}
    }

    func testCancelledDownloadShowsImageNotDownloadedAndRetryContinues() async throws {
        images.downloadDuration = .seconds(30)
        let config = linux()
        let create = Task { try await coordinator.create(config, image: .catalog(ubuntuID)) }
        await waitFor { self.images.downloads[self.ubuntuID] != nil && self.vms.machine(config.id)?.state == .downloading }
        images.cancelDownload(catalogID: ubuntuID)
        try await create.value
        XCTAssertEqual(vms.machine(config.id)?.state, .waitingForImage("Image not downloaded"))

        images.downloadDuration = .zero
        await coordinator.retry(id: config.id)
        let vm = try XCTUnwrap(vms.machine(config.id))
        XCTAssertEqual(vm.state, .running)
        XCTAssertNil(vm.config?.pendingImageID)
        XCTAssertEqual(opened, [config.id])
    }

    func testTwoVMsWaitingForOneImageShareTheDownloadAndBothContinue() async throws {
        images.downloadDuration = .milliseconds(200)
        let first = linux("first")
        let second = linux("second")
        let a = Task { try await coordinator.create(first, image: .catalog(ubuntuID)) }
        let b = Task { try await coordinator.create(second, image: .catalog(ubuntuID)) }
        try await a.value
        try await b.value
        XCTAssertEqual(images.downloadsStarted, 1)
        XCTAssertEqual(vms.machine(first.id)?.state, .running)
        XCTAssertEqual(vms.machine(second.id)?.state, .running)
        XCTAssertEqual(Set(opened), [first.id, second.id])
    }

    func testDeletingAWaitingVMDoesNotCancelTheDownload() async throws {
        images.downloadDuration = .milliseconds(200)
        let config = linux()
        let create = Task { try await coordinator.create(config, image: .catalog(ubuntuID)) }
        await waitFor { self.vms.machine(config.id)?.state == .downloading }
        try await vms.delete(id: config.id)
        XCTAssertNotNil(images.downloads[ubuntuID])
        try await create.value
        XCTAssertNotNil(images.libraryEntry(forCatalogID: ubuntuID))
        XCTAssertNil(vms.machine(config.id))
        XCTAssertTrue(opened.isEmpty)
    }

    func testOtherVMsWaitingForTheSameImageAreCounted() async throws {
        images.downloadDuration = .seconds(30)
        let first = linux("first")
        let second = linux("second")
        let a = Task { try await coordinator.create(first, image: .catalog(ubuntuID)) }
        let b = Task { try await coordinator.create(second, image: .catalog(ubuntuID)) }
        await waitFor { self.vms.machine(first.id)?.state == .downloading && self.vms.machine(second.id)?.state == .downloading }
        XCTAssertEqual(VMCreationCoordinator.othersWaiting(on: ubuntuID, besides: first.id, in: vms.machines), 1)
        images.cancelDownload(catalogID: ubuntuID)
        _ = try? await a.value
        _ = try? await b.value
        XCTAssertEqual(vms.machine(first.id)?.state, .waitingForImage("Image not downloaded"))
        XCTAssertEqual(vms.machine(second.id)?.state, .waitingForImage("Image not downloaded"))
    }

    func testResumeAtLaunchMarksPendingBundlesInterrupted() async throws {
        var config = linux()
        config.pendingImageID = ubuntuID
        try await vms.create(config)
        vms.markDownloading(id: config.id, progress: 0.3)
        coordinator.resumePendingAtLaunch()
        XCTAssertEqual(vms.machine(config.id)?.state, .waitingForImage("Download interrupted"))
        XCTAssertEqual(images.downloadsStarted, 0)
    }

    func testMarkersLeaveVMsWithoutAPendingImageAlone() async throws {
        let config = VMConfigTests.linux()
        try await vms.create(config)
        vms.markWaiting(id: config.id, reason: "x")
        vms.markDownloading(id: config.id, progress: 0.5)
        XCTAssertEqual(vms.machine(config.id)?.state, .stopped)
    }

    func testImageOfTheWrongKindIsRefused() async throws {
        let config = VMConfigTests.macOS()
        do {
            try await coordinator.create(config, image: .catalog(ubuntuID))
            XCTFail("a Linux image can't install macOS")
        } catch {}
        XCTAssertNil(vms.machine(config.id))
    }
}

@MainActor
final class VMPendingImageBundleTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("lada-vm-pending-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    func testConfigWithoutPendingImageIDDecodes() throws {
        let json = """
        {"id":"7A1F0C55-2B1E-4B7A-9C11-000000000001","name":"old","kind":"linux","cpus":2,"memoryMB":2048,"diskGB":20,
         "shares":[],"rosetta":false,"clipboard":false,"installerPath":"/tmp/a.iso","displayWidth":1280,"displayHeight":800}
        """
        let config = try JSONDecoder().decode(VMConfig.self, from: Data(json.utf8))
        XCTAssertNil(config.pendingImageID)
        XCTAssertEqual(config.name, "old")
    }

    func testPendingImageIDRoundTrips() throws {
        var config = VMConfigTests.macOS()
        config.pendingImageID = "macos-15.6-24G84"
        XCTAssertEqual(try JSONDecoder().decode(VMConfig.self, from: JSONEncoder().encode(config)), config)
    }

    func testAPendingBundleIsWaitingAfterRelaunch() async throws {
        var config = VMConfigTests.linux()
        config.installerPath = nil
        config.pendingImageID = "ubuntu-26.04-desktop"
        let first = LiveVirtualMachineService(root: root)
        try await first.create(config)
        XCTAssertEqual(try VMBundle(url: VMBundle.url(for: config.id, in: root)).readConfig().pendingImageID, "ubuntu-26.04-desktop")

        let relaunched = LiveVirtualMachineService(root: root)
        relaunched.refresh()
        XCTAssertEqual(relaunched.machine(config.id)?.state, .waitingForImage("Download interrupted"))
        relaunched.markWaiting(id: config.id, reason: "Image not downloaded")
        relaunched.refresh()
        XCTAssertEqual(relaunched.machine(config.id)?.state, .waitingForImage("Image not downloaded"))
        relaunched.markDownloading(id: config.id, progress: 0.4)
        relaunched.refresh()
        XCTAssertEqual(relaunched.machine(config.id)?.state, .downloading)
        XCTAssertEqual(relaunched.machine(config.id)?.progress, 0.4)
    }

    func testClearingThePendingImageAttachesTheInstaller() async throws {
        var config = VMConfigTests.linux()
        config.installerPath = nil
        config.pendingImageID = "ubuntu-26.04-desktop"
        let service = LiveVirtualMachineService(root: root)
        try await service.create(config)
        service.markDownloading(id: config.id, progress: 1)
        try await service.clearPendingImage(id: config.id, installerPath: "/tmp/ubuntu.iso")
        let saved = try VMBundle(url: VMBundle.url(for: config.id, in: root)).readConfig()
        XCTAssertNil(saved.pendingImageID)
        XCTAssertEqual(saved.installerPath, "/tmp/ubuntu.iso")
        XCTAssertEqual(service.machine(config.id)?.state, .stopped)
    }

    func testAWaitingVMCanBeDeleted() async throws {
        var config = VMConfigTests.linux()
        config.installerPath = nil
        config.pendingImageID = "ubuntu-26.04-desktop"
        let service = MockVirtualMachineService()
        try await service.create(config)
        XCTAssertEqual(service.machine(config.id)?.state, .waitingForImage("Download interrupted"))
        service.markDownloading(id: config.id, progress: 0.2)
        try await service.delete(id: config.id)
        XCTAssertNil(service.machine(config.id))
    }
}
