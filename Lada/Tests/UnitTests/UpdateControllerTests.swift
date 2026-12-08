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
        confirmQuit: Bool = true,
        confirm: (() async -> Bool)? = nil
    ) -> (UpdateController, MockUpdateService) {
        let service = MockUpdateService(release: release ?? MockUpdateService.sampleRelease(current: current))
        let resolvedInstallability = installability ?? .installable(bundleURL: bundleURL)
        let controller = UpdateController(
            service: service,
            currentVersion: current,
            installability: { resolvedInstallability },
            isStartupCheckEnabled: { startupCheckEnabled },
            confirmQuit: confirm ?? { confirmQuit }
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

    func testDownloadProgressNeverGoesBack() async {
        let (controller, service) = makeController(release: release("v1.18.0"))
        service.progressSteps = [0.4, 1, 0.99, 0.7]
        var progress: [Double] = []
        let observer = controller.$state.sink { state in
            if case .downloading(_, let value) = state { progress.append(value) }
        }
        await controller.check(userInitiated: false)
        observer.cancel()

        XCTAssertEqual(progress, progress.sorted(), "\(progress)")
        XCTAssertEqual(progress.last, 1)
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
        let state = AppState(preferences: AppPreferences(updateStore: makeDefaults()), injectedService: MockContainerRuntimeService())
        XCTAssertTrue(state.updateService is MockUpdateService, "tests and snapshots never reach GitHub")
        await state.updates.check(userInitiated: true)
        guard case .ready(let version, _, _) = state.updates.state else {
            return XCTFail("expected the mock's sample release, got \(state.updates.state)")
        }
        XCTAssertEqual(version, MockUpdateService.sampleRelease().version?.description)
    }

    private func makeDefaults() -> UserDefaults {
        let name = "LadaUpdateControllerTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        return defaults
    }

    func testPreferencesDefaultToCheckingAtStartup() {
        let preferences = AppPreferences(updateStore: makeDefaults())
        XCTAssertTrue(preferences.checkForUpdatesAtStartup)
        XCTAssertNil(preferences.lastUpdateCheck)
        preferences.checkForUpdatesAtStartup = false
        XCTAssertFalse(preferences.checkForUpdatesAtStartup)
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        preferences.lastUpdateCheck = date
        XCTAssertEqual(preferences.lastUpdateCheck, date)
        preferences.lastUpdateCheck = nil
        XCTAssertNil(preferences.lastUpdateCheck)
    }

    func testMockRuntimeNeverStoresTheCheckTime() async {
        let defaults = makeDefaults()
        let state = AppState(preferences: AppPreferences(updateStore: defaults), injectedService: MockContainerRuntimeService())
        await state.updates.check(userInitiated: true)
        XCTAssertNotNil(state.updates.lastChecked)
        XCTAssertNil(defaults.object(forKey: "lada.lastUpdateCheck"), "tests and snapshots keep no real check time")
    }

    /// An AppState on the mock runtime with no virtual machines, so the quit guard passes
    /// without an alert, and a downloaded update ready to install.
    private func readyAppState() async throws -> (AppState, MockUpdateService) {
        let state = AppState(
            preferences: AppPreferences(updateStore: makeDefaults()),
            injectedService: MockContainerRuntimeService(),
            virtualMachineService: MockVirtualMachineService()
        )
        await state.updates.check(userInitiated: true)
        return (state, try XCTUnwrap(state.updateService as? MockUpdateService))
    }

    private func vmAppState() async throws -> (AppState, MockUpdateService, MockVirtualMachineService, UUID) {
        let vms = MockVirtualMachineService()
        let state = AppState(
            preferences: AppPreferences(updateStore: makeDefaults()),
            injectedService: MockContainerRuntimeService(),
            virtualMachineService: vms
        )
        let config = VMConfigTests.linux(name: "during-update")
        try await vms.create(config)
        await state.updates.check(userInitiated: true)
        return (state, try XCTUnwrap(state.updateService as? MockUpdateService), vms, config.id)
    }

    func testVirtualMachinesCantStartWhileAnUpdateInstalls() async throws {
        let (state, service, vms, id) = try await vmAppState()
        var refusal: String?
        service.onInstall = {
            do {
                try await vms.start(id: id)
            } catch {
                refusal = error.localizedDescription
            }
        }
        service.installError = .installFailed("disk full")
        await state.updates.installAndRestart()

        XCTAssertEqual(refusal, AppState.updateInstallingVMMessage)
        XCTAssertEqual(AppState.updateInstallingVMMessage, "Låda is installing an update; start the VM after it restarts.")
        XCTAssertEqual(vms.machine(id)?.state, .stopped)
        // Låda stays open after the failed install: VMs start again.
        try await vms.start(id: id)
        XCTAssertEqual(vms.machine(id)?.state, .running)
        try await vms.pause(id: id)
        XCTAssertNil(vms.startBlockedReason)
    }

    func testVirtualMachineStartedDuringTheInstallIsAskedAboutBeforeTheRelaunch() async throws {
        let (state, service, vms, id) = try await vmAppState()
        service.onInstall = {
            // However it got there, a VM running now would be ended by the relaunch.
            vms.startBlockedReason = nil
            try? await vms.start(id: id)
        }
        var asked: [Int] = []
        // Nothing runs at the first question; the second one is cancelled.
        state.activeMachinesQuestion = { service in asked.append(service.activeMachines.count); return service.activeMachines.isEmpty }
        await state.updates.installAndRestart()

        XCTAssertEqual(asked, [0, 1], "asked again once the VM was running")
        XCTAssertTrue(service.relaunches.isEmpty, "Cancel stops the relaunch")
        XCTAssertEqual(service.installs.count, 1)
        XCTAssertFalse(state.virtualMachinesSettledForQuit, "the VM is asked about at Quit again")
        guard case .installedNotReopened = state.updates.state else { return XCTFail("\(state.updates.state)") }
        XCTAssertEqual(UpdatePromptView.subtitle(for: state.updates.state), "The update is installed. Quit Låda and open it again to finish.")
        XCTAssertEqual(vms.machine(id)?.state, .running)
    }

    func testVirtualMachineStartedDuringTheInstallSettledBeforeTheRelaunch() async throws {
        let (state, service, vms, id) = try await vmAppState()
        service.onInstall = {
            vms.startBlockedReason = nil
            try? await vms.start(id: id)
        }
        state.activeMachinesQuestion = { service in
            for vm in service.activeMachines { try? await service.stop(id: vm.id) }
            return true
        }
        await state.updates.installAndRestart()

        XCTAssertEqual(service.relaunches.count, 1)
        XCTAssertTrue(state.virtualMachinesSettledForQuit)
        XCTAssertEqual(vms.machine(id)?.state, .stopped)
    }

    func testFailedInstallKeepsTheQuitGuard() async throws {
        let (state, service) = try await readyAppState()
        service.installError = .installFailed("disk full")
        await state.updates.installAndRestart()

        XCTAssertFalse(state.virtualMachinesSettledForQuit, "VMs started later must be asked about at Quit again")
        XCTAssertEqual(state.updates.state, .failed(UpdateError.installFailed("disk full").localizedDescription))
        XCTAssertTrue(service.relaunches.isEmpty)
    }

    func testFailedRelaunchKeepsTheQuitGuardAndIsShown() async throws {
        let (state, service) = try await readyAppState()
        service.relaunchError = .relaunchFailed("not found.")
        guard case .ready(let version, _, _) = state.updates.state else { return XCTFail("not ready") }
        await state.updates.installAndRestart()

        XCTAssertFalse(state.virtualMachinesSettledForQuit)
        XCTAssertEqual(state.updates.state, .installedNotReopened(
            version: version,
            reason: UpdateError.relaunchFailed("not found.").localizedDescription
        ))
        XCTAssertTrue(state.updates.isPromptPresented)
        XCTAssertEqual(service.installs.count, 1)
        state.updates.dismissPrompt()
        XCTAssertEqual(state.updates.state, .idle)
    }

    func testPromptSubtitleSaysWhetherLadaChanged() {
        XCTAssertEqual(UpdatePromptView.subtitle(for: .failed("disk full")), "Låda is unchanged.")
        let reopened = UpdatePromptView.subtitle(for: .installedNotReopened(version: "1.99.0", reason: "not found."))
        XCTAssertFalse(reopened.contains("unchanged"))
        XCTAssertEqual(reopened, "The update is installed. Quit Låda and open it again to finish.")
    }

    func testSuccessfulInstallSettlesTheQuitGuard() async throws {
        let (state, service) = try await readyAppState()
        await state.updates.installAndRestart()
        XCTAssertTrue(state.virtualMachinesSettledForQuit)
        XCTAssertEqual(service.relaunches.count, 1)
    }

    func testFailedInstallIsNeverOfferedAgainWithoutANewDownload() async {
        let (controller, service) = makeController(release: release("v1.18.0"))
        service.installError = .installFailed("disk full")
        await controller.check(userInitiated: true)
        await controller.installAndRestart()
        service.installError = nil
        await controller.installAndRestart()
        XCTAssertTrue(service.installs.isEmpty, "the work folder is gone after a failed install")

        await controller.check(userInitiated: true)
        XCTAssertEqual(service.downloadedAssets.count, 2, "a new check downloads again")
        guard case .ready = controller.state else { return XCTFail("expected .ready, got \(controller.state)") }
    }

    func testConcurrentInstallRunsOnce() async {
        var confirmations = 0
        var stateWhileConfirming: UpdateController.State?
        var controllerRef: UpdateController?
        let (controller, service) = makeController(release: release("v1.18.0"), confirm: {
            confirmations += 1
            stateWhileConfirming = controllerRef?.state
            for _ in 0..<5 { await Task.yield() }
            return true
        })
        controllerRef = controller
        await controller.check(userInitiated: true)

        async let first: Void = controller.installAndRestart()
        async let second: Void = controller.installAndRestart()
        _ = await (first, second)

        XCTAssertEqual(confirmations, 1)
        XCTAssertEqual(service.installs.count, 1)
        XCTAssertEqual(service.relaunches.count, 1)
        XCTAssertEqual(stateWhileConfirming, .installing(version: "1.18.0"))
        XCTAssertTrue(controller.isBusy)
    }

    func testCancelledInstallReturnsToReady() async {
        let (controller, _) = makeController(release: release("v1.18.0"), confirmQuit: false)
        await controller.check(userInitiated: true)
        await controller.installAndRestart()
        guard case .ready = controller.state else { return XCTFail("expected .ready, got \(controller.state)") }
        XCTAssertFalse(controller.isBusy)
    }

    func testNoLongerInstallableAtInstallTimeIsReported() async {
        var installable = true
        let service = MockUpdateService(release: release("v1.18.0"))
        let controller = UpdateController(
            service: service,
            currentVersion: "1.16.5",
            installability: { installable ? .installable(bundleURL: self.bundleURL) : .notInstallable(reason: "Moved to a disk image.") },
            isStartupCheckEnabled: { true },
            confirmQuit: { true }
        )
        await controller.check(userInitiated: true)
        installable = false
        await controller.installAndRestart()
        XCTAssertEqual(controller.state, .failed("Moved to a disk image."))
        XCTAssertTrue(service.installs.isEmpty)
    }

    func testNetworkDropDuringDownloadIsNotCalledRefused() async {
        let (controller, service) = makeController(release: release("v1.18.0"))
        service.downloadError = URLError(.networkConnectionLost)
        var titles: [String] = []
        controller.onActivity = { title, _, _ in titles.append(title) }
        await controller.check(userInitiated: false)
        XCTAssertEqual(titles, ["Update 1.18.0 Not Downloaded"])

        service.downloadError = nil
        service.verificationOutcome = .failure(.notNotarized)
        await controller.check(userInitiated: true)
        XCTAssertEqual(titles.last, "Update 1.18.0 Refused")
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
