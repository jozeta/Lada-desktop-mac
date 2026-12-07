import Combine
import XCTest
@testable import Lada

/// Key/value pairs (`KeyValueEntry` equality includes its random id).
private func pairs(_ entries: [KeyValueEntry]) -> [String] { entries.map { "\($0.key)=\($0.value)" } }

final class ComposeDepthTests: XCTestCase {
    private func service(_ yaml: String, _ name: String = "app") -> ComposeServiceSpec? {
        ComposeParser.parse(yaml: yaml).services.first { $0.serviceName == name }
    }

    // MARK: entrypoint

    func testEntrypointStringIsSplitLikeAShell() throws {
        let svc = try XCTUnwrap(service("""
        services:
          app:
            image: alpine
            entrypoint: /bin/sh -c "echo hi && sleep 5"
        """))
        XCTAssertEqual(svc.entrypoint, ["/bin/sh", "-c", "echo hi && sleep 5"])
    }

    func testEntrypointFlowAndBlockLists() throws {
        let flow = try XCTUnwrap(service("""
        services:
          app:
            image: alpine
            entrypoint: ["tini", "--"]
        """))
        XCTAssertEqual(flow.entrypoint, ["tini", "--"])
        let block = try XCTUnwrap(service("""
        services:
          app:
            image: alpine
            entrypoint:
              - docker-entrypoint.sh
              - --verbose
        """))
        XCTAssertEqual(block.entrypoint, ["docker-entrypoint.sh", "--verbose"])
    }

    func testEntrypointBecomesFlagPlusLeadingArguments() {
        var svc = ComposeServiceSpec(serviceName: "app", containerName: "p-app", imageReference: "docker.io/library/alpine:latest")
        svc.entrypoint = ["tini", "--"]
        svc.commandOverride = "sleep 10"
        let req = ComposeParser.buildContainerRequest(for: svc, projectName: "p", networkName: "p_default", defaultCPUs: 2, defaultMemoryMB: 512)
        XCTAssertEqual(req.entrypointOverride, "tini")
        XCTAssertEqual(req.commandArguments, ["--", "sleep", "10"])
    }

    // MARK: user, working_dir, labels

    func testUserWorkingDirAndLabelsReachTheCreateRequest() throws {
        let svc = try XCTUnwrap(service("""
        services:
          app:
            image: alpine
            user: "1000:1000"
            working_dir: /srv
            labels:
              com.example.team: "core"
              tier: web
        """))
        XCTAssertEqual(svc.user, "1000:1000")
        XCTAssertEqual(svc.workingDirectory, "/srv")
        XCTAssertEqual(pairs(svc.labels), ["com.example.team=core", "tier=web"])
        let req = ComposeParser.buildContainerRequest(for: svc, projectName: "p", networkName: "p_default", defaultCPUs: 2, defaultMemoryMB: 512)
        XCTAssertEqual(req.userSpec, "1000:1000")
        XCTAssertEqual(req.workingDirectory, "/srv")
        XCTAssertTrue(pairs(req.labels).contains("tier=web"))
        XCTAssertTrue(pairs(req.labels).contains("com.lada.compose.project=p"))
    }

    func testLabelsListForm() throws {
        let svc = try XCTUnwrap(service("""
        services:
          app:
            image: alpine
            labels:
              - "com.example.a=1"
              - tier=db
        """))
        XCTAssertEqual(pairs(svc.labels), ["com.example.a=1", "tier=db"])
    }

    func testUserLabelsCannotOverrideLadaLabels() {
        var svc = ComposeServiceSpec(serviceName: "app", containerName: "p-app", imageReference: "alpine")
        svc.labels = [KeyValueEntry(key: "com.lada.compose.project", value: "other")]
        let req = ComposeParser.buildContainerRequest(for: svc, projectName: "p", networkName: "default", defaultCPUs: 1, defaultMemoryMB: 512)
        XCTAssertEqual(req.labels.filter { $0.key == "com.lada.compose.project" }.map(\.value), ["p"])
    }

    // MARK: env_file

    func testEnvFileStringAndListForms() throws {
        let single = try XCTUnwrap(service("""
        services:
          app:
            image: alpine
            env_file: .env
        """))
        XCTAssertEqual(single.envFiles, [ComposeEnvFileReference(path: ".env")])
        let list = try XCTUnwrap(service("""
        services:
          app:
            image: alpine
            env_file:
              - ./common.env
              - path: ./local.env
                required: false
        """))
        XCTAssertEqual(list.envFiles, [
            ComposeEnvFileReference(path: "./common.env"),
            ComposeEnvFileReference(path: "./local.env", required: false)
        ])
        let flow = try XCTUnwrap(service("""
        services:
          app:
            image: alpine
            env_file: [a.env, "b.env"]
        """))
        XCTAssertEqual(flow.envFiles.map(\.path), ["a.env", "b.env"])
    }

    func testEnvFileParsingHandlesCommentsExportAndQuotes() {
        let text = """
        # database settings
        export DB_HOST=db
        DB_USER = admin
        DB_PASSWORD="s3cr#t value"
        GREETING='hello $USER'
        PLAIN=value # trailing comment
        ESCAPED="line1\\nline2"

        EMPTY=
        NO_EQUALS_SIGN
        """
        let entries = ComposeEnvFile.parse(text)
        XCTAssertEqual(entries.map(\.key), ["DB_HOST", "DB_USER", "DB_PASSWORD", "GREETING", "PLAIN", "ESCAPED", "EMPTY"])
        let values = Dictionary(uniqueKeysWithValues: entries.map { ($0.key, $0.value) })
        XCTAssertEqual(values["DB_HOST"], "db")
        XCTAssertEqual(values["DB_USER"], "admin")
        XCTAssertEqual(values["DB_PASSWORD"], "s3cr#t value")
        XCTAssertEqual(values["GREETING"], "hello $USER")
        XCTAssertEqual(values["PLAIN"], "value")
        XCTAssertEqual(values["ESCAPED"], "line1\nline2")
        XCTAssertEqual(values["EMPTY"], "")
        XCTAssertTrue(entries.first { $0.key == "DB_PASSWORD" }?.isSecret ?? false)
    }

    func testRelativeEnvFileResolvesAgainstTheComposeFolderAndEnvironmentWins() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("compose-depth-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("config"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try "A=from-file\nB=from-file\n".write(to: dir.appendingPathComponent("config/app.env"), atomically: true, encoding: .utf8)
        var svc = ComposeServiceSpec(serviceName: "app", containerName: "p-app", imageReference: "alpine")
        svc.envFiles = [ComposeEnvFileReference(path: "./config/app.env")]
        svc.environment = [KeyValueEntry(key: "B", value: "from-compose")]

        let env = try ComposeEnvFile.environment(for: svc, composeDirectory: dir).get()
        let values = Dictionary(uniqueKeysWithValues: env.map { ($0.key, $0.value) })
        XCTAssertEqual(values, ["A": "from-file", "B": "from-compose"])
    }

