import XCTest
@testable import Lada

/// Holds the first list call in flight until released; later calls pass straight through, so the
/// held one is the last to finish.
private actor ListGate {
    private var entered = false
    private var released = false
    private var enteredWaiters: [CheckedContinuation<Void, Never>] = []
    private var releaseWaiters: [CheckedContinuation<Void, Never>] = []

    func enter() async {
        guard !entered else { return }
        entered = true
        enteredWaiters.forEach { $0.resume() }
        enteredWaiters = []
        guard !released else { return }
        await withCheckedContinuation { releaseWaiters.append($0) }
    }

    func waitUntilEntered() async {
        guard !entered else { return }
        await withCheckedContinuation { enteredWaiters.append($0) }
    }

    func release() {
        released = true
        releaseWaiters.forEach { $0.resume() }
        releaseWaiters = []
    }
}

/// A change made while a poll is in flight must show at once, and the poll's older snapshot must
/// not put back what the change removed.
@MainActor
final class RefreshAfterChangeTests: XCTestCase {
    private func makeState() async -> (AppState, MockContainerRuntimeService) {
        let preferences = AppPreferences()
        preferences.hasCompletedFirstLaunchSetup = true
        let mock = MockContainerRuntimeService()
        let state = AppState(preferences: preferences, injectedService: mock)
        await state.refreshAll(isUserInitiated: false)
        return (state, mock)
    }

    /// Waits (briefly) until the mock has recorded `operation`.
    private func waitForOperation(_ operation: String, in mock: MockContainerRuntimeService) async {
        for _ in 0..<200 where !mock.recordedOperations.contains(operation) {
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(mock.recordedOperations.contains(operation), "\(operation) never ran")
    }

    func testDeletedImageLeavesTheListWhileAFullRefreshIsInFlight() async throws {
        let (state, mock) = await makeState()
        let doomed = try XCTUnwrap(state.images.first?.fullReference)
        let gate = ListGate()
        mock.afterListSnapshot = { name in if name == "listImages" { await gate.enter() } }

        // A poll reads the image list (still holding the image), then stalls.
        let poll = Task { await state.refreshAll(isUserInitiated: false) }
        await gate.waitUntilEntered()

        let delete = Task { await state.deleteImages(references: [doomed], forced: []) }
        await waitForOperation("deleteImage:\(doomed)", in: mock)
        await gate.release()
        await poll.value
        await delete.value

        XCTAssertFalse(state.images.contains { $0.fullReference == doomed },
                       "the deleted image is still listed")
        XCTAssertNil(state.activeError)
    }

    func testDeletedContainerIsNotPutBackByAFastPollThatStartedBefore() async throws {
        let (state, mock) = await makeState()
        let doomed = try XCTUnwrap(state.containers.first { $0.state != .running }?.id)
        let gate = ListGate()
        mock.afterListSnapshot = { name in if name == "listContainers" { await gate.enter() } }

        let poll = Task { await state.refreshFastWorkloadState() }
        await gate.waitUntilEntered()

        let delete = Task { await state.deleteContainers(ids: [doomed]) }
        await waitForOperation("deleteContainer:\(doomed):force=false", in: mock)
        await gate.release()
        await poll.value
        await delete.value

        XCTAssertFalse(state.containers.contains { $0.id == doomed },
                       "the poll's older snapshot put the deleted container back")
    }

    func testStoppingTheContainerSystemDuringAPollShowsItStopped() async {
        let (state, mock) = await makeState()
        XCTAssertEqual(state.systemStatus.state, .running)
        let gate = ListGate()
        mock.afterListSnapshot = { name in if name == "listContainers" { await gate.enter() } }

        let poll = Task { await state.refreshFastWorkloadState() }
        await gate.waitUntilEntered()

        let stop = Task { await state.stopContainerSystem() }
        await waitForOperation("stopSystemService", in: mock)
        await gate.release()
        await poll.value
        await stop.value

        XCTAssertEqual(state.systemStatus.state, .stopped, "every window still shows the system running")
    }

    func testStartingTheSystemWhileAPollIsHeldStillResumesRestartPolicies() async {
        let (state, mock) = await makeState()
        await state.stopContainerSystem()
        XCTAssertTrue(state.supervisionSuspended)
        let gate = ListGate()
        mock.afterListSnapshot = { name in if name == "discoverRuntime" { await gate.enter() } }

        // A poll that outlasts the start's 5 s wait (so the start falls back to the lists alone)
        // and reads the system status only after the start.
        let poll = Task { await state.refreshAll(isUserInitiated: false) }
        await gate.waitUntilEntered()
        await state.startContainerSystem(enableKernelInstall: false)
        await gate.release()
        await poll.value
        await state.refreshAll(isUserInitiated: false)

        XCTAssertEqual(state.systemStatus.state, .running)
        XCTAssertFalse(state.supervisionSuspended, "restart policies stay off until Låda is relaunched")
    }

    func testSupervisorListDoesNotOverwriteALaterChange() async throws {
        let (state, mock) = await makeState()
        let doomed = try XCTUnwrap(state.containers.first { $0.state != .running }?.id)
        let gate = ListGate()
        mock.afterListSnapshot = { name in if name == "listContainers" { await gate.enter() } }

        let supervisor = Task { await state.refreshContainerListForSupervisor() }
        await gate.waitUntilEntered()
        let delete = Task { await state.deleteContainers(ids: [doomed]) }
        await waitForOperation("deleteContainer:\(doomed):force=false", in: mock)
        await delete.value
        await gate.release()
        await supervisor.value

        XCTAssertFalse(state.containers.contains { $0.id == doomed })
    }

    func testAnOlderVMDiskMeasurementFinishingLastIsDropped() async {
        let (state, _) = await makeState()
        let gate = ListGate()
        let calls = ProbeCounter()
        state.vmBundleDiskProbe = { _ in
            let call = await calls.next()
            if call == 1 { await gate.enter(); return 111 }
            return 222
        }
        let older = Task { await state.refreshVMDiskUsage() }
        await gate.waitUntilEntered()
        await state.refreshVMDiskUsage()
        await gate.release()
        await older.value
        XCTAssertEqual(state.vmBundleDiskBytes, 222)
    }
}

private actor ProbeCounter {
    private var count = 0
    func next() -> Int { count += 1; return count }
}
