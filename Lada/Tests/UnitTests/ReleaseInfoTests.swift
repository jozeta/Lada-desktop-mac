import XCTest
@testable import Lada

/// Decoding of GitHub's `releases/latest` response and the choice of the download asset.
final class ReleaseInfoTests: XCTestCase {
    /// The shape of `GET /repos/jozeta/Lada-desktop-mac/releases/latest`, trimmed to the keys Låda
    /// reads plus keys it ignores (`id`, `draft`, `content_type`, `unexpected_field`).
    private let latestJSON = """
    {
      "id": 432388441,
      "html_url": "https://github.com/jozeta/Lada-desktop-mac/releases/tag/v1.8.1",
      "tag_name": "v1.8.1",
      "name": "Låda v1.8.1",
      "draft": false,
      "body": "Låda 1.8.1 for Apple's `container` runtime.",
      "unexpected_field": {"nested": [1, 2, 3]},
      "assets": [
        {
          "name": "Lada-1.8.1-macOS-arm64.zip",
          "content_type": "application/zip",
          "size": 5272398,
          "browser_download_url": "https://github.com/jozeta/Lada-desktop-mac/releases/download/v1.8.1/Lada-1.8.1-macOS-arm64.zip"
        },
        {
          "name": "Lada-1.8.1.dmg",
          "content_type": "application/x-apple-diskimage",
          "size": 6112654,
          "browser_download_url": "https://github.com/jozeta/Lada-desktop-mac/releases/download/v1.8.1/Lada-1.8.1.dmg"
        }
      ]
    }
    """

    private func release(tag: String = "v1.18.0", assets: [ReleaseInfo.Asset]) -> ReleaseInfo {
        ReleaseInfo(
            tagName: tag,
            name: "Låda \(tag)",
            body: nil,
            htmlURL: URL(string: "https://github.com/jozeta/Lada-desktop-mac/releases/tag/\(tag)")!,
            assets: assets
        )
    }

    private func asset(_ name: String, size: Int64 = 5_000_000, url: String? = nil) -> ReleaseInfo.Asset {
        ReleaseInfo.Asset(
            name: name,
            browserDownloadURL: URL(string: url ?? "https://github.com/jozeta/Lada-desktop-mac/releases/download/v1.18.0/\(name)")!,
            size: size
        )
    }

    func testDecodesTrimmedRealResponse() throws {
        let info = try JSONDecoder().decode(ReleaseInfo.self, from: Data(latestJSON.utf8))
        XCTAssertEqual(info.tagName, "v1.8.1")
        XCTAssertEqual(info.name, "Låda v1.8.1")
        XCTAssertEqual(info.body, "Låda 1.8.1 for Apple's `container` runtime.")
        XCTAssertEqual(info.htmlURL.absoluteString, "https://github.com/jozeta/Lada-desktop-mac/releases/tag/v1.8.1")
        XCTAssertEqual(info.assets.count, 2)
        XCTAssertEqual(info.assets[0].name, "Lada-1.8.1-macOS-arm64.zip")
        XCTAssertEqual(info.assets[0].size, 5_272_398)
        XCTAssertEqual(info.version, SemanticVersion(major: 1, minor: 8, patch: 1))
        XCTAssertEqual(info.asset(forVersion: SemanticVersion(major: 1, minor: 8, patch: 1))?.name, "Lada-1.8.1-macOS-arm64.zip")
    }

    func testDecodesNullNameAndBody() throws {
        let json = """
        {"tag_name": "v2.0.0", "name": null, "body": null,
         "html_url": "https://github.com/jozeta/Lada-desktop-mac/releases/tag/v2.0.0", "assets": []}
        """
        let info = try JSONDecoder().decode(ReleaseInfo.self, from: Data(json.utf8))
        XCTAssertNil(info.name)
        XCTAssertNil(info.body)
        XCTAssertTrue(info.assets.isEmpty)
    }

    func testVersionStripsV() {
        XCTAssertEqual(release(tag: "v1.18.0", assets: []).version, SemanticVersion(major: 1, minor: 18, patch: 0))
        XCTAssertEqual(release(tag: "1.18.0", assets: []).version, SemanticVersion(major: 1, minor: 18, patch: 0))
        XCTAssertNil(release(tag: "latest", assets: []).version)
        XCTAssertNil(release(tag: "release-v1.18.0", assets: []).version)
    }

    func testAssetExactName() {
        let info = release(assets: [
            asset("Lada-1.18.0.dmg"),
            asset("Lada-1.18.0-macOS-arm64.zip.sig"),
            asset("Lada-1.18.0-macOS-arm64.zip"),
            asset("Lada-1.18.0-macOS-arm64.zip.zip")
        ])
        let picked = info.asset(forVersion: SemanticVersion(major: 1, minor: 18, patch: 0))
        XCTAssertEqual(picked?.name, "Lada-1.18.0-macOS-arm64.zip")
        XCTAssertNil(release(assets: [asset("Lada-1.18.0.dmg")]).asset(forVersion: SemanticVersion(major: 1, minor: 18, patch: 0)))
    }

    func testAssetTooLargeRejected() {
        let v = SemanticVersion(major: 1, minor: 18, patch: 0)
        XCTAssertNil(release(assets: [asset("Lada-1.18.0-macOS-arm64.zip", size: 401 * 1_024 * 1_024)]).asset(forVersion: v))
        XCTAssertNotNil(release(assets: [asset("Lada-1.18.0-macOS-arm64.zip", size: 400 * 1_024 * 1_024)]).asset(forVersion: v))
        XCTAssertNil(release(assets: [asset("Lada-1.18.0-macOS-arm64.zip", size: 0)]).asset(forVersion: v))
    }

    func testAssetOtherHostRejected() {
        let v = SemanticVersion(major: 1, minor: 18, patch: 0)
        let name = "Lada-1.18.0-macOS-arm64.zip"
        for bad in [
            "http://github.com/jozeta/Lada-desktop-mac/releases/download/v1.18.0/\(name)",
            "https://evil.example/\(name)",
            "https://github.com.evil.example/\(name)",
            "https://user:pass@github.com/\(name)",
            "https://github.com:8443/\(name)",
            "file:///tmp/\(name)"
        ] {
            XCTAssertNil(release(assets: [asset(name, url: bad)]).asset(forVersion: v), bad)
        }
        XCTAssertNotNil(release(assets: [asset(name, url: "https://objects.githubusercontent.com/x/\(name)")]).asset(forVersion: v))
    }

    func testAllowedUpdateURL() {
        XCTAssertTrue(ReleaseInfo.isAllowedUpdateURL(URL(string: "https://api.github.com/repos/jozeta/Lada-desktop-mac/releases/latest")!))
        XCTAssertTrue(ReleaseInfo.isAllowedUpdateURL(URL(string: "https://release-assets.githubusercontent.com/a")!))
        XCTAssertTrue(ReleaseInfo.isAllowedUpdateURL(URL(string: "https://GitHub.com/a")!))
        XCTAssertFalse(ReleaseInfo.isAllowedUpdateURL(URL(string: "http://api.github.com/a")!))
        XCTAssertFalse(ReleaseInfo.isAllowedUpdateURL(URL(string: "https://raw.githubusercontent.com/a")!))
    }
}
