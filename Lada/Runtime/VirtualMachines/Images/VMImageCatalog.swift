import Foundation

/// A published hash for a catalog image. Apple publishes only SHA-1; Linux distributions publish
/// SHA-256 (openSUSE Leap only SHA-512).
public enum ImageChecksum: Codable, Equatable, Sendable {
    case sha256(String)
    case sha1(String)
    case sha512(String)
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
    /// Where the published hashes are.
    enum Checksums: Equatable, Sendable {
        /// One checksum file. NixOS and openSUSE answer with a redirect within their own servers
        /// (`VMImageNetworkPolicy.trustAnchorRedirects`); the image is then taken from the folder
        /// the checksum file came from.
        case list(URL)
        /// A `*-CHECKSUM` file found by listing `folderURL` (Fedora).
        case folderChecksumFile
        /// The newest image in the listing of `folderURL`, with its own `<image><suffix>` file (Alpine).
        case perFile(suffix: String)
    }

    enum Algorithm: Equatable, Sendable { case sha256, sha512 }

    var id: String
    var displayName: String
    var checksum: Checksums
    var algorithm: Algorithm = .sha256
    /// Folder holding the images; the download URL is this folder plus the file name.
    var folderURL: URL
    /// Regular expression the whole file name must match.
    var filePattern: String

    var checksumListURL: URL? {
        if case .list(let url) = checksum { return url }
        return nil
    }

