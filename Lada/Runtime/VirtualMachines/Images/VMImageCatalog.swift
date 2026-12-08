import Foundation

/// A published hash for a catalog image. Apple publishes only SHA-1; Linux distributions publish SHA-256.
public enum ImageChecksum: Codable, Equatable, Sendable {
    case sha256(String)
    case sha1(String)
}

/// One downloadable installer image, fully resolved (URL, file name and hash known).
public struct VMImageCatalogEntry: Codable, Equatable, Identifiable, Sendable {
    /// Stable catalog id, for example `ubuntu-26.04-desktop` or `macos-15.6.1-24G90`.
    public var id: String
    public var kind: VMKind
    public var displayName: String
    public var version: String
    public var build: String?
    public var downloadURL: URL
    public var fileName: String
    /// Only set when the source reports it; never guessed.
    public var sizeBytes: Int64?
    public var checksum: ImageChecksum
}

/// A Linux distribution image that is resolved at runtime from the distribution's checksum file,
/// so point releases do not break download URLs.
struct LinuxImageSource: Sendable {
    var id: String
    var displayName: String
    /// `nil` when the checksum file name has to be found by listing `folderURL` (Fedora: `*-CHECKSUM`).
    var checksumListURL: URL?
    /// Folder holding the images; the download URL is this folder plus the file name.
    var folderURL: URL
    /// Regular expression the whole file name must match.
    var filePattern: String

    // swiftlint:disable force_unwrapping
    static let all: [LinuxImageSource] = [
        LinuxImageSource(
            id: "ubuntu-26.04-desktop",
            displayName: "Ubuntu 26.04 LTS Desktop",
            checksumListURL: URL(string: "https://cdimage.ubuntu.com/ubuntu/releases/26.04/release/SHA256SUMS")!,
            folderURL: URL(string: "https://cdimage.ubuntu.com/ubuntu/releases/26.04/release/")!,
            filePattern: #"ubuntu-26.04(\.\d+)?-desktop-arm64.iso"#),
        LinuxImageSource(
            id: "ubuntu-26.04-server",
            displayName: "Ubuntu 26.04 LTS Server",
            checksumListURL: URL(string: "https://cdimage.ubuntu.com/ubuntu/releases/26.04/release/SHA256SUMS")!,
            folderURL: URL(string: "https://cdimage.ubuntu.com/ubuntu/releases/26.04/release/")!,
            filePattern: #"ubuntu-26.04(\.\d+)?-live-server-arm64.iso"#),
        LinuxImageSource(
            id: "ubuntu-24.04-server",
            displayName: "Ubuntu 24.04 LTS Server",
            checksumListURL: URL(string: "https://cdimage.ubuntu.com/ubuntu/releases/24.04/release/SHA256SUMS")!,
            folderURL: URL(string: "https://cdimage.ubuntu.com/ubuntu/releases/24.04/release/")!,
            filePattern: #"ubuntu-24.04(\.\d+)?-live-server-arm64.iso"#),
        LinuxImageSource(
            id: "fedora-workstation-43",
            displayName: "Fedora Workstation 43",
            checksumListURL: nil,
            folderURL: URL(string: "https://download.fedoraproject.org/pub/fedora/linux/releases/43/Workstation/aarch64/iso/")!,
            filePattern: #"Fedora-Workstation-Live-43-[\d.]+\.aarch64\.iso"#),
        LinuxImageSource(
            id: "debian-13-netinst",
            displayName: "Debian 13 (netinst)",
            checksumListURL: URL(string: "https://cdimage.debian.org/debian-cd/current/arm64/iso-cd/SHA256SUMS")!,
            folderURL: URL(string: "https://cdimage.debian.org/debian-cd/current/arm64/iso-cd/")!,
            filePattern: #"debian-13(\.\d+)*-arm64-netinst.iso"#)
    ]
    // swiftlint:enable force_unwrapping
}

/// Picks the newest image of a source from a parsed checksum list.
enum LinuxCatalogResolver {
    static func newest(
        in list: [(fileName: String, sha256: String)],
        matching pattern: String
    ) -> (fileName: String, sha256: String)? {
        guard let regex = try? NSRegularExpression(pattern: "^(?:\(pattern))$") else { return nil }
        let matches = list.filter { item in
            !item.fileName.contains("/")
                && regex.firstMatch(in: item.fileName, range: NSRange(item.fileName.startIndex..., in: item.fileName)) != nil
        }
        return matches.max { compare(numbers(in: $0.fileName), numbers(in: $1.fileName)) }
    }

    /// Digit runs of a name, so `24.04.5` reads as `[24, 4, 5]`. The architecture suffix is dropped
    /// first, or the `64` of `arm64` would outrank a point release.
    static func numbers(in name: String) -> [Int] {
        name.replacingOccurrences(of: "aarch64", with: "").replacingOccurrences(of: "arm64", with: "")
            .split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
    }

    /// True when `lhs` is older than `rhs`; with equal prefixes the longer list is newer.
    static func compare(_ lhs: [Int], _ rhs: [Int]) -> Bool {
        for (left, right) in zip(lhs, rhs) where left != right { return left < right }
        return lhs.count < rhs.count
    }
}
