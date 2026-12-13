import Foundation

/// The Stacks screen's compose file and activity, kept in `AppState` so edits survive leaving the
/// screen.
@MainActor
public final class StackWorkspace: ObservableObject {
    public enum Tab: String, CaseIterable, Identifiable {
        case services = "Services"
        case file = "Compose File"
        case logs = "Logs"
        public var id: String { rawValue }
    }

    /// Starts empty: build a stack yourself or pick a template.
    @Published public var yamlText: String = ""
    /// The stack that was just started successfully (the window was cleared after it).
    @Published public var lastStarted: StartedStack?

    public struct StartedStack: Equatable {
        public let name: String
        public let serviceCount: Int
    }

    public var isEmpty: Bool { yamlText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// A new, empty stack with a name, ready for Add Service.
    public func newStack(named name: String) {
        let clean = Self.cleanName(name)
        currentFileURL = nil
        yamlText = "name: \(clean)\n\nservices:\n"
        tab = .services
        lastStarted = nil
    }

    public func useTemplate(_ template: ComposeStackTemplate) {
        currentFileURL = nil
        yamlText = template.instantiate()
        tab = .services
        lastStarted = nil
    }

    /// Renames the stack (the compose file's `name:`).
    public func rename(to name: String) {
        yamlText = ComposeDocument.setProjectName(Self.cleanName(name), in: yamlText)
    }

    static func cleanName(_ raw: String) -> String {
        let s = raw.lowercased()
            .replacingOccurrences(of: "[^a-z0-9_-]+", with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-_"))
        return s.isEmpty ? "my-stack" : s
    }

    // MARK: Started stacks

    private static let deployedKey = "lada.stacks.deployedCompose"

    /// The compose file of a stack started from here, so it can be reopened for editing later.
    public func deployedCompose(for stack: String) -> String? {
        (UserDefaults.standard.dictionary(forKey: Self.deployedKey) as? [String: String])?[stack]
    }

    /// Loads a started stack's compose file back into the editor.
    public func reopen(stack: String) {
        guard let yaml = deployedCompose(for: stack) else { return }
        currentFileURL = nil
        yamlText = yaml
        tab = .services
        lastStarted = nil
    }

    private func rememberDeployed(name: String, yaml: String) {
        var all = (UserDefaults.standard.dictionary(forKey: Self.deployedKey) as? [String: String]) ?? [:]
        all[name] = yaml
        UserDefaults.standard.set(all, forKey: Self.deployedKey)
    }
    @Published public var currentFileURL: URL?
    @Published public var isDeploying = false
    @Published public var consoleLines: [String] = []
    @Published public var tab: Tab = .services
    @Published public var logsText = ""
    @Published public var isLoadingLogs = false
    @Published public var logSearch = ""
    @Published public var logPaused = false
    @Published public var logAutoScroll = true

    /// The parsed compose file (re-parsed on every edit, so typed services appear at once).
    public var parsed: ParsedComposeStack { ComposeParser.parse(yaml: yamlText) }

    // MARK: Recent files

    private static let recentKey = "lada.stacks.recentFiles"

    /// Recently opened or saved compose files that still exist, newest first.
    public var recentFiles: [URL] {
        (UserDefaults.standard.stringArray(forKey: Self.recentKey) ?? [])
            .map { URL(fileURLWithPath: $0) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    public func noteRecent(_ url: URL) {
        var paths = UserDefaults.standard.stringArray(forKey: Self.recentKey) ?? []
        paths.removeAll { $0 == url.path }
        paths.insert(url.path, at: 0)
        UserDefaults.standard.set(Array(paths.prefix(8)), forKey: Self.recentKey)
        objectWillChange.send()
    }

    public func open(_ url: URL) {
        guard let content = try? String(contentsOf: url, encoding: .utf8) else { return }
        currentFileURL = url
        yamlText = content
        noteRecent(url)
    }

    // MARK: Lifecycle

    /// The running stack start, so it can be cancelled.
    private(set) var deployTask: Task<Void, Never>?

    /// Files the stack reads or builds from outside its compose file's folder (shown before Start).
    public var pathsOutsideFolder: [String] {
        ComposeParser.pathsOutsideFolder(of: parsed, composeDirectory: currentFileURL?.deletingLastPathComponent())
    }

    /// Starts the stack in the background (`start`), so Cancel can stop it.
    public func beginStart(appState: AppState, allowingOutsidePaths allowed: [String] = []) {
        guard !isDeploying else { return }
        isDeploying = true   // at once, so the button can't start a second run
        deployTask = Task { [weak self] in
            await self?.start(appState: appState, allowingOutsidePaths: allowed)
        }
    }

    /// Cancels a stack start: no further builds, volumes or services; the health wait ends.
    /// Services already started keep running.
    public func cancelStart() {
        deployTask?.cancel()
    }

    /// How the health wait pauses between probes (tests replace it so they don't wait).
    var healthSleep: @Sendable (Double) async -> Void = { seconds in
        try? await Task.sleep(for: .seconds(seconds))
    }

    /// Starts the stack the way `compose up` does: checks env files and build contexts first, builds
    /// `build:` services, creates named volumes and the stack's network, then starts every service
    /// in dependency order, waiting for `service_healthy` dependencies to pass their health check.
    ///
    /// Files outside the compose file's folder (`pathsOutsideFolder`) are read only when every one
    /// of them is in `allowed`, which the Stacks screen fills after the user confirms.
    public func start(appState: AppState, allowingOutsidePaths allowed: [String] = []) async {
        isDeploying = true
        let stack = parsed
        let composeDirectory = currentFileURL?.deletingLastPathComponent()
        consoleLines = ["==> Deploying stack '\(stack.projectName)' (\(stack.services.count) services)…"]
        defer { isDeploying = false; deployTask = nil }
        if !stack.unsupportedKeys.isEmpty {
            consoleLines.append("    ! Not applied by Låda: \(stack.unsupportedKeys.joined(separator: ", "))")
        }
        // Bind sources are resolved once: the outside-folder check sees exactly the paths that are
        // mounted, and each is checked again right before its service runs.
        var resolvedStack = stack
        resolvedStack.services = stack.services.map { ComposeParser.resolvingBindSources(of: $0, composeDirectory: composeDirectory) }
        let resolvedServices = Dictionary(resolvedStack.services.map { ($0.serviceName, $0) }, uniquingKeysWith: { first, _ in first })
        let outside = ComposeParser.pathsOutsideFolder(of: resolvedStack, composeDirectory: composeDirectory)
        if !outside.isEmpty {
            if Set(outside).isSubset(of: Set(allowed)) {
                consoleLines.append("    ! Reads files outside the stack's folder (allowed): \(outside.joined(separator: "; "))")
            } else {
                consoleLines.append("    ✗ This stack reads files outside its folder: \(outside.joined(separator: "; "))")
                consoleLines.append("==> Nothing was started. Start the stack again and choose Allow to use these files.")
                return
            }
        }
        /// Ends a cancelled start: says so and refreshes. True when the start was cancelled.
        func stopIfCancelled() async -> Bool {
            guard Task.isCancelled else { return false }
            consoleLines.append("==> Cancelled. Services already started keep running.")
            await appState.refreshAfterChange()
            return true
        }

        // 0. Check what can be checked before anything is created.
        let alreadyRunning = Set(stack.services.filter { svc in
            appState.containers.first { $0.id == svc.containerName }?.state == .running
        }.map(\.serviceName))
        var environments: [String: [KeyValueEntry]] = [:]
        var builds: [(service: ComposeServiceSpec, request: ImageBuildRequest)] = []
        var problems: [String] = []
        if let problem = stack.mixedInternalNetworksProblem { problems.append(problem) }
        problems += stack.vulnerableImageProblems
        for svc in stack.topologicalServices {
            var envNotes: [String] = []
            switch ComposeEnvFile.environment(for: svc, composeDirectory: composeDirectory, notes: &envNotes) {
            case .success(let env): environments[svc.serviceName] = env
            case .failure(let problem): problems.append(problem.message)
            }
            consoleLines += envNotes.map { "    ! \($0)" }
            if let problem = ComposeParser.relativeBindProblem(of: svc, composeDirectory: composeDirectory) {
                problems.append(problem.message)
            }
            guard !(svc.buildContext ?? "").isEmpty, !alreadyRunning.contains(svc.serviceName) else { continue }
            switch ComposeParser.buildImageRequest(
                for: svc,
                composeDirectory: composeDirectory,
                cpus: appState.preferences.defaultBuildCPUs,
                memoryMB: appState.preferences.defaultBuildMemoryMB
            ) {
            case .success(let request): builds.append((svc, request))
            case .failure(let problem): problems.append(problem.message)
            }
        }
        // An internal stack never starts on a network that isn't internal (checked against the
        // runtime's current list, not the cached one).
        if stack.usesInternalNetwork {
            let current = try? await appState.runtimeService.listNetworks()
            if let current { appState.networks = current }
            let planned = ComposeParser.stackNetwork(
                for: stack,
                networksSupported: appState.capabilities.networkManagement.isEnabledByDefault,
                runningMemberNetworks: stack.services.compactMap { svc in
                    appState.containers.first { $0.id == svc.containerName && $0.state == .running }?.configuration.configuredNetworks.first
                })
            if let problem = ComposeParser.internalNetworkProblem(for: stack, networkName: planned.name, networks: current) {
                problems.append(problem)
            }
        }
        guard problems.isEmpty else {
            consoleLines += problems.map { "    ✗ \($0)" }
            consoleLines.append("==> Nothing was started. Fix the problems above, then start the stack again.")
            return
        }

        // 1. Build images for `build:` services.
        var failed = Set<String>()
        for build in builds {
            if await stopIfCancelled() { return }
            let tag = build.request.tags.first ?? build.service.imageReference
            consoleLines.append("==> Building image '\(tag)' for '\(build.service.serviceName)'…")
            do {
                _ = try await appState.runtimeService.buildImage(request: build.request) { _ in }
                consoleLines.append("    ✓ Built '\(tag)'")
            } catch {
                failed.insert(build.service.serviceName)
                consoleLines.append("    ✗ Build of '\(build.service.serviceName)' failed: \(SecretRedactor.redact(error.localizedDescription))")
            }
        }

        // 2. Named volumes: a size only when the file gives one. A volume that can't be created
        // stops the deploy, since services would start without their data.
        if await stopIfCancelled() { return }
        let existingVolNames = Set(appState.volumes.map(\.name))
        for vol in stack.declaredVolumes where !existingVolNames.contains(vol) {
            consoleLines.append("==> Creating named volume '\(vol)'…")
            do {
                try await appState.runtimeService.createVolume(request: stack.volumeCreateRequest(for: vol))
            } catch {
                consoleLines.append("    ✗ Could not create volume '\(vol)': \(SecretRedactor.redact(error.localizedDescription))")
                consoleLines.append("==> Stopped before starting services. Fix the volume, then start the stack again.")
                await appState.refreshAfterChange()
                return
            }
        }

        // 3. The stack's own network (macOS 26+).
        let runningNetworks = stack.services.compactMap { svc in
            appState.containers.first { $0.id == svc.containerName && $0.state == .running }?.configuration.configuredNetworks.first
        }
        var network = ComposeParser.stackNetwork(
            for: stack,
            networksSupported: appState.capabilities.networkManagement.isEnabledByDefault,
            runningMemberNetworks: runningNetworks
        )
        if let note = network.note { consoleLines.append("    ! \(note)") }
        if network.name != "default" && !appState.networks.contains(where: { $0.id == network.name }) {
            consoleLines.append("==> Creating \(stack.usesInternalNetwork ? "internal " : "")network '\(network.name)'…")
            do {
                try await appState.runtimeService.createNetwork(request: stack.networkCreateRequest(name: network.name))
                if let updated = try? await appState.runtimeService.listNetworks() { appState.networks = updated }
            } catch {
                let reason = SecretRedactor.redact(error.localizedDescription)
                if stack.usesInternalNetwork {
                    consoleLines.append("    ✗ Could not create the internal network '\(network.name)': \(reason)")
                    consoleLines.append("==> Stopped before starting services: the file asks for an internal network.")
                    await appState.refreshAfterChange()
                    return
                }
                consoleLines.append("    ! Could not create network '\(network.name)': \(reason) The stack uses the 'default' network instead.")
                network = ("default", nil)
            }
        }

        // 4. Services in dependency order.
        var healthResults: [String: Bool] = [:]
        for svc in stack.topologicalServices {
            if await stopIfCancelled() { return }
            if failed.contains(svc.serviceName) { continue }
            // Already running (Start Missing Services): nothing to wait for before it.
            if appState.containers.contains(where: { $0.id == svc.containerName && $0.state == .running }) {
                consoleLines.append("==> Service '\(svc.serviceName)' (\(svc.containerName)) is already running.")
                continue
            }
            if let blocker = svc.dependsOn.first(where: { failed.contains($0) }) {
                failed.insert(svc.serviceName)
                consoleLines.append("    ✗ Not starting '\(svc.serviceName)': '\(blocker)' didn't start.")
                continue
            }
            var unhealthyDependency: String?
            for dep in svc.dependsOn {
                switch svc.condition(for: dep) {
                case .serviceStarted:
                    continue
                case .serviceCompletedSuccessfully:
                    consoleLines.append("    ! '\(svc.serviceName)' waits for '\(dep)' to start, not to finish: Låda doesn't track one-off services.")
                case .serviceHealthy:
                    if healthResults[dep] == nil, let depSpec = stack.services.first(where: { $0.serviceName == dep }) {
                        if let check = depSpec.healthcheck {
                            healthResults[dep] = await waitForHealth(of: depSpec, check: check, appState: appState)
                            if await stopIfCancelled() { return }
                        } else {
                            consoleLines.append("    ! '\(dep)' has no healthcheck, so '\(svc.serviceName)' starts without waiting for it.")
                            healthResults[dep] = true
                        }
                    }
                    if healthResults[dep] == false { unhealthyDependency = dep }
                }
                if unhealthyDependency != nil { break }
            }
            if let dep = unhealthyDependency {
                failed.insert(svc.serviceName)
                consoleLines.append("    ✗ Not starting '\(svc.serviceName)': '\(dep)' did not become healthy.")
                continue
            }

            if let existing = appState.containers.first(where: { $0.id == svc.containerName }), existing.state != .running {
                consoleLines.append("==> Removing stopped container '\(svc.containerName)' before re-creating…")
                try? await appState.deleteContainer(id: svc.containerName, force: true, keepFolderPlace: true)
            }

            // Give each service its name (plus Compose `aliases:`) as DNS aliases so peers can
            // reach it as e.g. `db`, the way Compose does.
            let dnsDomain = appState.systemProperties.dns.domain
            let resolved = ComposeParser.serviceDNSAliases(
                for: svc,
                defaultDNSDomain: dnsDomain,
                claimedNames: ComposeParser.claimedDNSNames(in: appState.containers, network: network.name, defaultDNSDomain: dnsDomain, excluding: svc.containerName)
            )
            for note in resolved.notes {
                consoleLines.append("    ! \(note)")
            }
            var deployed = resolvedServices[svc.serviceName] ?? svc
            deployed.environment = environments[svc.serviceName] ?? svc.environment
            let req = ComposeParser.buildContainerRequest(
                for: deployed,
                projectName: stack.projectName,
                networkName: network.name,
                defaultCPUs: appState.preferences.defaultContainerCPUs,
                defaultMemoryMB: appState.preferences.defaultContainerMemoryMB,
                dnsAliases: resolved.aliases
            )
            if !resolved.aliases.isEmpty {
                consoleLines.append("    DNS aliases: \(resolved.aliases.joined(separator: ", "))")
            }

            if let problem = ComposeParser.verifyBindMounts(of: deployed, composeDirectory: composeDirectory, allowed: allowed) {
                failed.insert(svc.serviceName)
                consoleLines.append("    ✗ Not starting '\(svc.serviceName)': \(problem.message)")
                continue
            }
            // The last check before the container exists: a vulnerable image only on an internal network.
            if VulnerableLab.isVulnerable(imageReference: req.imageReference),
               let problem = VulnerableLab.networkProblem(networkName: req.networkName, networks: appState.networks) {
                failed.insert(svc.serviceName)
                consoleLines.append("    ✗ Not starting '\(svc.serviceName)': \(problem)")
                continue
            }
            consoleLines.append("==> Starting service '\(svc.serviceName)' (\(svc.imageReference))…")
            do {
                let id = try await appState.runtimeService.createOrRunContainer(request: req)
                consoleLines.append("    ✓ Started '\(id)'")
            } catch {
                failed.insert(svc.serviceName)
                consoleLines.append("    ✗ Failed to start '\(svc.serviceName)': \(SecretRedactor.redact(error.localizedDescription))")
            }
        }

        await appState.refreshAfterChange()
        consoleLines.append("==> Stack '\(stack.projectName)' orchestration finished.")
        await refreshLogs(appState: appState)

        // Success = every service's container exists and runs. Then the window is cleared for the
        // next stack; the compose file is remembered so the stack can be reopened from Containers.
        let allRunning = !stack.services.isEmpty && stack.services.allSatisfy { svc in
            appState.containers.first { $0.id == svc.containerName }?.state == .running
        }
        if allRunning {
            rememberDeployed(name: stack.projectName, yaml: yamlText)
            lastStarted = StartedStack(name: stack.projectName, serviceCount: stack.services.count)
            yamlText = ""
            currentFileURL = nil
            consoleLines = []
            logsText = ""
            tab = .services
        }
    }

    /// Runs the service's health check inside its container until it passes or runs out of retries.
    private func waitForHealth(of svc: ComposeServiceSpec, check: ComposeHealthcheck, appState: AppState) async -> Bool {
        let shown = SecretRedactor.redact(ShellWords.join(check.test))
        consoleLines.append("==> Waiting for '\(svc.serviceName)' to be healthy (\(shown), every \(ComposeDuration.format(check.intervalSeconds)), up to \(max(1, check.retries)) failures)…")
        let runtime = appState.runtimeService
        let id = svc.containerName
        let result = await ComposeHealthWaiter.wait(check: check, probe: {
            await Self.probe(runtime: runtime, containerID: id, command: check.test, timeoutSeconds: check.timeoutSeconds)
        }, sleep: healthSleep)
        switch result {
        case .healthy(let attempts):
            consoleLines.append("    ✓ '\(svc.serviceName)' is healthy (check \(attempts)).")
            return true
        case .unhealthy(let attempts):
            consoleLines.append("    ✗ '\(svc.serviceName)' failed its health check (\(attempts) checks).")
            return false
        case .cancelled:
            return false
        }
    }

    /// One health probe: `container exec <id> <test…>`, passed when it exits 0 within the timeout.
    nonisolated static func probe(runtime: ContainerRuntimeService, containerID: String, command: [String], timeoutSeconds: Double) async -> Bool {
        await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                (try? await runtime.execCommand(containerID: containerID, command: command, user: nil, workdir: nil, env: []))?.exitStatus == 0
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(timeoutSeconds.isFinite ? min(max(1, timeoutSeconds), ComposeDuration.maximumSeconds) : 30))
                return false
            }
            let first = await group.next() ?? false
            group.cancelAll()
            return first
        }
    }

    /// Stops services in reverse dependency order; they keep their data.
    public func stop(appState: AppState) async {
        isDeploying = true
        consoleLines.append("==> Stopping stack '\(parsed.projectName)'…")
        defer { isDeploying = false }

        // Stop in reverse dependency order
        for svc in parsed.topologicalServices.reversed()
        where appState.containers.first(where: { $0.id == svc.containerName })?.state == .running {
            consoleLines.append("==> Stopping '\(svc.containerName)'…")
            try? await appState.stopContainer(id: svc.containerName)
        }
        await appState.refreshAfterChange()
        consoleLines.append("==> Stack stopped.")
    }

    /// Deletes the stack's containers (named volumes are kept).
    public func remove(appState: AppState) async {
        isDeploying = true
        consoleLines.append("==> Deleting all containers in stack '\(parsed.projectName)'…")
        defer { isDeploying = false }

        let members = parsed.topologicalServices.reversed()
            .compactMap { svc in appState.containers.first { $0.id == svc.containerName } }
        for member in members {
            consoleLines.append("==> Deleting '\(member.id)'…")
            try? await appState.deleteContainer(id: member.id, force: true, checkStack: false)
        }
        // Once for the whole stack: it leaves its folder when none of its containers is left.
        await appState.forgetFolderItemsGone(members)
        await appState.refreshAfterChange()
        consoleLines.append("==> Stack containers deleted.")

        // The stack's own network goes too, like `compose down`, when Låda created it for this
        // stack (its label says so) and no container uses it any more.
        let stack = parsed
        if let network = appState.networks.first(where: { $0.id == stack.networkName }),
           network.labels["com.lada.compose.project"] == stack.projectName,
           !appState.containers.contains(where: { $0.configuration.configuredNetworks.contains(network.id) }) {
            consoleLines.append("==> Deleting network '\(network.id)'…")
            do {
                try await appState.runtimeService.deleteNetwork(name: network.id)
            } catch {
                consoleLines.append("    ! Could not delete network '\(network.id)': \(SecretRedactor.redact(error.localizedDescription))")
            }
            await appState.refreshAfterChange()
        }
    }

    /// Recent log lines of every service, prefixed with the service name.
    public func refreshLogs(appState: AppState) async {
        isLoadingLogs = true
        defer { isLoadingLogs = false }
        var combined: [String] = []
        for svc in parsed.topologicalServices {
            guard appState.containers.contains(where: { $0.id == svc.containerName }) else { continue }
            if let log = try? await appState.runtimeService.fetchContainerLogs(
                id: svc.containerName,
                bootLogs: false,
                tailLines: 60
            ) {
                let prefixed = log
                    .components(separatedBy: .newlines)
                    .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
                    .map { "[\(svc.serviceName)] \($0)" }
                    .joined(separator: "\n")
                if !prefixed.isEmpty {
                    combined.append(prefixed)
                }
            }
        }
        logsText = combined.joined(separator: "\n")
    }

}
