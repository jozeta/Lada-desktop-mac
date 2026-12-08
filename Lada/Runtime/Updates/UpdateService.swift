import Foundation

/// Checks GitHub for a newer Låda, downloads and verifies it, and replaces the running app.
///
/// Live: `LiveUpdateService`; Mock Sandbox and tests: `MockUpdateService`. Decisions that need no
/// network or file system live in `UpdateDecisions` and `UpdateVerification`.
@MainActor
public protocol UpdateService: AnyObject {
    func latestRelease() async throws -> ReleaseInfo
    /// Downloads the zip to a new temporary folder and returns its location.
    func download(_ asset: ReleaseInfo.Asset, progress: @escaping @MainActor (Double) -> Void) async throws -> URL
    /// Unpacks the zip and returns the app only if every check passes; otherwise deletes the
    /// download and throws an `UpdateError`.
    func extractAndVerify(zip: URL, release: ReleaseInfo) async throws -> URL
    /// Replaces the app at `bundleURL` with the verified `app`. On failure Låda stays as it was.
    func install(_ app: URL, replacing bundleURL: URL) async throws
    /// Opens the new copy and quits this one. Throws when the new copy can't be opened; Låda
    /// then keeps running.
    func relaunch(_ bundleURL: URL) async throws
}
