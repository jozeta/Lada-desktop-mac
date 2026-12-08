import AppKit
import Foundation

/// The real updater: GitHub Releases over HTTPS, `ditto` to unpack, Security framework checks,
/// `FileManager.replaceItemAt` to install.
///
/// Every connection, redirect included, must be HTTPS to a host in `ReleaseInfo.allowedHosts`.
/// Downloads go to a fresh `LadaUpdate-<uuid>` folder in the temporary directory, which is deleted
/// when verification or installation fails and after a successful install.
@MainActor
public final class LiveUpdateService: UpdateService {
    nonisolated static let workFolderPrefix = "LadaUpdate-"
    nonisolated static let backupItemName = "Lada (previous).app"
    /// GitHub's release JSON is a few kB; anything far larger is refused.
    nonisolated static let maxReleaseJSONBytes = 2 * 1_024 * 1_024

    private let reader: CodeSignatureReading
    private let runningTeamID: @Sendable () -> String?
    private let currentVersion: SemanticVersion?
    /// Release versions of the apps this service verified, by path. `install` accepts only these
    /// and checks the staged copy again against the same version.
    private var verifiedReleases: [String: SemanticVersion] = [:]

    public init(
        reader: CodeSignatureReading = CodeSignatureReader(),
        runningTeamID: @escaping @Sendable () -> String? = { CodeSignatureReader.runningTeamID() },
        currentVersion: SemanticVersion? = SemanticVersion(parsing: AppVersion.marketing)
    ) {
        self.reader = reader
        self.runningTeamID = runningTeamID
        self.currentVersion = currentVersion
    }

    // MARK: Check