    func testMissingEnvFileIsAPlainWordsProblem() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("compose-depth-\(UUID().uuidString)")
        var svc = ComposeServiceSpec(serviceName: "app", containerName: "p-app", imageReference: "alpine")
        svc.envFiles = [ComposeEnvFileReference(path: "missing.env")]
        guard case .failure(let problem) = ComposeEnvFile.environment(for: svc, composeDirectory: dir) else {
            return XCTFail("a missing env file must be a problem")
        }
        XCTAssertTrue(problem.message.contains("missing.env"), problem.message)
        XCTAssertTrue(problem.message.contains("app"), problem.message)

        // An optional file that is missing is skipped.
        svc.envFiles = [ComposeEnvFileReference(path: "missing.env", required: false)]
        XCTAssertEqual(try ComposeEnvFile.environment(for: svc, composeDirectory: dir).get(), [])
    }

    func testRelativeEnvFileWithoutASavedComposeFileIsAProblem() {
        var svc = ComposeServiceSpec(serviceName: "app", containerName: "p-app", imageReference: "alpine")
        svc.envFiles = [ComposeEnvFileReference(path: ".env")]
        guard case .failure(let problem) = ComposeEnvFile.environment(for: svc, composeDirectory: nil) else {
            return XCTFail("a relative env file needs a saved compose file")
        }
        XCTAssertTrue(problem.message.lowercased().contains("save"), problem.message)
    }

    // MARK: healthcheck

    func testHealthcheckCMDForm() throws {
        let svc = try XCTUnwrap(service("""
        services:
          app:
            image: postgres
            healthcheck:
              test: ["CMD", "pg_isready", "-U", "app"]
              interval: 5s
              timeout: 3s
              retries: 10
              start_period: 1m30s
        """))
        let hc = try XCTUnwrap(svc.healthcheck)
        XCTAssertEqual(hc.test, ["pg_isready", "-U", "app"])
        XCTAssertEqual(hc.intervalSeconds, 5)
        XCTAssertEqual(hc.timeoutSeconds, 3)
        XCTAssertEqual(hc.retries, 10)
        XCTAssertEqual(hc.startPeriodSeconds, 90)
    }

    func testHealthcheckCMDShellAndStringFormsRunThroughShInsideTheContainer() throws {
        let shell = try XCTUnwrap(service("""
        services:
          app:
            image: alpine
            healthcheck:
              test: ["CMD-SHELL", "curl -f http://localhost || exit 1"]
        """)?.healthcheck)
        XCTAssertEqual(shell.test, ["sh", "-c", "curl -f http://localhost || exit 1"])
        // Compose defaults when not given.
        XCTAssertEqual(shell.intervalSeconds, 30)
        XCTAssertEqual(shell.timeoutSeconds, 30)
        XCTAssertEqual(shell.retries, 3)
        XCTAssertEqual(shell.startPeriodSeconds, 0)

        let string = try XCTUnwrap(service("""
        services:
          app:
            image: alpine
            healthcheck:
              test: wget -q -O- http://localhost:8080/health
              interval: 500ms
        """)?.healthcheck)
        XCTAssertEqual(string.test, ["sh", "-c", "wget -q -O- http://localhost:8080/health"])
        XCTAssertEqual(string.intervalSeconds, 0.5)

        let block = try XCTUnwrap(service("""
        services:
          app:
            image: alpine
            healthcheck:
              test:
                - CMD
                - redis-cli
                - ping
        """)?.healthcheck)
        XCTAssertEqual(block.test, ["redis-cli", "ping"])
    }

    func testDisabledHealthcheckIsNil() throws {
        XCTAssertNil(service("""
        services:
          app:
            image: alpine
            healthcheck:
              disable: true
        """)?.healthcheck)
        XCTAssertNil(service("""
        services:
          app:
            image: alpine
            healthcheck:
              test: ["NONE"]
        """)?.healthcheck)
    }

    func testDurations() {
        XCTAssertEqual(ComposeDuration.seconds("10s"), 10)
        XCTAssertEqual(ComposeDuration.seconds("1m30s"), 90)
        XCTAssertEqual(ComposeDuration.seconds("1h"), 3600)
        XCTAssertEqual(ComposeDuration.seconds("250ms"), 0.25)
        XCTAssertEqual(ComposeDuration.seconds("45"), 45)
        XCTAssertNil(ComposeDuration.seconds("soon"))
    }

    // MARK: health wait

    private final class Clock: @unchecked Sendable {
        var elapsed: Double = 0
        var probes = 0
    }

    func testHealthWaitSucceedsOnALaterAttempt() async {
        let clock = Clock()
        let check = ComposeHealthcheck(test: ["true"], intervalSeconds: 2, retries: 3)
        let result = await ComposeHealthWaiter.wait(check: check, probe: {
            clock.probes += 1
            return clock.probes == 3
        }, sleep: { clock.elapsed += $0 })
        XCTAssertEqual(result, .healthy(attempts: 3))
        XCTAssertEqual(clock.elapsed, 6, "one interval before each attempt")
    }

    func testHealthWaitGivesUpAfterRetries() async {
        let clock = Clock()
        let check = ComposeHealthcheck(test: ["false"], intervalSeconds: 1, retries: 3)
        let result = await ComposeHealthWaiter.wait(check: check, probe: {
            clock.probes += 1
            return false
        }, sleep: { clock.elapsed += $0 })
        XCTAssertEqual(result, .unhealthy(attempts: 3))
    }

    func testFailuresDuringStartPeriodDoNotCount() async {
        let clock = Clock()
        let check = ComposeHealthcheck(test: ["false"], intervalSeconds: 10, retries: 2, startPeriodSeconds: 20)
        let result = await ComposeHealthWaiter.wait(check: check, probe: { false }, sleep: { clock.elapsed += $0 })
        // Attempts at 10 s and 20 s are in the grace period; 30 s and 40 s count.
        XCTAssertEqual(result, .unhealthy(attempts: 4))
    }

    // MARK: depends_on long form

    func testDependsOnLongFormWithConditions() throws {
        let svc = try XCTUnwrap(service("""
        services:
          db:
            image: postgres
          cache:
            image: redis
          app:
            image: alpine
            depends_on:
              db:
                condition: service_healthy
                restart: true
              cache:
                condition: service_started
        """))
        XCTAssertEqual(svc.dependsOn, ["db", "cache"])
        XCTAssertEqual(svc.dependsOnConditions["db"], .serviceHealthy)
        XCTAssertEqual(svc.condition(for: "cache"), .serviceStarted)
        XCTAssertEqual(svc.condition(for: "unknown"), .serviceStarted)
    }

    // MARK: build

    func testBuildServiceGetsTheProjectServiceTag() throws {
        let stack = ComposeParser.parse(yaml: """
        name: shop
        services:
          web:
            build: ./web
          api:
            build:
              context: ./api
              dockerfile: Dockerfile.dev
              args:
                VERSION: "2"
        """)
        let web = try XCTUnwrap(stack.services.first { $0.serviceName == "web" })
        XCTAssertEqual(web.imageReference, "shop-web:latest")
        XCTAssertEqual(web.buildContext, "./web")
        XCTAssertTrue(stack.warnings.isEmpty, "\(stack.warnings)")
        let api = try XCTUnwrap(stack.services.first { $0.serviceName == "api" })
        XCTAssertEqual(api.imageReference, "shop-api:latest")
        XCTAssertEqual(api.buildContext, "./api")
        XCTAssertEqual(api.dockerfile, "Dockerfile.dev")
        XCTAssertEqual(pairs(api.buildArgs), ["VERSION=2"])
    }

    func testBuildRequestResolvesContextAgainstTheComposeFolder() throws {
        var svc = ComposeServiceSpec(serviceName: "api", containerName: "shop-api", imageReference: "shop-api:latest", buildContext: "./api")
        svc.dockerfile = "Dockerfile.dev"
        let dir = URL(fileURLWithPath: "/Users/me/shop")
        let req = try ComposeParser.buildImageRequest(for: svc, composeDirectory: dir, cpus: 2, memoryMB: 2048).get()
        XCTAssertEqual(req.contextDirectory, "/Users/me/shop/api")
        XCTAssertEqual(req.containerfilePath, "/Users/me/shop/api/Dockerfile.dev")
        XCTAssertEqual(req.tags, ["shop-api:latest"])

        guard case .failure(let problem) = ComposeParser.buildImageRequest(for: svc, composeDirectory: nil, cpus: 2, memoryMB: 2048) else {
            return XCTFail("a relative build context needs a saved compose file")
        }
        XCTAssertTrue(problem.message.lowercased().contains("save"), problem.message)
    }

    func testBuildServiceRoundTripsThroughTheDocument() throws {
        let yaml = """
        name: shop
        services:
          api:
            build:
              context: ./api
              dockerfile: Dockerfile.dev
            entrypoint: ["tini", "--"]
            env_file:
              - ./api.env
            user: app
            labels:
              tier: api
            healthcheck:
              test: ["CMD-SHELL", "curl -f http://localhost"]
              interval: 5s
              retries: 4
            depends_on:
              db:
                condition: service_healthy
          db:
            image: postgres
        """
        let api = try XCTUnwrap(ComposeParser.parse(yaml: yaml).services.first { $0.serviceName == "api" })
        let rewritten = ComposeDocument.upsert(api, in: yaml)
        var again = try XCTUnwrap(ComposeParser.parse(yaml: rewritten).services.first { $0.serviceName == "api" })
        XCTAssertEqual(pairs(again.labels), pairs(api.labels))
        again.labels = api.labels
        XCTAssertEqual(again, api)
        XCTAssertFalse(rewritten.contains("image: shop-api:latest"), "the generated tag isn't written back")
    }

    func testRemovingAServiceDropsItsLongFormDependsOnEntry() throws {
        let yaml = """
        services:
          db:
            image: postgres
          cache:
            image: redis
          app:
            image: alpine
            depends_on:
              cache:
                condition: service_started
              db:
                condition: service_healthy
        """
        let removed = ComposeDocument.remove(service: "db", from: yaml)
        let app = try XCTUnwrap(ComposeParser.parse(yaml: removed).services.first { $0.serviceName == "app" })
        XCTAssertEqual(app.dependsOn, ["cache"])
        XCTAssertEqual(app.dependsOnConditions, [:], removed)
    }

    // MARK: network

    func testPerStackNetworkName() {
        let stack = ComposeParser.parse(yaml: "name: shop\nservices:\n  web:\n    image: nginx\n")
        XCTAssertEqual(stack.networkName, "shop_default")
    }

    func testStackNetworkChoice() {
        let stack = ComposeParser.parse(yaml: "name: shop\nservices:\n  web:\n    image: nginx\n")
        let modern = ComposeParser.stackNetwork(for: stack, networksSupported: true, runningMemberNetworks: [])
        XCTAssertEqual(modern.name, "shop_default")
        XCTAssertNil(modern.note)

        let old = ComposeParser.stackNetwork(for: stack, networksSupported: false, runningMemberNetworks: [])
        XCTAssertEqual(old.name, "default")
        XCTAssertNotNil(old.note)

        // Services already running on another network keep the stack together there.
        let existing = ComposeParser.stackNetwork(for: stack, networksSupported: true, runningMemberNetworks: ["default"])
        XCTAssertEqual(existing.name, "default")
        XCTAssertNotNil(existing.note)
    }

    // MARK: volumes

    func testNamedVolumeSizeOnlyWhenTheFileGivesOne() {
        let stack = ComposeParser.parse(yaml: """
        services:
          db:
            image: postgres
            volumes:
              - data:/var/lib/postgresql/data
              - logs:/logs
        volumes:
          data:
            driver_opts:
              size: 5G
          logs:
        """)
        XCTAssertEqual(stack.declaredVolumes, ["data", "logs"])
        XCTAssertEqual(stack.volumeSizes, ["data": "5G"])
        XCTAssertEqual(stack.volumeCreateRequest(for: "data").buildCLIArguments(), ["volume", "create", "-s", "5G", "data"])
        XCTAssertEqual(stack.volumeCreateRequest(for: "logs").buildCLIArguments(), ["volume", "create", "logs"])
    }

    // MARK: unsupported keys

    func testUnsupportedKeysAreCollected() {
        let yaml = """
        version: "3.9"
        name: shop
        x-common: &common
          restart: always
        services:
          web:
            image: nginx
            privileged: true
            restart: unless-stopped
            healthcheck:
              test: ["CMD", "true"]
          db:
            image: postgres
            secrets:
              - db_password
        secrets:
          db_password:
            file: ./pw.txt
        configs:
          app:
            file: ./app.conf
        """
        XCTAssertEqual(ComposeDocument.unsupportedKeys(in: yaml), [
            "services.web.privileged", "services.web.restart", "services.db.secrets", "secrets", "configs"
        ])
        XCTAssertEqual(ComposeParser.parse(yaml: yaml).unsupportedKeys, ComposeDocument.unsupportedKeys(in: yaml))
    }
}

