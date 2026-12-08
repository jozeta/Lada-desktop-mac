import Foundation

/// The updater for Mock Sandbox mode and tests: no network, no files, nothing installed.
@MainActor
public final class MockUpdateService: UpdateService {
    public var release: ReleaseInfo
    /// What `latestRelease()` throws instead of returning `release`, e.g. to act offline.
    public var checkError: UpdateError?
    /// What `extractAndVerify` returns or throws.
    public var verificationOutcome: Result<URL, UpdateError>
    public var installError: UpdateError?
    /// What `download` throws, e.g. a dropped connection.
    public var downloadError: Error?
    public var relaunchError: UpdateError?
    /// The fractions `download` reports, in order (a late, lower one acts like an out-of-order callback).
    public var progressSteps: [Double] = [1]
    /// Runs while `install` is in progress, as the user could act during the real one.
    public var onInstall: (@MainActor () async -> Void)?
    public private(set) var downloadedAssets: [ReleaseInfo.Asset] = []
    public private(set) var installs: [(app: URL, bundleURL: URL)] = []
    public private(set) var relaunches: [URL] = []

    public init(release: ReleaseInfo = MockUpdateService.sampleRelease(), verificationOutcome: Result<URL, UpdateError>? = nil) {
        self.release = release
        self.verificationOutcome = verificationOutcome
            ?? .success(FileManager.default.temporaryDirectory.appendingPathComponent("LadaMockUpdate/Lada.app"))
    }

    /// A release one minor version above the running one, with its zip.
    public static func sampleRelease(current: String = AppVersion.marketing) -> ReleaseInfo {
        let running = SemanticVersion(parsing: current) ?? SemanticVersion(major: 0, minor: 0, patch: 0)
        let next = SemanticVersion(major: running.major, minor: running.minor + 1, patch: 0)
        let tag = "v\(next)"
        let base = "https://github.com/jozeta/Lada-desktop-mac/releases"
        return ReleaseInfo(
            tagName: tag,
            name: "Låda \(tag)",
            body: "Sample release notes for Mock Sandbox mode.",
            htmlURL: URL(string: "\(base)/tag/\(tag)")!,
            assets: [ReleaseInfo.Asset(
                name: ReleaseInfo.assetName(for: next),
                browserDownloadURL: URL(string: "\(base)/download/\(tag)/\(ReleaseInfo.assetName(for: next))")!,
                size: 5_000_000
            )]
        )
    }

    public func latestRelease() async throws -> ReleaseInfo {
        if let checkError { throw checkError }
        return release
    }

    public func download(_ asset: ReleaseInfo.Asset, progress: @escaping @MainActor (Double) -> Void) async throws -> URL {
        downloadedAssets.append(asset)
        if let downloadError { throw downloadError }
        for step in progressSteps { progress(step) }
        return FileManager.default.temporaryDirectory.appendingPathComponent("LadaMockUpdate/\(asset.name)")
    }

    public func extractAndVerify(zip: URL, release: ReleaseInfo) async throws -> URL {
        try verificationOutcome.get()
    }

    public func install(_ app: URL, replacing bundleURL: URL) async throws {
        await onInstall?()
        if let installError { throw installError }
        installs.append((app, bundleURL))
    }

    public func relaunch(_ bundleURL: URL) async throws {
        if let relaunchError { throw relaunchError }
        relaunches.append(bundleURL)
    }
}