    public func latestRelease() async throws -> ReleaseInfo {
        var request = URLRequest(url: ReleaseInfo.latestReleaseURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Lada", forHTTPHeaderField: "User-Agent")

        let guardDelegate = UpdateRedirectGuard()
        let session = URLSession(configuration: .ephemeral, delegate: guardDelegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            // A refused redirect cancels the task; say why instead of "cancelled".
            if guardDelegate.refusedHost != nil { throw UpdateError.untrustedRedirect }
            throw error
        }
        if guardDelegate.refusedHost != nil { throw UpdateError.untrustedRedirect }
        guard let http = response as? HTTPURLResponse else { throw UpdateError.invalidResponse }
        guard let finalURL = http.url, ReleaseInfo.isAllowedUpdateURL(finalURL) else {
            throw UpdateError.disallowedURL(http.url?.host ?? "an unknown host")
        }
        guard http.statusCode == 200 else { throw UpdateError.httpStatus(http.statusCode) }
        guard data.count <= Self.maxReleaseJSONBytes else { throw UpdateError.invalidResponse }
        do {
            return try JSONDecoder().decode(ReleaseInfo.self, from: data)
        } catch {
            throw UpdateError.invalidResponse
        }
    }

    // MARK: Download

    public func download(_ asset: ReleaseInfo.Asset, progress: @escaping @MainActor (Double) -> Void) async throws -> URL {
        guard ReleaseInfo.isAllowedUpdateURL(asset.browserDownloadURL) else {
            throw UpdateError.disallowedURL(asset.browserDownloadURL.host ?? asset.browserDownloadURL.absoluteString)
        }
        guard asset.size > 0, asset.size <= ReleaseInfo.maxAssetBytes else { throw UpdateError.downloadTooLarge }

        let workFolder = try Self.makeWorkFolder()
        // The name is fixed rather than taken from the release, so it can't point anywhere else.
        let destination = workFolder.appendingPathComponent("update.zip")
        do {
            var request = URLRequest(url: asset.browserDownloadURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
            request.setValue("application/octet-stream", forHTTPHeaderField: "Accept")
            request.setValue("Lada", forHTTPHeaderField: "User-Agent")
            let file = try await UpdateDownload.run(
                request: request,
                destination: destination,
                expectedBytes: asset.size,
                progress: { fraction in Task { @MainActor in progress(fraction) } }
            )
            let size = (try FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.int64Value ?? -1
            guard size == asset.size else { throw UpdateError.sizeMismatch(expected: asset.size, actual: size) }
            progress(1)
            return file
        } catch {
            Self.removeWorkFolder(containing: destination)
            throw error
        }
    }

    // MARK: Verify

    public func extractAndVerify(zip: URL, release: ReleaseInfo) async throws -> URL {
        do {
            guard Self.isInsideWorkFolder(zip) else {
                throw UpdateError.extractFailed("the download isn't in Låda's update folder.")
            }
            guard let releaseVersion = release.version else { throw UpdateError.unparsableVersion(tag: release.tagName) }
            guard let currentVersion else { throw UpdateError.invalidResponse }
            guard let requiredTeamID = runningTeamID(), !requiredTeamID.isEmpty else { throw UpdateError.noTeamID }

            let fileManager = FileManager.default
            let destination = zip.deletingLastPathComponent().appendingPathComponent("extracted", isDirectory: true)
            try fileManager.createDirectory(at: destination, withIntermediateDirectories: false)
            let result = try await CommandRunner.shared.execute(
                executablePath: "/usr/bin/ditto",
                arguments: ["-x", "-k", zip.path, destination.path],
                environment: nil,
                stdinData: nil,
                timeoutSeconds: 300
            )
            guard result.exitStatus == 0 else {
                let detail = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                throw UpdateError.extractFailed(detail.isEmpty ? "ditto exited with status \(result.exitStatus)." : detail)
            }
            try? fileManager.removeItem(at: zip)

            let items = try Self.checkExtractedTree(destination)

            let reader = self.reader
            let verdict = await Task.detached(priority: .userInitiated) {
                UpdateVerification.verify(
                    extractedItems: items,
                    expectedBundleID: AppVersion.bundleIdentifier,
                    releaseVersion: releaseVersion,
                    currentVersion: currentVersion,
                    requiredTeamID: requiredTeamID,
                    reader: reader,
                    bundleInfo: LiveUpdateService.bundleInfo(of:)
                )
            }.value
            let app = try verdict.get()
            verifiedReleases[app.standardizedFileURL.path] = releaseVersion
            return app
        } catch {
            Self.removeWorkFolder(containing: zip)
            throw error
        }
    }

    /// Defence in depth after `ditto`: the top level holds real folders and files only (no
    /// symlink, no `.app` that isn't a folder), and every symlink in the tree resolves, through
    /// the file system (chained links and `..` included), to a path inside `root`. A link that
    /// doesn't resolve (dangling or a loop) is refused too. Symlinks are not followed while
    /// walking. Returns the top-level items.
    nonisolated static func checkExtractedTree(_ root: URL) throws -> [URL] {
        let fileManager = FileManager.default
        let keys: [URLResourceKey] = [.isSymbolicLinkKey, .isDirectoryKey]
        let items = try fileManager.contentsOfDirectory(at: root, includingPropertiesForKeys: keys, options: [])
        for item in items {
            let values = try item.resourceValues(forKeys: Set(keys))
            if values.isSymbolicLink == true || (item.pathExtension == "app" && values.isDirectory != true) {
                throw UpdateError.unexpectedItems
            }
        }

        guard let realRoot = realPath(root) else { throw UpdateError.unexpectedItems }
        let rootComponents = URL(fileURLWithPath: realRoot).pathComponents
        guard let walker = fileManager.enumerator(at: root, includingPropertiesForKeys: keys, options: []) else {
            throw UpdateError.unexpectedItems
        }
        for case let entry as URL in walker {
            guard (try entry.resourceValues(forKeys: [.isSymbolicLinkKey])).isSymbolicLink == true else { continue }
            guard let resolved = realPath(entry) else { throw UpdateError.unexpectedItems }
            let components = URL(fileURLWithPath: resolved).pathComponents
            guard components.count > rootComponents.count,
                  Array(components.prefix(rootComponents.count)) == rootComponents else {
                throw UpdateError.unexpectedItems
            }
        }
        return items
    }

    /// The path the file system resolves `url` to (every link followed), or nil when it doesn't.
    nonisolated static func realPath(_ url: URL) -> String? {
        guard let resolved = realpath(url.path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    nonisolated static func bundleInfo(of app: URL) -> (id: String?, version: String?) {
        let plistURL = app.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: plistURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            return (nil, nil)
        }
        return (plist["CFBundleIdentifier"] as? String, plist["CFBundleShortVersionString"] as? String)
    }

    // MARK: Install

    public func install(_ app: URL, replacing bundleURL: URL) async throws {
        guard Self.isInsideWorkFolder(app), app.pathExtension == "app",
              let workFolder = Self.workFolder(containing: app) else {
            throw UpdateError.installFailed("the new app isn't the verified download.")
        }
        guard bundleURL.pathExtension == "app" else {
            throw UpdateError.installFailed("Låda isn't running as an app.")
        }
        // Found before the app is moved: once it's gone, its path no longer resolves the same way.
        defer { try? FileManager.default.removeItem(at: workFolder) }
        guard let releaseVersion = verifiedReleases.removeValue(forKey: app.standardizedFileURL.path) else {
            throw UpdateError.installFailed("the new app isn't the verified download.")
        }
        guard let currentVersion else { throw UpdateError.invalidResponse }
        guard let requiredTeamID = runningTeamID(), !requiredTeamID.isEmpty else { throw UpdateError.noTeamID }

        // The move (a copy across volumes) and the full signature check take a while: off the main actor.
        let reader = self.reader
        try await Task.detached(priority: .userInitiated) {
            try LiveUpdateService.stageVerifyAndReplace(
                app: app, bundleURL: bundleURL, releaseVersion: releaseVersion,
                currentVersion: currentVersion, requiredTeamID: requiredTeamID, reader: reader)
        }.value
    }

    /// Moves `app` next to the installed copy, checks the staged copy again in full and, only if it
    /// passes, swaps exactly that staged path in. The staging folder is deleted either way.
    nonisolated static func stageVerifyAndReplace(
        app: URL, bundleURL: URL, releaseVersion: SemanticVersion, currentVersion: SemanticVersion,
        requiredTeamID: String, reader: CodeSignatureReading
    ) throws {
        let fileManager = FileManager.default
        // Stage on the same volume as the installed app so the swap is a rename, not a copy.
        let staging: URL
        do {
            staging = try fileManager.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: bundleURL, create: true)
        } catch {
            throw UpdateError.installFailed(error.localizedDescription)
        }
        defer { try? fileManager.removeItem(at: staging) }

        // The verified copy waited in the temporary folder, where any process of this user could
        // change it. Check the staged copy again, in full, right before it replaces Låda.
        let staged = staging.appendingPathComponent(UpdateVerification.expectedAppName)
        do {
            try fileManager.moveItem(at: app, to: staged)
        } catch {
            throw UpdateError.installFailed(error.localizedDescription)
        }
        let changed = "the update changed after it was checked."
        // A real folder (not a link to one elsewhere), and no link in it leading out.
        guard (try? fileManager.attributesOfItem(atPath: staged.path)[.type]) as? FileAttributeType == .typeDirectory,
              let items = try? checkExtractedTree(staging) else {
            throw UpdateError.installFailed("\(changed) \(UpdateError.unexpectedItems.localizedDescription)")
        }
        let recheck = UpdateVerification.verify(
            extractedItems: items,
            expectedBundleID: AppVersion.bundleIdentifier,
            releaseVersion: releaseVersion,
            currentVersion: currentVersion,
            requiredTeamID: requiredTeamID,
            reader: reader,
            bundleInfo: LiveUpdateService.bundleInfo(of:)
        )
        switch recheck {
        case .failure(let reason):
            throw UpdateError.installFailed("\(changed) \(reason.localizedDescription)")
        case .success(let verified) where verified.standardizedFileURL.path != staged.standardizedFileURL.path:
            throw UpdateError.installFailed(changed)
        case .success:
            break
        }

        let backup = bundleURL.deletingLastPathComponent().appendingPathComponent(backupItemName)
        do {
            _ = try fileManager.replaceItemAt(
                bundleURL,
                withItemAt: staged,
                backupItemName: backupItemName,
                options: .usingNewMetadataOnly
            )
        } catch {
            if !fileManager.fileExists(atPath: bundleURL.path), fileManager.fileExists(atPath: backup.path) {
                try? fileManager.moveItem(at: backup, to: bundleURL)
            }
            throw UpdateError.installFailed(error.localizedDescription)
        }
    }

    public func relaunch(_ bundleURL: URL) async throws {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        do {
            _ = try await NSWorkspace.shared.openApplication(at: bundleURL, configuration: configuration)
        } catch {
            StructuredLogger.shared.log(.error, subsystem: "Updates", "Couldn't open the updated Låda: \(error.localizedDescription)")
            throw UpdateError.relaunchFailed(error.localizedDescription)
        }
        NSApp.terminate(nil)
    }

    // MARK: Running app

    /// Whether the running copy may replace itself (feeds `UpdateDecisions.installability`).
    public static func installabilityOfRunningApp(bundle: Bundle = .main) -> Installability {
        let bundleURL = bundle.bundleURL.pathExtension == "app" ? bundle.bundleURL : nil
        let parent = bundle.bundleURL.deletingLastPathComponent()
        let readOnly = (try? bundle.bundleURL.resourceValues(forKeys: [.volumeIsReadOnlyKey]))?.volumeIsReadOnly ?? true
        return UpdateDecisions.installability(
            bundleURL: bundleURL,
            bundleIdentifier: bundle.bundleIdentifier,
            isWritableParent: FileManager.default.isWritableFile(atPath: parent.path),
            isOnReadOnlyVolume: readOnly,
            teamID: CodeSignatureReader.runningTeamID()
        )
    }

    // MARK: Work folder

    nonisolated static func makeWorkFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent(workFolderPrefix + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        return folder
    }

    /// The `LadaUpdate-<uuid>` folder directly under the temporary directory that holds `url`, if any.
    nonisolated static func workFolder(containing url: URL) -> URL? {
        let temp = FileManager.default.temporaryDirectory.standardizedFileURL.pathComponents
        let path = url.standardizedFileURL.pathComponents
        guard path.count > temp.count, Array(path.prefix(temp.count)) == temp,
              path[temp.count].hasPrefix(workFolderPrefix) else {
            return nil
        }
        return URL(fileURLWithPath: NSString.path(withComponents: Array(path.prefix(temp.count + 1))), isDirectory: true)
    }

    nonisolated static func isInsideWorkFolder(_ url: URL) -> Bool {
        guard let folder = workFolder(containing: url) else { return false }
        return url.standardizedFileURL.path != folder.standardizedFileURL.path
    }

    /// Deletes `LadaUpdate-<UUID>` folders left in `directory` by earlier sessions (an update
    /// postponed with "Later" and then quit, or a crash). Only real folders whose name is the exact
    /// prefix plus an upper-case UUID, created before `createdBefore` (this launch), are removed;
    /// symlinks and files are never followed or touched. Returns what was removed.
    @discardableResult
    nonisolated static func removeStaleWorkFolders(
        in directory: URL = FileManager.default.temporaryDirectory,
        createdBefore: Date
    ) -> [URL] {
        let fileManager = FileManager.default
        let keys: Set<URLResourceKey> = [.isSymbolicLinkKey, .isDirectoryKey, .creationDateKey]
        guard let items = try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys), options: []) else {
            return []
        }
        var removed: [URL] = []
        for item in items where isWorkFolderName(item.lastPathComponent) {
            guard let values = try? item.resourceValues(forKeys: keys),
                  values.isSymbolicLink == false, values.isDirectory == true,
                  let created = values.creationDate, created < createdBefore else { continue }
            if (try? fileManager.removeItem(at: item)) != nil { removed.append(item) }
        }
        return removed
    }

    nonisolated static func isWorkFolderName(_ name: String) -> Bool {
        guard name.hasPrefix(workFolderPrefix) else { return false }
        let suffix = String(name.dropFirst(workFolderPrefix.count))
        return UUID(uuidString: suffix)?.uuidString == suffix
    }

    nonisolated static func removeWorkFolder(containing url: URL) {
        guard let folder = workFolder(containing: url) else { return }
        try? FileManager.default.removeItem(at: folder)
    }
}

/// Refuses any redirect that isn't HTTPS to an allowed host.
class UpdateRedirectGuard: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var refused: String?

