import Foundation

/// Restart policies Låda keeps per container ID in `restart-policies.json` (Application Support),
/// plus the containers with a policy that the user stopped in Låda (for `unlessStopped`).
public final class RestartPolicyStore: ObservableObject {
    public struct Entry: Codable, Equatable, Sendable {
        public var policy: RestartPolicy
        /// Created with `--restart`: the runtime restarts it, so Låda's supervisor leaves it alone.
        public var handledByRuntime: Bool
        /// The container's creation date as the runtime reports it, recorded the first time Låda
        /// lists it. A container with the same name but another creation date is a different
        /// container and doesn't inherit the policy.
        public var createdAt: Date?

        public init(policy: RestartPolicy, handledByRuntime: Bool = false, createdAt: Date? = nil) {
            self.policy = policy
            self.handledByRuntime = handledByRuntime
            self.createdAt = createdAt
        }
    }

    private struct FileContents: Codable {
        var policies: [String: Entry] = [:]
        var stoppedByUser: [String] = []
    }

    public let fileURL: URL
    @Published public private(set) var entries: [String: Entry] = [:]
    @Published public private(set) var userStopped: Set<String> = []
    /// Why the file couldn't be read at launch (it was moved aside), for Activity.
    public private(set) var loadProblem: String?
    /// Called with a plain-words message when the file can't be written.
    public var onSaveFailure: ((String) -> Void)?

    public init(fileURL: URL) {
        self.fileURL = fileURL
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
        do {
            let contents = try JSONDecoder().decode(FileContents.self, from: Data(contentsOf: fileURL))
            entries = contents.policies
            userStopped = Set(contents.stoppedByUser).intersection(contents.policies.keys)
        } catch {
            // Keep the unreadable file instead of overwriting it with the next change.
            let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
            let backup = fileURL.deletingLastPathComponent()
                .appendingPathComponent("\(fileURL.lastPathComponent).corrupt-\(stamp)")
            var problem = "Couldn't read \(fileURL.lastPathComponent) (\(error.localizedDescription)); restart policies start empty."
            do {
                try FileManager.default.moveItem(at: fileURL, to: backup)
                problem += " The old file was kept as \(backup.lastPathComponent)."
            } catch {
                problem += " Moving it aside failed too: \(error.localizedDescription)"
            }
            loadProblem = problem
            StructuredLogger.shared.log(.error, subsystem: "Containers", problem)
        }
    }

    public func policy(for id: String) -> RestartPolicy {
        entries[id]?.policy ?? .no
    }

    /// Policies Låda applies itself (not those handed to the runtime with `--restart`).
    public var supervisedPolicies: [String: RestartPolicy] {
        entries.filter { !$0.value.handledByRuntime }.mapValues(\.policy)
    }

    public func setPolicy(_ policy: RestartPolicy, for id: String, handledByRuntime: Bool = false, createdAt: Date? = nil) {
        if policy == .no {
            guard entries[id] != nil || userStopped.contains(id) else { return }
            entries[id] = nil
            userStopped.remove(id)
        } else {
            let entry = Entry(policy: policy, handledByRuntime: handledByRuntime, createdAt: createdAt ?? entries[id]?.createdAt)
            guard entries[id] != entry else { return }
            entries[id] = entry
        }
        save()
    }

    /// Only containers with a policy are remembered.
    public func setUserStopped(_ stopped: Bool, for id: String) {
        guard entries[id] != nil, stopped != userStopped.contains(id) else { return }
        if stopped { userStopped.insert(id) } else { userStopped.remove(id) }
        save()
    }

    public func remove(_ id: String) {
        setPolicy(.no, for: id)
    }

    /// Matches the entries to a complete container list from the runtime: entries for
    /// containers that are gone, or that were re-created under the same name (another creation
    /// date), are dropped; new entries learn their container's creation date.
    public func reconcile(with containers: [ContainerModel]) {
        let byID = Dictionary(containers.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var changed = false
        for (id, entry) in entries {
            guard let container = byID[id] else {
                entries[id] = nil
                userStopped.remove(id)
                changed = true
                continue
            }
            if let recorded = entry.createdAt {
                if abs(recorded.timeIntervalSince(container.creationDate)) > 1 {
                    entries[id] = nil
                    userStopped.remove(id)
                    changed = true
                }
            } else {
                entries[id]?.createdAt = container.creationDate
                changed = true
            }
        }
        if changed { save() }
    }

    private func save() {
        let contents = FileContents(policies: entries, stoppedByUser: userStopped.sorted())
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            let data = try encoder.encode(contents)
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            let message = "Couldn't save restart policies to \(fileURL.path): \(error.localizedDescription)"
            StructuredLogger.shared.log(.error, subsystem: "Containers", message)
            onSaveFailure?(message)
        }
    }
}
