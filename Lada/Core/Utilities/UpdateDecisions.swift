import Foundation

/// What the latest release means for the running copy of Låda.
public enum UpdateAvailability: Equatable, Sendable {
    case upToDate
    /// Newer, with a zip for this Mac.
    case available(ReleaseInfo, ReleaseInfo.Asset)
    /// Newer, but without a zip for this Mac: offer the release page only.
    case availableWithoutDownload(ReleaseInfo)
}

/// Whether this copy of Låda may replace itself with a downloaded update.
public enum Installability: Equatable, Sendable {
    case installable(bundleURL: URL)
    case notInstallable(reason: String)
}

/// Why a check, download, verification or install was refused. Messages are plain words.
public enum UpdateError: Error, Equatable, Sendable, LocalizedError {
    case noApp
    case severalApps(count: Int)
    case unexpectedItems
    case wrongBundleID(found: String?)
    case versionMismatch(found: String?, expected: String)
    case notNewer(found: String, current: String)
    case invalidSignature
    case otherTeam(found: String?)
    case noTeamID
    case malformedTeamID
    case notNotarized
    case notDeveloperIDSigned
    case untrustedRedirect
    case unparsableVersion(tag: String)
    case disallowedURL(String)
    case httpStatus(Int)
    case invalidResponse
    case downloadTooLarge
    case sizeMismatch(expected: Int64, actual: Int64)
    case extractFailed(String)
    case installFailed(String)
    case relaunchFailed(String)

    public var errorDescription: String? {
        switch self {
        case .noApp:
            return "The download doesn't contain Låda."
        case .severalApps(let count):
            return "The download contains \(count) apps instead of one."
        case .unexpectedItems:
            return "The download contains something other than Lada.app."
        case .wrongBundleID(let found):
            return "The downloaded app isn't Låda (bundle identifier \(found ?? "missing"))."
        case .versionMismatch(let found, let expected):
            return "The downloaded app is version \(found ?? "unknown"), not \(expected) as the release says."
        case .notNewer(let found, let current):
            return "The downloaded app (\(found)) isn't newer than this one (\(current))."
        case .invalidSignature:
            return "The downloaded app's code signature isn't valid."
        case .otherTeam(let found):
            if let found {
                return "The downloaded app is signed by another developer (team \(found))."
            }
            return "The downloaded app isn't signed with a Developer ID."
        case .noTeamID:
            return "This copy of Låda isn't signed with a Developer ID, so an update can't be verified."
        case .malformedTeamID:
            return "This copy of Låda has an unreadable Team ID, so an update can't be verified."
        case .notNotarized:
            return "The downloaded app isn't notarized by Apple."
        case .notDeveloperIDSigned:
            return "The downloaded app isn't signed with Låda's Developer ID certificate."
        case .untrustedRedirect:
            return "The download was redirected to a server Låda doesn't trust."
        case .unparsableVersion(let tag):
            return "The release tag \"\(tag)\" isn't a version number."
        case .disallowedURL(let host):
            return "Refused to connect to \(host): updates come only from GitHub over HTTPS."
        case .httpStatus(let status):
            return "GitHub answered with HTTP status \(status)."
        case .invalidResponse:
            return "GitHub's answer couldn't be read."
        case .downloadTooLarge:
            return "The download is larger than 400 MB."
        case .sizeMismatch(let expected, let actual):
            return "The download is \(actual) bytes, but the release lists \(expected) bytes."
        case .extractFailed(let detail):
            return "The download couldn't be unpacked: \(detail)"
        case .installFailed(let detail):
            return "The update couldn't be installed, Låda is unchanged: \(detail)"
        case .relaunchFailed(let detail):
            return "Låda was updated but the new version couldn't be opened: \(detail) Quit Låda and open it again from Applications."
        }
    }
}

/// Reads a bundle's code signature. Live: `CodeSignatureReader`; tests use a fake.
public protocol CodeSignatureReading: Sendable {
    /// The signing team, or nil for ad-hoc or unsigned code. Throws when the signature can't be read.
    func teamID(of url: URL) throws -> String?
    /// Valid signature, strictly checked, nested code included.
    func isValid(_ url: URL) -> Bool
    /// Satisfies the `notarized` requirement.
    func isNotarized(_ url: URL) -> Bool
    /// The trust anchor: one code requirement that ties the bundle identifier, a Developer ID
    /// certificate issued to `teamID`, and notarization together (see
    /// `CodeSignatureReader.updateRequirement`). Only called with a well-formed `teamID`.
    func satisfiesUpdateRequirement(_ url: URL, teamID: String, bundleID: String) -> Bool
}