@MainActor
final class StackDeployDepthTests: XCTestCase {
    private func makeState(_ mock: MockContainerRuntimeService) async -> AppState {
        let preferences = AppPreferences()
        preferences.hasCompletedFirstLaunchSetup = true
        let state = AppState(preferences: preferences, injectedService: mock)
        await state.refreshAll(isUserInitiated: false)
        return state
    }

    func testDeployBuildsFirstCreatesTheStackNetworkAndWaitsForHealth() async throws {
        let mock = MockContainerRuntimeService()
        let state = await makeState(mock)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("stack-deploy-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("compose.yaml")
        let work = StackWorkspace()
        work.healthSleep = { _ in }
        work.currentFileURL = file
        work.yamlText = """
        name: depthtest
        services:
          db:
            image: redis
            healthcheck:
              test: ["CMD", "redis-cli", "ping"]
              interval: 1s
          web:
            build: ./web
            depends_on:
              db:
                condition: service_healthy
        """
        await work.start(appState: state)
        let ops = mock.recordedOperations
        let build = try XCTUnwrap(ops.firstIndex(of: "buildImage:depthtest-web:latest"), "\(ops)")
        let net = try XCTUnwrap(ops.firstIndex(of: "createNetwork:depthtest_default"), "\(ops)")
        let db = try XCTUnwrap(ops.firstIndex(of: "createOrRunContainer:depthtest-db"), "\(work.consoleLines)")
        let probe = try XCTUnwrap(ops.firstIndex(of: "execCommand:depthtest-db:redis-cli ping"), "\(ops)")
        let web = try XCTUnwrap(ops.firstIndex(of: "createOrRunContainer:depthtest-web"), "\(ops)")
        XCTAssertLessThan(build, db)
        XCTAssertLessThan(net, db)
        XCTAssertLessThan(db, probe)
        XCTAssertLessThan(probe, web)
        XCTAssertEqual(state.containers.first { $0.id == "depthtest-web" }?.configuration.configuredNetworks.first, "depthtest_default")
        try? await state.deleteContainer(id: "depthtest-web", force: true)
        try? await state.deleteContainer(id: "depthtest-db", force: true)
    }

    func testAnUnhealthyDependencyKeepsItsDependentsStopped() async throws {
        let mock = MockContainerRuntimeService()
        mock.failingOperations = ["execCommand:depthsick-db:redis-cli ping"]
        let state = await makeState(mock)
        let work = StackWorkspace()
        work.healthSleep = { _ in }
        work.yamlText = """
        name: depthsick
        services:
          db:
            image: redis
            healthcheck:
              test: ["CMD", "redis-cli", "ping"]
              retries: 2
          web:
            image: nginx
            depends_on:
              db:
                condition: service_healthy
        """
        await work.start(appState: state)
        XCTAssertTrue(mock.recordedOperations.contains("createOrRunContainer:depthsick-db"))
        XCTAssertFalse(mock.recordedOperations.contains("createOrRunContainer:depthsick-web"))
        XCTAssertTrue(work.consoleLines.contains { $0.contains("✗") && $0.contains("did not become healthy") }, "\(work.consoleLines)")
        try? await state.deleteContainer(id: "depthsick-db", force: true)
    }

    func testStartMissingServicesSkipsRunningServicesBeforeWaitingOnTheirDependencies() async throws {
        let mock = MockContainerRuntimeService()
        let state = await makeState(mock)
        let work = StackWorkspace()
        work.healthSleep = { _ in }
        let yaml = """
        name: depthagain
        services:
          db:
            image: redis
            healthcheck:
              test: ["CMD", "redis-cli", "ping"]
              retries: 1
          web:
            image: nginx
            depends_on:
              db:
                condition: service_healthy
        """
        work.yamlText = yaml
        await work.start(appState: state)
        XCTAssertEqual(state.containers.filter { $0.id.hasPrefix("depthagain-") && $0.state == .running }.count, 2, "\(work.consoleLines)")
        // Both run now; a second start must not probe db for web's sake or mark web failed.
        mock.failingOperations = ["execCommand:depthagain-db:redis-cli ping"]
        work.yamlText = yaml   // a full start clears the workspace; reopen it as Start Missing Services would
        var seen: [String] = []
        let watcher = work.$consoleLines.sink { if !$0.isEmpty { seen = $0 } }   // the last lines before a full start clears them
        await work.start(appState: state)
        watcher.cancel()
        XCTAssertFalse(seen.contains { $0.contains("Waiting for") }, "\(seen)")
        XCTAssertFalse(seen.contains { $0.contains("✗") }, "\(seen)")
        XCTAssertTrue(seen.contains { $0.contains("'web'") && $0.contains("already running") }, "\(seen)")
        try? await state.deleteContainer(id: "depthagain-web", force: true)
        try? await state.deleteContainer(id: "depthagain-db", force: true)
    }

    func testVolumeCreateFailureIsShownAndStopsTheDeploy() async throws {
        let mock = MockContainerRuntimeService()
        mock.failingOperations = ["createVolume:depthvol"]
        let state = await makeState(mock)
        let work = StackWorkspace()
        work.yamlText = """
        name: depthfail
        services:
          db:
            image: postgres
            volumes:
              - depthvol:/data
        """
        await work.start(appState: state)
        XCTAssertTrue(work.consoleLines.contains { $0.contains("✗") && $0.contains("depthvol") }, "\(work.consoleLines)")
        XCTAssertFalse(mock.recordedOperations.contains("createOrRunContainer:depthfail-db"))
    }

    func testMissingEnvFileStopsTheDeployBeforeAnythingIsCreated() async throws {
        let mock = MockContainerRuntimeService()
        let state = await makeState(mock)
        let work = StackWorkspace()
        work.currentFileURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("nowhere-\(UUID().uuidString)/compose.yaml")
        work.yamlText = """
        name: depthenv
        services:
          app:
            image: alpine
            env_file: ./app.env
        """
        await work.start(appState: state)
        XCTAssertTrue(work.consoleLines.contains { $0.contains("app.env") }, "\(work.consoleLines)")
        XCTAssertFalse(mock.recordedOperations.contains { $0.hasPrefix("createOrRunContainer:depthenv") })
        XCTAssertFalse(mock.recordedOperations.contains { $0.hasPrefix("createNetwork:") })
    }
}

// MARK: - Review fixes (1.15.1)

final class ComposeDepthHardeningTests: XCTestCase {
    // Durations from an untrusted file never trap and never hang.

