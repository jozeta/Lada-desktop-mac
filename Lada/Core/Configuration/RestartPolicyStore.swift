import Foundation

/// Restart policies Låda keeps per container ID in `restart-policies.json` (Application Support),
/// plus the containers with a policy that the user stopped in Låda (for `unlessStopped`).
public final class RestartPolicyStore: ObservableObject {
    public struct Entry: Codable, Equatable, Sendable {
        public var policy: RestartPolicy
        /// Created with `--restart`: the runtime restarts it, so Låda's supervisor leaves it alone.
        public var handledByRuntime: Bool
    }

    private struct FileContents: Codable {
        var policies: [String: Entry] = [:]
        var stoppedByUser: [String] = []
    }

    public let fileURL: URL
    @Published public private(set) var entries: [String: Entry] = [:]
    @Published public private(set) var userStopped: Set<String> = []

    public init(fileURL: URL) {
        self.fileURL = fileURL
        if let data = try? Data(contentsOf: fileURL),
           let contents = try? JSONDecoder().decode(FileContents.self, from: data) {
            entries = contents.policies
            userStopped = Set(contents.stoppedByUser).intersection(contents.policies.keys)
        }
    }

    public func policy(for id: String) -> RestartPolicy {
        entries[id]?.policy ?? .no
    }

    /// Policies Låda applies itself (not those handed to the runtime with `--restart`).
    public var supervisedPolicies: [String: RestartPolicy] {
        entries.filter { !$0.value.handledByRuntime }.mapValues(\.policy)
    }

    public func setPolicy(_ policy: RestartPolicy, for id: String, handledByRuntime: Bool = false) {
        if policy == .no {
            guard entries[id] != nil || userStopped.contains(id) else { return }
            entries[id] = nil
            userStopped.remove(id)
        } else {
            let entry = Entry(policy: policy, handledByRuntime: handledByRuntime)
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

    private func save() {
        let contents = FileContents(policies: entries, stoppedByUser: userStopped.sorted())
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(contents) else { return }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: .atomic)
    }
}
