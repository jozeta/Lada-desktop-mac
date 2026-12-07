import Foundation

/// A container's restart policy. Låda applies it itself (see `RestartSupervisor`) unless the
/// runtime advertises `--restart`, in which case the create wizard hands it to the runtime.
public enum RestartPolicy: String, Codable, CaseIterable, Sendable, Identifiable {
    case no
    case onFailure
    case always
    case unlessStopped

    public var id: String { rawValue }

    /// The value for `container run --restart`.
    public var cliValue: String {
        switch self {
        case .no: return "no"
        case .onFailure: return "on-failure"
        case .always: return "always"
        case .unlessStopped: return "unless-stopped"
        }
    }

    public var displayName: String {
        switch self {
        case .no: return "No"
        case .onFailure: return "On failure"
        case .always: return "Always"
        case .unlessStopped: return "Unless stopped"
        }
    }
}

public enum RestartDecision: Equatable, Sendable {
    case restart(String, after: TimeInterval)
    case giveUp(String, reason: String)
}

/// Decides which containers to restart after a refresh. Pure: AppState feeds it the container
/// lists before and after, and carries out the decisions.
public enum RestartSupervisor {
    /// Wait before the 1st, 2nd, … restart within the crash-loop window; the last value repeats.
    public static let backoffSeconds: [TimeInterval] = [2, 4, 8, 16, 32, 60]
    /// At most this many restarts within `crashLoopWindow`; the next crash gives up.
    public static let crashLoopLimit = 5
    public static let crashLoopWindow: TimeInterval = 10 * 60

    /// `container` (1.6.1) reports no exit code in `list` or `inspect`, so `onFailure` can't tell
    /// a failure from a clean exit and behaves like `always`.
    public static let runtimeReportsExitCodes = false

    public static func decide(
        previous: [ContainerModel],
        current: [ContainerModel],
        policies: [String: RestartPolicy],
        userStopped: Set<String>,
        history: [String: [Date]],
        now: Date
    ) -> [RestartDecision] {
        let wasUp = Set(previous.filter { $0.state == .running || $0.state == .stopping }.map(\.id))
        return current.compactMap { container in
            guard wasUp.contains(container.id), !container.isRuntimeManaged,
                  container.state == .stopped || container.state == .exited,
                  !userStopped.contains(container.id),
                  let policy = policies[container.id], policy != .no else { return nil }
            // `.onFailure` needs an exit code; without one it restarts like `.always`.
            let recent = (history[container.id] ?? []).filter { now.timeIntervalSince($0) < crashLoopWindow }
            guard recent.count < crashLoopLimit else {
                return .giveUp(container.id, reason: "Restarted \(crashLoopLimit) times in 10 minutes and it stopped again, so Låda stopped restarting it. Check its logs, then start it yourself.")
            }
            return .restart(container.id, after: backoffSeconds[min(recent.count, backoffSeconds.count - 1)])
        }
    }

    /// After the container system went down on its own and came back: containers that were
    /// running before, are stopped now and have a restart policy (`onFailure` included: there is
    /// no exit code), unless the user stopped them in Låda. An empty `previous` (Låda just
    /// launched) is not an outage.
    public static func outageRecoveryIDs(
        previous: [ContainerModel],
        current: [ContainerModel],
        policies: [String: RestartPolicy],
        userStopped: Set<String>
    ) -> [String] {
        let wasRunning = Set(previous.filter { $0.state == .running || $0.state == .stopping }.map(\.id))
        return current.compactMap { container in
            guard wasRunning.contains(container.id), !container.isRuntimeManaged,
                  container.state == .stopped || container.state == .exited,
                  !userStopped.contains(container.id),
                  let policy = policies[container.id], policy != .no else { return nil }
            return container.id
        }
    }

    /// Whether Låda must keep running in the background (no App Nap): a listed container has a
    /// policy Låda applies.
    public static func needsBackgroundActivity(containers: [ContainerModel], policies: [String: RestartPolicy]) -> Bool {
        containers.contains { (policies[$0.id] ?? .no) != .no }
    }

    /// Containers to start when Låda launches with Auto-start on: stopped ones whose policy is
    /// `always`, or `unlessStopped` when the user didn't stop them in Låda.
    public static func launchStartIDs(
        containers: [ContainerModel],
        policies: [String: RestartPolicy],
        userStopped: Set<String>
    ) -> [String] {
        containers.compactMap { container in
            guard container.state != .running, let policy = policies[container.id] else { return nil }
            switch policy {
            case .always: return container.id
            case .unlessStopped: return userStopped.contains(container.id) ? nil : container.id
            case .no, .onFailure: return nil
            }
        }
    }
}

/// The plain-words note under a restart policy picker.
public enum RestartPolicyNote {
    public static func text(for policy: RestartPolicy, runtimeHandlesFlag: Bool) -> String? {
        guard policy != .no else { return nil }
        if runtimeHandlesFlag {
            return "Passed to the runtime as `--restart \(policy.cliValue)`; the runtime restarts it, also when Låda isn't running."
        }
        var note = "Låda restarts it while Låda is running (your `container` has no `--restart` flag). It waits 2, 4, 8, 16, 32, then 60 s, and stops trying after 5 restarts in 10 minutes. Stops you make in Låda are never undone."
        if policy == .onFailure && !RestartSupervisor.runtimeReportsExitCodes {
            note += " The runtime doesn't report exit codes, so On failure works like Always."
        }
        return note
    }
}
