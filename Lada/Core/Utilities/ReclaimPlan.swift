import Foundation

/// What "Reclaim space" would remove, worked out on the Mac from the lists Låda already has. The
/// runtime has no dry run, so this is the preview; each prune then removes everything of its kind
/// that the runtime itself finds unused, which is what this list mirrors.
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
                            networks: [NetworkModel], includeAllUnusedImages: Bool) -> ReclaimPlan {
        // Any container, stopped ones too, keeps its image, volumes and networks: the prunes run
        // images, volumes and networks first and stopped containers last, so this preview is what
        // those prunes will find.
        let stopped = containers.filter { $0.state == .stopped || $0.state == .exited }
        let unusedImages = images.filter { image in
            !containers.contains { ImageReferenceMatch.isUsed(imageReference: image.fullReference, digest: image.digest, by: $0) }
        }
        let imagesToRemove = includeAllUnusedImages ? unusedImages : unusedImages.filter(Self.isDangling)

        let incomplete = containers.contains { $0.rawInspectJSON == nil && $0.configuration.mounts.isEmpty }
        let mounted = Set(containers.flatMap(\.configuration.mounts).filter { $0.kind == .volume }.map { $0.volumeName ?? $0.source })
        let freeVolumes = incomplete ? [] : volumes.filter { !mounted.contains($0.name) }

        let attached = Set(containers.flatMap { c in c.networks.map(\.network) + c.configuration.configuredNetworks })
        let freeNetworks = networks.filter { $0.name != "default" && !$0.isBuiltin && !attached.contains($0.name) }

        return ReclaimPlan(stoppedContainers: stopped, images: imagesToRemove, volumes: freeVolumes,
                           networks: freeNetworks, volumeInfoIncomplete: incomplete)
    }

    /// An image with no tag (`<none>`).
    static func isDangling(_ image: ImageModel) -> Bool {
        image.tag.isEmpty || image.tag == "<none>" || image.fullReference.contains("<none>")
    }
}

/// One prune of the wizard, in the order they run.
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

    public func title(allUnusedImages: Bool) -> String {
        switch self {
        case .images: return allUnusedImages ? "Reclaim: prune unused images" : "Reclaim: prune dangling images"
        case .volumes: return "Reclaim: prune unused volumes"
        case .networks: return "Reclaim: prune unused networks"
        case .containers: return "Reclaim: prune stopped containers"
        }
    }

    public func arguments(allUnusedImages: Bool) -> [String] {
        switch self {
        case .images: return allUnusedImages ? ["image", "prune", "-a"] : ["image", "prune"]
        case .volumes: return ["volume", "prune"]
        case .networks: return ["network", "prune"]
        case .containers: return ["prune"]
        }
    }

    public func command(allUnusedImages: Bool) -> String {
        "container " + arguments(allUnusedImages: allUnusedImages).joined(separator: " ")
    }
}
