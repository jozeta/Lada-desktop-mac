import XCTest
@testable import Lada

@MainActor
final class VMImageServiceMockTests: XCTestCase {
    // MARK: Mock service

    func testTwoDownloadsOfOneImageShareOneResult() async throws {
        let service = MockVMImageService()
        service.downloadDuration = .milliseconds(100)
        let id = try XCTUnwrap(service.catalog.first?.id)
        async let first = service.download(catalogID: id)
        async let second = service.download(catalogID: id)
        let (a, b) = try await (first, second)
        XCTAssertEqual(a, b)
        XCTAssertEqual(service.downloadsStarted, 1)
        XCTAssertEqual(service.library.filter { $0.catalogID == id }.count, 1)
        XCTAssertEqual(service.libraryEntry(forCatalogID: id), a)
        XCTAssertNil(service.downloads[id])
    }

    func testDownloadShowsRunningState() async throws {
        let service = MockVMImageService()
        service.downloadDuration = .seconds(5)
        let id = try XCTUnwrap(service.catalog.first?.id)
        let task = Task { try await service.download(catalogID: id) }
        while service.downloads[id] == nil { await Task.yield() }
        guard case .running = service.downloads[id] else { return XCTFail("expected a running download") }
        service.cancelDownload(catalogID: id)
        _ = try? await task.value
    }

    func testCancelFailsEveryWaiter() async throws {
        let service = MockVMImageService()
        service.downloadDuration = .seconds(30)
        let id = try XCTUnwrap(service.catalog.first?.id)
        let first = Task { try await service.download(catalogID: id) }
        let second = Task { try await service.download(catalogID: id) }
        while service.downloadsStarted == 0 || service.joins == 0 { await Task.yield() }
        service.cancelDownload(catalogID: id)
        for task in [first, second] {
            do {
                _ = try await task.value
                XCTFail("a waiter finished after cancel")
            } catch {}
        }
        XCTAssertNil(service.libraryEntry(forCatalogID: id))
        XCTAssertNil(service.downloads[id])
    }

    func testUnknownCatalogIDThrows() async {
        let service = MockVMImageService()
        do {
            _ = try await service.download(catalogID: "no-such-image")
            XCTFail("expected an error")
        } catch {}
    }

    func testAddCustomKindsByExtension() async throws {
        let service = MockVMImageService()
        let iso = try await service.addCustom(url: URL(fileURLWithPath: "/Users/demo/Downloads/alpine.iso"))
        XCTAssertEqual(iso.kind, .linux)
        XCTAssertTrue(iso.isCustom)
        XCTAssertEqual(iso.customPath, "/Users/demo/Downloads/alpine.iso")
        let img = try await service.addCustom(url: URL(fileURLWithPath: "/tmp/disk.img"))
        XCTAssertEqual(img.kind, .linux)
        let ipsw = try await service.addCustom(url: URL(fileURLWithPath: "/tmp/UniversalMac.ipsw"))
        XCTAssertEqual(ipsw.kind, .macOS)
        do {
            _ = try await service.addCustom(url: URL(fileURLWithPath: "/tmp/installer.dmg"))
            XCTFail("expected an error for .dmg")
        } catch {}
        XCTAssertEqual(service.library.count, 3)
    }

    func testDeleteRemovesLibraryEntry() async throws {
        let service = MockVMImageService()
        let entry = try await service.addCustom(url: URL(fileURLWithPath: "/tmp/x.iso"))
        try service.delete(libraryID: entry.id)
        XCTAssertTrue(service.library.isEmpty)
    }

    // MARK: Live service, catalog refresh with no network

    private func temporaryRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lada-images-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    private let ubuntu = VMImageCatalogEntry(
        id: "ubuntu-26.04-desktop", kind: .linux, displayName: "Ubuntu 26.04 LTS Desktop", version: "26.04",
        build: nil, downloadURL: URL(string: "https://cdimage.ubuntu.com/ubuntu/releases/26.04/release/ubuntu-26.04-desktop-arm64.iso")!,
        fileName: "ubuntu-26.04-desktop-arm64.iso", sizeBytes: 6_000_000_000, checksum: .sha256(String(repeating: "b", count: 64)))

