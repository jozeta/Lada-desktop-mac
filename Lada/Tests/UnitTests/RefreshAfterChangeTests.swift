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
}
