import XCTest
@testable import Lada

/// The update check, download, prompt and install flow, against `MockUpdateService` only: no
/// network, nothing installed, nothing relaunched.
@MainActor
final class UpdateControllerTests: XCTestCase {
    private let bundleURL = URL(fileURLWithPath: "/Applications/Lada.app")

    private func makeController(
        current: String = "1.16.5",
        release: ReleaseInfo? = nil,
        installability: Installability? = nil,
        startupCheckEnabled: Bool = true,
        confirmQuit: Bool = true
    ) -> (UpdateController, MockUpdateService) {
        let service = MockUpdateService(release: release ?? MockUpdateService.sampleRelease(current: current))
        let resolvedInstallability = installability ?? .installable(bundleURL: bundleURL)
        let controller = UpdateController(
            service: service,
            currentVersion: current,
            installability: { resolvedInstallability },
            isStartupCheckEnabled: { startupCheckEnabled },
            confirmQuit: { confirmQuit }
        )
        return (controller, service)
    }

    private func release(_ tag: String, body: String? = nil, withAsset: Bool = true) -> ReleaseInfo {
        let version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        let name = "Lada-\(version)-macOS-arm64.zip"
        return ReleaseInfo(
            tagName: tag,
            name: "Låda \(tag)",
            body: body,
            htmlURL: URL(string: "https://github.com/jozeta/Lada-desktop-mac/releases/tag/\(tag)")!,
            assets: withAsset ? [ReleaseInfo.Asset(
                name: name,
                browserDownloadURL: URL(string: "https://github.com/jozeta/Lada-desktop-mac/releases/download/\(tag)/\(name)")!,
                size: 5_000_000
            )] : []
        )
    }

    func testStartupCheckSilentWhenUpToDate() async {
        let (controller, _) = makeController(release: release("v1.16.5"))
        await controller.check(userInitiated: false)
        XCTAssertEqual(controller.state, .idle)
        XCTAssertFalse(controller.isPromptPresented)
        XCTAssertNotNil(controller.lastChecked)
    }

    func testManualCheckReportsUpToDate() async {
        let (controller, service) = makeController(release: release("v1.16.5"))
        await controller.check(userInitiated: true)
        XCTAssertEqual(controller.state, .upToDate("1.16.5"))
        XCTAssertFalse(controller.isPromptPresented)
        XCTAssertTrue(service.downloadedAssets.isEmpty)
    }

    func testAvailableDownloadsThenReady() async {
        let (controller, service) = makeController(release: release("v1.18.0", body: "Faster pulls."))
        var progress: [Double] = []
        let observer = controller.$state.sink { state in
            if case .downloading(_, let value) = state { progress.append(value) }
        }
        await controller.check(userInitiated: false)
        observer.cancel()

        XCTAssertEqual(service.downloadedAssets.map(\.name), ["Lada-1.18.0-macOS-arm64.zip"])
        XCTAssertEqual(progress.first, 0)
        XCTAssertEqual(progress.last, 1)
        guard case .ready(let version, let notes, let app) = controller.state else {
            return XCTFail("expected .ready, got \(controller.state)")
        }
        XCTAssertEqual(version, "1.18.0")
        XCTAssertEqual(notes, "Faster pulls.")
        XCTAssertEqual(app, try? service.verificationOutcome.get())
        XCTAssertTrue(controller.isPromptPresented)
        XCTAssertTrue(service.installs.isEmpty, "nothing is installed before the user says so")
    }

    func testVerificationFailureIsReportedAndNothingInstalled() async {
        let (controller, service) = makeController(release: release("v1.18.0"))
        service.verificationOutcome = .failure(.otherTeam(found: "ABCDE12345"))
        await controller.check(userInitiated: true)

        XCTAssertEqual(controller.state, .failed(UpdateError.otherTeam(found: "ABCDE12345").localizedDescription))
        XCTAssertFalse(controller.isPromptPresented)
        await controller.installAndRestart()
        XCTAssertTrue(service.installs.isEmpty)
        XCTAssertTrue(service.relaunches.isEmpty)
    }

    func testNotInstallableOffersReleasePage() async {
        let reason = "Låda is running from a read-only place, such as its disk image."
        let (controller, service) = makeController(release: release("v1.18.0"), installability: .notInstallable(reason: reason))
        await controller.check(userInitiated: false)

        XCTAssertEqual(controller.state, .releasePageOnly(
            version: "1.18.0",
            url: URL(string: "https://github.com/jozeta/Lada-desktop-mac/releases/tag/v1.18.0")!,
            reason: reason
        ))
        XCTAssertTrue(controller.isPromptPresented)
        XCTAssertTrue(service.downloadedAssets.isEmpty, "nothing is downloaded that can't be installed")
    }

    func testReleaseWithoutDownloadOffersReleasePage() async {
        let (controller, service) = makeController(release: release("v1.18.0", withAsset: false))
        await controller.check(userInitiated: false)

        guard case .releasePageOnly(let version, _, let reason) = controller.state else {
            return XCTFail("expected .releasePageOnly, got \(controller.state)")
        }
        XCTAssertEqual(version, "1.18.0")
        XCTAssertEqual(reason, "Låda 1.18.0 is out, but has no download for this Mac.")
        XCTAssertTrue(service.downloadedAssets.isEmpty)
    }

