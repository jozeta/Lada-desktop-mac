import Foundation

/// Live implementation of `ContainerRuntimeService` backed by Apple's `container` CLI.
public final class ContainerCLIClient: ContainerRuntimeService, @unchecked Sendable {
    private let discoveryService: RuntimeDiscoveryService
    private let runner: CommandExecuting
    private let credentialStore: CredentialStore
    private let lock = NSLock()
    private var cachedExecutablePath: String?
    private var restartFlagAdvertised = false

    public init(
        discoveryService: RuntimeDiscoveryService = RuntimeDiscoveryService(),
        runner: CommandExecuting = CommandRunner.shared,
        credentialStore: CredentialStore = KeychainCredentialStore()
    ) {
        self.discoveryService = discoveryService
        self.runner = runner
        self.credentialStore = credentialStore
    }

    public func setCustomExecutablePath(_ path: String?) {
        lock.lock()
        cachedExecutablePath = path?.trimmingCharacters(in: .whitespacesAndNewlines)
        lock.unlock()
    }

    private func resolveExecutable() async throws -> String {
        let custom: String? = {
            lock.lock()
            defer { lock.unlock() }
            return cachedExecutablePath
        }()
        let installation = await discoveryService.discoverRuntime(customExecutablePath: custom)
        guard let exec = installation.executablePath else {
            throw LadaError(
                category: .missingPrerequisites,
                explanation: "Apple's `container` CLI is not installed on this Mac.",
                suggestedRemediation: "Open Setup or Settings → Runtime to download and install the official signed `container` package.",
                isRetryable: true,
                documentationURL: RuntimeHealthService.officialReleasesURL
            )
        }
        return exec
    }

    private func runCLI(
        _ arguments: [String],
        stdinData: Data? = nil,
        environment: [String: String]? = nil,
        timeoutSeconds: TimeInterval = 45
    ) async throws -> CommandExecutionResult {
        let exec = try await resolveExecutable()
        let result = try await runner.execute(
            executablePath: exec,
            arguments: arguments,
            environment: environment,
            stdinData: stdinData,
            timeoutSeconds: timeoutSeconds
        )
        guard result.isSuccess else {
            throw LadaError.classifyCLIError(
                command: arguments,
                exitStatus: result.exitStatus,
                stderr: result.stderr,
                stdout: result.stdout
            )
        }
        return result
    }

    // MARK: - Discovery & System

    public func detectHostEnvironment() -> HostEnvironmentInfo {
        discoveryService.detectHostEnvironment()
    }

    public func discoverRuntime(customExecutablePath: String? = nil) async throws -> RuntimeInstallation {
        if let customExecutablePath {
            setCustomExecutablePath(customExecutablePath)
        }
        let custom: String? = {
            lock.lock()
            defer { lock.unlock() }
            return cachedExecutablePath
        }()
        return await discoveryService.discoverRuntime(customExecutablePath: custom)
    }

    public func getCapabilities(installation: RuntimeInstallation, host: HostEnvironmentInfo) -> RuntimeCapabilities {
        RuntimeCapabilities(detectedVersion: installation.cliVersion, hostEnvironment: host)
    }

    public func getSystemStatus() async throws -> RuntimeSystemStatus {
        let installation = try await discoverRuntime()
        guard let exec = installation.executablePath else {
            return RuntimeSystemStatus(
                state: .missingCLI,
                statusMessage: "Apple `container` CLI not installed"
            )
        }

        let result = try await runner.execute(
            executablePath: exec,
            arguments: ["system", "status", "--format", "json"],
            environment: nil,
            stdinData: nil,
            timeoutSeconds: 12
        )

        if let parsed = try? ContainerOutputParser.parseSystemStatus(jsonString: result.stdout) {
            return parsed
        }

        let combined = (result.stderr + "\n" + result.stdout).lowercased()
        if combined.contains("unregistered") {
            return RuntimeSystemStatus(
                state: .unregistered,
                statusMessage: "API server is not registered with launchd"
            )
        }
        return RuntimeSystemStatus(
            state: result.isSuccess ? .running : .stopped,
            statusMessage: result.stderr.isEmpty ? result.stdout : result.stderr
        )
    }

    public func getSystemVersions() async throws -> [RuntimeComponentVersion] {
        let res = try await runCLI(["system", "version", "--format", "json"], timeoutSeconds: 10)
        return try ContainerOutputParser.parseSystemVersions(jsonString: res.stdout)
    }

