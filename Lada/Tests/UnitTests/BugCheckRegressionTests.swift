import XCTest
@testable import Lada

/// Regression tests for the December 2026 bug check (see CHANGELOG 1.8.4).
final class StackStartOrderTests: XCTestCase {
    private func member(_ service: String, image: String, project: String = "shop", dependsOn: String? = nil) -> ContainerModel {
        var config = ContainerConfigurationModel()
        config.labels = ["com.lada.compose.project": project, "com.lada.compose.service": service]
        if let dependsOn { config.labels[StackStartOrder.dependsOnLabel] = dependsOn }
        return ContainerModel(id: "\(project)-\(service)", imageReference: image, state: .stopped, configuration: config)
    }

    /// Containers started by this version carry their `depends_on`, which decides the order.
    func testDependsOnLabelOrdersTheStart() {
        let api = member("api", image: "example/api:1", dependsOn: "cache,db")
        let cache = member("cache", image: "redis:8", dependsOn: "db")
        let db = member("db", image: "postgres:17")
        let web = member("web", image: "nginx:1", dependsOn: "api")
        let order = StackStartOrder.order([api, cache, db, web]).map(\.id)
        XCTAssertEqual(order, ["shop-db", "shop-cache", "shop-api", "shop-web"])
    }

    /// Older stack containers have no label: databases and caches go first, then the rest, each in
    /// list order.
    func testWithoutLabelsDataServicesStartFirst() {
        let app = member("app", image: "docker.io/library/wordpress:6")
        let db = member("db", image: "docker.io/library/mysql:8.4")
        let other = ContainerModel(id: "solo", imageReference: "alpine", state: .stopped)
        let order = StackStartOrder.order([app, other, db]).map(\.id)
        XCTAssertEqual(order, ["solo", "shop-db", "shop-app"])
    }

    func testCyclesAndUnknownDependenciesDontDropContainers() {
        let a = member("a", image: "x/a", dependsOn: "b")
        let b = member("b", image: "x/b", dependsOn: "a,ghost")
        XCTAssertEqual(Set(StackStartOrder.order([a, b]).map(\.id)), ["shop-a", "shop-b"])
    }

    func testComposeRequestCarriesDependsOnLabel() {
        let yaml = "services:\n  db:\n    image: postgres:17\n  web:\n    image: nginx:1\n    depends_on:\n      - db\n"
        let web = ComposeParser.parse(yaml: yaml).services.first { $0.serviceName == "web" }!
        let req = ComposeParser.buildContainerRequest(for: web, projectName: "p", networkName: "default", defaultCPUs: 1, defaultMemoryMB: 512)
        XCTAssertEqual(req.labels.first { $0.key == StackStartOrder.dependsOnLabel }?.value, "db")
    }
}

final class ImageReferenceMatchTests: XCTestCase {
    func testNormalisation() {
        XCTAssertEqual(ImageReferenceMatch.normalized("nginx"), "docker.io/library/nginx:latest")
        XCTAssertEqual(ImageReferenceMatch.normalized("postgres:17"), "docker.io/library/postgres:17")
        XCTAssertEqual(ImageReferenceMatch.normalized("bitnami/redis:7"), "docker.io/bitnami/redis:7")
        XCTAssertEqual(ImageReferenceMatch.normalized("ghcr.io/apple/x"), "ghcr.io/apple/x:latest")
        XCTAssertEqual(ImageReferenceMatch.normalized("localhost:5000/app"), "localhost:5000/app:latest")
        XCTAssertEqual(ImageReferenceMatch.normalized("docker.io/library/nginx:1.27-alpine"), "docker.io/library/nginx:1.27-alpine")
    }

    /// Other tags of the same repository used to count as "in use".
    func testOnlyTheSameReferenceOrDigestMatches() {
        let used = ContainerModel(id: "pg", imageReference: "postgres:18", state: .running)
        XCTAssertTrue(ImageReferenceMatch.isUsed(imageReference: "docker.io/library/postgres:18", digest: "", by: used))
        XCTAssertFalse(ImageReferenceMatch.isUsed(imageReference: "docker.io/library/postgres:17", digest: "", by: used))
        XCTAssertFalse(ImageReferenceMatch.isUsed(imageReference: "docker.io/library/postgres-exporter:1", digest: "", by: used))
        let byDigest = ContainerModel(id: "d", imageReference: "something:else", imageDigest: "sha256:abc", state: .stopped)
        XCTAssertTrue(ImageReferenceMatch.isUsed(imageReference: "docker.io/library/x:1", digest: "sha256:abc", by: byDigest))
    }
}

