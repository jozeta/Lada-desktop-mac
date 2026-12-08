import XCTest
@testable import Lada

/// Whether an update is offered, whether this copy may replace itself, and whether a downloaded
/// app is trusted.
final class UpdateDecisionsTests: XCTestCase {
    private func v(_ raw: String) -> SemanticVersion { SemanticVersion(parsing: raw)! }

    private func release(_ tag: String, withAsset: Bool = true) -> ReleaseInfo {
        let version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        let name = "Lada-\(version)-macOS-arm64.zip"
        return ReleaseInfo(
            tagName: tag,
            name: nil,
            body: nil,
            htmlURL: URL(string: "https://github.com/jozeta/Lada-desktop-mac/releases/tag/\(tag)")!,
            assets: withAsset ? [ReleaseInfo.Asset(
                name: name,
                browserDownloadURL: URL(string: "https://github.com/jozeta/Lada-desktop-mac/releases/download/\(tag)/\(name)")!,
                size: 5_000_000
            )] : []
        )
    }

    // MARK: Availability

    func testNewerAvailable() {
        guard case .available(let info, let asset) = UpdateDecisions.availability(current: v("1.16.5"), release: release("v1.18.0")) else {
            return XCTFail("expected .available")
        }
        XCTAssertEqual(info.tagName, "v1.18.0")
        XCTAssertEqual(asset.name, "Lada-1.18.0-macOS-arm64.zip")
    }

    func testEqualIsUpToDate() {
        XCTAssertEqual(UpdateDecisions.availability(current: v("1.18.0"), release: release("v1.18.0")), .upToDate)
    }

    func testOlderIsUpToDate() {
        XCTAssertEqual(UpdateDecisions.availability(current: v("1.18.1"), release: release("v1.18.0")), .upToDate)
        XCTAssertEqual(UpdateDecisions.availability(current: v("2.0.0"), release: release("v1.99.99")), .upToDate)
    }

    func testPatchOrdering() {
        XCTAssertTrue(v("1.16.10") > v("1.16.9"))
        guard case .available = UpdateDecisions.availability(current: v("1.16.9"), release: release("v1.16.10")) else {
            return XCTFail("1.16.10 is newer than 1.16.9")
        }
        XCTAssertEqual(UpdateDecisions.availability(current: v("1.16.10"), release: release("v1.16.9")), .upToDate)
    }

    func testNoAssetMeansReleasePageOnly() {
        let info = release("v1.18.0", withAsset: false)
        XCTAssertEqual(UpdateDecisions.availability(current: v("1.16.5"), release: info), .availableWithoutDownload(info))
    }

    func testUnparsableTagIsUpToDate() {
        XCTAssertEqual(UpdateDecisions.availability(current: v("1.16.5"), release: release("nightly")), .upToDate)
    }

    // MARK: Installability

    private let app = URL(fileURLWithPath: "/Applications/Lada.app")

    private func installability(
        bundleURL: URL?? = .none,
        bundleIdentifier: String? = "app.lada.desktop",
        isWritableParent: Bool = true,
        isOnReadOnlyVolume: Bool = false,
        teamID: String? = "ABCDE12345"
    ) -> Installability {
        UpdateDecisions.installability(
            bundleURL: bundleURL ?? app,
            bundleIdentifier: bundleIdentifier,
            isWritableParent: isWritableParent,
            isOnReadOnlyVolume: isOnReadOnlyVolume,
            teamID: teamID
        )
    }

    func testInstallableFromApplications() {
        XCTAssertEqual(installability(), .installable(bundleURL: app))
    }

