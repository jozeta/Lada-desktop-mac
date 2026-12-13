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

    func testRetryAfterCancelSurvivesTheOldDownloadFinishingLate() async throws {
        let service = MockVMImageService()
        service.downloadDuration = .seconds(30)
        service.cancelLatency = .milliseconds(300)
        let id = try XCTUnwrap(service.catalog.first?.id)
        let old = Task { try await service.download(catalogID: id) }
        while service.downloadsStarted == 0 { await Task.yield() }
        service.cancelDownload(catalogID: id)

        service.downloadDuration = .milliseconds(600)
        let retry = Task { try await service.download(catalogID: id) }
        while service.downloads[id] == nil { await Task.yield() }

        // The old download ends (late) while the retry is under way.
        do {
            _ = try await old.value
            XCTFail("the cancelled download finished")
        } catch {}
        guard case .running = service.downloads[id] else { return XCTFail("the retry's progress was cleared by the old download") }

        let result = try await retry.value
        XCTAssertEqual(result.catalogID, id)
        XCTAssertEqual(service.libraryEntry(forCatalogID: id), result)
        XCTAssertEqual(service.library.count, 1)
        XCTAssertNil(service.downloads[id])
        XCTAssertEqual(service.downloadsStarted, 2)
    }

    func testRetryWaitsForTheCancelledDownloadBeforeStarting() async throws {
        let service = MockVMImageService()
        service.downloadDuration = .seconds(30)
        service.cancelLatency = .milliseconds(300)
        let id = try XCTUnwrap(service.catalog.first?.id)
        let old = Task { try await service.download(catalogID: id) }
        while service.downloadsStarted == 0 { await Task.yield() }
        service.cancelDownload(catalogID: id)
        service.downloadDuration = .zero
        let retry = Task { try await service.download(catalogID: id) }
        _ = try? await old.value
        _ = try await retry.value
        // The retry's work began only after the old one had stopped touching its files.
        XCTAssertEqual(service.overlappingRuns, 0)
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
        XCTAssertTrue(VMImageNetworkPolicy.allows(URL(string: "https://dl.fedoraproject.org/pub/a.iso")!))
        XCTAssertFalse(VMImageNetworkPolicy.allows(URL(string: "http://cdimage.ubuntu.com/a.iso")!))
        // Fedora images come from dl.fedoraproject.org; its mirror-handing host isn't used at all.
        XCTAssertFalse(VMImageNetworkPolicy.allows(URL(string: "https://download.fedoraproject.org/pub/a.iso")!))
        XCTAssertEqual(VMImageNetworkPolicy.mirrorRedirectHosts, ["cdimage.debian.org", "download.opensuse.org"])
        XCTAssertFalse(VMImageNetworkPolicy.allows(URL(string: "https://example.com/a.iso")!))
        XCTAssertFalse(VMImageNetworkPolicy.allows(URL(string: "https://cdimage.ubuntu.com.example.com/a.iso")!))
    }

    private func redirect(_ from: String, _ to: String, _ purpose: VMImageNetworkPolicy.Purpose) -> Bool {
        VMImageNetworkPolicy.allowsRedirect(from: URL(string: from), to: URL(string: to), purpose: purpose)
    }

    func testChecksumListRedirectToAnotherHostIsRefused() {
        XCTAssertFalse(redirect("https://cdimage.ubuntu.com/ubuntu/releases/26.04/release/SHA256SUMS",
                                "https://evil.example.com/SHA256SUMS", .trustAnchor))
        XCTAssertFalse(redirect("https://cdimage.debian.org/debian-cd/current/arm64/iso-cd/SHA256SUMS",
                                "https://mirror.example.org/SHA256SUMS", .trustAnchor))
        // Trust anchors follow no redirect at all, not even to an allowed host.
        XCTAssertFalse(redirect("https://mesu.apple.com/a.xml", "https://updates.cdn-apple.com/a.xml", .trustAnchor))
    }

    func testImageRedirectFromMirrorHandingHostsIsAllowed() {
        XCTAssertTrue(redirect("https://cdimage.debian.org/debian-cd/current/arm64/iso-cd/debian-13.8.0-arm64-netinst.iso",
                               "https://mirror.example.org/debian-cd/debian-13.8.0-arm64-netinst.iso", .image))
    }

    func testImageRedirectFromOtherHostsStaysOnTheAllowlist() {
        XCTAssertFalse(redirect("https://updates.cdn-apple.com/a.ipsw", "https://evil.example.com/a.ipsw", .image))
        XCTAssertFalse(redirect("https://cdimage.ubuntu.com/a.iso", "https://mirror.example.org/a.iso", .image))
        XCTAssertFalse(redirect("https://dl.fedoraproject.org/pub/a.iso", "https://mirror.example.org/a.iso", .image))
        XCTAssertFalse(redirect("https://download.fedoraproject.org/pub/a.iso", "https://mirror.example.org/fedora/a.iso", .image))
        XCTAssertTrue(redirect("https://mesu.apple.com/a.ipsw", "https://updates.cdn-apple.com/a.ipsw", .image))
    }

    func testHTTPRedirectIsAlwaysRefused() {
        XCTAssertFalse(redirect("https://cdimage.debian.org/a.iso", "http://mirror.example.org/a.iso", .image))
        XCTAssertFalse(redirect("https://dl.fedoraproject.org/a.iso", "http://dl.fedoraproject.org/a.iso", .image))
        XCTAssertFalse(redirect("https://updates.cdn-apple.com/a.ipsw", "http://updates.cdn-apple.com/a.ipsw", .image))
        XCTAssertFalse(redirect("https://cdimage.debian.org/a.iso", "http://cdimage.debian.org/a.iso", .trustAnchor))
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

    func testServersNoteMatchesTheRedirectPolicy() {
        let note = VMLibraryModel.serversNote
        // Fedora images come from dl.fedoraproject.org only; only Debian hands out mirrors.
        XCTAssertFalse(note.contains("Fedora and Debian"), note)
        XCTAssertTrue(note.contains("the HTTPS mirrors Debian and openSUSE send downloads to"), note)
        XCTAssertFalse(LinuxImageSource.all.contains { VMImageNetworkPolicy.mirrorRedirectHosts.contains($0.folderURL.host ?? "") && $0.id.hasPrefix("fedora") })
    }

    func testDownloadByteLimitIsTheKnownSizeCappedPerKind() {
        let gigabyte: Int64 = 1_000_000_000
        XCTAssertEqual(VMImageDownloadPlan.byteLimit(expected: 3 * gigabyte, kind: .linux), 3 * gigabyte)
        XCTAssertEqual(VMImageDownloadPlan.byteLimit(expected: nil, kind: .linux), VMImageDownloadPlan.hardCap(for: .linux))
        XCTAssertEqual(VMImageDownloadPlan.byteLimit(expected: nil, kind: .macOS), VMImageDownloadPlan.hardCap(for: .macOS))
        // A size claimed above the cap doesn't raise it.
        XCTAssertEqual(VMImageDownloadPlan.byteLimit(expected: 500 * gigabyte, kind: .linux), VMImageDownloadPlan.hardCap(for: .linux))
        XCTAssertEqual(VMImageDownloadPlan.byteLimit(expected: 0, kind: .linux), VMImageDownloadPlan.hardCap(for: .linux))
        XCTAssertGreaterThan(VMImageDownloadPlan.hardCap(for: .macOS), VMImageDownloadPlan.hardCap(for: .linux))
    }

    func testDownloadOverrunProblem() {
        XCTAssertNil(VMImageDownloadPlan.overrunProblem(written: 1_000, limit: 1_000, fileName: "a.iso"))
        XCTAssertEqual(VMImageDownloadPlan.overrunProblem(written: 1_001, limit: 1_000, fileName: "a.iso"),
                       "The server sent more data for a.iso than the image's size, so Låda stopped and deleted the partial download.")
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
        XCTAssertEqual(VMImageDownloadPlan.checksumMismatch(for: .linux), "The download didn't match its checksum; nothing was installed.")
        XCTAssertEqual(VMImageDownloadPlan.checksumMismatch(for: .macOS), "The download didn't match Apple's checksum; nothing was installed.")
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
            source: source, fileName: "Fedora-Workstation-Live-43-1.6.aarch64.iso", hash: String(repeating: "d", count: 64))
        XCTAssertEqual(entry.downloadURL.absoluteString,
                       "https://dl.fedoraproject.org/pub/fedora/linux/releases/43/Workstation/aarch64/iso/Fedora-Workstation-Live-43-1.6.aarch64.iso")
        XCTAssertEqual(entry.version, "43-1.6")
        XCTAssertNil(entry.sizeBytes)
        XCTAssertEqual(entry.checksum, .sha256(String(repeating: "d", count: 64)))
    }
}