    func testReleasePageLinkOnlyOpensGitHub() async {
        let hostile = ReleaseInfo(
            tagName: "v1.18.0", name: nil, body: nil,
            htmlURL: URL(string: "https://example.com/lada")!,
            assets: []
        )
        let (controller, _) = makeController(release: hostile)
        await controller.check(userInitiated: true)
        guard case .releasePageOnly(_, let url, _) = controller.state else {
            return XCTFail("expected .releasePageOnly, got \(controller.state)")
        }
        XCTAssertEqual(url, UpdateController.releasesPageURL, "a link off GitHub is replaced by Låda's releases page")
    }

    func testStartupCheckSkippedWhenPreferenceOff() async {
        let (controller, service) = makeController(release: release("v1.18.0"), startupCheckEnabled: false)
        await controller.check(userInitiated: false)
        XCTAssertEqual(controller.state, .idle)
        XCTAssertNil(controller.lastChecked)
        XCTAssertTrue(service.downloadedAssets.isEmpty)

        // A manual check still runs with the preference off.
        await controller.check(userInitiated: true)
        guard case .ready = controller.state else { return XCTFail("expected .ready, got \(controller.state)") }
    }

    func testOfflineStartupIsSilent() async {
        let (controller, service) = makeController(release: release("v1.18.0"))
        service.checkError = .httpStatus(503)
        await controller.check(userInitiated: false)
        XCTAssertEqual(controller.state, .idle)
        XCTAssertFalse(controller.isPromptPresented)
        XCTAssertNil(controller.lastChecked)

        await controller.check(userInitiated: true)
        XCTAssertEqual(controller.state, .failed(UpdateError.httpStatus(503).localizedDescription))
    }

    func testNotesArePlainTextAndTrimmedTo20Lines() {
        let body = "## What's new\r\n[Click here](https://example.com)\u{0007}\n"
            + (1...30).map { "- Line \($0)" }.joined(separator: "\n")
        let notes = UpdateController.plainNotes(body)
        let lines = notes.components(separatedBy: "\n")
        XCTAssertEqual(lines.count, 20)
        XCTAssertEqual(lines[0], "## What's new", "Markdown stays literal text")
        XCTAssertEqual(lines[1], "[Click here](https://example.com)", "links aren't rendered; control characters are dropped")
        XCTAssertEqual(lines[19], "- Line 18")
        XCTAssertEqual(UpdateController.plainNotes(nil), "")
        XCTAssertEqual(UpdateController.plainNotes("\n\n  Only line  \n\n"), "Only line")
    }

    func testInstallAndRestartInstallsVerifiedAppAndRelaunches() async {
        let (controller, service) = makeController(release: release("v1.18.0"))
        await controller.check(userInitiated: true)
        await controller.installAndRestart()

        XCTAssertEqual(service.installs.count, 1)
        XCTAssertEqual(service.installs.first?.app, try? service.verificationOutcome.get())
        XCTAssertEqual(service.installs.first?.bundleURL, bundleURL)
        XCTAssertEqual(service.relaunches, [bundleURL])
    }

    func testInstallCancelledByVirtualMachineGuard() async {
        let (controller, service) = makeController(release: release("v1.18.0"), confirmQuit: false)
        await controller.check(userInitiated: true)
        await controller.installAndRestart()

        XCTAssertTrue(service.installs.isEmpty)
        XCTAssertTrue(service.relaunches.isEmpty)
        guard case .ready = controller.state else { return XCTFail("still ready to install later") }
    }

    func testAppStateWithMockRuntimeUsesMockUpdater() async {
        let state = AppState(preferences: AppPreferences(), injectedService: MockContainerRuntimeService())
        XCTAssertTrue(state.updateService is MockUpdateService, "tests and snapshots never reach GitHub")
        await state.updates.check(userInitiated: true)
        guard case .ready(let version, _, _) = state.updates.state else {
            return XCTFail("expected the mock's sample release, got \(state.updates.state)")
        }
        XCTAssertEqual(version, MockUpdateService.sampleRelease().version?.description)
    }

    func testPreferencesDefaultToCheckingAtStartup() {
        let preferences = AppPreferences()
        let savedEnabled = preferences.checkForUpdatesAtStartup
        let savedLast = preferences.lastUpdateCheck
        defer {
            preferences.checkForUpdatesAtStartup = savedEnabled
            preferences.lastUpdateCheck = savedLast
        }
        UserDefaults.standard.removeObject(forKey: "lada.checkForUpdatesAtStartup")
        XCTAssertTrue(preferences.checkForUpdatesAtStartup)
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        preferences.lastUpdateCheck = date
        XCTAssertEqual(preferences.lastUpdateCheck, date)
        preferences.lastUpdateCheck = nil
        XCTAssertNil(preferences.lastUpdateCheck)
    }

    func testInstallFailureIsShownAndNoRelaunch() async {
        let (controller, service) = makeController(release: release("v1.18.0"))
        service.installError = .installFailed("disk full")
        await controller.check(userInitiated: true)
        await controller.installAndRestart()

        XCTAssertEqual(controller.state, .failed(UpdateError.installFailed("disk full").localizedDescription))
        XCTAssertTrue(service.relaunches.isEmpty)
    }
}