    func testNotInstallableCasesHaveDistinctReasons() {
        let cases: [Installability] = [
            installability(bundleURL: .some(nil)),
            installability(bundleURL: .some(URL(fileURLWithPath: "/Users/me/code/.build/debug/Lada"))),
            installability(bundleIdentifier: "com.example.other"),
            installability(isOnReadOnlyVolume: true),
            installability(isWritableParent: false),
            installability(teamID: nil),
            installability(teamID: "")
        ]
        var reasons: [String] = []
        for result in cases {
            guard case .notInstallable(let reason) = result else {
                return XCTFail("expected .notInstallable, got \(result)")
            }
            XCTAssertFalse(reason.isEmpty)
            reasons.append(reason)
        }
        // Debug binary (no bundle / not an .app) shares a reason; empty and missing team ID share one.
        XCTAssertEqual(reasons[0], reasons[1])
        XCTAssertEqual(reasons[5], reasons[6])
        XCTAssertEqual(Set([reasons[0], reasons[2], reasons[3], reasons[4], reasons[5]]).count, 5)
    }

    // MARK: Verification

    private final class FakeReader: CodeSignatureReading, @unchecked Sendable {
        var team: String?
        var teamThrows: Bool
        var valid: Bool
        var notarized: Bool
        var meetsRequirement: Bool
        private(set) var requirementTeams: [String] = []

        init(team: String? = "ABCDE12345", teamThrows: Bool = false, valid: Bool = true, notarized: Bool = true, meetsRequirement: Bool = true) {
            self.team = team
            self.teamThrows = teamThrows
            self.valid = valid
            self.notarized = notarized
            self.meetsRequirement = meetsRequirement
        }

        func teamID(of url: URL) throws -> String? {
            if teamThrows { throw UpdateError.invalidSignature }
            return team
        }
        func isValid(_ url: URL) -> Bool { valid }
        func isNotarized(_ url: URL) -> Bool { notarized }
        func satisfiesUpdateRequirement(_ url: URL, teamID: String, bundleID: String) -> Bool {
            requirementTeams.append(teamID)
            return meetsRequirement
        }
    }

    private let extracted = URL(fileURLWithPath: "/tmp/update/Lada.app")

    private func verify(
        items: [URL]? = nil,
        reader: FakeReader = FakeReader(),
        id: String? = "app.lada.desktop",
        version: String? = "1.18.0",
        current: String = "1.17.1",
        releaseVersion: String = "1.18.0",
        requiredTeam: String = "ABCDE12345"
    ) -> Result<URL, UpdateError> {
        UpdateVerification.verify(
            extractedItems: items ?? [extracted],
            expectedBundleID: "app.lada.desktop",
            releaseVersion: v(releaseVersion),
            currentVersion: v(current),
            requiredTeamID: requiredTeam,
            reader: reader,
            bundleInfo: { _ in (id: id, version: version) }
        )
    }

    func testVerificationAllGood() {
        XCTAssertEqual(verify(), .success(extracted))
    }

    func testUpdateRequirementGoldenString() {
        XCTAssertEqual(
            CodeSignatureReader.updateRequirement(teamID: "ABCDE12345", bundleID: "app.lada.desktop"),
            #"anchor apple generic and identifier "app.lada.desktop" and certificate 1[field.1.2.840.113635.100.6.2.6] and certificate leaf[field.1.2.840.113635.100.6.1.13] and certificate leaf[subject.OU] = "ABCDE12345" and notarized"#
        )
    }

    func testMalformedTeamRefusedBeforeAnyRequirement() {
        for bad in ["AB\"CD", "abcde12345", "ABCDE1234", "ABCDE123456", "ABCDE 1234", ""] {
            XCTAssertFalse(CodeSignatureReader.isWellFormedTeamID(bad), bad)
            XCTAssertNil(CodeSignatureReader.updateRequirement(teamID: bad, bundleID: "app.lada.desktop"), bad)
            let reader = FakeReader()
            let result = verify(reader: reader, requiredTeam: bad)
            XCTAssertEqual(result, .failure(bad.isEmpty ? .noTeamID : .malformedTeamID), bad)
            XCTAssertTrue(reader.requirementTeams.isEmpty, "no requirement built for \(bad)")
        }
        XCTAssertNil(CodeSignatureReader.updateRequirement(teamID: "ABCDE12345", bundleID: "app\" or true"))
    }

    func testRequirementCheckedWithRunningTeam() {
        let reader = FakeReader()
        XCTAssertEqual(verify(reader: reader), .success(extracted))
        XCTAssertEqual(reader.requirementTeams, ["ABCDE12345"])
    }