    // swiftlint:disable force_unwrapping
    static let all: [LinuxImageSource] = [
        LinuxImageSource(
            id: "ubuntu-26.04-desktop",
            displayName: "Ubuntu 26.04 LTS Desktop",
            checksum: .list(URL(string: "https://cdimage.ubuntu.com/ubuntu/releases/26.04/release/SHA256SUMS")!),
            folderURL: URL(string: "https://cdimage.ubuntu.com/ubuntu/releases/26.04/release/")!,
            filePattern: #"ubuntu-26.04(\.\d+)?-desktop-arm64.iso"#),
        LinuxImageSource(
            id: "ubuntu-26.04-server",
            displayName: "Ubuntu 26.04 LTS Server",
            checksum: .list(URL(string: "https://cdimage.ubuntu.com/ubuntu/releases/26.04/release/SHA256SUMS")!),
            folderURL: URL(string: "https://cdimage.ubuntu.com/ubuntu/releases/26.04/release/")!,
            filePattern: #"ubuntu-26.04(\.\d+)?-live-server-arm64.iso"#),
        LinuxImageSource(
            id: "ubuntu-24.04-server",
            displayName: "Ubuntu 24.04 LTS Server",
            checksum: .list(URL(string: "https://cdimage.ubuntu.com/ubuntu/releases/24.04/release/SHA256SUMS")!),
            folderURL: URL(string: "https://cdimage.ubuntu.com/ubuntu/releases/24.04/release/")!,
            filePattern: #"ubuntu-24.04(\.\d+)?-live-server-arm64.iso"#),
        LinuxImageSource(
            id: "fedora-workstation-43",
            displayName: "Fedora Workstation 43",
            checksum: .folderChecksumFile,
            folderURL: URL(string: "https://dl.fedoraproject.org/pub/fedora/linux/releases/43/Workstation/aarch64/iso/")!,
            filePattern: #"Fedora-Workstation-Live-43-[\d.]+\.aarch64\.iso"#),
        LinuxImageSource(
            id: "fedora-server-45",
            displayName: "Fedora Server 45 (netinst)",
            checksum: .folderChecksumFile,
            folderURL: URL(string: "https://dl.fedoraproject.org/pub/fedora/linux/releases/45/Server/aarch64/iso/")!,
            filePattern: #"Fedora-Server-netinst-aarch64-45-[\d.]+\.iso"#),
        LinuxImageSource(
            id: "debian-13-netinst",
            displayName: "Debian 13 (netinst)",
            checksum: .list(URL(string: "https://cdimage.debian.org/debian-cd/current/arm64/iso-cd/SHA256SUMS")!),
            folderURL: URL(string: "https://cdimage.debian.org/debian-cd/current/arm64/iso-cd/")!,
            filePattern: #"debian-13(\.\d+)*-arm64-netinst.iso"#),
        LinuxImageSource(
            id: "rocky-10-minimal",
            displayName: "Rocky Linux 10 (minimal)",
            checksum: .list(URL(string: "https://download.rockylinux.org/pub/rocky/10/isos/aarch64/CHECKSUM")!),
            folderURL: URL(string: "https://download.rockylinux.org/pub/rocky/10/isos/aarch64/")!,
            filePattern: #"Rocky-10\.\d+-aarch64-minimal\.iso"#),
        LinuxImageSource(
            id: "almalinux-10-minimal",
            displayName: "AlmaLinux 10 (minimal)",
            checksum: .list(URL(string: "https://repo.almalinux.org/almalinux/10/isos/aarch64/CHECKSUM")!),
            folderURL: URL(string: "https://repo.almalinux.org/almalinux/10/isos/aarch64/")!,
            filePattern: #"AlmaLinux-10\.\d+-aarch64-minimal\.iso"#),
        LinuxImageSource(
            id: "opensuse-leap-16.1",
            displayName: "openSUSE Leap 16.1",
            checksum: .list(URL(string: "https://download.opensuse.org/distribution/leap/16.1/offline/Leap-16.1-offline-installer-aarch64.install.iso.sha512")!),
            algorithm: .sha512,
            folderURL: URL(string: "https://download.opensuse.org/distribution/leap/16.1/offline/")!,
            filePattern: #"Leap-16\.1-offline-installer-aarch64\.install\.iso"#),
        LinuxImageSource(
            id: "opensuse-tumbleweed",
            displayName: "openSUSE Tumbleweed (network installer)",
            checksum: .list(URL(string: "https://download.opensuse.org/ports/aarch64/tumbleweed/iso/openSUSE-Tumbleweed-NET-aarch64-Current.iso.sha256")!),
            folderURL: URL(string: "https://download.opensuse.org/ports/aarch64/tumbleweed/iso/")!,
            filePattern: #"openSUSE-Tumbleweed-NET-aarch64-Snapshot\d+-Media\.iso"#),
        LinuxImageSource(
            id: "alpine-virt",
            displayName: "Alpine Linux (virtual)",
            checksum: .perFile(suffix: ".sha256"),
            folderURL: URL(string: "https://dl-cdn.alpinelinux.org/alpine/latest-stable/releases/aarch64/")!,
            filePattern: #"alpine-virt-\d+\.\d+\.\d+-aarch64\.iso"#),
        LinuxImageSource(
            id: "kali-installer",
            displayName: "Kali Linux (installer)",
            checksum: .list(URL(string: "https://kali.download/base-images/current/SHA256SUMS")!),
            folderURL: URL(string: "https://kali.download/base-images/current/")!,
            filePattern: #"kali-linux-\d{4}\.\d+[a-z]?-installer-arm64\.iso"#),
        LinuxImageSource(
            id: "nixos-26.11-minimal",
            displayName: "NixOS 26.11 (minimal)",
            checksum: .list(URL(string: "https://channels.nixos.org/nixos-26.11/latest-nixos-minimal-aarch64-linux.iso.sha256")!),
            folderURL: URL(string: "https://releases.nixos.org/nixos/26.11/")!,
            filePattern: #"nixos-minimal-26\.11\.\d+\.[0-9a-f]+-aarch64-linux\.iso"#)
    ]
    // swiftlint:enable force_unwrapping
}

/// An operating system people ask for that Apple's Virtualization framework can't run: listed in
/// the VM Library, greyed out, with the reason and where to get it for other software.
public struct VMUnsupportedSystem: Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    /// Two lines for the card.
    public let summary: String
    /// The whole explanation (the card's tooltip and README).
    public let reason: String
    public let linkTitle: String
    public let linkURL: URL

    // swiftlint:disable force_unwrapping
    public static let windows11 = VMUnsupportedSystem(
        id: "windows-11-arm", title: "Windows 11 on Arm",
        summary: "Not supported by Apple's Virtualization framework (no TPM 2.0 device, which Windows 11 requires).",
        reason: "Apple's Virtualization framework doesn't support Windows: Apple lists macOS and Linux guests only, "
            + "and it has no TPM 2.0 device, which Windows 11 requires. Apps built on Apple's Hypervisor framework "
            + "with their own virtual hardware (such as UTM with QEMU, Parallels Desktop or VMware Fusion) can run it.",
        linkTitle: "Microsoft's Windows 11 Arm64 Page",
        linkURL: URL(string: "https://www.microsoft.com/en-us/software-download/windows11arm64")!)
    // swiftlint:enable force_unwrapping

    public static let all = [windows11]
}

/// Picks the newest image of a source from a parsed checksum list.
enum LinuxCatalogResolver {
    static func newest(
        in list: [(fileName: String, hash: String)],
        matching pattern: String
    ) -> (fileName: String, hash: String)? {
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
