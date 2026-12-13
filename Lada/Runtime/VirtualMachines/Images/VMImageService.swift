import Foundation

/// A catalog image being fetched. A download that finished is in the library instead; one that
/// was cancelled has no state.
public enum VMImageDownloadState: Equatable, Sendable {
    case running(progress: Double, bytes: Int64, total: Int64?)
    case failed(String)
}

/// Installer images for virtual machines: the catalog Låda offers, the library of images on this
/// Mac, and the downloads in between. The app-level service owns downloads; VMs waiting for an
/// image subscribe to them. Implementations are `@Observable`.
@MainActor
public protocol VMImageService: AnyObject {
    var catalog: [VMImageCatalogEntry] { get }
    /// Set when the catalog shown is not freshly resolved ("Couldn't refresh (offline)").
    var catalogNote: String? { get }
    var library: [VMImageLibraryEntry] { get }
    /// Downloads by catalog id.
    var downloads: [String: VMImageDownloadState] { get }
    /// Resolves the catalog from the distributions and Apple (at most once a day unless it failed).
    func refreshCatalog() async
    func libraryEntry(forCatalogID catalogID: String) -> VMImageLibraryEntry?
    /// Downloads and verifies a catalog image into the library. A second call for the same image
    /// joins the download already running.
    func download(catalogID: String) async throws -> VMImageLibraryEntry
    /// Cancels the download for every caller waiting on it. A partial file stays for resuming.
    func cancelDownload(catalogID: String)
    /// Removes a library entry; downloaded and adopted files are deleted, custom files are kept.
    func delete(libraryID: UUID) throws
    /// References a file of the owner's in place: `.iso`/`.img` for Linux, `.ipsw` for macOS.
    func addCustom(url: URL) async throws -> VMImageLibraryEntry
    func fileURL(for entry: VMImageLibraryEntry) -> URL
    func isMissing(_ entry: VMImageLibraryEntry) -> Bool
    /// The folder downloaded images are kept in.
    var libraryFolder: URL { get }
    /// Bytes on disk of the library's own files (custom and adopted files elsewhere don't count).
    func usedBytes() -> Int64
    /// `usedBytes()` and the entries whose file is missing, read off the main actor.
    func libraryStats() async -> VMImageLibraryStats
}

/// What the image library takes on disk and which of its files are gone (VM Overview).
public struct VMImageLibraryStats: Equatable, Sendable {
    public var usedBytes: Int64
    public var missingIDs: Set<UUID>

    public init(usedBytes: Int64 = 0, missingIDs: Set<UUID> = []) {
        self.usedBytes = usedBytes
        self.missingIDs = missingIDs
    }
}

/// What a catalog refresh brought back from the network, before it is merged with the built-in list.
struct VMImageCatalogFetch: Sendable {
    var linux: [VMImageCatalogEntry]
    /// Every build in Apple's current catalog (often several builds of one version).
    var macOSCurrent: [VMImageCatalogEntry]
    /// The build `VZMacOSRestoreImage.latestSupported` names for this Mac, when known.
    var latestSupportedBuild: String?
}

enum VMImageErrors {
    static let offlineNote = "Couldn't refresh (offline)"

    static func unsupportedCustomFile(_ name: String) -> LadaError {
        VMErrors.failure("“\(name)” isn't an installer image Låda can use.",
                         remedy: "Choose an .iso or .img file for Linux, or an .ipsw restore image for macOS.")
    }

    static func unknownCatalogID(_ id: String) -> LadaError {
        VMErrors.failure("Låda doesn't offer the image “\(id)” right now.", remedy: "Refresh the image list and try again.")
    }

    /// A waiting VM's image left the catalog and nothing can stand in for it.
    static let noLongerOffered = VMErrors.failure(
        "Låda no longer offers this virtual machine's image, so delete the virtual machine and create it again.",
        remedy: "Delete the virtual machine, then create it again with an image from the list.")

    static func message(for error: Error) -> String {
        (error as? LadaError)?.explanation ?? error.localizedDescription
    }
}