    func testVerificationTable() {
        let cases: [(String, Result<URL, UpdateError>, UpdateError)] = [
            ("two apps", verify(items: [extracted, URL(fileURLWithPath: "/tmp/update/Other.app")]), .severalApps(count: 2)),
            ("zero apps", verify(items: []), .noApp),
            ("other item", verify(items: [extracted, URL(fileURLWithPath: "/tmp/update/run.sh")]), .unexpectedItems),
            ("renamed app", verify(items: [URL(fileURLWithPath: "/tmp/update/Other.app")]), .unexpectedItems),
            ("wrong bundle id", verify(id: "com.example.evil"), .wrongBundleID(found: "com.example.evil")),
            ("no bundle id", verify(id: nil), .wrongBundleID(found: nil)),
            ("version not release", verify(version: "1.18.1"), .versionMismatch(found: "1.18.1", expected: "1.18.0")),
            ("no version", verify(version: nil), .versionMismatch(found: nil, expected: "1.18.0")),
            ("equal to current", verify(version: "1.17.1", current: "1.17.1", releaseVersion: "1.17.1"), .notNewer(found: "1.17.1", current: "1.17.1")),
            ("older than current", verify(version: "1.16.0", current: "1.17.1", releaseVersion: "1.16.0"), .notNewer(found: "1.16.0", current: "1.17.1")),
            ("invalid signature", verify(reader: FakeReader(valid: false)), .invalidSignature),
            ("unreadable signature", verify(reader: FakeReader(teamThrows: true)), .invalidSignature),
            ("other team", verify(reader: FakeReader(team: "ZZZZZ99999")), .otherTeam(found: "ZZZZZ99999")),
            ("ad-hoc (no team)", verify(reader: FakeReader(team: nil)), .otherTeam(found: nil)),
            ("empty required team", verify(requiredTeam: ""), .noTeamID),
            ("not notarized", verify(reader: FakeReader(notarized: false)), .notNotarized),
            ("forged team field", verify(reader: FakeReader(meetsRequirement: false)), .notDeveloperIDSigned),
            ("malformed required team", verify(requiredTeam: "AB\"CD"), .malformedTeamID)
        ]
        var messages = Set<String>()
        for (label, result, expected) in cases {
            XCTAssertEqual(result, .failure(expected), label)
            messages.insert(expected.localizedDescription)
        }
        let distinctCases = Set(cases.map { "\($0.2)".prefix(while: { $0 != "(" }) })
        XCTAssertEqual(distinctCases.count, 12)
        XCTAssertTrue(messages.allSatisfy { !$0.isEmpty })
    }
}

/// The live service's file handling, without network: unpacking a local zip, the work folder,
/// and refusals that must not touch anything.
@MainActor
final class LiveUpdateServiceFileTests: XCTestCase {
    private struct TrustingReader: CodeSignatureReading {
        func teamID(of url: URL) throws -> String? { "ABCDE12345" }
        func isValid(_ url: URL) -> Bool { true }
        func isNotarized(_ url: URL) -> Bool { true }
        func satisfiesUpdateRequirement(_ url: URL, teamID: String, bundleID: String) -> Bool { true }
    }

    private let release = ReleaseInfo(
        tagName: "v1.18.0",
        name: nil,
        body: nil,
        htmlURL: URL(string: "https://github.com/jozeta/Lada-desktop-mac/releases/tag/v1.18.0")!,
        assets: []
    )

    private func service(team: String? = "ABCDE12345") -> LiveUpdateService {
        LiveUpdateService(reader: TrustingReader(), runningTeamID: { team }, currentVersion: SemanticVersion(parsing: "1.17.1"))
    }

    private func makeApp(named name: String, in folder: URL, id: String = "app.lada.desktop", version: String = "1.18.0") throws {
        let contents = folder.appendingPathComponent(name).appendingPathComponent("Contents")
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        let plist: [String: Any] = ["CFBundleIdentifier": id, "CFBundleShortVersionString": version]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            .write(to: contents.appendingPathComponent("Info.plist"))
    }