    func testOfflineRefreshUsesCatalogCache() async throws {
        let root = try temporaryRoot()
        let folder = root.appendingPathComponent("VMImages", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONEncoder().encode([ubuntu]).write(to: folder.appendingPathComponent("catalog-cache.json"))
        let service = LiveVMImageService(
            folder: folder, restoreImagesFolder: root.appendingPathComponent("RestoreImages"), hostMajor: 27,
            fetchCatalog: { throw URLError(.notConnectedToInternet) })
        await service.refreshCatalog()
        XCTAssertEqual(service.catalog, [ubuntu])
        XCTAssertEqual(service.catalogNote, "Couldn't refresh (offline)")
    }

    func testOfflineRefreshWithoutCacheShowsBuiltInMacOS() async throws {
        let root = try temporaryRoot()
        let service = LiveVMImageService(
            folder: root.appendingPathComponent("VMImages"), restoreImagesFolder: root.appendingPathComponent("RestoreImages"),
            hostMajor: 15, fetchCatalog: { throw URLError(.notConnectedToInternet) })
        await service.refreshCatalog()
        XCTAssertEqual(service.catalog.map(\.version), ["15.6.1", "14.6.1", "13.6", "12.6"])
        XCTAssertEqual(service.catalogNote, "Couldn't refresh (offline)")
    }

    func testOnlineRefreshComposesAndWritesCache() async throws {
        let root = try temporaryRoot()
        let folder = root.appendingPathComponent("VMImages", isDirectory: true)
        let current = macEntry("27.2.1", "26C101")
        let fetch = VMImageCatalogFetch(linux: [ubuntu], macOSCurrent: [current], latestSupportedBuild: nil)
        let service = LiveVMImageService(
            folder: folder, restoreImagesFolder: root.appendingPathComponent("RestoreImages"), hostMajor: 27,
            fetchCatalog: { fetch })
        await service.refreshCatalog()
        XCTAssertNil(service.catalogNote)
        XCTAssertEqual(service.catalog.first, ubuntu)
        XCTAssertEqual(service.catalog.filter { $0.kind == .macOS }.first, current)
        let cached = try JSONDecoder().decode([VMImageCatalogEntry].self,
                                              from: Data(contentsOf: folder.appendingPathComponent("catalog-cache.json")))
        XCTAssertEqual(cached, service.catalog)
    }

    func testLiveAdoptsRestoreImagesOnInit() throws {
        let root = try temporaryRoot()
        let restore = root.appendingPathComponent("RestoreImages", isDirectory: true)
        try FileManager.default.createDirectory(at: restore, withIntermediateDirectories: true)
        try Data([1, 2, 3]).write(to: restore.appendingPathComponent("UniversalMac_26.6.2_25G83_Restore.ipsw"))
        let service = LiveVMImageService(folder: root.appendingPathComponent("VMImages"), restoreImagesFolder: restore,
                                         hostMajor: 27, fetchCatalog: { throw URLError(.notConnectedToInternet) })
        XCTAssertEqual(service.library.map(\.version), ["26.6.2"])
    }

    // MARK: Pure decisions

    private func macEntry(_ version: String, _ build: String) -> VMImageCatalogEntry {
        VMImageCatalogEntry(
            id: "macos-\(version)-\(build)", kind: .macOS, displayName: "macOS \(version)", version: version, build: build,
            downloadURL: URL(string: "https://updates.cdn-apple.com/x/UniversalMac_\(version)_\(build)_Restore.ipsw")!,
            fileName: "UniversalMac_\(version)_\(build)_Restore.ipsw", sizeBytes: nil, checksum: .sha1(String(repeating: "c", count: 40)))
    }

    func testCurrentMacOSPicksTheBuildThisMacSupports() {
        let builds = [macEntry("27.2.1", "26C101"), macEntry("27.2.1", "26C105"), macEntry("27.2.1", "26C99")]
        XCTAssertEqual(VMImageCatalogComposer.currentMacOS(from: builds, latestSupportedBuild: "26C101")?.build, "26C101")
    }

    func testCurrentMacOSFallsBackToHighestBuildInAnyOrder() {
        let builds = [macEntry("27.2.1", "26C101"), macEntry("27.2.1", "26C105"), macEntry("27.2.1", "26C99")]
        XCTAssertEqual(VMImageCatalogComposer.currentMacOS(from: builds, latestSupportedBuild: nil)?.build, "26C105")
        XCTAssertEqual(VMImageCatalogComposer.currentMacOS(from: builds.reversed(), latestSupportedBuild: "nope")?.build, "26C105")
        XCTAssertEqual(VMImageCatalogComposer.currentMacOS(from: builds.shuffled(), latestSupportedBuild: nil)?.build, "26C105")
        XCTAssertNil(VMImageCatalogComposer.currentMacOS(from: [], latestSupportedBuild: nil))
    }

    func testComposeOffersOneCurrentMacOSEntry() {
        let fetch = VMImageCatalogFetch(
            linux: [ubuntu], macOSCurrent: [macEntry("27.2.1", "26C101"), macEntry("27.2.1", "26C105")], latestSupportedBuild: nil)
        let catalog = VMImageCatalogComposer.compose(fetch, hostMajor: 27)
        XCTAssertEqual(catalog.filter { $0.version == "27.2.1" }.count, 1)
        XCTAssertEqual(catalog.filter { $0.kind == .macOS }.map(\.version), ["27.2.1", "26.6.2", "15.6.1", "14.6.1", "13.6", "12.6"])
    }

    func testNetworkPolicy() {
        XCTAssertTrue(VMImageNetworkPolicy.allows(URL(string: "https://cdimage.ubuntu.com/a.iso")!))
        XCTAssertTrue(VMImageNetworkPolicy.allows(URL(string: "https://updates.cdn-apple.com/a.ipsw")!))
        XCTAssertFalse(VMImageNetworkPolicy.allows(URL(string: "http://cdimage.ubuntu.com/a.iso")!))
        XCTAssertFalse(VMImageNetworkPolicy.allows(URL(string: "https://example.com/a.iso")!))
        XCTAssertFalse(VMImageNetworkPolicy.allows(URL(string: "https://cdimage.ubuntu.com.example.com/a.iso")!))
        XCTAssertTrue(VMImageNetworkPolicy.allowsRedirect(to: URL(string: "https://mirror.example.org/fedora/a.iso")!))
        XCTAssertFalse(VMImageNetworkPolicy.allowsRedirect(to: URL(string: "http://mirror.example.org/fedora/a.iso")!))
    }

    func testResumeOffset() {
        XCTAssertEqual(VMImageDownloadPlan.resumeOffset(partialSize: 500, acceptsRanges: true, total: 1_000), 500)
        XCTAssertEqual(VMImageDownloadPlan.resumeOffset(partialSize: 500, acceptsRanges: true, total: nil), 500)
        XCTAssertEqual(VMImageDownloadPlan.resumeOffset(partialSize: 500, acceptsRanges: false, total: 1_000), 0)
        XCTAssertEqual(VMImageDownloadPlan.resumeOffset(partialSize: 0, acceptsRanges: true, total: 1_000), 0)
        // A partial as large as (or larger than) the file can't be resumed: start again.
        XCTAssertEqual(VMImageDownloadPlan.resumeOffset(partialSize: 1_000, acceptsRanges: true, total: 1_000), 0)
        XCTAssertEqual(VMImageDownloadPlan.resumeOffset(partialSize: 2_000, acceptsRanges: true, total: 1_000), 0)
    }

    func testFreeSpaceNeedsSizePlusOneGigabyte() {
        let gigabyte: Int64 = 1_000_000_000
        XCTAssertNil(VMImageDownloadPlan.freeSpaceProblem(available: 7 * gigabyte, remaining: 6 * gigabyte))
        XCTAssertNotNil(VMImageDownloadPlan.freeSpaceProblem(available: 7 * gigabyte - 1, remaining: 6 * gigabyte))
        XCTAssertNil(VMImageDownloadPlan.freeSpaceProblem(available: nil, remaining: 6 * gigabyte))
    }

    func testHTTPProblems() {
        let builtIn = MacOSRestoreCatalog.builtIn[1]
        XCTAssertEqual(VMImageDownloadPlan.httpProblem(status: 404, entry: builtIn), "Apple no longer offers macOS 15.6.1 for download.")
        XCTAssertEqual(VMImageDownloadPlan.httpProblem(status: 410, entry: builtIn), "Apple no longer offers macOS 15.6.1 for download.")
        XCTAssertNil(VMImageDownloadPlan.httpProblem(status: 200, entry: builtIn))
        XCTAssertNil(VMImageDownloadPlan.httpProblem(status: 206, entry: builtIn))
        XCTAssertEqual(VMImageDownloadPlan.httpProblem(status: 404, entry: ubuntu),
                       "The server answered 404 for ubuntu-26.04-desktop-arm64.iso.")
        XCTAssertEqual(VMImageDownloadPlan.checksumMismatch, "The download didn't match its checksum; nothing was installed.")
    }

    func testFedoraChecksumFileFoundInFolderListing() {
        let html = """
        <a href="Fedora-Workstation-Live-43-1.6.aarch64.iso">Fedora-Workstation-Live-43-1.6.aarch64.iso</a>
        <a href="Fedora-Workstation-43-1.6-aarch64-CHECKSUM">Fedora-Workstation-43-1.6-aarch64-CHECKSUM</a>
        <a href="../evil/x-CHECKSUM">x</a>
        """
        XCTAssertEqual(VMImageCatalogComposer.checksumFileName(inFolderListing: html), "Fedora-Workstation-43-1.6-aarch64-CHECKSUM")
        XCTAssertNil(VMImageCatalogComposer.checksumFileName(inFolderListing: "<html></html>"))
    }

    func testLinuxEntryFromResolvedFile() throws {
        let source = try XCTUnwrap(LinuxImageSource.all.first { $0.id == "fedora-workstation-43" })
        let entry = VMImageCatalogComposer.linuxEntry(
            source: source, fileName: "Fedora-Workstation-Live-43-1.6.aarch64.iso", sha256: String(repeating: "d", count: 64))
        XCTAssertEqual(entry.downloadURL.absoluteString,
                       "https://download.fedoraproject.org/pub/fedora/linux/releases/43/Workstation/aarch64/iso/Fedora-Workstation-Live-43-1.6.aarch64.iso")
        XCTAssertEqual(entry.version, "43-1.6")
        XCTAssertNil(entry.sizeBytes)
        XCTAssertEqual(entry.checksum, .sha256(String(repeating: "d", count: 64)))
    }
}
