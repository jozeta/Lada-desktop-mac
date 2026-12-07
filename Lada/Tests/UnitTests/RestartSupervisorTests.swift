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

    func testOutageRecoveryStartsPolicyContainersThatWereRunning() {
        let before = [container("a", .running), container("b", .running), container("c", .running),
                      container("d", .running), container("e", .stopped), container("f", .running)]
        let after = before.map { container($0.id, .stopped) }
        let ids = RestartSupervisor.outageRecoveryIDs(
            previous: before, current: after,
            policies: ["a": .always, "b": .unlessStopped, "c": .onFailure, "d": .no, "e": .always, "f": .always],
            userStopped: ["f"])
        XCTAssertEqual(ids, ["a", "b", "c"], "not: no policy, stopped before the outage, stopped by the user")
        XCTAssertEqual(RestartSupervisor.outageRecoveryIDs(previous: [], current: after, policies: ["a": .always], userStopped: []), [],
                       "launch (no earlier list) is not an outage")
    }

    func testBackgroundActivityIsNeededOnlyWhileAListedContainerHasAPolicy() {
        XCTAssertTrue(RestartSupervisor.needsBackgroundActivity(containers: [container("a", .stopped)], policies: ["a": .always]))
        XCTAssertFalse(RestartSupervisor.needsBackgroundActivity(containers: [container("a", .running)], policies: ["b": .always]))
        XCTAssertFalse(RestartSupervisor.needsBackgroundActivity(containers: [container("a", .running)], policies: ["a": .no]))
        XCTAssertFalse(RestartSupervisor.needsBackgroundActivity(containers: [], policies: [:]))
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

    func testCorruptStoreIsKeptAsideAndReported() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lada-restart-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("restart-policies.json")
        try Data("not json".utf8).write(to: url)
        let store = RestartPolicyStore(fileURL: url)
        XCTAssertEqual(store.entries, [:])
        XCTAssertNotNil(store.loadProblem)
        let backups = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasPrefix("restart-policies.json.corrupt-") }
        XCTAssertEqual(backups.count, 1)
        XCTAssertEqual(try String(contentsOf: dir.appendingPathComponent(backups[0]), encoding: .utf8), "not json")
        store.setPolicy(.always, for: "web")   // the next save doesn't touch the backup
        XCTAssertEqual(try String(contentsOf: dir.appendingPathComponent(backups[0]), encoding: .utf8), "not json")
        XCTAssertTrue(StructuredLogger.shared.recentEntries().contains { $0.message.contains("restart-policies.json") })
    }

    func testStoreSaveFailureIsReported() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lada-restart-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let blocker = dir.appendingPathComponent("not-a-folder")
        try Data("x".utf8).write(to: blocker)
        let store = RestartPolicyStore(fileURL: blocker.appendingPathComponent("restart-policies.json"))
        var reported: String?
        store.onSaveFailure = { reported = $0 }
        store.setPolicy(.always, for: "web")
        XCTAssertNotNil(reported)
        XCTAssertTrue(reported?.contains("Couldn't save restart policies") ?? false)
    }

    func testStoreReconcileDropsGoneAndRecreatedContainers() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lada-restart-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = RestartPolicyStore(fileURL: dir.appendingPathComponent("restart-policies.json"))
        let created = Date(timeIntervalSince1970: 1_700_000_000)
        store.setPolicy(.always, for: "web")
        store.setPolicy(.always, for: "gone")
        store.reconcile(with: [ContainerModel(id: "web", imageReference: "nginx", state: .running, creationDate: created)])
        XCTAssertNil(store.entries["gone"])
        XCTAssertEqual(store.entries["web"]?.createdAt, created, "learns the container's creation date")
        store.reconcile(with: [ContainerModel(id: "web", imageReference: "nginx", state: .running, creationDate: created)])
        XCTAssertEqual(store.policy(for: "web"), .always)
        store.reconcile(with: [ContainerModel(id: "web", imageReference: "nginx", state: .running, creationDate: created.addingTimeInterval(60))])
        XCTAssertNil(store.entries["web"], "a new container with the same name doesn't inherit the policy")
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

    func testRestartPolicyWithRemoveWhenStoppedIsRejected() {
        var req = ContainerCreateRequest(name: "web", imageReference: "nginx:latest")
        req.removeWhenStopped = true
        XCTAssertTrue(ValidationUtils.validateContainerCreateRequest(req).isEmpty)
        req.restartPolicy = .always
        XCTAssertTrue(ValidationUtils.validateContainerCreateRequest(req).contains { $0.contains("--rm") })
    }

    func testRuntimeManagedContainersAreNeverSupervised() {
        let builder = ContainerModel(id: "buildkit", imageReference: "builder", state: .running,
                                     configuration: ContainerConfigurationModel(labels: ["com.apple.container.resource.role": "builder"]))
        let stopped = ContainerModel(id: "buildkit", imageReference: "builder", state: .stopped,
                                     configuration: ContainerConfigurationModel(labels: ["com.apple.container.resource.role": "builder"]))
        XCTAssertEqual(decide(previous: [builder], current: [stopped], policies: ["buildkit": .always]), [])
    }

    func testCreateRequestPassesRestartFlagOnlyWhenHandedOver() {
        var req = ContainerCreateRequest(name: "web", imageReference: "nginx:latest")
        req.restartPolicy = .always
        XCTAssertFalse(req.buildCLIArguments().contains("--restart"), "Låda supervises; no flag")
        XCTAssertTrue(ValidationUtils.validateContainerCreateRequest(req).isEmpty)

        req.passRestartFlag = true
        let args = req.buildCLIArguments()
        guard let index = args.firstIndex(of: "--restart") else { return XCTFail("no --restart in \(args)") }
        XCTAssertEqual(args[index + 1], "always")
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
        XCTAssertEqual(LoginItemState(.notFound), .notFound)
        XCTAssertNotEqual(LoginItemState.notFound.message, LoginItemState.unavailable.message)
        XCTAssertTrue(LoginItemState.enabled.isOn)
        XCTAssertTrue(LoginItemState.requiresApproval.isOn)
        XCTAssertFalse(LoginItemState.notRegistered.isOn)
        XCTAssertNil(LoginItemState.enabled.message)
    }
}