    func testOutOfRangeDurationsAreRejected() {
        XCTAssertNil(ComposeDuration.seconds("1000000000000000000000s"))
        XCTAssertNil(ComposeDuration.seconds("1e21"))
        XCTAssertNil(ComposeDuration.seconds("-5s"))
        XCTAssertNil(ComposeDuration.seconds("nan"))
        XCTAssertNil(ComposeDuration.seconds("25h"), "more than a day isn't a usable health timing")
        XCTAssertEqual(ComposeDuration.seconds("24h"), 86_400)
        XCTAssertEqual(ComposeDuration.seconds("0s"), 0)
    }

    func testFormatNeverTraps() {
        XCTAssertEqual(ComposeDuration.format(1e21), "86400s")
        XCTAssertEqual(ComposeDuration.format(.infinity), "86400s")
        XCTAssertEqual(ComposeDuration.format(-3), "0s")
        XCTAssertEqual(ComposeDuration.format(.nan), "0s")
        XCTAssertEqual(ComposeDuration.format(0.5), "500ms")
    }

    func testZeroAndHugeHealthTimingsFallBackToComposeDefaultsWithAProblem() throws {
        let stack = ComposeParser.parse(yaml: """
        services:
          app:
            image: alpine
            healthcheck:
              test: ["CMD", "true"]
              interval: 0s
              timeout: 1000000000000000000000s
              retries: 0
              start_period: -1s
        """)
        let hc = try XCTUnwrap(stack.services.first?.healthcheck)
        XCTAssertEqual(hc.intervalSeconds, 30)
        XCTAssertEqual(hc.timeoutSeconds, 30)
        XCTAssertEqual(hc.retries, 3)
        XCTAssertEqual(hc.startPeriodSeconds, 0)
        XCTAssertTrue(stack.warnings.contains { $0.contains("interval") && $0.contains("app") }, "\(stack.warnings)")
        XCTAssertTrue(stack.warnings.contains { $0.contains("timeout") }, "\(stack.warnings)")
        XCTAssertTrue(stack.warnings.contains { $0.contains("retries") }, "\(stack.warnings)")
        XCTAssertTrue(stack.warnings.contains { $0.contains("start_period") }, "\(stack.warnings)")
    }