    var refusedHost: String? { lock.withLock { refused } }

    func noteRefused(_ request: URLRequest) {
        lock.withLock { refused = request.url?.host ?? request.url?.absoluteString ?? "an unknown host" }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        if let url = request.url, ReleaseInfo.isAllowedUpdateURL(url) {
            completionHandler(request)
        } else {
            noteRefused(request)
            task.cancel()
            completionHandler(nil)
        }
    }
}

/// One download task with progress, a size cap and the redirect guard.
final class UpdateDownload: UpdateRedirectGuard, URLSessionDownloadDelegate, @unchecked Sendable {
    private let destination: URL
    private let expectedBytes: Int64
    private let progress: @Sendable (Double) -> Void
    private let state = NSLock()
    private var continuation: CheckedContinuation<URL, Error>?
    private var failure: Error?
    private var lastReported: Double = -1

    private init(destination: URL, expectedBytes: Int64, progress: @escaping @Sendable (Double) -> Void) {
        self.destination = destination
        self.expectedBytes = expectedBytes
        self.progress = progress
    }

    static func run(
        request: URLRequest,
        destination: URL,
        expectedBytes: Int64,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> URL {
        let delegate = UpdateDownload(destination: destination, expectedBytes: expectedBytes, progress: progress)
        let session = URLSession(configuration: .ephemeral, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let task = session.downloadTask(with: request)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                delegate.state.withLock { delegate.continuation = continuation }
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    private func fail(_ error: Error, task: URLSessionTask) {
        state.withLock { if failure == nil { failure = error } }
        task.cancel()
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        if totalBytesWritten > ReleaseInfo.maxAssetBytes || totalBytesWritten > expectedBytes {
            fail(UpdateError.downloadTooLarge, task: downloadTask)
            return
        }
        let fraction = min(1, Double(totalBytesWritten) / Double(max(expectedBytes, 1)))
        let report: Bool = state.withLock {
            guard fraction - lastReported >= 0.005 else { return false }
            lastReported = fraction
            return true
        }
        if report { progress(fraction) }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let http = downloadTask.response as? HTTPURLResponse else {
            fail(UpdateError.invalidResponse, task: downloadTask)
            return
        }
        guard let url = http.url, ReleaseInfo.isAllowedUpdateURL(url) else {
            fail(UpdateError.disallowedURL(http.url?.host ?? "an unknown host"), task: downloadTask)
            return
        }
        guard http.statusCode == 200 else {
            fail(UpdateError.httpStatus(http.statusCode), task: downloadTask)
            return
        }
        do {
            // The system deletes `location` when this method returns, so move it now.
            try FileManager.default.moveItem(at: location, to: destination)
        } catch {
            fail(UpdateError.extractFailed(error.localizedDescription), task: downloadTask)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let refused = refusedHost
        let (continuation, recorded): (CheckedContinuation<URL, Error>?, Error?) = state.withLock {
            defer { self.continuation = nil }
            return (self.continuation, failure)
        }
        guard let continuation else { return }
        if refused != nil {
            continuation.resume(throwing: UpdateError.untrustedRedirect)
        } else if let recorded {
            continuation.resume(throwing: recorded)
        } else if let error {
            continuation.resume(throwing: error)
        } else if FileManager.default.fileExists(atPath: destination.path) {
            continuation.resume(returning: destination)
        } else {
            continuation.resume(throwing: UpdateError.invalidResponse)
        }
    }
}