/// Turns what the network returned into the catalog shown.
enum VMImageCatalogComposer {
    static func compose(_ fetch: VMImageCatalogFetch, hostMajor: Int) -> [VMImageCatalogEntry] {
        let current = currentMacOS(from: fetch.macOSCurrent, latestSupportedBuild: fetch.latestSupportedBuild)
        return fetch.linux + MacOSRestoreCatalog.offered(
            current: current.map { [$0] } ?? [], builtIn: MacOSRestoreCatalog.builtIn, hostMajor: hostMajor)
    }

    /// Apple's current catalog lists several builds of the newest macOS (for different Macs). One is
    /// offered: the build this Mac's `latestSupported` names, else the highest version and build.
    static func currentMacOS(from entries: [VMImageCatalogEntry], latestSupportedBuild: String?) -> VMImageCatalogEntry? {
        if let latestSupportedBuild, let match = entries.filter({ $0.build == latestSupportedBuild }).min(by: { $0.id < $1.id }) {
            return match
        }
        return entries.max { lhs, rhs in
            let left = LinuxCatalogResolver.numbers(in: lhs.version)
            let right = LinuxCatalogResolver.numbers(in: rhs.version)
            if left != right { return LinuxCatalogResolver.compare(left, right) }
            let order = (lhs.build ?? "").compare(rhs.build ?? "", options: .numeric)
            if order != .orderedSame { return order == .orderedAscending }
            return lhs.id < rhs.id
        }
    }

    /// The newest `*-CHECKSUM` file linked from an HTML folder listing (Fedora's release folders).
    static func checksumFileName(inFolderListing html: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: #"href="([A-Za-z0-9._-]+-CHECKSUM)""#) else { return nil }
        let names = regex.matches(in: html, range: NSRange(html.startIndex..., in: html)).compactMap { match in
            Range(match.range(at: 1), in: html).map { String(html[$0]) }
        }
        return names.max { LinuxCatalogResolver.compare(LinuxCatalogResolver.numbers(in: $0), LinuxCatalogResolver.numbers(in: $1)) }
    }

    /// A catalog entry for the file a checksum list named. The size is filled in later from a HEAD
    /// request, if the server reports one.
    /// `folder`: where the checksum file was found after a publisher's redirect (NixOS), else the
    /// source's own folder.
    static func linuxEntry(source: LinuxImageSource, fileName: String, hash: String, folder: URL? = nil) -> VMImageCatalogEntry {
        let stripped = fileName.replacingOccurrences(of: "aarch64", with: "").replacingOccurrences(of: "arm64", with: "")
        let version = stripped.range(of: #"\d+(?:[.-]\d+)*"#, options: .regularExpression).map { String(stripped[$0]) } ?? ""
        return VMImageCatalogEntry(
            id: source.id, kind: .linux, displayName: source.displayName, version: version, build: nil,
            downloadURL: (folder ?? source.folderURL).appendingPathComponent(fileName), fileName: fileName,
            sizeBytes: nil, checksum: source.algorithm == .sha512 ? .sha512(hash) : .sha256(hash))
    }

    /// The newest file of a folder listing whose whole name matches `pattern` (Alpine's releases).
    /// Links into other folders are ignored.
    static func newestFile(inFolderListing html: String, matching pattern: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: #"href="(?:\./)?([A-Za-z0-9._+-]+)""#) else { return nil }
        let names = regex.matches(in: html, range: NSRange(html.startIndex..., in: html)).compactMap { match in
            Range(match.range(at: 1), in: html).map { String(html[$0]) }
        }
        return LinuxCatalogResolver.newest(in: names.map { ($0, "") }, matching: pattern)?.fileName
    }
}

/// Which servers image requests may go to: HTTPS to the known hosts only.
enum VMImageNetworkPolicy {
    /// What a request fetches, which decides the redirects it may follow.
    enum Purpose: Sendable {
        /// Checksum lists, folder listings and Apple's catalog: they supply the hashes, so they
        /// follow no redirect at all.
        case trustAnchor
        /// An image file (or its HEAD): checked against a hash afterwards.
        case image
    }

