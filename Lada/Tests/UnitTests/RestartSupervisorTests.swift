import XCTest
@testable import Lada

final class RestartSupervisorTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func container(_ id: String, _ state: ContainerState) -> ContainerModel {
        ContainerModel(id: id, imageReference: "nginx:latest", state: state)
    }

    private func decide(previous: [ContainerModel], current: [ContainerModel], policies: [String: RestartPolicy],
                        userStopped: Set<String> = [], history: [String: [Date]] = [:]) -> [RestartDecision] {
        RestartSupervisor.decide(previous: previous, current: current, policies: policies,
                                 userStopped: userStopped, history: history, now: now)
    }

    // MARK: - Decisions

    func testUserStopIsNeverRestarted() {
        for policy in RestartPolicy.allCases {
            let decisions = decide(previous: [container("web", .running)], current: [container("web", .stopped)],
                                   policies: ["web": policy], userStopped: ["web"])
            XCTAssertEqual(decisions, [], "\(policy)")
        }
    }

    func testAlwaysRestartsWithTwoSecondFirstBackoff() {
        let decisions = decide(previous: [container("web", .running)], current: [container("web", .stopped)],
                               policies: ["web": .always])
        XCTAssertEqual(decisions, [.restart("web", after: 2)])
    }

    func testBackoffDoublesThenCapsAtSixtySeconds() {
        XCTAssertEqual(RestartSupervisor.backoffSeconds, [2, 4, 8, 16, 32, 60])
        let history = ["web": [now.addingTimeInterval(-30), now.addingTimeInterval(-20), now.addingTimeInterval(-10)]]
        let decisions = decide(previous: [container("web", .running)], current: [container("web", .exited)],
                               policies: ["web": .always], history: history)
        XCTAssertEqual(decisions, [.restart("web", after: 16)])
    }

    func testSixthCrashWithinTenMinutesGivesUp() {
        let five = (1...5).map { now.addingTimeInterval(TimeInterval(-60 * $0)) }
        let decisions = decide(previous: [container("web", .running)], current: [container("web", .stopped)],
                               policies: ["web": .always], history: ["web": five])
        guard case .giveUp(let id, let reason)? = decisions.first, decisions.count == 1 else {
            return XCTFail("expected one give-up, got \(decisions)")
        }
        XCTAssertEqual(id, "web")
        XCTAssertTrue(reason.contains("5 times in 10 minutes"), reason)
    }

    func testRestartsOlderThanTenMinutesDoNotCount() {
        let old = (1...5).map { now.addingTimeInterval(TimeInterval(-601 - $0)) }
        let decisions = decide(previous: [container("web", .running)], current: [container("web", .stopped)],
                               policies: ["web": .always], history: ["web": old + [now.addingTimeInterval(-5)]])
        XCTAssertEqual(decisions, [.restart("web", after: 4)])
    }

    func testUnlessStoppedIsHonoured() {
        let crashed = decide(previous: [container("db", .running)], current: [container("db", .stopped)],
                             policies: ["db": .unlessStopped])
        XCTAssertEqual(crashed, [.restart("db", after: 2)])
        let stopped = decide(previous: [container("db", .running)], current: [container("db", .stopped)],
                             policies: ["db": .unlessStopped], userStopped: ["db"])
        XCTAssertEqual(stopped, [])
    }

    func testDisappearedContainerIsIgnored() {
        let decisions = decide(previous: [container("web", .running)], current: [],
                               policies: ["web": .always])
        XCTAssertEqual(decisions, [])
    }

    func testOnFailureWithoutExitCodeBehavesLikeAlways() {
        XCTAssertFalse(RestartSupervisor.runtimeReportsExitCodes)
        let decisions = decide(previous: [container("web", .running)], current: [container("web", .stopped)],
                               policies: ["web": .onFailure])
        XCTAssertEqual(decisions, [.restart("web", after: 2)])
    }

    func testNoPolicyNoTransitionAndStillRunningAreIgnored() {
        XCTAssertEqual(decide(previous: [container("a", .running)], current: [container("a", .stopped)],
                              policies: ["a": .no]), [])
        XCTAssertEqual(decide(previous: [container("a", .running)], current: [container("a", .stopped)],
                              policies: [:]), [])
        XCTAssertEqual(decide(previous: [container("a", .stopped)], current: [container("a", .stopped)],
                              policies: ["a": .always]), [])
        XCTAssertEqual(decide(previous: [container("a", .running)], current: [container("a", .running)],
                              policies: ["a": .always]), [])
        // `stopping` is on its way down, not down yet.
        XCTAssertEqual(decide(previous: [container("a", .running)], current: [container("a", .stopping)],
                              policies: ["a": .always]), [])
    }

    func testLaunchAutoStartPicksAlwaysAndUnlessStoppedNotUserStopped() {
        let containers = [container("a", .stopped), container("b", .stopped), container("c", .stopped),
                          container("d", .running), container("e", .stopped), container("f", .stopped)]
        let ids = RestartSupervisor.launchStartIDs(
            containers: containers,
            policies: ["a": .always, "b": .unlessStopped, "c": .unlessStopped, "d": .always, "e": .onFailure, "f": .no],
            userStopped: ["c"])
        XCTAssertEqual(ids, ["a", "b"])
    }

    // MARK: - Policy values

    func testPolicyCLIValues() {
        XCTAssertEqual(RestartPolicy.allCases.map(\.cliValue), ["no", "on-failure", "always", "unless-stopped"])
    }

    // MARK: - Store

    func testStoreRoundTripsPoliciesAndUserStops() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lada-restart-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("restart-policies.json")
        let store = RestartPolicyStore(fileURL: url)
        store.setPolicy(.always, for: "web")
        store.setPolicy(.unlessStopped, for: "db", handledByRuntime: true)
        store.setUserStopped(true, for: "web")
        XCTAssertEqual(url.lastPathComponent, "restart-policies.json")
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))

        let reloaded = RestartPolicyStore(fileURL: url)
        XCTAssertEqual(reloaded.policy(for: "web"), .always)
        XCTAssertEqual(reloaded.policy(for: "db"), .unlessStopped)
        XCTAssertEqual(reloaded.supervisedPolicies, ["web": .always], "runtime-handled containers are skipped")
        XCTAssertEqual(reloaded.userStopped, ["web"])

        reloaded.setPolicy(.no, for: "web")
        XCTAssertNil(RestartPolicyStore(fileURL: url).entries["web"])
        XCTAssertEqual(RestartPolicyStore(fileURL: url).userStopped, [])
    }

    func testStoreWithCorruptFileStartsEmpty() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lada-restart-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("restart-policies.json")
        try Data("not json".utf8).write(to: url)
        XCTAssertEqual(RestartPolicyStore(fileURL: url).entries, [:])
    }

    // MARK: - `--restart` capability

    func testRunHelpDetection() {
        let v161 = """
        MANAGEMENT OPTIONS:
          -a, --arch <arch>       Set arch if image can target multiple architectures
          --rm, --remove          Remove the container after it stops
          --runtime <runtime>     Set the runtime handler for the container
        """
        XCTAssertFalse(RuntimeCapabilities.runHelpAdvertisesRestart(v161))
        XCTAssertTrue(RuntimeCapabilities.runHelpAdvertisesRestart(v161 + "\n  --restart <policy>      Restart policy"))
        XCTAssertFalse(RuntimeCapabilities.runHelpAdvertisesRestart("  --restart-delay <s>  something else"))
    }

    func testCapabilityFlipsOnlyWhenAdvertised() {
        let host = HostEnvironmentInfo(
            cpuArchitecture: "arm64", cpuBrandString: "Apple M4", isAppleSilicon: true,
            supportsNestedVirtualizationChip: true, macOSMajorVersion: 26, macOSMinorVersion: 1, macOSPatchVersion: 0,
            macOSVersionString: "Version 26.1", macOSBuildString: "25B78", physicalMemoryBytes: 16 << 30,
            processorCount: 10, availableDiskSpaceBytes: 100 << 30, hypervisorFrameworkAvailable: true)
        let base = RuntimeCapabilities(detectedVersion: SemanticVersion(major: 1, minor: 6, patch: 1), hostEnvironment: host)
        XCTAssertFalse(base.containerRestartPolicies.isEnabledByDefault)
        XCTAssertFalse(base.withRestartFlag(advertised: false).containerRestartPolicies.isEnabledByDefault)
        XCTAssertTrue(base.withRestartFlag(advertised: true).containerRestartPolicies.isEnabledByDefault)
    }

    func testCreateRequestPassesRestartFlagOnlyWhenHandedOver() {
        var req = ContainerCreateRequest(name: "web", imageReference: "nginx:latest")
        req.restartPolicy = .always
        XCTAssertFalse(req.buildCLIArguments().contains("--restart"), "Låda supervises; no flag")
        XCTAssertTrue(ValidationUtils.validateContainerCreateRequest(req).isEmpty)

        req.passRestartFlag = true
        let args = req.buildCLIArguments()
        let index = try? XCTUnwrap(args.firstIndex(of: "--restart"))
        XCTAssertEqual(index.map { args[$0 + 1] }, "always")
        XCTAssertTrue(ValidationUtils.validateContainerCreateRequest(req).contains { $0.contains("not supported by Apple's `container` runtime") })
        XCTAssertTrue(ValidationUtils.validateContainerCreateRequest(req, runtimeSupportsRestartFlag: true).isEmpty)
    }

    func testMockDetectsRestartFlagFromItsSetting() async {
        let mock = MockContainerRuntimeService()
        let initial = await mock.detectRestartFlagSupport()
        XCTAssertFalse(initial)
        mock.simulatedRunHelpAdvertisesRestart = true
        let flipped = await mock.detectRestartFlagSupport()
        XCTAssertTrue(flipped)
    }

    // MARK: - Login item

    func testLoginItemStatusMessages() {
        XCTAssertEqual(LoginItemState.requiresApproval.message, "Approve in System Settings › Login Items")
        XCTAssertTrue(LoginItemState.enabled.isOn)
        XCTAssertTrue(LoginItemState.requiresApproval.isOn)
        XCTAssertFalse(LoginItemState.notRegistered.isOn)
        XCTAssertNil(LoginItemState.enabled.message)
    }
}