    public func getSystemDiskUsage() async throws -> DiskUsageSummary {
        let res = try await runCLI(["system", "df", "--format", "json"], timeoutSeconds: 20)
        return try ContainerOutputParser.parseDiskUsage(jsonString: res.stdout)
    }

    public func getSystemProperties() async throws -> SystemProperties {
        let res = try await runCLI(["system", "property", "list", "--format", "json"], timeoutSeconds: 10)
        return try ContainerOutputParser.parseSystemProperties(jsonString: res.stdout)
    }

    public func startSystemService(enableKernelInstall: Bool = true) async throws {
        var args = ["system", "start"]
        args.append(enableKernelInstall ? "--enable-kernel-install" : "--disable-kernel-install")
        _ = try await runCLI(args, timeoutSeconds: 180)
    }

    public func stopSystemService() async throws {
        _ = try await runCLI(["system", "stop"], timeoutSeconds: 30)
    }

    public func installRecommendedKernel() async throws {
        _ = try await runCLI(["system", "kernel", "set", "--recommended"], timeoutSeconds: 300)
    }

    public func fetchSystemLogs(lastPeriod: String = "15m") async throws -> String {
        let res = try await runCLI(["system", "logs", "--last", lastPeriod], timeoutSeconds: 20)
        return res.stdout
    }

    public func listDNSDomains() async throws -> [String] {
        let res = try await runCLI(["system", "dns", "list", "--format", "json"], timeoutSeconds: 10)
        guard let data = res.stdout.data(using: .utf8),
              let arr = try? JSONSerialization.jsonObject(with: data) as? [String] else {
            return []
        }
        return arr
    }

    public func detectRestartFlagSupport() async -> Bool {
        let help = (try? await runCLI(["run", "--help"], timeoutSeconds: 10)).map { $0.stdout + "\n" + $0.stderr } ?? ""
        let advertised = RuntimeCapabilities.runHelpAdvertisesRestart(help)
        lock.withLock { restartFlagAdvertised = advertised }
        return advertised
    }

    // MARK: - Containers

    public func listRuntimeManagedContainers() async throws -> [ContainerModel] {
        let res = try await runCLI(["list", "--format", "json", "--all"], timeoutSeconds: 15)
        return try ContainerOutputParser.parseContainers(jsonString: res.stdout).filter(\.isRuntimeManaged)
    }

    public func listContainers(includeStopped: Bool = true) async throws -> [ContainerModel] {
        var args = ["list", "--format", "json"]
        if includeStopped {
            args.append("--all")
        }
        let res = try await runCLI(args, timeoutSeconds: 15)
        // The BuildKit builder VM is listed like any container since 1.6 (builder plugin); it is
        // managed in the Builds section, so keep it out of the user's container list.
        return try ContainerOutputParser.parseContainers(jsonString: res.stdout).filter { !$0.isRuntimeManaged }
    }

    public func inspectContainer(id: String) async throws -> ContainerModel {
        let res = try await runCLI(["inspect", id], timeoutSeconds: 15)
        let parsed = try ContainerOutputParser.parseContainers(jsonString: res.stdout)
        guard let first = parsed.first else {
            throw LadaError(
                category: .containerLifecycleFailure,
                explanation: "Container '\(id)' not found.",
                suggestedRemediation: "Refresh the container list and verify that the container still exists.",
                isRetryable: false
            )
        }
        return first
    }

    public func getContainerStats(ids: [String] = []) async throws -> [ContainerStatsModel] {
        var args = ["stats", "--format", "json", "--no-stream"]
        args.append(contentsOf: ids)
        let res = try await runCLI(args, timeoutSeconds: 12)
        return try ContainerOutputParser.parseContainerStats(jsonString: res.stdout)
    }

    public func createOrRunContainer(request: ContainerCreateRequest) async throws -> String {
        let validationErrors = ValidationUtils.validateContainerCreateRequest(
            request, runtimeSupportsRestartFlag: lock.withLock { restartFlagAdvertised })
        if let firstIssue = validationErrors.first {
            throw LadaError(
                category: .invalidConfiguration,
                explanation: firstIssue,
                suggestedRemediation: "Resolve all validation errors in the Create Container form before proceeding.",
                isRetryable: false
            )
        }
        let args = request.buildCLIArguments()
        let secrets = request.secretEnvironment()
        let res = try await runCLI(args, environment: secrets.isEmpty ? nil : secrets, timeoutSeconds: 180)
        let id = res.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return id.isEmpty ? request.name : id
    }