@MainActor
final class RestartSupervisorAppStateTests: XCTestCase {
    private var dirs: [URL] = []

    override func tearDown() {
        dirs.forEach { try? FileManager.default.removeItem(at: $0) }
        super.tearDown()
    }

    private func web(_ state: ContainerState) -> ContainerModel {
        ContainerModel(id: "web", imageReference: "nginx:latest", state: state, creationDate: Date(timeIntervalSince1970: 1_700_000_000))
    }

    private func makeState(policy: RestartPolicy, id: String = "web") -> (AppState, MockContainerRuntimeService) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lada-restart-\(UUID().uuidString)")
        dirs.append(dir)
        let store = RestartPolicyStore(fileURL: dir.appendingPathComponent("restart-policies.json"))
        store.setPolicy(policy, for: id)
        let mock = MockContainerRuntimeService()
        mock.simulatedContainers = [ContainerModel(id: id, imageReference: "nginx:latest", state: .running,
                                                   creationDate: Date(timeIntervalSince1970: 1_700_000_000))]
        let state = AppState(injectedService: mock, restartPolicyStore: store)
        state.supervisorStartsRestarts = false
        state.supervisorBackoffScale = 0.001
        return (state, mock)
    }

    func testCrashSchedulesRestart() {
        let (state, _) = makeState(policy: .always)
        state.containers = [web(.running)]
        state.containers = [web(.stopped)]
        XCTAssertEqual(state.lastRestartDecisions, [.restart("web", after: 2)])
    }

    func testStopsInitiatedInLadaAreNeverRestarted() async {
        for path in ["single", "bulk", "kill", "stack", "delete", "bulk delete"] {
            let (state, mock) = makeState(policy: .always, id: "demo-web")
            state.supervisorStartsRestarts = true
            let running = mock.simulatedContainers
            await state.refreshAll(isUserInitiated: false)
            XCTAssertEqual(state.containers.map(\.state), [.running], path)
            switch path {
            case "single": try? await state.stopContainer(id: "demo-web")
            case "bulk": await state.stopContainers(ids: ["demo-web"])
            case "kill": await state.killContainers(ids: ["demo-web"], signal: "KILL")
            case "stack":
                state.stacks.yamlText = "name: demo\nservices:\n  web:\n    image: nginx:latest\n"
                XCTAssertEqual(state.stacks.parsed.services.first?.containerName, "demo-web")
                await state.stacks.stop(appState: state)
            case "delete": try? await state.deleteContainer(id: "demo-web", force: true)
            default: await state.deleteContainers(ids: ["demo-web"])
            }
            // Whatever the runtime shows next (stopped, or gone) is not a crash.
            let startsBefore = mock.recordedOperations.filter { $0 == "startContainer:demo-web" }.count
            state.containers = running.map { ContainerModel(id: $0.id, imageReference: $0.imageReference, state: .stopped, creationDate: $0.creationDate) }
            XCTAssertEqual(state.lastRestartDecisions, [], path)
            XCTAssertEqual(state.scheduledRestartIDs, [], path)
            try? await Task.sleep(for: .milliseconds(50))
            XCTAssertEqual(mock.recordedOperations.filter { $0 == "startContainer:demo-web" }.count, startsBefore, path)
        }
    }

    func testACrashAfterLadasOwnRestartIsStillRestarted() async throws {
        let (state, _) = makeState(policy: .always)
        await state.refreshAll(isUserInitiated: false)
        try await state.restartContainer(id: "web")
        XCTAssertNil(state.userStopRequests["web"], "a finished restart is a start, not a stop")
        XCTAssertFalse(state.restartPolicyStore.userStopped.contains("web"), "Auto-start must not skip it")
        state.containers = [web(.running)]
        state.containers = [web(.stopped)]
        XCTAssertEqual(state.lastRestartDecisions, [.restart("web", after: 2)])
    }

    func testFailedRestartKeepsTheStopRequest() async {
        let (state, mock) = makeState(policy: .always)
        await state.refreshAll(isUserInitiated: false)
        mock.failingOperations = ["restartContainer:web"]
        try? await state.restartContainer(id: "web")
        XCTAssertNotNil(state.userStopRequests["web"])
    }

    func testKillWithANonTerminatingSignalIsNotAStop() async {
        let (state, _) = makeState(policy: .always)
        await state.refreshAll(isUserInitiated: false)
        await state.killContainers(ids: ["web"], signal: "HUP")   // the mock stops it anyway
        XCTAssertEqual(state.containers.map(\.state), [.stopped])
        XCTAssertEqual(state.scheduledRestartIDs, ["web"], "a container that dies after HUP is restarted")
    }

    func testRestartingTheContainerSystemIsNotACrash() async {
        let (state, mock) = makeState(policy: .always)
        await state.refreshAll(isUserInitiated: false)
        XCTAssertEqual(state.containers.map(\.state), [.running])
        mock.simulatedContainers = [web(.stopped)]   // containers come back stopped
        await state.restartContainerServices()
        XCTAssertEqual(state.containers.map(\.state), [.stopped])
        XCTAssertEqual(state.lastRestartDecisions, [])
        XCTAssertFalse(state.supervisionSuspended)
        // Supervision resumes afterwards: a later crash is restarted.
        state.containers = [web(.running)]
        state.containers = [web(.stopped)]
        XCTAssertEqual(state.lastRestartDecisions, [.restart("web", after: 2)])
    }

    func testStoppingTheContainerSystemIsNotACrashWhenItComesBack() async {
        let (state, mock) = makeState(policy: .always)
        await state.refreshAll(isUserInitiated: false)
        await state.stopContainerSystem()
        XCTAssertEqual(state.systemStatus.state, .stopped)
        mock.simulatedContainers = [web(.stopped)]
        try? await mock.startSystemService(enableKernelInstall: true)   // e.g. started from the CLI
        await state.refreshAll(isUserInitiated: false)
        XCTAssertEqual(state.containers.map(\.state), [.stopped])
        XCTAssertEqual(state.lastRestartDecisions, [])
        XCTAssertFalse(state.supervisionSuspended)
    }

    func testUnplannedRuntimeOutageRestartsPolicyContainers() async {
        let (state, mock) = makeState(policy: .always)
        await state.refreshAll(isUserInitiated: false)
        XCTAssertEqual(state.containers.map(\.state), [.running])
        try? await mock.stopSystemService()            // the runtime went down on its own
        await state.refreshAll(isUserInitiated: false)
        XCTAssertEqual(state.systemStatus.state, .stopped)
        mock.simulatedContainers = [web(.stopped)]
        try? await mock.startSystemService(enableKernelInstall: true)
        await state.refreshAll(isUserInitiated: false)
        XCTAssertTrue(mock.recordedOperations.contains("startContainer:web"), "\(mock.recordedOperations)")
        XCTAssertTrue(state.activityEvents.contains { $0.title == "Runtime Came Back" })
        XCTAssertEqual(state.restartHistory["web"] ?? [], [], "not counted as a crash")
    }

    func testPlannedSystemStopDoesNotRestartWhenTheRuntimeComesBack() async {
        let (state, mock) = makeState(policy: .always)
        await state.refreshAll(isUserInitiated: false)
        await state.stopContainerSystem()
        mock.simulatedContainers = [web(.stopped)]
        try? await mock.startSystemService(enableKernelInstall: true)
        await state.refreshAll(isUserInitiated: false)
        XCTAssertFalse(mock.recordedOperations.contains("startContainer:web"), "\(mock.recordedOperations)")
    }

    func testAppNapActivityIsHeldOnlyWhileAListedContainerHasAPolicy() {
        let (state, _) = makeState(policy: .always)
        XCTAssertFalse(state.holdsRestartActivity)
        state.containers = [web(.running)]
        XCTAssertTrue(state.holdsRestartActivity)
        state.setRestartPolicy(.no, for: "web")
        XCTAssertFalse(state.holdsRestartActivity)
        state.setRestartPolicy(.always, for: "web")
        XCTAssertTrue(state.holdsRestartActivity)
        state.containers = []
        XCTAssertFalse(state.holdsRestartActivity, "the container is gone, and its policy with it")
    }

    func testSupervisedRestartStartsTheContainerAfterTheBackoff() async throws {
        let (state, mock) = makeState(policy: .always)
        state.supervisorStartsRestarts = true
        state.containers = [web(.running)]
        mock.simulatedContainers = [web(.stopped)]
        state.containers = mock.simulatedContainers
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(mock.recordedOperations.contains("startContainer:web"), "\(mock.recordedOperations)")
        XCTAssertEqual(state.activityEvents.first?.title, "Restarted web")
        XCTAssertEqual(state.containers.first?.state, .running)
    }

    func testFailedSupervisedStartIsRetriedWithTheNextBackoff() async throws {
        let (state, mock) = makeState(policy: .always)
        state.supervisorStartsRestarts = true
        mock.failingOperations = ["startContainer:web"]
        state.containers = [web(.running)]
        mock.simulatedContainers = [web(.stopped)]
        state.containers = mock.simulatedContainers
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(state.activityEvents.first(where: { $0.title.hasPrefix("Restart") })?.title, "Restart of web Failed")
        XCTAssertTrue(state.restartHistory["web"]?.count ?? 0 >= 1)
        // The failed attempt counted: the next one waits longer (or, eventually, gives up).
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertTrue(state.activityEvents.contains { $0.title == "Stopped Restarting web" }, "\(state.activityEvents.map(\.title))")
        XCTAssertEqual(state.activityEvents.filter { $0.title == "Restart of web Failed" }.count, RestartSupervisor.crashLoopLimit)
    }

    func testPoliciesOfContainersNoLongerListedAreDropped() {
        let (state, _) = makeState(policy: .always)
        state.containers = [web(.running)]
        XCTAssertTrue(state.hasSupervisedContainers)
        state.containers = [ContainerModel(id: "other", imageReference: "redis", state: .running)]
        XCTAssertNil(state.restartPolicyStore.entries["web"])
        XCTAssertFalse(state.hasSupervisedContainers, "no background poll for a policy without a container")
    }

    func testRecreatedContainerWithTheSameNameDoesNotInheritThePolicy() {
        let (state, _) = makeState(policy: .always)
        state.containers = [web(.running)]
        let newer = ContainerModel(id: "web", imageReference: "nginx:latest", state: .running, creationDate: Date(timeIntervalSince1970: 1_800_000_000))
        state.containers = [newer]
        state.containers = [ContainerModel(id: "web", imageReference: "nginx:latest", state: .stopped, creationDate: newer.creationDate)]
        XCTAssertEqual(state.lastRestartDecisions, [])
        XCTAssertNil(state.restartPolicyStore.entries["web"])
    }

    func testAutoStartWaitsForTheContainerSystem() async {
        let (state, mock) = makeState(policy: .always)
        let previous = state.preferences.autoStartContainersAtLaunch
        state.preferences.autoStartContainersAtLaunch = true
        defer { state.preferences.autoStartContainersAtLaunch = previous }
        mock.simulatedContainers = [web(.stopped)]
        try? await mock.stopSystemService()
        await state.refreshAll(isUserInitiated: false)
        await state.autoStartContainersAtLaunch()
        XCTAssertTrue(state.autoStartPending)
        try? await mock.startSystemService(enableKernelInstall: true)
        await state.refreshAll(isUserInitiated: false)
        XCTAssertFalse(state.autoStartPending)
        XCTAssertTrue(mock.recordedOperations.contains("startContainer:web"), "\(mock.recordedOperations)")
    }
}