    static let allowedHosts: Set<String> = [
        "mesu.apple.com", "updates.cdn-apple.com", "cdimage.ubuntu.com",
        "dl.fedoraproject.org", "cdimage.debian.org", "download.rockylinux.org", "repo.almalinux.org",
        "download.opensuse.org", "dl-cdn.alpinelinux.org", "kali.download", "channels.nixos.org", "releases.nixos.org"
    ]
    /// Hosts that hand image downloads out to HTTPS mirrors elsewhere.
    static let mirrorRedirectHosts: Set<String> = ["cdimage.debian.org", "download.opensuse.org"]
    /// The only redirects a checksum file may follow: within one publisher's own servers (NixOS's
    /// channel names its current release folder; openSUSE's "Current" names the dated snapshot).
    static let trustAnchorRedirects: [String: Set<String>] = [
        "channels.nixos.org": ["releases.nixos.org"],
        "download.opensuse.org": ["download.opensuse.org"]
    ]

    static func allows(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", let host = url.host?.lowercased() else { return false }
        return allowedHosts.contains(host)
    }

    /// A redirect is HTTPS only. Trust anchors follow only `trustAnchorRedirects`; an image may go
    /// to any HTTPS mirror when the request started at a mirror-handing host, else only to an allowed host.
    static func allowsRedirect(from original: URL?, to target: URL?, purpose: Purpose) -> Bool {
        guard let target, target.scheme?.lowercased() == "https",
              let host = target.host?.lowercased(), !host.isEmpty else { return false }
        if purpose == .trustAnchor {
            guard original?.scheme?.lowercased() == "https", let origin = original?.host?.lowercased() else { return false }
            return trustAnchorRedirects[origin]?.contains(host) == true
        }
        if let origin = original?.host?.lowercased(), original?.scheme?.lowercased() == "https",
           mirrorRedirectHosts.contains(origin) {
            return true
        }
        return allowedHosts.contains(host)
    }
}

/// The decisions around one download, kept pure so they can be tested without a network.
enum VMImageDownloadPlan {
    static let spareBytes: Int64 = 1_000_000_000
    /// Apple publishes the macOS hashes; Linux hashes come from the distribution's checksum list.
    static func checksumMismatch(for kind: VMKind) -> String {
        kind == .macOS
            ? "The download didn't match Apple's checksum; nothing was installed."
            : "The download didn't match its checksum; nothing was installed."
    }

    /// Where to continue: the size of the partial file when the server takes ranges and the partial
    /// is shorter than the image, else 0 (start again).
    static func resumeOffset(partialSize: Int64, acceptsRanges: Bool, total: Int64?) -> Int64 {
        guard acceptsRanges, partialSize > 0 else { return 0 }
        if let total, partialSize >= total { return 0 }
        return partialSize
    }

    /// A plain-words problem when the volume has less than the rest of the image plus 1 GB free.
    /// An unknown free space isn't guessed at.
    static func freeSpaceProblem(available: Int64?, remaining: Int64?) -> String? {
        guard let available else { return nil }
        let needed = max(remaining ?? 0, 0) + spareBytes
        guard available < needed else { return nil }
        let format = { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
        return "There isn't enough free space for this image: it needs \(format(needed)) (the image plus 1 GB to spare) and \(format(available)) is free."
    }

    /// The most bytes an image of `kind` may have when no size is known (or a larger one is
    /// claimed): well above today's images (Linux ISOs up to about 7 GB, macOS restore images up
    /// to about 20 GB).
    static func hardCap(for kind: VMKind) -> Int64 {
        kind == .macOS ? 40_000_000_000 : 20_000_000_000
    }

    /// How many bytes a download may write: the known size, never more than the hard cap.
    static func byteLimit(expected: Int64?, kind: VMKind) -> Int64 {
        let cap = hardCap(for: kind)
        guard let expected, expected > 0 else { return cap }
        return min(expected, cap)
    }

    /// A plain-words problem once a download has written more than its limit.
    static func overrunProblem(written: Int64, limit: Int64, fileName: String) -> String? {
        guard written > limit else { return nil }
        return "The server sent more data for \(fileName) than the image's size, so Låda stopped and deleted the partial download."
    }

    static func httpProblem(status: Int, entry: VMImageCatalogEntry) -> String? {
        guard !(200..<300).contains(status) else { return nil }
        if [404, 410].contains(status), MacOSRestoreCatalog.builtIn.contains(where: { $0.id == entry.id }) {
            return "Apple no longer offers macOS \(entry.version) for download."
        }
        return "The server answered \(status) for \(entry.fileName)."
    }
}
