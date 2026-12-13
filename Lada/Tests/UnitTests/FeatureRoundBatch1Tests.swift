import XCTest
@testable import Lada

@MainActor
final class FeatureRoundBatch1Tests: XCTestCase {
    // MARK: Argument builders

    func testCommitArguments() {
        XCTAssertEqual(ContainerCommit.cliArguments(id: "web", reference: "local/web:snap"), ["commit", "web", "local/web:snap"])
    }

    func testInspectArgumentsPerKind() {
        XCTAssertEqual(InspectKind.container.cliArguments(id: "web"), ["inspect", "web"])
        XCTAssertEqual(InspectKind.network.cliArguments(id: "backend"), ["network", "inspect", "backend"])
        XCTAssertEqual(InspectKind.volume.cliArguments(id: "data"), ["volume", "inspect", "data"])
        XCTAssertEqual(InspectKind.image.cliArguments(id: "alpine:3.20"), ["image", "inspect", "alpine:3.20"])
    }

    func testPrettyPrintedInspectJSON() throws {
        let pretty = ContainerOutputParser.prettyPrintedJSON(#"[{"b":1,"a":"x/y"}]"#)
        XCTAssertTrue(pretty.contains("\n"))
        XCTAssertTrue(pretty.contains("\"a\" : \"x/y\""), "slashes stay unescaped, keys are sorted")
        let aRange = try XCTUnwrap(pretty.range(of: "\"a\""))
        let bRange = try XCTUnwrap(pretty.range(of: "\"b\""))
        XCTAssertLessThan(aRange.lowerBound, bRange.lowerBound)
        XCTAssertEqual(ContainerOutputParser.prettyPrintedJSON("not json\n"), "not json")
    }

    // MARK: Kill signals

    func testKillSignalsOfferedPerDecision8() {
        XCTAssertEqual(KillSignal.allCases.map(\.rawValue), ["KILL", "TERM", "INT", "HUP", "USR1", "USR2", "QUIT"])
        XCTAssertEqual(KillSignal.menuDefault, .term)
        XCTAssertEqual(KillSignal.destructive, .kill)
    }

    func testKillContainersSendsTheSignalToEach() async throws {
        let mock = MockContainerRuntimeService()
        let preferences = AppPreferences()
        preferences.hasCompletedFirstLaunchSetup = true
        let appState = AppState(preferences: preferences, injectedService: mock)
        await appState.refreshAll(isUserInitiated: false)
        let running = appState.containers.filter { $0.state == .running }.map(\.id)
        XCTAssertFalse(running.isEmpty)
        await appState.killContainers(ids: running, signal: "TERM")
        XCTAssertNil(appState.activeError)
        for id in running { XCTAssertTrue(mock.recordedOperations.contains("killContainer:\(id):TERM")) }
    }

    // MARK: Commit and inspect through the runtime

    func testMockCommitAndInspectRaw() async throws {
        let mock = MockContainerRuntimeService()
        let all = try await mock.listContainers(includeStopped: true)
        let first = try XCTUnwrap(all.first)
        try await mock.commitContainer(id: first.id, reference: "local/snap:1")
        XCTAssertTrue(mock.recordedOperations.contains("commitContainer:\(first.id):local/snap:1"))
        let images = try await mock.listImages()
        XCTAssertTrue(images.contains { $0.fullReference == "local/snap:1" })

        let json = try await mock.inspectRaw(kind: .container, id: first.id)
        XCTAssertTrue(json.contains(first.id))
        let nets = try await mock.listNetworks()
        let net = try XCTUnwrap(nets.first)
        let netJSON = try await mock.inspectRaw(kind: .network, id: net.id)
        XCTAssertFalse(netJSON.isEmpty)
    }

    func testImageReferenceValidation() {
        for ok in ["local/web:snap", "alpine", "ghcr.io/acme/app:1.2.3", "localhost:5000/team/app:v1", "docker.io/library/alpine@sha256:" + String(repeating: "a", count: 64)] {
            XCTAssertNil(ValidationUtils.validateImageReference(ok), ok)
        }
        for bad in ["", "Has Space:1", "UPPER/case:1", "bad//path:1", "app:", "-lead:1", "app:tag with space", "http://x/y:1"] {
            XCTAssertNotNil(ValidationUtils.validateImageReference(bad), bad)
        }
    }

    // MARK: Capability gate

    func testCommitIsGatedOnRuntime160() {
        let host = MockContainerRuntimeService().simulatedHost
        func caps(_ v: SemanticVersion?) -> RuntimeCapabilities { RuntimeCapabilities(detectedVersion: v, hostEnvironment: host) }
        XCTAssertFalse(caps(SemanticVersion(major: 1, minor: 5, patch: 0)).containerCommit.isEnabledByDefault)
        XCTAssertFalse(caps(SemanticVersion(major: 1, minor: 5, patch: 9)).containerCommit.isEnabledByDefault)
        XCTAssertTrue(caps(SemanticVersion(major: 1, minor: 6, patch: 0)).containerCommit.isEnabledByDefault)
        XCTAssertTrue(caps(SemanticVersion(major: 1, minor: 7, patch: 1)).containerCommit.isEnabledByDefault)
    }

    // MARK: Stats: cpuUtilization (1.7.1)

    // Real `container stats --format json --no-stream` output from apple/container #2146: two CPUs,
    // two busy loops. `cpuUtilization` is a fraction of one core (2.0 = two cores fully used).
    private static let stats171 = #"[{"blockReadBytes":1679360,"blockWriteBytes":0,"cpuUsageUsec":11660531,"cpuUtilization":2.0004153297179847,"id":"stats2146","memoryLimitBytes":1073741824,"memoryUsageBytes":2617344,"networkRxBytes":12744,"networkTxBytes":602,"numProcesses":3}]"#
    private static let stats161 = #"[{"blockReadBytes":4096,"blockWriteBytes":0,"cpuUsageUsec":7968,"id":"web","memoryLimitBytes":1073741824,"memoryUsageBytes":6148096,"networkRxBytes":1400,"networkTxBytes":602,"numProcesses":7}]"#

    func testStatsWithCPUUtilizationParsesAndIsUsed() throws {
        let s = try XCTUnwrap(ContainerOutputParser.parseContainerStats(jsonString: Self.stats171).first)
        XCTAssertEqual(try XCTUnwrap(s.cpuUtilization), 2.0004, accuracy: 0.0001)
        let prev = ContainerStatsModel(id: "stats2146", cpuUsageUsec: 11_000_000)
        let rates = AppState.telemetryRates(current: s, previous: prev, interval: 2, cpus: 2)
        XCTAssertEqual(rates.cpuPercent, 100, accuracy: 0.0001, "two of two cores: 100 % of the allotment")
        XCTAssertEqual(rates.cpuCoresUsed, 2.0004, accuracy: 0.0001)
    }

    func testReportedUtilizationIsAFractionOfOneCoreSharedOverTheAllottedCPUs() {
        let cur = ContainerStatsModel(id: "w", cpuUsageUsec: 0, cpuUtilization: 1.5)
        let rates = AppState.telemetryRates(current: cur, previous: ContainerStatsModel(id: "w", cpuUsageUsec: 0), interval: 2, cpus: 4)
        XCTAssertEqual(rates.cpuPercent, 37.5, accuracy: 0.0001, "reported value wins over the usec delta")
        XCTAssertEqual(rates.cpuCoresUsed, 1.5, accuracy: 0.0001)
    }

    func testStatsWithoutCPUUtilizationStillComputesFromUsecDeltas() throws {
        let s = try XCTUnwrap(ContainerOutputParser.parseContainerStats(jsonString: Self.stats161).first)
        XCTAssertNil(s.cpuUtilization)
        let prev = ContainerStatsModel(id: "web", cpuUsageUsec: 0)
        let cur = ContainerStatsModel(id: "web", cpuUsageUsec: 1_000_000)
        XCTAssertEqual(AppState.telemetryRates(current: cur, previous: prev, interval: 2, cpus: 4).cpuPercent, 12.5, accuracy: 0.0001)
    }

    func testReportedUtilizationIsClampedToAPercentage() {
        let cur = ContainerStatsModel(id: "w", cpuUtilization: 2.5)
        XCTAssertEqual(AppState.telemetryRates(current: cur, previous: ContainerStatsModel(id: "w"), interval: 2, cpus: 2).cpuPercent, 100)
    }

    // MARK: Internal networks

    func testInternalNetworkIsRecognisedFromItsMode() {
        XCTAssertTrue(NetworkModel(id: "n", mode: "hostOnly", ipv4Subnet: "10.0.0.0/24").isInternal)
        XCTAssertFalse(NetworkModel(id: "n", mode: "nat", ipv4Subnet: "10.0.0.0/24").isInternal)
        XCTAssertEqual(NetworkModel.internalOutboundNote, "Checked on container 1.7.1: containers on an internal network reached no outside address (TCP, HTTP and ping) and got no DNS answers. apple/container #2062 reported outbound TCP getting through on internal networks.")
    }

    // MARK: Build options

    func testAdvancedBuildOptionsProduceTheExpectedArguments() {
        var options = BuildAdvancedOptions()
        options.buildArgs = [KeyValueEntry(key: "VERSION", value: "1.2"), KeyValueEntry(key: "API_TOKEN", value: "tok-123-abc")]
        options.targetStage = "runtime"
        options.noCache = true
        options.pullLatest = true
        options.labels = [KeyValueEntry(key: "org.opencontainers.image.title", value: "App")]
        options.secrets = [BuildSecretSpec(secretID: "npmrc", sourceType: .file, sourceValue: "/tmp/.npmrc"),
                           BuildSecretSpec(secretID: "tok", sourceType: .environmentVariable, sourceValue: "NPM_TOKEN")]
        options.forwardSSH = true
        options.outputSpec = "type=tar,dest=/tmp/out.tar"
        var req = ImageBuildRequest(contextDirectory: "/ctx", containerfilePath: "/ctx/Dockerfile", tags: ["app:1"], cpus: 2, memoryMB: 2048)
        options.apply(to: &req)
        XCTAssertEqual(req.buildCLIArguments(), [
            "build", "--progress", "plain", "-f", "/ctx/Dockerfile", "-t", "app:1",
            "--build-arg", "VERSION=1.2", "--build-arg", "API_TOKEN=tok-123-abc",
            "-l", "org.opencontainers.image.title=App",
            "--target", "runtime", "--cpus", "2", "--memory", "2048M",
            "--no-cache", "--pull", "--ssh", "default",
            "--secret", "id=npmrc,src=/tmp/.npmrc", "--secret", "id=tok,env=NPM_TOKEN",
            "-o", "type=tar,dest=/tmp/out.tar", "/ctx"
        ])
        let preview = SecretRedactor.formatCommandPreview(executable: "container", arguments: req.buildCLIArguments())
        XCTAssertFalse(preview.contains("tok-123-abc"), "sensitive build args are redacted")
        XCTAssertTrue(preview.contains("API_TOKEN=<REDACTED>"))
        XCTAssertTrue(preview.contains("VERSION=1.2"))
    }

    func testDefaultBuildOptionsChangeNothing() {
        var req = ImageBuildRequest(contextDirectory: "/ctx", containerfilePath: "/ctx/D", tags: ["a:1"])
        let before = req
        BuildAdvancedOptions().apply(to: &req)
        XCTAssertEqual(req, before)
    }

    func testStageNamesFeedTheTargetPicker() {
        let parsed = DockerfileParser.parse(content: "FROM node AS build\nRUN x\nFROM alpine AS runtime\nCOPY --from=build /a /b\n", sourceFileURL: nil)
        XCTAssertEqual(parsed.stages, ["build", "runtime"])
    }

    // MARK: Registry "Log In Again"

    func testKeychainRoundTripWithTheInMemoryStore() throws {
        let store = InMemoryCredentialStore()
        XCTAssertNil(try store.loadPassword(for: "ghcr.io", account: "octocat"))
        try store.savePassword("pat-123", for: "ghcr.io", account: "octocat")
        XCTAssertEqual(try store.loadPassword(for: "ghcr.io", account: "octocat"), "pat-123")
    }

    func testLogInAgainUsesTheSavedPasswordOrAsksForOne() async throws {
        let mock = MockContainerRuntimeService()
        let store = InMemoryCredentialStore()
        let preferences = AppPreferences()
        preferences.hasCompletedFirstLaunchSetup = true
        let appState = AppState(preferences: preferences, injectedService: mock, credentialStore: store)
        let registry = RegistryModel(hostname: "ghcr.io", username: "octocat", isAuthenticated: false, scheme: "https")

        let none = await appState.logInAgain(to: registry)
        XCTAssertEqual(none, .needsPassword)
        XCTAssertFalse(mock.recordedOperations.contains { $0.hasPrefix("loginRegistry") })

        try store.savePassword("pat-123", for: "ghcr.io", account: "octocat")
        let done = await appState.logInAgain(to: registry)
        XCTAssertEqual(done, .loggedIn)
        XCTAssertTrue(mock.recordedOperations.contains("loginRegistry:ghcr.io:octocat"))
        XCTAssertFalse(appState.activityEvents.contains { ($0.redactedCommand ?? "").contains("pat-123") })
    }

    // MARK: Builder start without invented resources

    func testBuilderStartArgumentsOnlyCarryReportedResources() {
        XCTAssertEqual(BuilderStart.cliArguments(cpus: nil, memoryMB: nil), ["builder", "start"])
        XCTAssertEqual(BuilderStart.cliArguments(cpus: 4, memoryMB: nil), ["builder", "start", "--cpus", "4"])
        XCTAssertEqual(BuilderStart.cliArguments(cpus: 4, memoryMB: 3072), ["builder", "start", "--cpus", "4", "--memory", "3072M"])
    }

    func testBuilderStatusKnowsWhetherResourcesWereReported() throws {
        XCTAssertFalse(BuilderStatusModel(isRunning: false).resourcesReported)
        let reported = try ContainerOutputParser.parseBuilderStatus(jsonString: Self.builderJSON)
        XCTAssertTrue(reported.resourcesReported)
        XCTAssertEqual(reported.cpus, 2)
    }

    func testStartFromCardPassesNoFlagsWhenNothingWasReported() async throws {
        let mock = MockContainerRuntimeService()
        let preferences = AppPreferences()
        preferences.hasCompletedFirstLaunchSetup = true
        let appState = AppState(preferences: preferences, injectedService: mock)
        appState.builderStatus = BuilderStatusModel(isRunning: false)
        await appState.startBuilderFromCard()
        XCTAssertTrue(mock.recordedOperations.contains("startBuilder:default"))
        appState.builderStatus = BuilderStatusModel(isRunning: false, cpus: 6, memoryBytes: 4_294_967_296, resourcesReported: true)
        await appState.startBuilderFromCard()
        XCTAssertTrue(mock.recordedOperations.contains("startBuilder:6cpus:4096MB"))
    }

    private static let builderJSON = #"[{"configuration":{"id":"buildkit","image":{"reference":"ghcr.io/apple/container-builder-shim/builder:0.13.2"},"labels":{"com.apple.container.plugin":"builder","com.apple.container.resource.role":"builder"},"resources":{"cpus":2,"memoryInBytes":2147483648}},"id":"buildkit","status":{"state":"stopped"}}]"#
}
