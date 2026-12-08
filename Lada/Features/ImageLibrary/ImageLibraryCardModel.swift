import Foundation

/// What an Image Library card shows, derived from a catalog item. Kept free of SwiftUI so it is unit tested.
struct ImageLibraryCardModel: Equatable {
    enum Badge: Equatable {
        case verified
        case amd64Only

        var title: String {
            switch self {
            case .verified: return "Verified"
            case .amd64Only: return "amd64 only · slow"
            }
        }
    }

    let badge: Badge?
    let metaLine: String
    let recommendedTag: String
    let otherTags: [String]
    let isPulled: Bool

    /// - Parameter pulledReferences: full references of the images already on this Mac.
    init(item: DockerHubRepositoryItem, pulledReferences: Set<String>) {
        if !item.architectures.contains("arm64") {
            badge = .amd64Only
        } else if item.isVerifiedPublisher && !item.isOfficial {
            badge = .verified
        } else {
            badge = nil
        }

        var meta = "★ \(item.formattedStarCount) · \(item.formattedPullCount) pulls"
        if let port = item.recommendedPorts.first {
            meta += " · :\(port.hostPort)"
        }
        metaLine = meta

        let tags = item.availableTags
        recommendedTag = tags.first ?? "latest"
        otherTags = Array(tags.dropFirst())

        let reference = item.imageReference(forTag: recommendedTag)
        isPulled = pulledReferences.contains { $0 == reference || $0.hasSuffix("/" + reference) }
    }
}
