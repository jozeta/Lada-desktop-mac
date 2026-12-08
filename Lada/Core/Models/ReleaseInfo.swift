import Foundation

/// A Låda release on GitHub, as returned by `GET /repos/jozeta/Lada-desktop-mac/releases/latest`.
///
/// The response is untrusted: only the keys below are decoded, and the download is chosen by exact
/// name, size cap and host (`asset(forVersion:)`).
public struct ReleaseInfo: Decodable, Sendable, Equatable {
    public struct Asset: Decodable, Sendable, Equatable {
        public let name: String
        public let browserDownloadURL: URL
        public let size: Int64

        public init(name: String, browserDownloadURL: URL, size: Int64) {
            self.name = name
            self.browserDownloadURL = browserDownloadURL
            self.size = size
        }

        enum CodingKeys: String, CodingKey {
            case name
            case browserDownloadURL = "browser_download_url"
            case size
        }
    }

    public let tagName: String
    public let name: String?
    /// Release notes as written on GitHub (Markdown source); show as plain text only.
    public let body: String?
    public let htmlURL: URL
    public let assets: [Asset]

    public init(tagName: String, name: String?, body: String?, htmlURL: URL, assets: [Asset]) {
        self.tagName = tagName
        self.name = name
        self.body = body
        self.htmlURL = htmlURL
        self.assets = assets
    }

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case name
        case body
        case htmlURL = "html_url"
        case assets
    }

    /// Where the newest published (non-draft, non-pre-release) release is read from.
    public static let latestReleaseURL = URL(string: "https://api.github.com/repos/jozeta/Lada-desktop-mac/releases/latest")!

    /// Hosts the updater talks to, including the hosts GitHub redirects asset downloads to.
    public static let allowedHosts: Set<String> = [
        "api.github.com",
        "github.com",
        "objects.githubusercontent.com",
        "release-assets.githubusercontent.com"
    ]

    /// The largest download accepted (400 MB).
    public static let maxAssetBytes: Int64 = 400 * 1_024 * 1_024

    /// The tag as a version: `v1.18.0` and `1.18.0` both give 1.18.0; anything else gives nil.
    public var version: SemanticVersion? {
        let raw = tagName.hasPrefix("v") ? String(tagName.dropFirst()) : tagName
        guard raw.range(of: #"^\d+\.\d+\.\d+(-[0-9A-Za-z.-]+)?$"#, options: .regularExpression) != nil else {
            return nil
        }
        return SemanticVersion(parsing: raw)
    }

    /// The zip `Scripts/package-app.sh` produces for `version`: exact name
    /// `Lada-<version>-macOS-arm64.zip`, at most 400 MB, on an allowed HTTPS host.
    public func asset(forVersion version: SemanticVersion) -> Asset? {
        let expected = Self.assetName(for: version)
        return assets.first { asset in
            asset.name == expected
                && asset.size > 0
                && asset.size <= Self.maxAssetBytes
                && Self.isAllowedUpdateURL(asset.browserDownloadURL)
        }
    }

    public static func assetName(for version: SemanticVersion) -> String {
        "Lada-\(version)-macOS-arm64.zip"
    }

    /// HTTPS on the default port, no credentials, host in `allowedHosts`.
    public static func isAllowedUpdateURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased(),
              allowedHosts.contains(host),
              url.user == nil, url.password == nil,
              url.port == nil || url.port == 443 else {
            return false
        }
        return true
    }
}