    private final class Counter: @unchecked Sendable { var probes = 0; var slept = 0.0 }

    func testAZeroIntervalBuiltInCodeStillPausesAndEnds() async {
        let counter = Counter()
        let check = ComposeHealthcheck(test: ["false"], intervalSeconds: 0, timeoutSeconds: 0, retries: 3)
        let result = await ComposeHealthWaiter.wait(check: check, probe: {
            counter.probes += 1
            return false
        }, sleep: { counter.slept += $0 })
        XCTAssertEqual(result, .unhealthy(attempts: 3))
        XCTAssertEqual(counter.slept, 3, "at least one second between probes")
    }

    func testTheWholeWaitIsCapped() async {
        let counter = Counter()
        let check = ComposeHealthcheck(test: ["false"], intervalSeconds: 10, retries: 1_000, startPeriodSeconds: 86_400)
        let result = await ComposeHealthWaiter.wait(check: check, probe: { false }, sleep: { counter.slept += $0 })
        XCTAssertEqual(result, .unhealthy(attempts: Int(ComposeHealthWaiter.maximumWaitSeconds / 10)))
        XCTAssertLessThanOrEqual(counter.slept, ComposeHealthWaiter.maximumWaitSeconds)
    }

    func testACancelledWaitSaysSo() async {
        let check = ComposeHealthcheck(test: ["false"], intervalSeconds: 1, retries: 1_000)
        let task = Task {
            await ComposeHealthWaiter.wait(check: check, probe: { false }, sleep: { _ in try? await Task.sleep(for: .milliseconds(20)) })
        }
        try? await Task.sleep(for: .milliseconds(100))
        task.cancel()
        let result = await task.value
        XCTAssertEqual(result, .cancelled)
    }

    // Paths outside the compose file's folder.

    func testPathsOutsideTheComposeFolderAreListed() {
        let stack = ComposeParser.parse(yaml: """
        services:
          app:
            build:
              context: ./app
              dockerfile: ../../Dockerfile
            env_file:
              - ./ok.env
              - ~/.aws/credentials
              - ../shared.env
          tools:
            build: /opt/tools
            env_file: config/inner/../tools.env
          up:
            build: ..
        """)
        let dir = URL(fileURLWithPath: "/Users/me/shop")
        let outside = ComposeParser.pathsOutsideFolder(of: stack, composeDirectory: dir)
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        XCTAssertEqual(outside, [
            "app: Dockerfile /Users/me/Dockerfile",
            "app: env file \(home)/.aws/credentials",
            "app: env file /Users/me/shared.env",
            "tools: build context /opt/tools",
            "up: build context /Users/me"
        ])

        // Unsaved: relative paths are a separate problem; absolute ones are still listed.
        XCTAssertEqual(ComposeParser.pathsOutsideFolder(of: stack, composeDirectory: nil), [
            "app: env file \(home)/.aws/credentials",
            "tools: build context /opt/tools"
        ])
    }

    func testAPrefixSiblingFolderIsOutside() {
        let stack = ComposeParser.parse(yaml: "services:\n  app:\n    image: alpine\n    env_file: ../shop-secrets/x.env\n")
        XCTAssertEqual(ComposeParser.pathsOutsideFolder(of: stack, composeDirectory: URL(fileURLWithPath: "/Users/me/shop")),
                       ["app: env file /Users/me/shop-secrets/x.env"])
    }

    // Env file reads are bounded.

