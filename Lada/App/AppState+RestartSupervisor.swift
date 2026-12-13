import Foundation

// MARK: - Restart supervisor: restart policies Låda applies itself

extension AppState {
    // MARK: Låda-initiated stops: the only place the UI stops, kills, restarts or deletes a
    // container, so no path can forget to tell the supervisor (`SupervisorChokePointTests`).

    /// `container stop`, recorded as a stop from Låda.
    public func stopContainer(id: String, timeoutSeconds: Int = 5) async throws {
        noteStopRequested(ids: [id])
        try await runtimeService.stopContainer(id: id, timeoutSeconds: timeoutSeconds)
    }

    /// `container kill --signal`. Signals that end the container count as a stop from Låda;
    /// HUP, USR1 and USR2 usually don't, so a crash after them is still restarted.
    public func killContainer(id: String, signal: String) async throws {
        if Self.terminatingSignals.contains(signal.uppercased()) { noteStopRequested(ids: [id]) }
        try await runtimeService.killContainer(id: id, signal: signal)
    }

    static let terminatingSignals: Set<String> = ["KILL", "TERM", "INT", "QUIT", "SIGKILL", "SIGTERM", "SIGINT", "SIGQUIT"]

    /// Låda's Restart (`stop` + `start`). The stop half is Låda's own; once the container is
    /// started again the stop request is over, so a later crash is restarted and Auto-start
    /// doesn't skip it. A failed restart keeps the request (the container may be left stopped).
    public func restartContainer(id: String) async throws {
        noteStopRequested(ids: [id])
        try await runtimeService.restartContainer(id: id)
        noteStartRequested(id: id)
    }

    /// `container delete`; on success the container's restart policy goes with it, so a new
    /// container with the same name (a stack or Dockerfile redeploy) doesn't inherit it. It also
    /// leaves its folder in the Containers list (with its stack, when it was the stack's last
    /// container), unless `keepFolderPlace` (a redeploy that puts a container with the same name
    /// back). A batch passes `checkStack: false` and calls `forgetFolderItemsGone` once at the end.
    public func deleteContainer(id: String, force: Bool, keepFolderPlace: Bool = false, checkStack: Bool = true) async throws {
        let deleted = containers.first { $0.id == id }
        noteStopRequested(ids: [id])
        try await runtimeService.deleteContainer(id: id, force: force)
        noteContainersDeleted(ids: [id])
        guard !keepFolderPlace else { return }
        containerFolders.forget([id])
        // The last container of a stack takes the stack out of its folder too.
        if checkStack, let deleted, deleted.composeProject != nil { await forgetFolderItemsGone([deleted]) }
    }

    /// Records stops (and kills, restarts) requested in Låda, so the supervisor never restarts a
    /// container the user stopped.
    public func noteStopRequested(ids: [String]) {
        let now = Date()
        for id in ids {
            userStopRequests[id] = now
            restartPolicyStore.setUserStopped(true, for: id)
        }
    }

    /// A container deleted in Låda loses its policy at once (containers deleted elsewhere are
    /// dropped when a full list no longer shows them; see `superviseRestarts`).
    public func noteContainersDeleted(ids: [String]) {
        for id in ids {
            restartPolicyStore.remove(id)
            restartHistory[id] = nil
        }
    }

    /// A start requested in Låda: forget the user stop and the crash-loop count.
    func noteStartRequested(id: String) {
        userStopRequests[id] = nil
        restartHistory[id] = nil
        restartPolicyStore.setUserStopped(false, for: id)
    }

    /// Sets a container's policy from the container detail. A container created with
    /// `--restart` keeps its runtime policy; Låda doesn't change what the runtime applies.
    public func setRestartPolicy(_ policy: RestartPolicy, for id: String) {
        restartPolicyStore.setPolicy(policy, for: id, createdAt: containers.first { $0.id == id }?.creationDate)
        restartHistory[id] = nil
        updateRestartActivity()
    }

    /// Whether a listed container has a policy Låda applies (keeps the background poll alive).
    var hasSupervisedContainers: Bool {
        RestartSupervisor.needsBackgroundActivity(containers: containers, policies: restartPolicyStore.supervisedPolicies)
    }