/// The pure decisions of the updater, separate from networking and file system work.
public enum UpdateDecisions {
    public static func availability(current: SemanticVersion, release: ReleaseInfo) -> UpdateAvailability {
        guard let version = release.version, version > current else { return .upToDate }
        if let asset = release.asset(forVersion: version) {
            return .available(release, asset)
        }
        return .availableWithoutDownload(release)
    }

    /// `bundleURL` is nil (or not an `.app`) for the debug binary from `swift run`.
    public static func installability(
        bundleURL: URL?,
        bundleIdentifier: String?,
        isWritableParent: Bool,
        isOnReadOnlyVolume: Bool,
        teamID: String?
    ) -> Installability {
        guard let bundleURL, bundleURL.pathExtension == "app" else {
            return .notInstallable(reason: "Låda isn't running as an app (this is a development build), so it can't replace itself.")
        }
        guard bundleIdentifier == AppVersion.bundleIdentifier else {
            return .notInstallable(reason: "This copy of Låda has another bundle identifier, so it can't replace itself.")
        }
        if isOnReadOnlyVolume {
            return .notInstallable(reason: "Låda is running from a read-only place, such as its disk image. Move it to Applications to install updates.")
        }
        if !isWritableParent {
            return .notInstallable(reason: "You can't change the folder Låda is in, so it can't replace itself.")
        }
        guard let teamID, !teamID.isEmpty else {
            return .notInstallable(reason: "This copy of Låda isn't signed with a Developer ID, so an update can't be verified.")
        }
        return .installable(bundleURL: bundleURL)
    }
}

/// Decides whether an unpacked update is trusted. Every check must pass; the first failure wins.
public struct UpdateVerification {
    public static let expectedAppName = "Lada.app"

    // swiftlint:disable:next function_parameter_count
    public static func verify(
        extractedItems: [URL],
        expectedBundleID: String,
        releaseVersion: SemanticVersion,
        currentVersion: SemanticVersion,
        requiredTeamID: String,
        reader: CodeSignatureReading,
        bundleInfo: (URL) -> (id: String?, version: String?)
    ) -> Result<URL, UpdateError> {
        let apps = extractedItems.filter { $0.pathExtension == "app" }
        if apps.isEmpty { return .failure(.noApp) }
        if apps.count > 1 { return .failure(.severalApps(count: apps.count)) }
        guard extractedItems.count == 1, let app = apps.first, app.lastPathComponent == expectedAppName else {
            return .failure(.unexpectedItems)
        }

        let info = bundleInfo(app)
        guard info.id == expectedBundleID else { return .failure(.wrongBundleID(found: info.id)) }
        guard let rawVersion = info.version,
              let version = SemanticVersion(parsing: rawVersion),
              version == releaseVersion,
              rawVersion == releaseVersion.description else {
            return .failure(.versionMismatch(found: info.version, expected: releaseVersion.description))
        }
        guard version > currentVersion else {
            return .failure(.notNewer(found: version.description, current: currentVersion.description))
        }

        guard !requiredTeamID.isEmpty else { return .failure(.noTeamID) }
        guard isWellFormedTeamID(requiredTeamID) else { return .failure(.malformedTeamID) }
        // The checks below give a plain reason; the requirement at the end is what decides.
        guard reader.isValid(app) else { return .failure(.invalidSignature) }
        let team: String?
        do {
            team = try reader.teamID(of: app)
        } catch {
            return .failure(.invalidSignature)
        }
        guard team == requiredTeamID else { return .failure(.otherTeam(found: team)) }
        guard reader.isNotarized(app) else { return .failure(.notNotarized) }
        guard reader.satisfiesUpdateRequirement(app, teamID: requiredTeamID, bundleID: expectedBundleID) else {
            return .failure(.notDeveloperIDSigned)
        }
        return .success(app)
    }

    /// Apple Team IDs are ten upper-case letters or digits; nothing else is put into a requirement.
    public static func isWellFormedTeamID(_ teamID: String) -> Bool {
        teamID.range(of: "^[A-Z0-9]{10}$", options: .regularExpression) != nil
    }

    static func isWellFormedBundleID(_ bundleID: String) -> Bool {
        bundleID.range(of: "^[A-Za-z0-9-]+(\\.[A-Za-z0-9-]+)+$", options: .regularExpression) != nil
    }
}