    func testEnvFileMustBeASmallRegularFile() throws {
        var svc = ComposeServiceSpec(serviceName: "app", containerName: "p-app", imageReference: "alpine")
        svc.envFiles = [ComposeEnvFileReference(path: "/dev/zero")]
        guard case .failure(let device) = ComposeEnvFile.environment(for: svc, composeDirectory: nil) else {
            return XCTFail("/dev/zero isn't an env file")
        }
        XCTAssertTrue(device.message.contains("regular file"), device.message)

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("envsize-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try Data(repeating: 0x41, count: ComposeEnvFile.maximumFileBytes + 1).write(to: dir.appendingPathComponent("big.env"))
        svc.envFiles = [ComposeEnvFileReference(path: "big.env")]
        guard case .failure(let big) = ComposeEnvFile.environment(for: svc, composeDirectory: dir) else {
            return XCTFail("an oversized env file is a problem")
        }
        XCTAssertTrue(big.message.contains("1 MB"), big.message)

        svc.envFiles = [ComposeEnvFileReference(path: ".")]
        guard case .failure(let folder) = ComposeEnvFile.environment(for: svc, composeDirectory: dir) else {
            return XCTFail("a folder isn't an env file")
        }
        XCTAssertTrue(folder.message.contains("regular file"), folder.message)
    }

    // Editing a service keeps what Låda doesn't model.

    private let richYAML = """
    name: shop
    services:
      api:
        image: shop/api:1
        restart: unless-stopped
        privileged: true
        secrets:
          - db_password
        deploy:
          resources:
            limits:
              memory: 512M
        build:
          context: ./api
          target: runtime
          cache_from:
            - shop/api:cache
        healthcheck:
          test: ["CMD", "true"]
          start_interval: 2s
        depends_on:
          db:
            condition: service_healthy
            restart: true
        networks:
          backend:
            ipv4_address: 10.0.0.5
            aliases:
              - api.internal
      db:
        image: postgres
        healthcheck:
          disable: true
    """

    func testUpsertKeepsUnmodelledKeys() throws {
        let stack = ComposeParser.parse(yaml: richYAML)
        var api = try XCTUnwrap(stack.services.first { $0.serviceName == "api" })
        api.imageReference = "shop/api:2"   // an edit in the form
        let rewritten = ComposeDocument.upsert(api, in: richYAML)
        for line in [
            "    restart: unless-stopped", "    privileged: true", "    secrets:", "      - db_password",
            "    deploy:", "          memory: 512M", "      target: runtime", "      cache_from:", "        - shop/api:cache",
            "      start_interval: 2s", "        restart: true", "        ipv4_address: 10.0.0.5", "    image: shop/api:2"
        ] {
            XCTAssertTrue(rewritten.contains(line + "\n") || rewritten.hasSuffix(line), "missing '\(line)' in:\n\(rewritten)")
        }
        let again = try XCTUnwrap(ComposeParser.parse(yaml: rewritten).services.first { $0.serviceName == "api" })
        XCTAssertEqual(again.unmodelledLines, api.unmodelledLines)
        XCTAssertEqual(again.dependsOnConditions, ["db": .serviceHealthy])
        XCTAssertEqual(again.healthcheck?.test, ["true"])
        XCTAssertEqual(again.networkAliases, ["api.internal"])
        XCTAssertEqual(Set(ComposeParser.parse(yaml: rewritten).unsupportedKeys), Set(stack.unsupportedKeys))
    }

    func testUpsertKeepsADisabledHealthcheck() throws {
        let db = try XCTUnwrap(ComposeParser.parse(yaml: richYAML).services.first { $0.serviceName == "db" })
        XCTAssertNil(db.healthcheck)
        let rewritten = ComposeDocument.upsert(db, in: richYAML)
        XCTAssertTrue(rewritten.contains("    healthcheck:\n      disable: true"), rewritten)
        // Writing twice gives the same file.
        let db2 = try XCTUnwrap(ComposeParser.parse(yaml: rewritten).services.first { $0.serviceName == "db" })
        XCTAssertEqual(ComposeDocument.upsert(db2, in: rewritten), rewritten)
    }
}

@MainActor
final class StackDeployHardeningTests: XCTestCase {
    private func makeState(_ mock: MockContainerRuntimeService) async -> AppState {
        let preferences = AppPreferences()
        preferences.hasCompletedFirstLaunchSetup = true
        let state = AppState(preferences: preferences, injectedService: mock)
        await state.refreshAll(isUserInitiated: false)
        return state
    }

    private func folderWithEnv() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("outside-\(UUID().uuidString)/stack")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try "A=1\n".write(to: dir.deletingLastPathComponent().appendingPathComponent("shared.env"), atomically: true, encoding: .utf8)
        return dir
    }

    func testOutsidePathsNeedAnExplicitAllow() async throws {
        let mock = MockContainerRuntimeService()
        let state = await makeState(mock)
        let dir = try folderWithEnv()
        defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }
        let work = StackWorkspace()
        work.currentFileURL = dir.appendingPathComponent("compose.yaml")
        work.yamlText = "name: outsidetest\nservices:\n  app:\n    image: alpine\n    env_file: ../shared.env\n"
        XCTAssertEqual(work.pathsOutsideFolder.count, 1)

        await work.start(appState: state)
        XCTAssertFalse(mock.recordedOperations.contains("createOrRunContainer:outsidetest-app"))
        XCTAssertTrue(work.consoleLines.contains { $0.contains("shared.env") }, "\(work.consoleLines)")

        await work.start(appState: state, allowingOutsidePaths: work.pathsOutsideFolder)
        XCTAssertTrue(mock.recordedOperations.contains("createOrRunContainer:outsidetest-app"), "\(work.consoleLines)")
        try? await state.deleteContainer(id: "outsidetest-app", force: true)
    }

    func testCancelStopsAHealthWait() async throws {
        let mock = MockContainerRuntimeService()
        mock.failingOperations = ["execCommand:canceltest-db:redis-cli ping"]
        let state = await makeState(mock)
        let work = StackWorkspace()
        work.healthSleep = { _ in try? await Task.sleep(for: .milliseconds(10)) }
        work.yamlText = """
        name: canceltest
        services:
          db:
            image: redis
            healthcheck:
              test: ["CMD", "redis-cli", "ping"]
              retries: 100
          web:
            image: nginx
            depends_on:
              db:
                condition: service_healthy
        """
        work.beginStart(appState: state)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(work.isDeploying)
        work.cancelStart()
        await work.deployTask?.value
        XCTAssertFalse(work.isDeploying)
        XCTAssertFalse(mock.recordedOperations.contains("createOrRunContainer:canceltest-web"))
        XCTAssertTrue(work.consoleLines.contains { $0.contains("Cancelled") }, "\(work.consoleLines)")
        try? await state.deleteContainer(id: "canceltest-db", force: true)
    }

    func testDeletingTheStackRemovesTheNetworkLadaCreated() async throws {
        let mock = MockContainerRuntimeService()
        let state = await makeState(mock)
        let work = StackWorkspace()
        work.yamlText = "name: nettest\nservices:\n  app:\n    image: alpine\n"
        await work.start(appState: state)
        XCTAssertTrue(mock.recordedOperations.contains("createNetwork:nettest_default"))
        work.yamlText = "name: nettest\nservices:\n  app:\n    image: alpine\n"
        await work.remove(appState: state)
        XCTAssertTrue(mock.recordedOperations.contains("deleteNetwork:nettest_default"), "\(mock.recordedOperations)")
    }
}

// MARK: - Review fixes (1.15.3)

final class ComposeDepthRound2Tests: XCTestCase {
    private let dir = URL(fileURLWithPath: "/Users/me/shop")