    public func startContainer(id: String) async throws {
        _ = try await runCLI(["start", id], timeoutSeconds: 30)
    }

    public func stopContainer(id: String, timeoutSeconds: Int = 5) async throws {
        _ = try await runCLI(["stop", "--time", "\(timeoutSeconds)", id], timeoutSeconds: TimeInterval(timeoutSeconds + 15))
    }

    public func restartContainer(id: String) async throws {
        // Documented sequence: stop then start
        _ = try await runCLI(["stop", id], timeoutSeconds: 30)
        _ = try await runCLI(["start", id], timeoutSeconds: 30)
    }

    public func killContainer(id: String, signal: String = "KILL") async throws {
        _ = try await runCLI(["kill", "--signal", signal, id], timeoutSeconds: 15)
    }

    public func commitContainer(id: String, reference: String) async throws {
        if let problem = ValidationUtils.validateImageReference(reference) {
            throw LadaError(category: .invalidConfiguration, explanation: problem,
                            suggestedRemediation: "Change the image name and try again.", isRetryable: false)
        }
        let target = reference.trimmingCharacters(in: .whitespacesAndNewlines)
        _ = try await runCLI(ContainerCommit.cliArguments(id: id, reference: target), timeoutSeconds: 180)
    }

    public func inspectRaw(kind: InspectKind, id: String) async throws -> String {
        let res = try await runCLI(kind.cliArguments(id: id), timeoutSeconds: 15)
        return ContainerOutputParser.prettyPrintedJSON(res.stdout)
    }

    public func deleteContainer(id: String, force: Bool = false) async throws {
        var args = ["delete"]
        if force { args.append("--force") }
        args.append(id)
        _ = try await runCLI(args, timeoutSeconds: 30)
    }

    public func copyFromContainer(id: String, containerPath: String, toHostPath hostPath: String) async throws {
        let args = try ContainerCopyArguments.copyFromContainer(containerID: id, containerPath: containerPath, hostPath: hostPath)
        _ = try await runCLI(args, timeoutSeconds: 600)
    }

    public func copyToContainer(id: String, fromHostPath hostPath: String, containerPath: String) async throws {
        let args = try ContainerCopyArguments.copyToContainer(hostPath: hostPath, containerID: id, containerPath: containerPath)
        _ = try await runCLI(args, timeoutSeconds: 600)
    }

    public func cleanContainer(id: String) async throws {
        _ = try await runCLI(["clean", id], timeoutSeconds: 30)
    }

