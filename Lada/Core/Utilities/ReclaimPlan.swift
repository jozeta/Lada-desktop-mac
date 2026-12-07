import Foundation

/// What "Reclaim space" would remove, worked out on the Mac from the lists Låda already has. The
/// runtime has no dry run, so this is the preview, and Låda deletes exactly these items one by one
/// (no `prune` command), after checking each is still unused.
public struct ReclaimPlan: Equatable, Sendable {
    /// Stopped containers (`container prune`). Running containers are never listed.
    public let stoppedContainers: [ContainerModel]
    /// Images no container uses: dangling ones only, or every unused one with "all unused".
    public let images: [ImageModel]
    /// Volumes no container mounts.
    public let volumes: [VolumeModel]
    /// Networks no container is attached to, never `default`.
    public let networks: [NetworkModel]
    /// Some container reported no mount information, so Låda can't tell which volumes are free and
    /// lists none (the safe side).
    public let volumeInfoIncomplete: Bool

    public var isEmpty: Bool { stoppedContainers.isEmpty && images.isEmpty && volumes.isEmpty && networks.isEmpty }

    public static func make(containers: [ContainerModel], images: [ImageModel], volumes: [VolumeModel],
                            networks: [NetworkModel], includeAllUnusedImages: Bool,
                            protectedImageReferences: [String] = [],
                            protectedVolumeNames: [String] = []) -> ReclaimPlan {
        // Any container, stopped ones too, keeps its image, volumes and networks: the prunes run
        // images, volumes and networks first and stopped containers last, so this preview is what
        // those prunes will find.
        // Containers the runtime manages itself (BuildKit builder, machine VMs) are never listed, but
        // they still count as users of images, volumes and networks.
        let stopped = containers.filter { ($0.state == .stopped || $0.state == .exited) && !$0.isRuntimeManaged }
        let unusedImages = images.filter { image in
            !Self.isInfrastructure(image, protectedReferences: protectedImageReferences) &&
            !containers.contains { ImageReferenceMatch.isUsed(imageReference: image.fullReference, digest: image.digest, by: $0) }
        }
        let imagesToRemove = includeAllUnusedImages ? unusedImages : unusedImages.filter(Self.isDangling)

        let incomplete = containers.contains { $0.rawInspectJSON == nil && $0.configuration.mounts.isEmpty }
        let mounted = Set(containers.flatMap(\.configuration.mounts).filter { $0.kind == .volume }.map { $0.volumeName ?? $0.source })
        let freeVolumes = incomplete ? [] : volumes.filter { !mounted.contains($0.name) && !protectedVolumeNames.contains($0.name) }

        let attached = Set(containers.flatMap { c in c.networks.map(\.network) + c.configuration.configuredNetworks })
        let freeNetworks = networks.filter { $0.name != "default" && !$0.isBuiltin && !attached.contains($0.name) }

        return ReclaimPlan(stoppedContainers: stopped, images: imagesToRemove, volumes: freeVolumes,
                           networks: freeNetworks, volumeInfoIncomplete: incomplete)
    }

    /// Every listed item of the chosen steps, in the order they are deleted.
    public func items(for steps: Set<ReclaimStep>) -> [ReclaimItem] {
        var list: [ReclaimItem] = []
        for step in ReclaimStep.allCases where steps.contains(step) {
            switch step {
            case .images: list += images.map { ReclaimItem(step: .images, target: Self.deleteTarget($0), label: $0.fullReference) }
            case .volumes: list += volumes.map { ReclaimItem(step: .volumes, target: $0.name, label: $0.name) }
            case .networks: list += networks.map { ReclaimItem(step: .networks, target: $0.name, label: $0.name) }
            case .containers: list += stoppedContainers.map { ReclaimItem(step: .containers, target: $0.id, label: $0.id) }
            }
        }
        return list
    }

    /// Splits what the user confirmed into what is still safe to delete and what is no longer
    /// listed (deleted, started or used meanwhile). Never returns an item that was not confirmed.
    public static func recheck(confirmed: [ReclaimItem], fresh: ReclaimPlan) -> (delete: [ReclaimItem], skipped: [ReclaimItem]) {
        let still = Set(fresh.items(for: Set(ReclaimStep.allCases)))
        return (confirmed.filter { still.contains($0) }, confirmed.filter { !still.contains($0) })
    }

    /// `image delete` takes references only, never digests.
    static func deleteTarget(_ image: ImageModel) -> String { image.fullReference }

    /// Repositories of the images the runtime itself needs: the init image every container VM boots
    /// from and the BuildKit builder. Never listed, whatever the tag.
    static let infrastructureRepositories: [String] = [
        "ghcr.io/apple/containerization/vminit",
        "ghcr.io/apple/container-builder-shim/builder"
    ]
    /// Anything else Apple publishes under this path (kernel, init) is runtime infrastructure too.
    static let infrastructurePrefix = "ghcr.io/apple/containerization/"

    /// `docker.io/library/nginx` for `nginx:1.27` (no tag, no digest).
    static func repository(of reference: String) -> String {
        var normalized = ImageReferenceMatch.normalized(reference)
        if let at = normalized.firstIndex(of: "@") { normalized = String(normalized[..<at]) }
        if let colon = normalized.lastIndex(of: ":"), !normalized[colon...].contains("/") {
            normalized = String(normalized[..<colon])
        }
        return normalized
    }

    static func isInfrastructure(_ image: ImageModel, protectedReferences: [String]) -> Bool {
        let repo = repository(of: image.fullReference)
        if repo.hasPrefix(infrastructurePrefix) { return true }
        let protected = Set((infrastructureRepositories + protectedReferences.filter { !$0.isEmpty }.map(repository(of:))))
        return protected.contains(repo)
    }

    /// An image with no tag (`<none>`).
    static func isDangling(_ image: ImageModel) -> Bool {
        image.tag.isEmpty || image.tag == "<none>" || image.fullReference.contains("<none>")
    }
}

/// One thing the wizard deletes.
public struct ReclaimItem: Hashable, Sendable {
    public let step: ReclaimStep
    /// What is passed to the delete command (container id, image reference or digest, name).
    public let target: String
    public let label: String
}

/// One kind of deletion in the wizard, in the order they run.
public enum ReclaimStep: CaseIterable, Hashable, Sendable {
    case images, volumes, networks, containers

    public var category: String {
        switch self {
        case .images: return "Images"
        case .volumes: return "Volumes"
        case .networks: return "Networks"
        case .containers: return "Containers"
        }
    }

    public var title: String {
        switch self {
        case .images: return "Reclaim: delete unused images"
        case .volumes: return "Reclaim: delete unused volumes"
        case .networks: return "Reclaim: delete unused networks"
        case .containers: return "Reclaim: delete stopped containers"
        }
    }

    /// The delete command for these targets (Låda runs it once per item).
    public func arguments(targets: [String]) -> [String] {
        switch self {
        case .images: return ["image", "delete"] + targets
        case .volumes: return ["volume", "delete"] + targets
        case .networks: return ["network", "delete"] + targets
        case .containers: return ["delete"] + targets
        }
    }
}