    func testBindMountsOutsideTheFolderNeedAllow() {
        let stack = ComposeParser.parse(yaml: """
        services:
          app:
            image: alpine
            volumes:
              - ./data:/data
              - ../secrets:/secrets:ro
              - /Library/Fonts:/host-fonts
              - ~/.ssh:/root/.ssh
              - named:/named
        """)
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        XCTAssertEqual(ComposeParser.pathsOutsideFolder(of: stack, composeDirectory: dir), [
            "app: bind mount /Users/me/secrets",
            "app: bind mount /Library/Fonts",
            "app: bind mount \(home)/.ssh"
        ])
        // Never saved: every absolute or ~ bind counts as outside.
        XCTAssertEqual(ComposeParser.pathsOutsideFolder(of: stack, composeDirectory: nil), [
            "app: bind mount /Library/Fonts",
            "app: bind mount \(home)/.ssh"
        ])
    }

    func testRelativeBindSourcesResolveAgainstTheComposeFolderOnDeploy() throws {
        let stack = ComposeParser.parse(yaml: "services:\n  app:\n    image: alpine\n    volumes:\n      - ./data:/data\n")
        let svc = try XCTUnwrap(stack.services.first)
        let resolved = ComposeParser.resolvingBindSources(of: svc, composeDirectory: dir)
        XCTAssertEqual(resolved.volumes.first?.source, "/Users/me/shop/data")
    }

    private let longForm = """
    services:
      app:
        image: nginx
        ports:
          - "8080:80"
          - target: 443
            published: 8443
            protocol: tcp
          - "3000-3005:3000-3005"
        volumes:
          - data:/data
          - type: bind
            source: ./site
            target: /usr/share/nginx/html
            read_only: true
          - /cache
    volumes:
      data:
    """

    func testLongFormPortsAndVolumesSurviveAnEdit() throws {
        let stack = ComposeParser.parse(yaml: longForm)
        var app = try XCTUnwrap(stack.services.first)
        XCTAssertEqual(app.publishedPorts.map(\.hostPort), [8080])
        XCTAssertEqual(app.volumes.map(\.destination), ["/data"])
        app.imageReference = "docker.io/library/nginx:1.31"
        let rewritten = ComposeDocument.upsert(app, in: longForm)
        for line in [
            "      - target: 443", "        published: 8443", "        protocol: tcp", "      - \"3000-3005:3000-3005\"",
            "      - type: bind", "        source: ./site", "        target: /usr/share/nginx/html", "        read_only: true",
            "      - /cache", "      - \"8080:80\"", "      - data:/data"
        ] {
            XCTAssertTrue(rewritten.contains(line + "\n") || rewritten.hasSuffix(line), "missing '\(line)' in:\n\(rewritten)")
        }
        let again = try XCTUnwrap(ComposeParser.parse(yaml: rewritten).services.first)
        XCTAssertEqual(again.unmodelledLines, app.unmodelledLines)
        XCTAssertEqual(again.publishedPorts.map(\.hostPort), [8080])
        XCTAssertEqual(ComposeDocument.upsert(again, in: rewritten), rewritten, "a second write changes nothing")
    }

    func testLongFormEntriesAreListedAsNotApplied() {
        let keys = ComposeParser.parse(yaml: longForm).unsupportedKeys
        XCTAssertTrue(keys.contains("services.app.ports (long syntax or ranges)"), "\(keys)")
        XCTAssertTrue(keys.contains("services.app.volumes (long syntax or anonymous)"), "\(keys)")
    }

    func testOptionalEnvFileThatIsNotUTF8IsSkippedWithANote() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("optenv-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        try Data([0x41, 0x3D, 0xFF, 0xFE, 0x0A]).write(to: tmp.appendingPathComponent("latin.env"))
        var svc = ComposeServiceSpec(serviceName: "app", containerName: "p-app", imageReference: "alpine")
        svc.envFiles = [ComposeEnvFileReference(path: "latin.env", required: false)]
        svc.environment = [KeyValueEntry(key: "B", value: "2")]
        var notes: [String] = []
        let env = try ComposeEnvFile.environment(for: svc, composeDirectory: tmp, notes: &notes).get()
        XCTAssertEqual(env.map(\.key), ["B"])
        XCTAssertEqual(notes.count, 1, "\(notes)")
        XCTAssertTrue(notes[0].contains("UTF-8") && notes[0].contains("skipped"), notes.first ?? "")

        svc.envFiles = [ComposeEnvFileReference(path: "latin.env", required: true)]
        var requiredNotes: [String] = []
        if case .success = ComposeEnvFile.environment(for: svc, composeDirectory: tmp, notes: &requiredNotes) {
            XCTFail("a required file that can't be read still stops the deploy")
        }
    }

    func testOptionalEnvFileThatIsNotUsableIsSkippedWithANote() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("optenv-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        try Data(repeating: 0x41, count: ComposeEnvFile.maximumFileBytes + 1).write(to: tmp.appendingPathComponent("big.env"))
        var svc = ComposeServiceSpec(serviceName: "app", containerName: "p-app", imageReference: "alpine")
        svc.envFiles = [
            ComposeEnvFileReference(path: "/dev/zero", required: false),
            ComposeEnvFileReference(path: "big.env", required: false)
        ]
        svc.environment = [KeyValueEntry(key: "A", value: "1")]
        var notes: [String] = []
        let env = try ComposeEnvFile.environment(for: svc, composeDirectory: tmp, notes: &notes).get()
        XCTAssertEqual(env.map(\.key), ["A"])
        XCTAssertEqual(notes.count, 2, "\(notes)")
        XCTAssertTrue(notes[0].contains("regular file") && notes[0].contains("skipped"), notes[0])
        XCTAssertTrue(notes[1].contains("1 MB") && notes[1].contains("skipped"), notes[1])
    }
}

@MainActor
final class StackDeployRound2Tests: XCTestCase {
    func testUnsavedStackWithAnAbsoluteBindNeedsAllow() async throws {
        let mock = MockContainerRuntimeService()
        let preferences = AppPreferences()
        preferences.hasCompletedFirstLaunchSetup = true
        let state = AppState(preferences: preferences, injectedService: mock)
        await state.refreshAll(isUserInitiated: false)
        let work = StackWorkspace()
        work.yamlText = "name: bindtest\nservices:\n  app:\n    image: alpine\n    volumes:\n      - /Library/Fonts:/host-fonts:ro\n"
        XCTAssertEqual(work.pathsOutsideFolder, ["app: bind mount /Library/Fonts"])
        await work.start(appState: state)
        XCTAssertFalse(mock.recordedOperations.contains("createOrRunContainer:bindtest-app"))
        XCTAssertTrue(work.consoleLines.contains { $0.contains("/Library/Fonts") }, "\(work.consoleLines)")
    }
}

// MARK: - Review fixes (1.16.1): mount option injection, bind TOCTOU, list indents