@MainActor
final class RestartSupervisorAppStateTests: XCTestCase {
    private func makeState(policy: RestartPolicy) -> (AppState, MockContainerRuntimeService, URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lada-restart-\(UUID().uuidString)")
        let store = RestartPolicyStore(fileURL: dir.appendingPathComponent("restart-policies.json"))
        store.setPolicy(policy, for: "web")
        let mock = MockContainerRuntimeService()
        mock.simulatedContainers = [ContainerModel(id: "web", imageReference: "nginx:latest", state: .running)]
        let state = AppState(injectedService: mock, restartPolicyStore: store)
        state.supervisorStartsRestarts = false
        return (state, mock, dir)
    }

    func testCrashSchedulesRestart() {
        let (state, _, dir) = makeState(policy: .always)
        defer { try? FileManager.default.removeItem(at: dir) }
        state.containers = [ContainerModel(id: "web", imageReference: "nginx:latest", state: .running)]
        state.containers = [ContainerModel(id: "web", imageReference: "nginx:latest", state: .stopped)]
        XCTAssertEqual(state.lastRestartDecisions, [.restart("web", after: 2)])
    }

    func testStopsInitiatedInLadaAreNeverRestarted() async {
        for stop in ["single", "bulk", "kill"] {
            let (state, _, dir) = makeState(policy: .always)
            defer { try? FileManager.default.removeItem(at: dir) }
            state.containers = [ContainerModel(id: "web", imageReference: "nginx:latest", state: .running)]
            switch stop {
            case "single": state.noteStopRequested(ids: ["web"])
            case "bulk": await state.stopContainers(ids: ["web"])
            default: await state.killContainers(ids: ["web"], signal: "KILL")
            }
            state.containers = [ContainerModel(id: "web", imageReference: "nginx:latest", state: .stopped)]
            XCTAssertEqual(state.lastRestartDecisions, [], stop)
        }
    }