    /// Zips `source`'s contents into a fresh work folder, as a download would leave it.
    private func zipIntoWorkFolder(_ source: URL) async throws -> URL {
        let folder = try LiveUpdateService.makeWorkFolder()
        let zip = folder.appendingPathComponent("update.zip")
        let items = try FileManager.default.contentsOfDirectory(atPath: source.path)
        let staging = FileManager.default.temporaryDirectory.appendingPathComponent("LadaZipSource-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: staging) }
        for item in items {
            try FileManager.default.copyItem(at: source.appendingPathComponent(item), to: staging.appendingPathComponent(item))
        }
        let result = try await CommandRunner.shared.execute(
            executablePath: "/usr/bin/ditto",
            arguments: ["-c", "-k", "--norsrc", staging.path, zip.path]
        )
        XCTAssertEqual(result.exitStatus, 0, result.stderr)
        return zip
    }

    private func scratch() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("LadaUpdateTest-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    func testExtractsAndVerifiesOneApp() async throws {
        let source = try scratch()
        try makeApp(named: "Lada.app", in: source)
        let zip = try await zipIntoWorkFolder(source)
        let folder = try XCTUnwrap(LiveUpdateService.workFolder(containing: zip))
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }

        let app = try await service().extractAndVerify(zip: zip, release: release)
        XCTAssertEqual(app.lastPathComponent, "Lada.app")
        XCTAssertEqual(LiveUpdateService.bundleInfo(of: app).id, "app.lada.desktop")
        XCTAssertEqual(LiveUpdateService.bundleInfo(of: app).version, "1.18.0")
        XCTAssertFalse(FileManager.default.fileExists(atPath: zip.path), "the zip is removed once unpacked")
    }

