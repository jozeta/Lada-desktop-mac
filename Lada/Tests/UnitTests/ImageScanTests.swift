import XCTest
@testable import Lada

final class TrivyReportTests: XCTestCase {
    private let sample = """
    {"SchemaVersion":2,"ArtifactName":"/scan/image.tar","Results":[
      {"Target":"alpine (alpine 3.19)","Class":"os-pkgs","Type":"alpine","Vulnerabilities":[
        {"VulnerabilityID":"CVE-2024-0001","PkgName":"openssl","InstalledVersion":"3.1.0","FixedVersion":"3.1.1","Severity":"HIGH","Title":"openssl: overflow"},
        {"VulnerabilityID":"CVE-2024-0002","PkgName":"busybox","InstalledVersion":"1.36","Severity":"LOW","Title":"busybox: minor"},
        {"VulnerabilityID":"CVE-2024-0003","PkgName":"zlib","InstalledVersion":"1.2","FixedVersion":"1.3","Severity":"CRITICAL"}]},
      {"Target":"app/package-lock.json","Class":"lang-pkgs","Type":"npm","Vulnerabilities":[
        {"VulnerabilityID":"CVE-2024-0004","PkgName":"lodash","InstalledVersion":"4.0","FixedVersion":"4.17","Severity":"MEDIUM","Title":"lodash: pollution"},
        {"VulnerabilityID":"GHSA-x","PkgName":"left-pad","InstalledVersion":"1.0","Severity":"SURPRISE"}]}
    ]}
    """

    func testCountsAndFindings() throws {
        let report = try TrivyReport.parse(json: sample)
        XCTAssertEqual(report.findings.count, 5)
        XCTAssertEqual(report.count(for: .critical), 1)
        XCTAssertEqual(report.count(for: .high), 1)
        XCTAssertEqual(report.count(for: .medium), 1)
        XCTAssertEqual(report.count(for: .low), 1)
        XCTAssertEqual(report.count(for: .unknown), 1, "an unrecognised severity counts as Unknown")
        // Worst first.
        XCTAssertEqual(report.findings.first?.vulnerabilityID, "CVE-2024-0003")
        let high = try XCTUnwrap(report.findings.first { $0.vulnerabilityID == "CVE-2024-0001" })
        XCTAssertEqual(high.packageName, "openssl")
        XCTAssertEqual(high.installedVersion, "3.1.0")
        XCTAssertEqual(high.fixedVersion, "3.1.1")
        XCTAssertEqual(high.title, "openssl: overflow")
        XCTAssertEqual(high.target, "alpine (alpine 3.19)")
        let unfixed = try XCTUnwrap(report.findings.first { $0.vulnerabilityID == "CVE-2024-0002" })
        XCTAssertNil(unfixed.fixedVersion)
    }

    func testNullAndMissingVulnerabilitiesAreZeroFindings() throws {
        let json = #"{"Results":[{"Target":"a","Vulnerabilities":null},{"Target":"b"},{"Target":"c","Vulnerabilities":[]}]}"#
        let report = try TrivyReport.parse(json: json)
        XCTAssertEqual(report.findings.count, 0)
        XCTAssertEqual(TrivySeverity.allCases.map { report.count(for: $0) }, [0, 0, 0, 0, 0])
    }

