import XCTest
@testable import Lada

final class ImageLibraryCardModelTests: XCTestCase {
    private func item(
        slug: String = "nginx",
        stars: Int = 21_400,
        pulls: Int64 = 13_500_000_000,
        official: Bool = false,
        verified: Bool = false,
        architectures: [String] = ["arm64", "amd64"],
        tags: [String] = ["latest"],
        ports: [PortMapping] = []
    ) -> DockerHubRepositoryItem {
        DockerHubRepositoryItem(
            slug: slug,
            name: slug,
            description: "Test image",
            starCount: stars,
            pullCount: pulls,
            isOfficial: official,
            isVerifiedPublisher: verified,
            architectures: architectures,
            availableTags: tags,
            recommendedPorts: ports
        )
    }

    func testOfficialImageHasNoBadge() {
        let model = ImageLibraryCardModel(item: item(official: true), pulledReferences: [])
        XCTAssertNil(model.badge)
    }

    func testVerifiedPublisherBadge() {
        let model = ImageLibraryCardModel(item: item(verified: true), pulledReferences: [])
        XCTAssertEqual(model.badge, .verified)
        XCTAssertEqual(ImageLibraryCardModel.Badge.verified.title, "Verified")
    }

    func testAmd64OnlyWarns() {
        let model = ImageLibraryCardModel(item: item(verified: true, architectures: ["amd64"]), pulledReferences: [])
        XCTAssertEqual(model.badge, .amd64Only)
        XCTAssertEqual(ImageLibraryCardModel.Badge.amd64Only.title, "amd64 only · slow")
    }

    func testMetaLineFormats() {
        let port = PortMapping(hostPort: 8080, containerPort: 80)
        XCTAssertEqual(
            ImageLibraryCardModel(item: item(ports: [port]), pulledReferences: []).metaLine,
            "★ 21.4k · 13.5B+ pulls · :8080"
        )
        XCTAssertEqual(
            ImageLibraryCardModel(item: item(), pulledReferences: []).metaLine,
            "★ 21.4k · 13.5B+ pulls"
        )
    }

    func testRecommendedTagIsFirstAvailable() {
        let model = ImageLibraryCardModel(item: item(tags: ["latest", "1.27"]), pulledReferences: [])
        XCTAssertEqual(model.recommendedTag, "latest")
        XCTAssertEqual(model.otherTags, ["1.27"])
        let empty = ImageLibraryCardModel(item: item(tags: []), pulledReferences: [])
        XCTAssertEqual(empty.recommendedTag, "latest")
        XCTAssertEqual(empty.otherTags, [])
    }

    func testPulledMatchesNameAndTag() {
        let nginx = item(official: true, tags: ["1.27", "latest"])
        XCTAssertTrue(ImageLibraryCardModel(item: nginx, pulledReferences: ["docker.io/library/nginx:1.27"]).isPulled)
        XCTAssertTrue(ImageLibraryCardModel(item: nginx, pulledReferences: ["nginx:1.27"]).isPulled)
        XCTAssertFalse(ImageLibraryCardModel(item: nginx, pulledReferences: ["docker.io/library/nginx:latest"]).isPulled)
        XCTAssertFalse(ImageLibraryCardModel(item: nginx, pulledReferences: ["docker.io/library/mynginx:1.27"]).isPulled)
    }
}