    func testTwoAppsRefusedAndDownloadDeleted() async throws {
        let source = try scratch()
        try makeApp(named: "Lada.app", in: source)
        try makeApp(named: "Other.app", in: source)
        let zip = try await zipIntoWorkFolder(source)
        let folder = try XCTUnwrap(LiveUpdateService.workFolder(containing: zip))

        do {
            _ = try await service().extractAndVerify(zip: zip, release: release)
            XCTFail("two apps must be refused")
        } catch let error as UpdateError {
            XCTAssertEqual(error, .severalApps(count: 2))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
    }

    func testSymlinkedAppRefused() async throws {
        let source = try scratch()
        try FileManager.default.createSymbolicLink(
            at: source.appendingPathComponent("Lada.app"),
            withDestinationURL: URL(fileURLWithPath: "/System/Applications/Calculator.app")
        )
        let zip = try await zipIntoWorkFolder(source)
        let folder = try XCTUnwrap(LiveUpdateService.workFolder(containing: zip))

        do {
            _ = try await service().extractAndVerify(zip: zip, release: release)
            XCTFail("a symlink must be refused")
        } catch let error as UpdateError {
            XCTAssertEqual(error, .unexpectedItems)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
    }

    func testSymlinkInsideAppPointingOutsideRefused() async throws {
        for target in ["/etc/passwd", "../../../../../../../../etc/passwd"] {
            let source = try scratch()
            try makeApp(named: "Lada.app", in: source)
            try FileManager.default.createSymbolicLink(
                atPath: source.appendingPathComponent("Lada.app/Contents/escape").path,
                withDestinationPath: target
            )
            let zip = try await zipIntoWorkFolder(source)
            let folder = try XCTUnwrap(LiveUpdateService.workFolder(containing: zip))

            do {
                _ = try await service().extractAndVerify(zip: zip, release: release)
                XCTFail("a symlink out of the app must be refused: \(target)")
            } catch let error as UpdateError {
                XCTAssertEqual(error, .unexpectedItems, target)
            }
            XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
        }
    }

    func testSymlinkInsideAppStayingInsideAllowed() async throws {
        let source = try scratch()
        try makeApp(named: "Lada.app", in: source)
        try FileManager.default.createSymbolicLink(
            atPath: source.appendingPathComponent("Lada.app/Contents/Current").path,
            withDestinationPath: "Info.plist"
        )
        let zip = try await zipIntoWorkFolder(source)
        let folder = try XCTUnwrap(LiveUpdateService.workFolder(containing: zip))
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }

        let app = try await service().extractAndVerify(zip: zip, release: release)
        XCTAssertEqual(app.lastPathComponent, "Lada.app")
    }

    func testNoRunningTeamRefused() async throws {
        let source = try scratch()
        try makeApp(named: "Lada.app", in: source)
        let zip = try await zipIntoWorkFolder(source)
        let folder = try XCTUnwrap(LiveUpdateService.workFolder(containing: zip))

        do {
            _ = try await service(team: nil).extractAndVerify(zip: zip, release: release)
            XCTFail("without a running Team ID nothing is trusted")
        } catch let error as UpdateError {
            XCTAssertEqual(error, .noTeamID)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
    }

    func testZipOutsideWorkFolderIsRefusedAndLeftAlone() async throws {
        let source = try scratch()
        let zip = source.appendingPathComponent("update.zip")
        try Data("not a zip".utf8).write(to: zip)
        do {
            _ = try await service().extractAndVerify(zip: zip, release: release)
            XCTFail("expected a refusal")
        } catch let error as UpdateError {
            guard case .extractFailed = error else { return XCTFail("\(error)") }
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: zip.path))
    }

    /// `install` is async; XCTAssertThrowsError takes no `await`.
    private func assertInstallFails(_ service: LiveUpdateService, _ app: URL, replacing installed: URL,
                                    file: StaticString = #filePath, line: UInt = #line,
                                    _ check: (UpdateError) -> Void = { _ in }) async {
        do {
            try await service.install(app, replacing: installed)
            XCTFail("install must be refused", file: file, line: line)
        } catch let error as UpdateError {
            check(error)
        } catch {
            XCTFail("unexpected \(error)", file: file, line: line)
        }
    }

    func testInstallRefusesAppOutsideWorkFolderWithoutTouchingAnything() async throws {
        let source = try scratch()
        try makeApp(named: "Lada.app", in: source)
        let target = try scratch()
        try makeApp(named: "Lada.app", in: target, version: "1.17.1")
        let installed = target.appendingPathComponent("Lada.app")

        await assertInstallFails(service(), source.appendingPathComponent("Lada.app"), replacing: installed)
        XCTAssertEqual(LiveUpdateService.bundleInfo(of: installed).version, "1.17.1")
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.appendingPathComponent("Lada.app").path))
    }

    /// A reader whose answer can change after verification, as if the unpacked app were swapped.
    private final class SwitchableReader: CodeSignatureReading, @unchecked Sendable {
        var valid = true
        private(set) var checkedPaths: [String] = []
        private(set) var checkedOnMainThread: [Bool] = []
        func teamID(of url: URL) throws -> String? { "ABCDE12345" }
        func isValid(_ url: URL) -> Bool {
            checkedPaths.append(url.path)
            checkedOnMainThread.append(Thread.isMainThread)
            return valid
        }
        func isNotarized(_ url: URL) -> Bool { true }
        func satisfiesUpdateRequirement(_ url: URL, teamID: String, bundleID: String) -> Bool { valid }
    }

    private func extractedUpdate(reader: CodeSignatureReading) async throws -> (LiveUpdateService, URL, URL) {
        let source = try scratch()
        try makeApp(named: "Lada.app", in: source)
        let zip = try await zipIntoWorkFolder(source)
        let folder = try XCTUnwrap(LiveUpdateService.workFolder(containing: zip))
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let service = LiveUpdateService(reader: reader, runningTeamID: { "ABCDE12345" }, currentVersion: SemanticVersion(parsing: "1.17.1"))
        let app = try await service.extractAndVerify(zip: zip, release: release)
        return (service, app, folder)
    }

    func testInstallReverifiesAndRefusesAnAppThatChangedAfterVerification() async throws {
        let reader = SwitchableReader()
        let (service, app, folder) = try await extractedUpdate(reader: reader)
        let target = try scratch()
        try makeApp(named: "Lada.app", in: target, version: "1.17.1")
        let installed = target.appendingPathComponent("Lada.app")

        reader.valid = false
        await assertInstallFails(service, app, replacing: installed) { error in
            guard case .installFailed = error else { return XCTFail("\(error)") }
        }
        XCTAssertEqual(LiveUpdateService.bundleInfo(of: installed).version, "1.17.1", "nothing is replaced")
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path), "the refused update is deleted")
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.appendingPathComponent(LiveUpdateService.backupItemName).path))
    }

    func testInstallRefusesAnAppWhoseVersionChangedAfterVerification() async throws {
        let (service, app, _) = try await extractedUpdate(reader: SwitchableReader())
        let plist: [String: Any] = ["CFBundleIdentifier": "app.lada.desktop", "CFBundleShortVersionString": "1.99.0"]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            .write(to: app.appendingPathComponent("Contents/Info.plist"))
        let target = try scratch()
        try makeApp(named: "Lada.app", in: target, version: "1.17.1")
        let installed = target.appendingPathComponent("Lada.app")

        await assertInstallFails(service, app, replacing: installed)
        XCTAssertEqual(LiveUpdateService.bundleInfo(of: installed).version, "1.17.1")
    }

    func testInstallRefusesAnAppThisServiceNeverVerified() async throws {
        let folder = try LiveUpdateService.makeWorkFolder()
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        try makeApp(named: "Lada.app", in: folder.appendingPathComponent("extracted"))
        let target = try scratch()
        try makeApp(named: "Lada.app", in: target, version: "1.17.1")
        let installed = target.appendingPathComponent("Lada.app")

        await assertInstallFails(service(), folder.appendingPathComponent("extracted/Lada.app"), replacing: installed)
        XCTAssertEqual(LiveUpdateService.bundleInfo(of: installed).version, "1.17.1")
    }

    func testInstallReplacesAppWhenStagedCopyStillVerifies() async throws {
        let reader = SwitchableReader()
        let (service, app, folder) = try await extractedUpdate(reader: reader)
        let target = try scratch()
        try makeApp(named: "Lada.app", in: target, version: "1.17.1")
        let installed = target.appendingPathComponent("Lada.app")

        try await service.install(app, replacing: installed)
        XCTAssertEqual(LiveUpdateService.bundleInfo(of: installed).version, "1.18.0")
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
        XCTAssertEqual(reader.checkedPaths.count, 2, "checked once after unpacking and once more when staged")
        XCTAssertEqual(reader.checkedOnMainThread, [false, false], "both checks (and the move) run off the main actor")
        XCTAssertFalse(reader.checkedPaths.last?.contains(LiveUpdateService.workFolderPrefix) ?? true, "the last check ran on the staged copy")
    }

    func testInstallRefusesAStagedAppThatBecameASymlink() async throws {
        let (service, app, _) = try await extractedUpdate(reader: SwitchableReader())
        // Swapped after verification for a link to a look-alike elsewhere.
        let elsewhere = try scratch()
        try makeApp(named: "Lada.app", in: elsewhere)
        try FileManager.default.removeItem(at: app)
        try FileManager.default.createSymbolicLink(at: app, withDestinationURL: elsewhere.appendingPathComponent("Lada.app"))
        let target = try scratch()
        try makeApp(named: "Lada.app", in: target, version: "1.17.1")
        let installed = target.appendingPathComponent("Lada.app")

        await assertInstallFails(service, app, replacing: installed) { error in
            guard case .installFailed = error else { return XCTFail("\(error)") }
        }
        XCTAssertEqual(LiveUpdateService.bundleInfo(of: installed).version, "1.17.1")
        let values = try installed.resourceValues(forKeys: [.isSymbolicLinkKey])
        XCTAssertNotEqual(values.isSymbolicLink, true)
    }

    func testInstallRefusesAStagedTreeWithALinkOutOfIt() async throws {
        let (service, app, _) = try await extractedUpdate(reader: SwitchableReader())
        try FileManager.default.createSymbolicLink(atPath: app.appendingPathComponent("Contents/escape").path,
                                                   withDestinationPath: "/etc/passwd")
        let target = try scratch()
        try makeApp(named: "Lada.app", in: target, version: "1.17.1")
        let installed = target.appendingPathComponent("Lada.app")

        await assertInstallFails(service, app, replacing: installed) { error in
            guard case .installFailed = error else { return XCTFail("\(error)") }
        }
        XCTAssertEqual(LiveUpdateService.bundleInfo(of: installed).version, "1.17.1")
    }

    /// `x/..` reads as "stay here" but, with `x` a link two levels up, really climbs three.
    func testChainedSymlinksThatEscapeAreRefused() throws {
        let root = try scratch()
        let deep = root.appendingPathComponent("Lada.app/Contents/A/B")
        try FileManager.default.createDirectory(at: deep, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: deep.appendingPathComponent("x").path, withDestinationPath: "../..")
        try FileManager.default.createSymbolicLink(atPath: deep.appendingPathComponent("escape").path,
                                                   withDestinationPath: "x/../../../..")
        XCTAssertThrowsError(try LiveUpdateService.checkExtractedTree(root)) { error in
            XCTAssertEqual(error as? UpdateError, .unexpectedItems)
        }

    }

    /// Read as text, a link to a name that doesn't exist (yet) seems to stay inside. Outside
    /// `/private` (where the temporary folder is), path standardizing doesn't refuse it by accident.
    func testChainedSymlinkToAMissingNameOutsideIsRefused() throws {
        let build = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../.build/lada-link-test-\(UUID().uuidString)").standardizedFileURL
        try FileManager.default.createDirectory(at: build, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: build) }
        let deep = build.appendingPathComponent("root/Lada.app/Contents/A/B")
        try FileManager.default.createDirectory(at: deep, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: deep.appendingPathComponent("x").path, withDestinationPath: "../..")
        try FileManager.default.createSymbolicLink(atPath: deep.appendingPathComponent("later").path,
                                                   withDestinationPath: "x/../../../../planted")
        XCTAssertThrowsError(try LiveUpdateService.checkExtractedTree(build.appendingPathComponent("root"))) { error in
            XCTAssertEqual(error as? UpdateError, .unexpectedItems)
        }
    }

    func testChainedSymlinksThatStayInsideAreAllowed() throws {
        let root = try scratch()
        let deep = root.appendingPathComponent("Lada.app/Contents/A/B")
        try FileManager.default.createDirectory(at: deep, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: root.appendingPathComponent("Lada.app/Contents/file"))
        try FileManager.default.createSymbolicLink(atPath: deep.appendingPathComponent("x").path, withDestinationPath: "../..")
        try FileManager.default.createSymbolicLink(atPath: deep.appendingPathComponent("ok").path, withDestinationPath: "x/file")
        XCTAssertEqual(try LiveUpdateService.checkExtractedTree(root).map(\.lastPathComponent), ["Lada.app"])
    }

    func testLaunchCleanupRemovesOnlyStaleUpdateFolders() throws {
        let temp = try scratch()
        let fileManager = FileManager.default
        let launch = Date()
        func folder(_ name: String, created: Date) throws -> URL {
            let url = temp.appendingPathComponent(name)
            try fileManager.createDirectory(at: url.appendingPathComponent("extracted"), withIntermediateDirectories: true)
            try fileManager.setAttributes([.creationDate: created], ofItemAtPath: url.path)
            return url
        }
        let old = launch.addingTimeInterval(-3_600)
        let stale = try folder("LadaUpdate-\(UUID().uuidString)", created: old)
        let current = try folder("LadaUpdate-\(UUID().uuidString)", created: launch.addingTimeInterval(5))
        let notUUID = try folder("LadaUpdate-notes", created: old)
        let lowercase = try folder("LadaUpdate-\(UUID().uuidString.lowercased())", created: old)
        let other = try folder("LadaUpdateTest-\(UUID().uuidString)", created: old)
        // A symlink with the right name pointing at a folder that must survive.
        let keep = try folder("Keep", created: old)
        let link = temp.appendingPathComponent("LadaUpdate-\(UUID().uuidString)")
        try fileManager.createSymbolicLink(at: link, withDestinationURL: keep)
        let file = temp.appendingPathComponent("LadaUpdate-\(UUID().uuidString)")
        try Data("x".utf8).write(to: file)
        try fileManager.setAttributes([.creationDate: old], ofItemAtPath: file.path)

        let removed = LiveUpdateService.removeStaleWorkFolders(in: temp, createdBefore: launch)

        XCTAssertEqual(removed.map(\.lastPathComponent), [stale.lastPathComponent])
        XCTAssertFalse(fileManager.fileExists(atPath: stale.path))
        for survivor in [current, notUUID, lowercase, other, keep, keep.appendingPathComponent("extracted"), file] {
            XCTAssertTrue(fileManager.fileExists(atPath: survivor.path), survivor.lastPathComponent)
        }
        XCTAssertNotNil(try? fileManager.destinationOfSymbolicLink(atPath: link.path), "the symlink itself is left alone")
    }

    func testCodeSignatureReaderOnRealAndUnsignedBundles() throws {
        let reader = CodeSignatureReader()
        let calculator = URL(fileURLWithPath: "/System/Applications/Calculator.app")
        XCTAssertTrue(reader.isValid(calculator))

        let source = try scratch()
        try makeApp(named: "Lada.app", in: source)
        let unsigned = source.appendingPathComponent("Lada.app")
        XCTAssertFalse(reader.isValid(unsigned))
        XCTAssertFalse(reader.isNotarized(unsigned))
        XCTAssertNil(try? reader.teamID(of: unsigned))
        // Apple-signed, but not by this team with a Developer ID certificate.
        XCTAssertFalse(reader.satisfiesUpdateRequirement(calculator, teamID: "ABCDE12345", bundleID: "com.apple.calculator"))
        XCTAssertFalse(reader.satisfiesUpdateRequirement(unsigned, teamID: "ABCDE12345", bundleID: "app.lada.desktop"))
    }

    func testWorkFolderContainment() {
        let temp = FileManager.default.temporaryDirectory
        let folder = temp.appendingPathComponent("LadaUpdate-ABC")
        XCTAssertEqual(LiveUpdateService.workFolder(containing: folder.appendingPathComponent("update.zip"))?.standardizedFileURL.path, folder.standardizedFileURL.path)
        XCTAssertTrue(LiveUpdateService.isInsideWorkFolder(folder.appendingPathComponent("extracted/Lada.app")))
        XCTAssertFalse(LiveUpdateService.isInsideWorkFolder(folder))
        XCTAssertNil(LiveUpdateService.workFolder(containing: temp.appendingPathComponent("Other/update.zip")))
        XCTAssertNil(LiveUpdateService.workFolder(containing: folder.appendingPathComponent("../Other/update.zip")))
        XCTAssertNil(LiveUpdateService.workFolder(containing: URL(fileURLWithPath: "/Applications/LadaUpdate-x/Lada.app")))
    }

    func testMockServiceRecordsWithoutTouchingAnything() async throws {
        let mock = MockUpdateService()
        let release = try await mock.latestRelease()
        guard case .available(_, let asset) = UpdateDecisions.availability(current: SemanticVersion(parsing: AppVersion.marketing)!, release: release) else {
            return XCTFail("the sample release is newer than the running version")
        }
        var fractions: [Double] = []
        let zip = try await mock.download(asset) { fractions.append($0) }
        XCTAssertEqual(fractions, [1])
        mock.verificationOutcome = .failure(.notNotarized)
        do {
            _ = try await mock.extractAndVerify(zip: zip, release: release)
            XCTFail("expected the set outcome")
        } catch let error as UpdateError {
            XCTAssertEqual(error, .notNotarized)
        }
        try await mock.install(URL(fileURLWithPath: "/tmp/x/Lada.app"), replacing: URL(fileURLWithPath: "/Applications/Lada.app"))
        try await mock.relaunch(URL(fileURLWithPath: "/Applications/Lada.app"))
        XCTAssertEqual(mock.installs.count, 1)
        XCTAssertEqual(mock.relaunches.count, 1)
    }
}