    func testMissingResultsIsZeroFindingsAndGarbageThrows() throws {
        XCTAssertEqual(try TrivyReport.parse(json: #"{"SchemaVersion":2}"#).findings.count, 0)
        XCTAssertEqual(try TrivyReport.parse(json: #"{"Results":null}"#).findings.count, 0)
        XCTAssertThrowsError(try TrivyReport.parse(json: "not json"))
        XCTAssertThrowsError(try TrivyReport.parse(json: ""))
    }

    func testFilterBySeverityAndText() throws {
        let report = try TrivyReport.parse(json: sample)
        XCTAssertEqual(report.filtered(severities: [.high, .critical], text: "").count, 2)
        XCTAssertEqual(report.filtered(severities: Set(TrivySeverity.allCases), text: "LODASH").map(\.vulnerabilityID), ["CVE-2024-0004"])
        XCTAssertEqual(report.filtered(severities: Set(TrivySeverity.allCases), text: "cve-2024-0002").count, 1)
        XCTAssertEqual(report.filtered(severities: [], text: "").count, 0)
    }
}

final class ImageScanCommandTests: XCTestCase {
    func testDefaults() {
        XCTAssertEqual(ImageScanCommands.defaultScanner, "docker.io/aquasec/trivy:latest")
        XCTAssertEqual(ImageScanCommands.cacheVolume, "lada-trivy-cache")
    }

    func testSaveArguments() {
        XCTAssertEqual(ImageScanCommands.saveArguments(reference: "docker.io/library/alpine:3.19", tarPath: "/tmp/x/image.tar"),
                       ["image", "save", "--output", "/tmp/x/image.tar", "docker.io/library/alpine:3.19"])
    }

    func testScanArguments() {
        let args = ImageScanCommands.scanArguments(containerName: "lada-scan-abc", scanDirectory: "/tmp/x", scanner: "docker.io/aquasec/trivy:latest", offline: false)
        XCTAssertEqual(args, [
            "run", "--rm", "--name", "lada-scan-abc", "--label", "com.lada.role=scanner",
            "-v", "/tmp/x:/scan:ro", "-v", "lada-trivy-cache:/root/.cache/trivy",
            "docker.io/aquasec/trivy:latest", "image", "--input", "/scan/image.tar", "--format", "json", "--quiet",
            "--skip-version-check", "--disable-telemetry"
        ])
        XCTAssertFalse(args.contains("-i"), "no -i on a run without a terminal")
    }

    func testOfflineAddsSkipDBUpdate() {
        let args = ImageScanCommands.scanArguments(containerName: "n", scanDirectory: "/tmp/x", scanner: "s:1", offline: true)
        XCTAssertEqual(Array(args.suffix(5)), ["--quiet", "--skip-version-check", "--disable-telemetry", "--skip-db-update", "--skip-java-db-update"])
        XCTAssertFalse(ImageScanCommands.scanArguments(containerName: "n", scanDirectory: "/tmp/x", scanner: "s:1", offline: false).contains("--skip-java-db-update"))
    }

    func testDatabaseUpdateArguments() {
        let args = ImageScanCommands.updateDatabaseArguments(containerName: "n", scanner: "s:1")
        XCTAssertEqual(args, [
            "run", "--rm", "--name", "n", "--label", "com.lada.role=scanner",
            "-v", "lada-trivy-cache:/root/.cache/trivy", "s:1", "image", "--download-db-only", "--quiet",
            "--skip-version-check", "--disable-telemetry"
        ])
    }

    func testValidatesScannerReferenceAndScanPath() {
        XCTAssertNil(ImageScanCommands.validate(scanner: "docker.io/aquasec/trivy:latest"))
        XCTAssertNotNil(ImageScanCommands.validate(scanner: ""))
        XCTAssertNotNil(ImageScanCommands.validate(scanner: "trivy --privileged"))
        XCTAssertNotNil(ImageScanCommands.validate(scanner: "-v/:/host"))
        XCTAssertTrue(ImageScanCommands.isSafeMountPath("/var/folders/ab/T/lada-scan-1"))
        XCTAssertFalse(ImageScanCommands.isSafeMountPath("/tmp/a:b"))
    }
}

/// Runs the live flow against a fake runner: no real container is started.
private final class ScanFakeRunner: CommandExecuting, @unchecked Sendable {
    private let lock = NSLock()
    private(set) var invocations: [[String]] = []
    /// What the temp folder looked like when `image save` ran.
    private(set) var savedDirPermissions: Int?
    private(set) var savedDir: String?
    var runStdout = #"{"Results":[]}"#
    var runExit: Int32 = 0
    var hangOnRun = false

    func execute(executablePath: String, arguments: [String], environment: [String: String]?, stdinData: Data?, timeoutSeconds: TimeInterval?) async throws -> CommandExecutionResult {
        lock.withLock { invocations.append(arguments) }
        var out = "[]"
        var status: Int32 = 0
        if arguments.first == "image", arguments.dropFirst().first == "save", let i = arguments.firstIndex(of: "--output") {
            let tar = arguments[i + 1]
            let dir = (tar as NSString).deletingLastPathComponent
            let attrs = try? FileManager.default.attributesOfItem(atPath: dir)
            lock.withLock {
                savedDir = dir
                savedDirPermissions = (attrs?[.posixPermissions] as? NSNumber)?.intValue
            }
            FileManager.default.createFile(atPath: tar, contents: Data("tar".utf8))
        } else if arguments.first == "run" {
            if hangOnRun { try await Task.sleep(for: .seconds(30)) }
            out = runStdout
            status = runExit
        }
        return CommandExecutionResult(executablePath: executablePath, redactedCommand: "", exitStatus: status, stdout: out, stderr: status == 0 ? "" : "boom", durationMs: 1)
    }

    func stream(executablePath: String, arguments: [String], environment: [String: String]?, onStdoutLine: @escaping @Sendable (String) -> Void, onStderrLine: @escaping @Sendable (String) -> Void) async throws -> CommandExecutionResult {
        try await execute(executablePath: executablePath, arguments: arguments, environment: environment, stdinData: nil, timeoutSeconds: nil)
    }

    var all: [[String]] { lock.withLock { invocations } }
}

final class ImageScanFlowTests: XCTestCase {
    private func makeClient(_ runner: ScanFakeRunner) -> ContainerCLIClient {
        let client = ContainerCLIClient(discoveryService: RuntimeDiscoveryService(runner: runner), runner: runner, credentialStore: InMemoryCredentialStore())
        client.setCustomExecutablePath("/bin/sh")
        return client
    }

    func testSaveThenRunThenTempFolderIsGone() async throws {
        let runner = ScanFakeRunner()
        let phases = PhaseBox()
        let json = try await makeClient(runner).scanImage(reference: "docker.io/library/alpine:3.19", scanner: "docker.io/aquasec/trivy:latest", offline: true) { phases.add($0) }
        XCTAssertEqual(json, #"{"Results":[]}"#)
        let calls = runner.all.filter { $0.first == "image" || $0.first == "run" }
        XCTAssertEqual(calls.count, 2)
        XCTAssertEqual(calls[0].prefix(3), ["image", "save", "--output"])
        XCTAssertEqual(calls[1].first, "run")
        XCTAssertTrue(calls[1].contains("--rm"))
        XCTAssertTrue(calls[1].contains("com.lada.role=scanner"))
        XCTAssertTrue(calls[1].contains("--skip-db-update"))
        let dir = try XCTUnwrap(runner.savedDir)
        XCTAssertTrue(calls[1].contains("\(dir):/scan:ro"))
        XCTAssertEqual(runner.savedDirPermissions, 0o700)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir), "the tarball folder is removed after the scan")
        XCTAssertEqual(phases.values, [.saving, .scanning])
    }

    func testTempFolderRemovedWhenScannerFails() async throws {
        let runner = ScanFakeRunner()
        runner.runExit = 1
        do {
            _ = try await makeClient(runner).scanImage(reference: "alpine:3", scanner: "docker.io/aquasec/trivy:latest", offline: false)
            XCTFail("expected a failure")
        } catch {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: try XCTUnwrap(runner.savedDir)))
    }

    func testInvalidScannerReferenceRunsNothing() async {
        let runner = ScanFakeRunner()
        do {
            _ = try await makeClient(runner).scanImage(reference: "alpine:3", scanner: "x --privileged", offline: false)
            XCTFail("expected a failure")
        } catch {}
        XCTAssertTrue(runner.all.isEmpty)
    }

    func testCancellationStopsTheScannerContainerAndCleansUp() async throws {
        let runner = ScanFakeRunner()
        runner.hangOnRun = true
        let client = makeClient(runner)
        let task = Task { try await client.scanImage(reference: "alpine:3", scanner: "docker.io/aquasec/trivy:latest", offline: false) }
        for _ in 0..<100 where !runner.all.contains(where: { $0.first == "run" }) { try await Task.sleep(for: .milliseconds(20)) }
        task.cancel()
        _ = await task.result
        let run = try XCTUnwrap(runner.all.first { $0.first == "run" })
        let name = try XCTUnwrap(run.firstIndex(of: "--name").map { run[$0 + 1] })
        XCTAssertTrue(name.hasPrefix("lada-scan-"))
        for _ in 0..<100 where !runner.all.contains(where: { $0.first == "stop" }) { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(runner.all.contains { $0.first == "stop" && $0.last == name })
        XCTAssertFalse(FileManager.default.fileExists(atPath: try XCTUnwrap(runner.savedDir)))
    }

    func testTimeoutOrFailureOfTheScannerStopsItByName() async throws {
        let runner = ScanFakeRunner()
        runner.runExit = 1
        _ = try? await makeClient(runner).scanImage(reference: "alpine:3", scanner: "docker.io/aquasec/trivy:latest", offline: false)
        let run = try XCTUnwrap(runner.all.first { $0.first == "run" })
        let name = try XCTUnwrap(run.firstIndex(of: "--name").map { run[$0 + 1] })
        XCTAssertTrue(runner.all.contains { $0.first == "stop" && $0.last == name })
    }

    func testUpdateDatabaseRunsDownloadDBOnly() async throws {
        let runner = ScanFakeRunner()
        _ = try await makeClient(runner).updateScannerDatabase(scanner: "docker.io/aquasec/trivy:latest")
        let run = try XCTUnwrap(runner.all.first { $0.first == "run" })
        XCTAssertTrue(run.contains("--download-db-only"))
        XCTAssertTrue(run.contains("--rm"))
    }

    func testMockReturnsParsableFixtureAndRecords() async throws {
        let mock = MockContainerRuntimeService()
        let json = try await mock.scanImage(reference: "alpine:3", scanner: "docker.io/aquasec/trivy:latest", offline: false)
        XCTAssertGreaterThan(try TrivyReport.parse(json: json).findings.count, 0)
        XCTAssertTrue(mock.recordedOperations.contains { $0.hasPrefix("scanImage:alpine:3") })
    }
}

private final class PhaseBox: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [ImageScanPhase] = []
    func add(_ p: ImageScanPhase) { lock.withLock { items.append(p) } }
    var values: [ImageScanPhase] { lock.withLock { items } }
}

final class ScannerReclaimProtectionTests: XCTestCase {
    func testScannerCacheVolumeAndScannerImageAreNeverListed() {
        let plan = ReclaimPlan.make(
            containers: [],
            images: [ImageModel(fullReference: "docker.io/aquasec/trivy:latest", digest: "sha256:aaa"),
                      ImageModel(fullReference: "docker.io/library/redis:7", digest: "sha256:bbb")],
            volumes: [VolumeModel(id: ImageScanCommands.cacheVolume), VolumeModel(id: "scratch")],
            networks: [], includeAllUnusedImages: true,
            protectedImageReferences: ["docker.io/aquasec/trivy:latest"],
            protectedVolumeNames: [ImageScanCommands.cacheVolume])
        XCTAssertEqual(plan.images.map(\.fullReference), ["docker.io/library/redis:7"])
        XCTAssertEqual(plan.volumes.map(\.name), ["scratch"])
    }
}