/// Every stop, kill, restart or delete from the UI goes through AppState's helpers, which tell
/// the restart supervisor; a direct runtime call would be restarted as a crash.
final class SupervisorChokePointTests: XCTestCase {
    /// Receivers that are AppState (its helpers); any other receiver, a local alias of the
    /// runtime included (`let service = runtimeService`), is a direct runtime call.
    private static let helperReceivers: Set<String> = ["appState", "self", "state"]

    func testNoDirectRuntimeStopOrDeleteOutsideTheHelpers() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let operations = ["stopContainer", "killContainer", "deleteContainer", "restartContainer", "stopSystemService"]
        let allowed: [String: Set<String>] = [
            "App/AppState+RestartSupervisor.swift": Set(operations.dropLast().map { "runtimeService.\($0)(" }),
            "App/AppState.swift": ["runtimeService.stopSystemService("],   // the suspension-aware system stop/restart
        ]
        let pattern = try NSRegularExpression(pattern: "([A-Za-z_][A-Za-z0-9_]*)\\??\\.(\(operations.joined(separator: "|")))\\(")
        var offenders: [String] = []
        let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)
        while let url = enumerator?.nextObject() as? URL {
            guard url.pathExtension == "swift" else { continue }
            let relative = String(url.path.dropFirst(root.path.count + 1))
            guard !relative.hasPrefix("Tests/"), !relative.hasPrefix("Runtime/") else { continue }
            let text = try String(contentsOf: url, encoding: .utf8)
            let range = NSRange(text.startIndex..., in: text)
            for match in pattern.matches(in: text, range: range) {
                guard let receiverRange = Range(match.range(at: 1), in: text),
                      let operationRange = Range(match.range(at: 2), in: text) else { continue }
                let receiver = String(text[receiverRange])
                let call = "\(receiver).\(text[operationRange])("
                if Self.helperReceivers.contains(receiver) && !call.hasSuffix("stopSystemService(") { continue }
                if allowed[relative]?.contains(call) ?? false { continue }
                offenders.append("\(relative): \(call)")
            }
        }
        XCTAssertEqual(offenders, [])
    }
}