    func testSupervisedRestartStartsTheContainerAfterTheBackoff() async throws {
        let (state, mock, dir) = makeState(policy: .always)
        defer { try? FileManager.default.removeItem(at: dir) }
        state.supervisorStartsRestarts = true
        state.containers = [ContainerModel(id: "web", imageReference: "nginx:latest", state: .running)]
        mock.simulatedContainers = [ContainerModel(id: "web", imageReference: "nginx:latest", state: .stopped)]
        state.containers = mock.simulatedContainers
        try await Task.sleep(for: .milliseconds(2600))
        XCTAssertTrue(mock.recordedOperations.contains("startContainer:web"), "\(mock.recordedOperations)")
        XCTAssertEqual(state.activityEvents.first?.title, "Restarted web")
        XCTAssertEqual(state.containers.first?.state, .running)
    }

    func testFailedSupervisedStartIsRetriedWithTheNextBackoff() async throws {
        let (state, mock, dir) = makeState(policy: .always)
        defer { try? FileManager.default.removeItem(at: dir) }
        state.supervisorStartsRestarts = true
        mock.failingOperations = ["startContainer:web"]
        state.containers = [ContainerModel(id: "web", imageReference: "nginx:latest", state: .running)]
        mock.simulatedContainers = [ContainerModel(id: "web", imageReference: "nginx:latest", state: .stopped)]
        state.containers = mock.simulatedContainers
        try await Task.sleep(for: .milliseconds(2600))
        XCTAssertEqual(state.activityEvents.first?.title, "Restart of web Failed")
        XCTAssertEqual(state.lastRestartDecisions, [.restart("web", after: 4)])
    }

    func testDeletedContainerLosesItsPolicyButAMissingOneKeepsIt() async {
        let (state, _, dir) = makeState(policy: .always)
        defer { try? FileManager.default.removeItem(at: dir) }
        state.containers = [ContainerModel(id: "web", imageReference: "nginx:latest", state: .running)]
        state.containers = []   // e.g. the Mock Sandbox, or another runtime: not a delete
        XCTAssertEqual(state.restartPolicyStore.policy(for: "web"), .always)
        state.containers = [ContainerModel(id: "web", imageReference: "nginx:latest", state: .running)]
        await state.deleteContainers(ids: ["web"])
        XCTAssertNil(state.restartPolicyStore.entries["web"])
        XCTAssertEqual(state.lastRestartDecisions, [], "a force-deleted container is never restarted")
    }
}