    var holdsRestartActivity: Bool { restartActivityToken != nil }

    /// The one place that begins and ends the App Nap opt-out: held while a listed container has
    /// a policy Låda applies.
    func updateRestartActivity() {
        if hasSupervisedContainers {
            guard restartActivityToken == nil else { return }
            restartActivityToken = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiatedAllowingIdleSystemSleep], reason: "Restart policies")
        } else if let token = restartActivityToken {
            ProcessInfo.processInfo.endActivity(token)
            restartActivityToken = nil
        }
    }

    /// The container system went down without Låda stopping it and is back: start the policy
    /// containers that went down with it (not counted as crashes).
    func recoverFromRuntimeOutage(previous: [ContainerModel]) async {
        let ids = RestartSupervisor.outageRecoveryIDs(
            previous: previous, current: containers,
            policies: restartPolicyStore.supervisedPolicies,
            userStopped: Set(userStopRequests.keys))
        guard !ids.isEmpty else { return }
        recordActivity(category: "Containers", title: "Runtime Came Back",
                       detail: "The container system stopped without a stop from Låda. Starting \(ids.count) container\(ids.count == 1 ? "" : "s") with a restart policy: \(ids.joined(separator: ", ")).")
        await startContainers(ids: ids)
    }

    /// The background poll: only `container list`, which is all the supervisor needs.
    func refreshContainerListForSupervisor() async {
        let changesAtStart = runtimeChangeCount
        guard !isRefreshing, installation.isInstalled, systemStatus.state == .running,
              let fresh = try? await runtimeService.listContainers(includeStopped: true),
              changesAtStart == runtimeChangeCount else { return }
        assignIfChanged(\.containers, fresh)
    }

    /// Takes a container list as the new baseline without treating its stops as crashes (the
    /// container system was stopped or restarted).
    func assignWithoutSupervision(_ list: [ContainerModel]) {
        let wasSuspended = supervisionSuspended
        supervisionSuspended = true
        assignIfChanged(\.containers, list)
        supervisionSuspended = wasSuspended
    }

    /// Runs after every change to `containers`.
    func superviseRestarts(previous: [ContainerModel]) {
        let now = Date()
        let currentIDs = Set(containers.map(\.id))

        // Every assignment comes from a successful `container list --all`: forget policies of
        // containers that are gone or were re-created under the same name. Not in the Mock
        // Sandbox, whose containers aren't the real ones.
        if sandboxMock == nil {
            restartPolicyStore.reconcile(with: containers)
        }
        updateRestartActivity()
        guard !supervisionSuspended else {
            supervisorRestartedIDs.subtract(currentIDs)
            lastRestartDecisions = []
            return
        }

        // A container seen coming back up was started again: its user stop no longer applies.
        // A stop request still showing running after 30 s (a failed stop) is dropped too.
        let previousState = Dictionary(previous.map { ($0.id, $0.state) }, uniquingKeysWith: { first, _ in first })
        for container in containers where container.state == .running {
            let cameBackUp = previousState[container.id].map { $0 != .running && $0 != .stopping } ?? false
            let staleRequest = userStopRequests[container.id].map { now.timeIntervalSince($0) > 30 } ?? false
            if cameBackUp || staleRequest {
                userStopRequests[container.id] = nil
                restartPolicyStore.setUserStopped(false, for: container.id)
            }
        }

        let baseline = previous.map { container -> ContainerModel in
            guard supervisorRestartedIDs.contains(container.id), container.state != .running else { return container }
            return ContainerModel(id: container.id, imageReference: container.imageReference, state: .running)
        }
        // A start still in flight keeps its baseline for the refresh that follows it.
        supervisorRestartedIDs.subtract(currentIDs.subtracting(supervisedStartsInFlight))

        let decisions = RestartSupervisor.decide(
            previous: baseline,
            current: containers,
            policies: restartPolicyStore.supervisedPolicies,
            userStopped: Set(userStopRequests.keys),
            history: restartHistory,
            now: now
        ).filter { decision in
            switch decision {
            case .restart(let id, _): return !scheduledRestartIDs.contains(id) && !supervisedStartsInFlight.contains(id)
            case .giveUp(let id, _): return !supervisedStartsInFlight.contains(id)
            }
        }
        lastRestartDecisions = decisions
        for decision in decisions { carryOut(decision) }
    }

    private func carryOut(_ decision: RestartDecision) {
        switch decision {
        case .giveUp(let id, let reason):
            recordActivity(category: "Containers", title: "Stopped Restarting \(id)", detail: reason, outcome: .warning)
            if preferences.notifyContainerFailures {
                sendUserNotification(title: "\(id) keeps stopping", body: reason)
            }
        case .restart(let id, let delay):
            scheduledRestartIDs.insert(id)
            guard supervisorStartsRestarts else { return }
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(delay * (self?.supervisorBackoffScale ?? 1)))
                await self?.performSupervisedRestart(id: id, delay: delay)
            }
        }
    }

    private func performSupervisedRestart(id: String, delay: TimeInterval) async {
        scheduledRestartIDs.remove(id)
        // Re-check: the user may have started, stopped or deleted it, or changed the policy.
        guard !supervisionSuspended,
              let container = containers.first(where: { $0.id == id }),
              container.state == .stopped || container.state == .exited,
              userStopRequests[id] == nil,
              let policy = restartPolicyStore.supervisedPolicies[id], policy != .no else { return }

        restartHistory[id, default: []].append(Date())
        restartHistory[id] = restartHistory[id]?.filter { Date().timeIntervalSince($0) < RestartSupervisor.crashLoopWindow }
        supervisorRestartedIDs.insert(id)
        supervisedStartsInFlight.insert(id)
        let attempt = restartHistory[id]?.count ?? 1
        let why = "Restart policy \(policy.displayName.lowercased()): it stopped without a stop from Låda. Attempt \(attempt) of \(RestartSupervisor.crashLoopLimit) in 10 minutes, after \(Int(delay)) s."
        do {
            try await runtimeService.startContainer(id: id)
            recordActivity(category: "Containers", title: "Restarted \(id)", detail: why,
                           redactedCommand: "container start \(id)")
        } catch {
            let detail = (error as? LadaError)?.explanation ?? error.localizedDescription
            recordActivity(category: "Containers", title: "Restart of \(id) Failed", detail: "\(why) \(detail)",
                           redactedCommand: "container start \(id)", outcome: .failure)
        }
        supervisedStartsInFlight.remove(id)
        noteRuntimeChanged()
        let changesBeforeList = runtimeChangeCount
        if let fresh = try? await runtimeService.listContainers(includeStopped: true),
           changesBeforeList == runtimeChangeCount {
            assignIfChanged(\.containers, fresh)
        }
        // Unchanged list (the start failed, or it died again at once): `containers` didn't
        // change, so check it here; it counts as another crash.
        if supervisorRestartedIDs.contains(id) {
            superviseRestarts(previous: containers)
        }
    }

    /// Auto-start (Settings): when Låda launches, start stopped containers whose policy is
    /// `always`, or `unlessStopped` unless they were stopped in Låda.
    func autoStartContainersAtLaunch() async {
        guard preferences.autoStartContainersAtLaunch else { return }
        // At login the container system is often not up yet: try again when it is.
        guard systemStatus.state == .running else {
            autoStartPending = true
            return
        }
        autoStartPending = false
        let ids = RestartSupervisor.launchStartIDs(
            containers: containers,
            policies: restartPolicyStore.supervisedPolicies,
            userStopped: restartPolicyStore.userStopped
        )
        guard !ids.isEmpty else { return }
        recordActivity(category: "Containers", title: "Auto-start",
                       detail: "Starting \(ids.count) container\(ids.count == 1 ? "" : "s") with a restart policy: \(ids.joined(separator: ", ")).")
        await startContainers(ids: ids)
    }

    /// Checks `container run --help` for `--restart` once per CLI version and path.
    func restartFlagAdvertised(by service: ContainerRuntimeService) async -> Bool {
        guard installation.isInstalled else { return false }
        if let probe = restartFlagProbe, probe.version == installation.cliVersion, probe.path == installation.executablePath {
            return probe.advertised
        }
        let advertised = await service.detectRestartFlagSupport()
        restartFlagProbe = (installation.cliVersion, installation.executablePath, advertised)
        return advertised
    }
}
