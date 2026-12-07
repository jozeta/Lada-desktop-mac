import Foundation

/// The order to start containers in, so a stack's dependencies come up before the services that
/// need them.
public enum StackStartOrder {
    /// Set by Låda on stack containers: the service's `depends_on`, comma-separated.
    public static let dependsOnLabel = "com.lada.compose.depends_on"

    /// Images that other services typically wait for, used for stack containers created before the
    /// `depends_on` label existed.
    private static let dataServiceRepositories: Set<String> = [
        "postgres", "postgresql", "mysql", "mariadb", "mongo", "mongodb", "redis", "valkey", "memcached",
        "rabbitmq", "nats", "elasticsearch", "opensearch", "cassandra", "clickhouse", "minio", "etcd", "kafka", "zookeeper"
    ]

    /// `containers` reordered so each comes after the stack members it depends on. Containers
    /// outside a stack keep their place relative to each other; cycles and unknown names don't drop
    /// anything.
    public static func order(_ containers: [ContainerModel]) -> [ContainerModel] {
        let indexByKey: [String: Int] = Dictionary(
            containers.enumerated().compactMap { index, c in key(for: c).map { ($0, index) } },
            uniquingKeysWith: { first, _ in first }
        )
        var deps: [Set<Int>] = containers.map { _ in [] }
        for (index, container) in containers.enumerated() {
            guard let project = container.composeProject else { continue }
            let labels = container.configuration.labels
            let siblings = containers.indices.filter { $0 != index && containers[$0].composeProject == project }
            if let declared = labels[dependsOnLabel] {
                for name in declared.split(separator: ",") {
                    if let dep = indexByKey["\(project)/\(name.trimmingCharacters(in: .whitespaces))"], dep != index {
                        deps[index].insert(dep)
                    }
                }
            } else if !siblings.contains(where: { containers[$0].configuration.labels[dependsOnLabel] != nil }),
                      !isDataService(container) {
                deps[index].formUnion(siblings.filter { isDataService(containers[$0]) })
            }
        }

        // Kahn's algorithm, always taking the earliest ready container to keep the list order.
        var result: [ContainerModel] = []
        var done = Set<Int>()
        while done.count < containers.count {
            let next = containers.indices.first { !done.contains($0) && deps[$0].isSubset(of: done) }
                ?? containers.indices.first { !done.contains($0) }!   // a cycle: take the earliest
            done.insert(next)
            result.append(containers[next])
        }
        return result
    }

    private static func key(for container: ContainerModel) -> String? {
        guard let project = container.composeProject,
              let service = container.configuration.labels["com.lada.compose.service"] else { return nil }
        return "\(project)/\(service)"
    }

    static func isDataService(_ container: ContainerModel) -> Bool {
        var repo = container.imageReference.lowercased()
        if let at = repo.firstIndex(of: "@") { repo = String(repo[..<at]) }
        if let slash = repo.lastIndex(of: "/") { repo = String(repo[repo.index(after: slash)...]) }
        if let colon = repo.firstIndex(of: ":") { repo = String(repo[..<colon]) }
        return dataServiceRepositories.contains(repo)
    }
}

/// Whether a container uses a local image: same normalised reference, or same digest.
public enum ImageReferenceMatch {
    /// `nginx` → `docker.io/library/nginx:latest`, `bitnami/redis:7` → `docker.io/bitnami/redis:7`.
    /// Digest references (`name@sha256:…`) keep their digest instead of a tag.
    public static func normalized(_ reference: String) -> String {
        var ref = reference.trimmingCharacters(in: .whitespaces).lowercased()
        var digest = ""
        if let at = ref.firstIndex(of: "@") {
            digest = String(ref[at...])
            ref = String(ref[..<at])
        }
        var components = ref.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        let first = components.first ?? ""
        let hasRegistry = components.count > 1 && (first.contains(".") || first.contains(":") || first == "localhost")
        var registry = "docker.io"
        if hasRegistry { registry = components.removeFirst() }
        if registry == "docker.io", components.count == 1 { components.insert("library", at: 0) }
        var path = components.joined(separator: "/")
        let lastPart = components.last ?? ""
        if digest.isEmpty, !lastPart.contains(":") { path += ":latest" }
        return "\(registry)/\(path)\(digest)"
    }

    public static func isUsed(imageReference: String, digest: String, by container: ContainerModel) -> Bool {
        if !digest.isEmpty, container.imageDigest == digest { return true }
        return normalized(container.imageReference) == normalized(imageReference)
    }
}