@MainActor
final class StackActionReliabilityTests: XCTestCase {
    private func makeState() async -> (AppState, MockContainerRuntimeService) {
        let preferences = AppPreferences()
        preferences.hasCompletedFirstLaunchSetup = true
        let mock = MockContainerRuntimeService()
        let appState = AppState(preferences: preferences, injectedService: mock)
        await appState.refreshAll(isUserInitiated: false)
        return (appState, mock)
    }

    /// Starting several containers used to clear the first one's error when the next started.
    func testBulkStartKeepsEarlierFailures() async throws {
        let (appState, mock) = await makeState()
        let ids = appState.containers.map(\.id)
        try XCTSkipIf(ids.count < 2)
        await appState.stopContainers(ids: ids)
        mock.failingOperations = ["startContainer:\(ids[0])"]
        await appState.startContainers(ids: ids)
        let error = try XCTUnwrap(appState.activeError, "the failed start is still reported")
        XCTAssertTrue(error.explanation.contains(ids[0]))
        XCTAssertEqual(appState.containers.first { $0.id == ids[1] }?.state, .running, "the others still start")
    }

    /// Stopping a stack used to give up at the first container that failed to stop.
    func testStackStopCarriesOnAfterAFailure() async throws {
        let (appState, mock) = await makeState()
        let ids = appState.containers.map(\.id)
        try XCTSkipIf(ids.count < 2)
        await appState.startContainers(ids: ids)
        mock.failingOperations = ["stopContainer:\(ids[0])"]
        let group = ContainerStackGroup(name: "s", members: appState.containers)
        await StackGroupSummaryView.stopAll(group, appState: appState)
        XCTAssertNotNil(appState.activeError)
        XCTAssertTrue(appState.containers.filter { $0.id != ids[0] }.allSatisfy { $0.state != .running })
    }

    /// Chart history of a deleted container used to stay until quit.
    func testTelemetryOfDeletedContainersIsDropped() async throws {
        let (appState, _) = await makeState()
        let ids = appState.containers.map(\.id)
        await appState.startContainers(ids: ids)
        try await Task.sleep(for: .milliseconds(50))
        await appState.refreshAll(isUserInitiated: false)
        // A container's own history (machines report stats under their container ID too).
        let tracked = try XCTUnwrap(appState.containers.map(\.id).first { appState.containerTelemetryHistory[$0] != nil })
        await appState.deleteContainers(ids: [tracked])
        XCTAssertNil(appState.containerTelemetryHistory[tracked])
        XCTAssertNil(appState.containerStats[tracked])
    }
}

final class RunnerAndLoginTests: XCTestCase {
    /// Large output must come back complete and in order (the last chunk used to race the final read).
    func testLargeOutputIsCompleteAndOrdered() async throws {
        let expected = (1...200_000).map(String.init).joined(separator: "\n") + "\n"
        for _ in 0..<5 {
            let res = try await CommandRunner().execute(executablePath: "/usr/bin/seq", arguments: ["1", "200000"])
            XCTAssertEqual(res.stdout.count, expected.count)
            XCTAssertTrue(res.stdout == expected, "output arrived out of order or incomplete")
        }
    }

    private final class FailingStore: CredentialStore, @unchecked Sendable {
        struct Denied: Error {}
        func savePassword(_ password: String, for server: String, account: String) throws { throw Denied() }
        func loadPassword(for server: String, account: String) throws -> String? { nil }
        func deletePassword(for server: String, account: String) throws {}
    }

    /// A failed Keychain save after a good login used to vanish silently.
    func testKeychainSaveFailureIsReported() async throws {
        let spy = SpyCommandRunner()
        let client = ContainerCLIClient(discoveryService: RuntimeDiscoveryService(runner: spy), runner: spy, credentialStore: FailingStore())
        client.setCustomExecutablePath("/bin/sh")
        let note = try await client.loginRegistry(server: "ghcr.io", username: "dev", password: "not-a-real-token", scheme: "https") // secret-scan:allow
        XCTAssertNotNil(note)
        XCTAssertTrue(note?.contains("Keychain") == true)
    }
}
