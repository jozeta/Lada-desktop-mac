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