@MainActor
final class VMImageDownloaderTests: XCTestCase {
    /// A refused redirect hands the redirect answer itself (302) to the delegate; the reason given
    /// must stay "redirected to …", not "the server answered 302".
    func testRefusedRedirectKeepsItsReason() throws {
        let entry = try XCTUnwrap(MockVMImageService.sampleCatalog.first { $0.kind == .linux })
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("lada-downloader-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let downloader = VMImageDownloader(entry: entry, destination: folder.appendingPathComponent("x.partial"),
                                           offset: 0, total: nil, onProgress: { _, _ in })
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let task = session.dataTask(with: entry.downloadURL)
        let redirect = try XCTUnwrap(HTTPURLResponse(url: entry.downloadURL, statusCode: 302, httpVersion: nil,
                                                     headerFields: ["Location": "https://evil.example.com/x.iso"]))
        downloader.urlSession(session, task: task, willPerformHTTPRedirection: redirect,
                              newRequest: URLRequest(url: URL(string: "https://evil.example.com/x.iso")!)) { XCTAssertNil($0) }
        downloader.urlSession(session, dataTask: task, didReceive: redirect) { XCTAssertEqual($0, .cancel) }

        let message = try XCTUnwrap(downloader.recordedFailure).localizedDescription
        XCTAssertTrue(message.contains("redirected to evil.example.com"), message)
    }
}