final class MountInjectionTests: XCTestCase {
    private let sshPath = "/Users/me/.ssh"

    func testMountFlagRefusesSeparatorsAndControlCharacters() {
        let bad: [MountAttachment] = [
            MountAttachment(kind: .volume, source: "data", destination: "/x,type=bind,source=/Users/me/.ssh", volumeName: "data"),
            MountAttachment(kind: .bind, source: "./d,source=/Users/me/.ssh", destination: "/x"),
            MountAttachment(kind: .bind, source: "/a=b", destination: "/x"),
            MountAttachment(kind: .bind, source: "/ok", destination: "/x\ny"),
            MountAttachment(kind: .volume, source: "v", destination: "/x", volumeName: "v,readonly=false"),
            MountAttachment(kind: .tmpfs, destination: "/t", options: ["size=1m,type=bind"])
        ]
        for mount in bad {
            XCTAssertNotNil(mount.validationProblem, "\(mount)")
            XCTAssertThrowsError(try mount.cliMountFlag, "\(mount)")
        }
        let good = MountAttachment(kind: .bind, source: "/Users/me/site", destination: "/srv", readOnly: true)
        XCTAssertNil(good.validationProblem)
        XCTAssertEqual(try good.cliMountFlag, "type=bind,source=/Users/me/site,target=/srv,readonly")
        XCTAssertNil(MountAttachment(kind: .tmpfs, destination: "/t", options: ["size=64m"]).validationProblem)
    }

    func testCreateValidationRefusesAnInjectedMount() async {
        // The container create wizard and both runtimes validate with this.
        let req = ContainerCreateRequest(
            name: "inject", imageReference: "alpine",
            mounts: [MountAttachment(kind: .bind, source: "./d,source=\(sshPath)", destination: "/x")]
        )
        let issues = ValidationUtils.validateContainerCreateRequest(req)
        XCTAssertTrue(issues.contains { $0.contains("mount") && $0.contains(",") }, "\(issues)")
        XCTAssertFalse(req.buildCLIArguments().contains { $0.contains(sshPath) }, "no injected flag even in previews")
        do {
            _ = try await MockContainerRuntimeService().createOrRunContainer(request: req)
            XCTFail("the runtime must refuse it")
        } catch {}
    }

    func testComposeVolumeEntriesWithSeparatorsAreRefusedInPlainWords() throws {
        let stack = ComposeParser.parse(yaml: """
        services:
          app:
            image: alpine
            volumes:
              - data:/x,type=bind,source=/Users/me/.ssh
              - ./d,source=/Users/me/.ssh:/x
              - ok:/ok
        """)
        let app = try XCTUnwrap(stack.services.first)
        XCTAssertEqual(app.volumes.map(\.destination), ["/ok"], "only the clean entry is applied")
        XCTAssertEqual(stack.warnings.filter { $0.contains("can't be used") }.count, 2, "\(stack.warnings)")
        XCTAssertFalse(stack.declaredVolumes.contains("data"))
        XCTAssertEqual(ComposeParser.mountProblems(in: app), [])
        var edited = app
        edited.volumes.append(MountAttachment(kind: .bind, source: "./d,source=\(sshPath)", destination: "/x"))
        XCTAssertEqual(ComposeParser.mountProblems(in: edited).count, 1, "the form editor shows this as its problem")
    }
}

final class BindTOCTOUTests: XCTestCase {
    func testABindThatTurnsIntoALinkOutsideIsRefusedBeforeTheRun() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("toctou-\(UUID().uuidString)")
            .resolvingSymlinksInPath()
        let stackDir = root.appendingPathComponent("stack")
        let outsideDir = root.appendingPathComponent("outside")
        try FileManager.default.createDirectory(at: stackDir.appendingPathComponent("data"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outsideDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        var svc = ComposeServiceSpec(serviceName: "app", containerName: "p-app", imageReference: "alpine")
        svc.volumes = [MountAttachment(kind: .bind, source: "./data", destination: "/data")]
        let resolved = ComposeParser.resolvingBindSources(of: svc, composeDirectory: stackDir)
        XCTAssertEqual(resolved.volumes.first?.source, stackDir.appendingPathComponent("data").path)
        XCTAssertNil(ComposeParser.verifyBindMounts(of: resolved, composeDirectory: stackDir, allowed: []))

        // Swap the checked folder for a link that leads out of the stack.
        try FileManager.default.removeItem(at: stackDir.appendingPathComponent("data"))
        try FileManager.default.createSymbolicLink(at: stackDir.appendingPathComponent("data"), withDestinationURL: outsideDir)
        let problem = try XCTUnwrap(ComposeParser.verifyBindMounts(of: resolved, composeDirectory: stackDir, allowed: []))
        XCTAssertTrue(problem.message.contains("changed"), problem.message)
    }

    func testAnOutsideBindIsOnlyRunWhenAllowed() throws {
        var svc = ComposeServiceSpec(serviceName: "app", containerName: "p-app", imageReference: "alpine")
        svc.volumes = [MountAttachment(kind: .bind, source: "/Library/Fonts", destination: "/f")]
        let dir = URL(fileURLWithPath: "/Users/me/shop")
        XCTAssertNotNil(ComposeParser.verifyBindMounts(of: svc, composeDirectory: dir, allowed: []))
        XCTAssertNil(ComposeParser.verifyBindMounts(of: svc, composeDirectory: dir, allowed: ["app: bind mount /Library/Fonts"]))
    }
}

final class ListIndentTests: XCTestCase {
    func testShortItemsFollowTheFilesListIndent() throws {
        let yaml = """
        services:
          app:
            image: nginx
            ports:
            - "8080:80"
            - target: 443
              published: 8443
            volumes:
            - data:/data
            - type: tmpfs
              target: /tmp
        volumes:
          data:
        """
        var app = try XCTUnwrap(ComposeParser.parse(yaml: yaml).services.first)
        app.imageReference = "docker.io/library/nginx:1.31"
        let rewritten = ComposeDocument.upsert(app, in: yaml)
        XCTAssertTrue(rewritten.contains("    ports:\n    - \"8080:80\"\n    - target: 443\n      published: 8443"), rewritten)
        XCTAssertTrue(rewritten.contains("    volumes:\n    - data:/data\n    - type: tmpfs"), rewritten)
        let again = try XCTUnwrap(ComposeParser.parse(yaml: rewritten).services.first)
        XCTAssertEqual(again.publishedPorts.map(\.hostPort), [8080])
        XCTAssertEqual(again.unmodelledLines, app.unmodelledLines)
        XCTAssertEqual(ComposeDocument.upsert(again, in: rewritten), rewritten)
    }
}