    public func pruneContainers() async throws -> String {
        let res = try await runCLI(["prune"], timeoutSeconds: 60)
        return res.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func exportContainer(id: String, outputPath: String) async throws {
        _ = try await runCLI(["export", "--output", outputPath, id], timeoutSeconds: 180)
    }

    public func fetchContainerLogs(id: String, bootLogs: Bool = false, tailLines: Int? = 500) async throws -> String {
        var args = ["logs"]
        if bootLogs {
            args.append("--boot")
        }
        if let tailLines {
            args.append(contentsOf: ["-n", "\(tailLines)"])
        }
        args.append(id)
        let res = try await runCLI(args, timeoutSeconds: 20)
        return res.stdout.isEmpty ? res.stderr : res.stdout
    }

    public func execCommand(
        containerID: String,
        command: [String],
        user: String? = nil,
        workdir: String? = nil,
        env: [String] = []
    ) async throws -> CommandExecutionResult {
        var args = ["exec"]
        if let user, !user.isEmpty {
            args.append(contentsOf: ["--user", user])
        }
        if let workdir, !workdir.isEmpty {
            args.append(contentsOf: ["--workdir", workdir])
        }
        for e in env where !e.isEmpty {
            args.append(contentsOf: ["--env", e])
        }
        args.append(containerID)
        args.append(contentsOf: command)
        let exec = try await resolveExecutable()
        return try await runner.execute(
            executablePath: exec,
            arguments: args,
            environment: nil,
            stdinData: nil,
            timeoutSeconds: 60
        )
    }

    // MARK: - Images

    public func listImages() async throws -> [ImageModel] {
        let res = try await runCLI(["image", "list", "--format", "json"], timeoutSeconds: 20)
        return try ContainerOutputParser.parseImages(jsonString: res.stdout)
    }

    public func inspectImage(reference: String) async throws -> ImageModel {
        let res = try await runCLI(["image", "inspect", reference], timeoutSeconds: 15)
        let parsed = try ContainerOutputParser.parseImages(jsonString: res.stdout)
        guard let first = parsed.first else {
            throw LadaError(
                category: .missingImage,
                explanation: "Image '\(reference)' not found.",
                suggestedRemediation: "Refresh the image list or pull the image from its registry.",
                isRetryable: false
            )
        }
        return first
    }

    public func pullImage(
        request: ImagePullRequest,
        onProgressLine: @escaping @Sendable (String) -> Void
    ) async throws {
        let exec = try await resolveExecutable()
        let args = request.buildCLIArguments()
        let res = try await runner.stream(
            executablePath: exec,
            arguments: args,
            environment: nil,
            onStdoutLine: onProgressLine,
            onStderrLine: onProgressLine
        )
        guard res.isSuccess else {
            throw LadaError.classifyCLIError(command: args, exitStatus: res.exitStatus, stderr: res.stderr, stdout: res.stdout)
        }
    }

    public func tagImage(source: String, target: String) async throws {
        _ = try await runCLI(["image", "tag", source, target], timeoutSeconds: 15)
    }

    public func pushImage(
        reference: String,
        platform: String? = nil,
        scheme: String = "https",
        onProgressLine: @escaping @Sendable (String) -> Void
    ) async throws {
        let exec = try await resolveExecutable()
        var args = ["image", "push", "--progress", "plain"]
        if scheme != "https" && !scheme.isEmpty {
            args.append(contentsOf: ["--scheme", scheme])
        }
        if let platform, !platform.isEmpty {
            args.append(contentsOf: ["--platform", platform])
        }
        args.append(reference)
        let res = try await runner.stream(
            executablePath: exec,
            arguments: args,
            environment: nil,
            onStdoutLine: onProgressLine,
            onStderrLine: onProgressLine
        )
        guard res.isSuccess else {
            throw LadaError.classifyCLIError(command: args, exitStatus: res.exitStatus, stderr: res.stderr, stdout: res.stdout)
        }
    }

    public func deleteImage(reference: String, force: Bool = false) async throws {
        var args = ["image", "delete"]
        if force { args.append("--force") }
        args.append(reference)
        _ = try await runCLI(args, timeoutSeconds: 30)
    }

    public func pruneImages(allUnused: Bool = false) async throws -> String {
        var args = ["image", "prune"]
        if allUnused { args.append("--all") }
        let res = try await runCLI(args, timeoutSeconds: 60)
        return res.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func saveImage(reference: String, outputPath: String, platform: String? = nil) async throws {
        var args = ["image", "save", "--output", outputPath]
        if let platform, !platform.isEmpty {
            args.append(contentsOf: ["--platform", platform])
        }
        args.append(reference)
        _ = try await runCLI(args, timeoutSeconds: 180)
    }

    public func loadImage(inputPath: String, force: Bool = false) async throws {
        var args = ["image", "load", "--input", inputPath]
        if force { args.append("--force") }
        _ = try await runCLI(args, timeoutSeconds: 180)
    }

    public func scanImage(reference: String, scanner: String, offline: Bool, onPhase: @escaping @Sendable (ImageScanPhase) -> Void) async throws -> String {
        if let problem = ValidationUtils.validateImageReference(reference) { throw Self.scanError(problem) }
        if let problem = ImageScanCommands.validate(scanner: scanner) { throw Self.scanError(problem) }
        let scannerRef = scanner.trimmingCharacters(in: .whitespacesAndNewlines)
        let directory = try ImageScanCommands.makeScanDirectory()
        // Removed on success, failure and cancel alike.
        defer { try? FileManager.default.removeItem(at: directory) }
        guard ImageScanCommands.isSafeMountPath(directory.path) else {
            throw Self.scanError("The temporary folder for the scan has a colon in its path, which a volume mount can't carry.")
        }

        onPhase(.saving)
        _ = try await runCLI(
            ImageScanCommands.saveArguments(reference: reference, tarPath: directory.appendingPathComponent("image.tar").path),
            timeoutSeconds: 900
        )
        try Task.checkCancellation()

        onPhase(.scanning)
        let name = ImageScanCommands.containerName()
        let args = ImageScanCommands.scanArguments(containerName: name, scanDirectory: directory.path, scanner: scannerRef, offline: offline)
        let res = try await runScanner(args, containerName: name)
        let out = res.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !out.isEmpty else { throw Self.scanError("The scanner finished without a report.") }
        return out
    }

    public func updateScannerDatabase(scanner: String) async throws -> String {
        if let problem = ImageScanCommands.validate(scanner: scanner) { throw Self.scanError(problem) }
        let name = ImageScanCommands.containerName()
        let args = ImageScanCommands.updateDatabaseArguments(containerName: name, scanner: scanner.trimmingCharacters(in: .whitespacesAndNewlines))
        _ = try await runScanner(args, containerName: name)
        return "Vulnerability database updated."
    }

    /// Runs the throwaway scanner container; cancelling the task stops it by name.
    private func runScanner(_ args: [String], containerName: String) async throws -> CommandExecutionResult {
        try await withTaskCancellationHandler {
            do {
                return try await runCLI(args, timeoutSeconds: 900)
            } catch {
                // A timeout ends the client process, not the container: stop it by name too.
                if !(error is CancellationError) { try? await stopContainer(id: containerName, timeoutSeconds: 5) }
                throw error
            }
        } onCancel: {
            // `--rm` removes the container once it stops.
            Task { try? await self.stopContainer(id: containerName, timeoutSeconds: 5) }
        }
    }

    private static func scanError(_ message: String) -> LadaError {
        LadaError(category: .internalError, explanation: message,
                  suggestedRemediation: "Check the scanner image under Settings → Advanced → Vulnerability scanning.", isRetryable: false)
    }

    // MARK: - Builds & Builder

    public func getBuilderStatus() async throws -> BuilderStatusModel {
        let exec = try await resolveExecutable()
        let res = try await runner.execute(
            executablePath: exec,
            arguments: ["builder", "status", "--format", "json"],
            environment: nil,
            stdinData: nil,
            timeoutSeconds: 15
        )
        if res.isSuccess {
            return (try? ContainerOutputParser.parseBuilderStatus(jsonString: res.stdout)) ?? BuilderStatusModel(isRunning: false)
        }
        return BuilderStatusModel(isRunning: false)
    }

    public func startBuilder(cpus: Int? = nil, memoryMB: Int? = nil) async throws {
        _ = try await runCLI(BuilderStart.cliArguments(cpus: cpus, memoryMB: memoryMB), timeoutSeconds: 120)
    }

    public func stopBuilder() async throws {
        _ = try await runCLI(["builder", "stop"], timeoutSeconds: 30)
    }

    public func deleteBuilder(force: Bool = false) async throws {
        var args = ["builder", "delete"]
        if force { args.append("--force") }
        _ = try await runCLI(args, timeoutSeconds: 30)
    }

    public func buildImage(
        request: ImageBuildRequest,
        onProgressLine: @escaping @Sendable (String) -> Void
    ) async throws -> CommandExecutionResult {
        let exec = try await resolveExecutable()
        let args = request.buildCLIArguments()
        let res = try await runner.stream(
            executablePath: exec,
            arguments: args,
            environment: nil,
            onStdoutLine: onProgressLine,
            onStderrLine: onProgressLine
        )
        guard res.isSuccess else {
            throw LadaError.classifyCLIError(command: args, exitStatus: res.exitStatus, stderr: res.stderr, stdout: res.stdout)
        }
        return res
    }

    // MARK: - Networks

    public func listNetworks() async throws -> [NetworkModel] {
        let res = try await runCLI(["network", "list", "--format", "json"], timeoutSeconds: 15)
        return try ContainerOutputParser.parseNetworks(jsonString: res.stdout)
    }

    public func inspectNetwork(name: String) async throws -> NetworkModel {
        let res = try await runCLI(["network", "inspect", name], timeoutSeconds: 15)
        let parsed = try ContainerOutputParser.parseNetworks(jsonString: res.stdout)
        guard let first = parsed.first else {
            throw LadaError(
                category: .invalidConfiguration,
                explanation: "Network '\(name)' not found.",
                suggestedRemediation: "Refresh the network list.",
                isRetryable: false
            )
        }
        return first
    }

    public func createNetwork(request: NetworkCreateRequest) async throws {
        guard ValidationUtils.isValidNetworkName(request.name) else {
            throw LadaError(
                category: .invalidConfiguration,
                explanation: "Invalid network name '\(request.name)'. Use lowercase alphanumeric characters, '.', '_', or '-'.",
                suggestedRemediation: "Update the network name and try again.",
                isRetryable: false
            )
        }
        let v4 = request.ipv4Subnet.trimmingCharacters(in: .whitespaces)
        if !v4.isEmpty && !ValidationUtils.isValidIPv4CIDR(v4) {
            throw LadaError(
                category: .invalidConfiguration,
                explanation: "Invalid IPv4 subnet CIDR '\(v4)'. Expected format such as `192.168.100.0/24`.",
                suggestedRemediation: "Enter a valid IPv4 CIDR or leave empty for automatic allocation.",
                isRetryable: false
            )
        }
        let v6 = request.ipv6Subnet.trimmingCharacters(in: .whitespaces)
        if !v6.isEmpty && !ValidationUtils.isValidIPv6CIDR(v6) {
            throw LadaError(
                category: .invalidConfiguration,
                explanation: "Invalid IPv6 subnet CIDR '\(v6)'. Expected format such as `fd00:1234::/64`.",
                suggestedRemediation: "Enter a valid IPv6 CIDR or leave empty for automatic allocation.",
                isRetryable: false
            )
        }
        _ = try await runCLI(request.buildCLIArguments(), timeoutSeconds: 20)
    }

    public func deleteNetwork(name: String) async throws {
        _ = try await runCLI(["network", "delete", name], timeoutSeconds: 20)
    }

    public func pruneNetworks() async throws -> String {
        let res = try await runCLI(["network", "prune"], timeoutSeconds: 30)
        return res.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Volumes

    public func listVolumes() async throws -> [VolumeModel] {
        let res = try await runCLI(["volume", "list", "--format", "json"], timeoutSeconds: 15)
        return try ContainerOutputParser.parseVolumes(jsonString: res.stdout)
    }

    public func inspectVolume(name: String) async throws -> VolumeModel {
        let res = try await runCLI(["volume", "inspect", name], timeoutSeconds: 15)
        let parsed = try ContainerOutputParser.parseVolumes(jsonString: res.stdout)
        guard let first = parsed.first else {
            throw LadaError(
                category: .invalidConfiguration,
                explanation: "Volume '\(name)' not found.",
                suggestedRemediation: "Refresh the volume list.",
                isRetryable: false
            )
        }
        return first
    }

    public func createVolume(request: VolumeCreateRequest) async throws {
        guard ValidationUtils.isValidVolumeName(request.name) else {
            throw LadaError(
                category: .invalidConfiguration,
                explanation: "Invalid volume name '\(request.name)'. Volume names must start with an alphanumeric character and contain only letters, digits, '_', '.', or '-'.",
                suggestedRemediation: "Update the volume name and try again.",
                isRetryable: false
            )
        }
        _ = try await runCLI(request.buildCLIArguments(), timeoutSeconds: 30)
    }

    public func deleteVolume(name: String) async throws {
        _ = try await runCLI(["volume", "delete", name], timeoutSeconds: 20)
    }

    public func pruneVolumes() async throws -> String {
        let res = try await runCLI(["volume", "prune"], timeoutSeconds: 60)
        return res.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Container Machines

    /// `machine list` omits the image, home mount, user and underlying container; `machine
    /// inspect` (one ID per call) has them, so each machine is inspected and the list entry is
    /// the fallback.
    public func listMachines() async throws -> [MachineModel] {
        let res = try await runCLI(["machine", "list", "--format", "json"], timeoutSeconds: 15)
        let listed = try ContainerOutputParser.parseMachines(jsonString: res.stdout)
        return await withTaskGroup(of: (Int, MachineModel?).self) { group in
            for (index, machine) in listed.enumerated() where ValidationUtils.isValidMachineName(machine.id) {
                group.addTask { [self] in (index, try? await self.inspectMachine(id: machine.id)) }
            }
            var merged = listed
            for await (index, inspected) in group {
                if let inspected {
                    // `default` is only reported by `list`.
                    merged[index] = inspected.withDefault(listed[index].isDefault)
                }
            }
            return merged
        }
    }

    public func inspectMachine(id: String) async throws -> MachineModel {
        let res = try await runCLI(["machine", "inspect", id], timeoutSeconds: 15)
        let parsed = try ContainerOutputParser.parseMachines(jsonString: res.stdout)
        guard let first = parsed.first else {
            throw LadaError(
                category: .containerLifecycleFailure,
                explanation: "Container machine '\(id)' not found.",
                suggestedRemediation: "Refresh the Machines list.",
                isRetryable: false
            )
        }
        return first
    }

    public func createMachine(request: MachineCreateRequest) async throws {
        if !request.name.isEmpty && !ValidationUtils.isValidMachineName(request.name) {
            throw LadaError(
                category: .invalidConfiguration,
                explanation: "Machine name '\(request.name)' must start and end with a lowercase letter or digit and contain only lowercase letters, digits, and hyphens (max 56 characters).",
                suggestedRemediation: "Update the machine name and try again.",
                isRetryable: false
            )
        }
        _ = try await runCLI(request.buildCLIArguments(), timeoutSeconds: 180)
    }

    public func startMachine(id: String) async throws {
        // `container machine run -n <id> true` boots the machine if stopped
        _ = try await runCLI(["machine", "run", "-n", id, "true"], timeoutSeconds: 60)
    }

    public func stopMachine(id: String) async throws {
        _ = try await runCLI(["machine", "stop", id], timeoutSeconds: 30)
    }

    public func deleteMachine(id: String) async throws {
        _ = try await runCLI(["machine", "delete", id], timeoutSeconds: 30)
    }

    public func updateMachineConfig(request: MachineUpdateRequest) async throws {
        _ = try await runCLI(request.buildCLIArguments(), timeoutSeconds: 20)
    }

    public func setDefaultMachine(id: String) async throws {
        _ = try await runCLI(["machine", "set-default", id], timeoutSeconds: 15)
    }

    public func fetchMachineLogs(id: String, bootLogs: Bool = false, tailLines: Int? = 500) async throws -> String {
        var args = ["machine", "logs"]
        if bootLogs { args.append("--boot") }
        if let tailLines {
            args.append(contentsOf: ["-n", "\(tailLines)"])
        }
        args.append(id)
        let res = try await runCLI(args, timeoutSeconds: 20)
        return res.stdout.isEmpty ? res.stderr : res.stdout
    }

    public func runInMachine(id: String, command: [String], asRoot: Bool = false) async throws -> CommandExecutionResult {
        var args = ["machine", "run", "-n", id]
        if asRoot { args.append("--root") }
        args.append("--")
        args.append(contentsOf: command)
        let exec = try await resolveExecutable()
        return try await runner.execute(
            executablePath: exec,
            arguments: args,
            environment: nil,
            stdinData: nil,
            timeoutSeconds: 60
        )
    }

    // MARK: - Registries

    public func listRegistries() async throws -> [RegistryModel] {
        let res = try await runCLI(["registry", "list", "--format", "json"], timeoutSeconds: 15)
        return try ContainerOutputParser.parseRegistries(jsonString: res.stdout)
    }

    @discardableResult
    public func loginRegistry(server: String, username: String, password: String, scheme: String = "https") async throws -> String? {
        let trimmedServer = server.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedServer.isEmpty, !trimmedUser.isEmpty, !password.isEmpty else {
            throw LadaError(
                category: .invalidConfiguration,
                explanation: "Registry server, username, and password/token are required.",
                suggestedRemediation: "Provide all required credentials.",
                isRetryable: false
            )
        }
        var args = ["registry", "login", "--username", trimmedUser, "--password-stdin"]
        if scheme != "https" && !scheme.isEmpty {
            args.append(contentsOf: ["--scheme", scheme])
        }
        args.append(trimmedServer)
        let stdinData = (password + "\n").data(using: .utf8)
        _ = try await runCLI(args, stdinData: stdinData, timeoutSeconds: 30)
        do {
            try credentialStore.savePassword(password, for: trimmedServer, account: trimmedUser)
            return nil
        } catch {
            StructuredLogger.shared.log(.warning, subsystem: "Registries", correlationID: "keychain",
                                        "Keychain save failed for \(trimmedServer): \(error.localizedDescription)")
            return "The password couldn't be saved in the Keychain (\(error.localizedDescription)); the login itself worked."
        }
    }

    public func logoutRegistry(server: String) async throws {
        let trimmedServer = server.trimmingCharacters(in: .whitespacesAndNewlines)
        _ = try await runCLI(["registry", "logout", trimmedServer], timeoutSeconds: 15)
    }
}
