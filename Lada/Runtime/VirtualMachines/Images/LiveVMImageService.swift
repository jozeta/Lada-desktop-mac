import Foundation
import Observation
@preconcurrency import Virtualization

/// Installer images in `~/Library/Application Support/Lada/VMImages/`: the catalog resolved from
/// the distributions' checksum files and Apple's restore-image catalog, downloads over HTTPS to the
/// known hosts (resumed when the server allows ranges, verified against the published hash before
/// they are kept), and the library index.
@MainActor
@Observable
final class LiveVMImageService: VMImageService {
    private(set) var catalog: [VMImageCatalogEntry] = []
    private(set) var catalogNote: String?
    private(set) var library: [VMImageLibraryEntry] = []
    private(set) var downloads: [String: VMImageDownloadState] = [:]
    /// Why the library index or the adoption of old restore images failed at launch, for Activity.
    @ObservationIgnored private(set) var loadProblem: String?

    @ObservationIgnored private let store: VMImageLibraryStore
    @ObservationIgnored private let hostMajor: Int
    @ObservationIgnored private let fetchCatalog: @Sendable () async throws -> VMImageCatalogFetch
    @ObservationIgnored private var lastRefresh: Date?
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var inFlight: [String: Task<VMImageLibraryEntry, Error>] = [:]
    /// Cancelled downloads that haven't stopped yet; a retry waits for them before touching the partial file.
    @ObservationIgnored private var finishing: [String: Task<VMImageLibraryEntry, Error>] = [:]
    /// The download that owns `downloads[id]`; a cancelled one that ends late leaves the state alone.
    @ObservationIgnored private var generations: [String: UUID] = [:]

    static let catalogLifetime: TimeInterval = 24 * 60 * 60

    nonisolated static func defaultFolder() -> URL {
        VMBundle.defaultRoot().deletingLastPathComponent().appendingPathComponent("VMImages", isDirectory: true)
    }

    init(
        folder: URL = LiveVMImageService.defaultFolder(),
        restoreImagesFolder: URL = VMBundle.restoreImagesFolder(),
        hostMajor: Int = ProcessInfo.processInfo.operatingSystemVersion.majorVersion,
        fetchCatalog: (@Sendable () async throws -> VMImageCatalogFetch)? = nil
    ) {
        store = VMImageLibraryStore(folder: folder)
        self.hostMajor = hostMajor
        self.fetchCatalog = fetchCatalog ?? { try await VMImageCatalogLoader.fetch() }
        var problem = store.loadProblem
        do {
            try store.adoptRestoreImages(from: restoreImagesFolder)
        } catch {
            problem = [problem, "Couldn't add the earlier macOS restore images to the VM image library: \(error.localizedDescription)"]
                .compactMap { $0 }.joined(separator: " ")
        }
        loadProblem = problem
        library = store.entries
        catalog = cachedCatalog() ?? VMImageCatalogComposer.compose(
            VMImageCatalogFetch(linux: [], macOSCurrent: [], latestSupportedBuild: nil), hostMajor: hostMajor)
        if library.contains(where: { $0.displayName == VMImageLibraryStore.adoptedFallbackName }) {
            Task { await self.describeAdoptedImages() }
        }
    }

    // MARK: Catalog

    private var cacheURL: URL { store.folder.appendingPathComponent(VMImageLibraryStore.catalogCacheName) }

    private func cachedCatalog() -> [VMImageCatalogEntry]? {
        guard let data = try? Data(contentsOf: cacheURL) else { return nil }
        return try? JSONDecoder().decode([VMImageCatalogEntry].self, from: data)
    }

    func refreshCatalog() async {
        if let lastRefresh, catalogNote == nil, Date().timeIntervalSince(lastRefresh) < Self.catalogLifetime { return }
        if let refreshTask { return await refreshTask.value }
        let task = Task { await self.performRefresh() }
        refreshTask = task
        await task.value
        refreshTask = nil
    }

    private func performRefresh() async {
        do {
            let fetched = try await fetchCatalog()
            catalog = VMImageCatalogComposer.compose(fetched, hostMajor: hostMajor)
            catalogNote = nil
            lastRefresh = Date()
            try? FileManager.default.createDirectory(at: store.folder, withIntermediateDirectories: true)
            try? JSONEncoder().encode(catalog).write(to: cacheURL, options: .atomic)
        } catch {
            catalog = cachedCatalog() ?? VMImageCatalogComposer.compose(
                VMImageCatalogFetch(linux: [], macOSCurrent: [], latestSupportedBuild: nil), hostMajor: hostMajor)
            catalogNote = VMImageErrors.offlineNote
        }
    }

    // MARK: Library

    func libraryEntry(forCatalogID catalogID: String) -> VMImageLibraryEntry? {
        VMImageLibraryEntry.matching(catalogID: catalogID, catalog: catalog, library: library)
    }

    func fileURL(for entry: VMImageLibraryEntry) -> URL { store.fileURL(for: entry) }

    func isMissing(_ entry: VMImageLibraryEntry) -> Bool { store.isMissing(entry) }

    var libraryFolder: URL { store.folder }

    func usedBytes() -> Int64 { store.usedBytes() }

    func libraryStats() async -> VMImageLibraryStats {
        let items = library.map { (entry: $0, url: fileURL(for: $0)) }
        return await Task.detached(priority: .utility) {
            var stats = VMImageLibraryStats()
            for item in items {
                if !FileManager.default.fileExists(atPath: item.url.path) { stats.missingIDs.insert(item.entry.id) }
                if item.entry.customPath == nil, item.entry.fileName != nil {
                    stats.usedBytes += VMImageLibraryStore.fileSize(item.url) ?? 0
                }
            }
            return stats
        }.value
    }

    func delete(libraryID: UUID) throws {
        guard let entry = library.first(where: { $0.id == libraryID }) else { return }
        try store.remove(id: libraryID, deleteFile: !entry.isCustom)
        library = store.entries
    }

    func addCustom(url: URL) async throws -> VMImageLibraryEntry {
        let name = url.lastPathComponent
        guard url.isFileURL, let kind = VMImageLibraryEntry.kind(forFileExtension: url.pathExtension) else {
            throw VMImageErrors.unsupportedCustomFile(name)
        }
        let path = url.standardizedFileURL.path
        if let existing = library.first(where: { $0.customPath == path }) { return existing }
        guard FileManager.default.fileExists(atPath: path) else {
            throw VMErrors.failure("“\(name)” isn't there any more.", remedy: "Choose the file again.")
        }
        var displayName = name
        var version: String?
        if kind == .macOS {
            do {
                let image = try await VZMacOSRestoreImage.image(from: url.standardizedFileURL)
                let described = Self.describe(image)
                displayName = described.name
                version = described.version
            } catch {
                throw VMErrors.failure("“\(name)” isn't a macOS restore image Låda can read (\(error.localizedDescription)).",
                                       remedy: "Choose a .ipsw restore image from Apple.")
            }
        }
        let entry = VMImageLibraryEntry(
            id: UUID(), catalogID: nil, kind: kind, displayName: displayName, version: version, fileName: nil,
            customPath: path, checksum: nil, sizeBytes: VMImageLibraryStore.fileSize(url), addedAt: Date(), isCustom: true)
        try store.add(entry)
        library = store.entries
        return entry
    }

    private static func describe(_ image: VZMacOSRestoreImage) -> (name: String, version: String) {
        let os = image.operatingSystemVersion
        let version = os.patchVersion > 0 ? "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)" : "\(os.majorVersion).\(os.minorVersion)"
        return ("macOS \(version) (\(image.buildVersion))", version)
    }

    /// Names adopted restore images whose file name didn't say which macOS they hold.
    private func describeAdoptedImages() async {
        for entry in library where entry.displayName == VMImageLibraryStore.adoptedFallbackName {
            guard let image = try? await VZMacOSRestoreImage.image(from: store.fileURL(for: entry)) else { continue }
            let described = Self.describe(image)
            var renamed = entry
            renamed.displayName = described.name
            renamed.version = described.version
            try? store.add(renamed)
        }
        library = store.entries
    }

    // MARK: Downloads

    func download(catalogID: String) async throws -> VMImageLibraryEntry {
        if let existing = libraryEntry(forCatalogID: catalogID), !isMissing(existing) { return existing }
        if let running = inFlight[catalogID] { return try await running.value }
        guard let entry = catalog.first(where: { $0.id == catalogID }) else { throw VMImageErrors.unknownCatalogID(catalogID) }
        let generation = UUID()
        generations[catalogID] = generation
        downloads[catalogID] = .running(progress: 0, bytes: 0, total: entry.sizeBytes)
        let previous = finishing[catalogID]
        let task = Task<VMImageLibraryEntry, Error> {
            // A cancelled download of the same image may still be writing, hashing or deleting the
            // partial file: let it stop first.
            if let previous { _ = await previous.result }
            try Task.checkCancellation()
            if let existing = self.libraryEntry(forCatalogID: catalogID), !self.isMissing(existing) { return existing }
            return try await self.fetch(entry, generation: generation)
        }
        inFlight[catalogID] = task
        defer {
            if inFlight[catalogID] == task { inFlight[catalogID] = nil }
            if finishing[catalogID] == task { finishing[catalogID] = nil }
        }
        do {
            let result = try await task.value
            if generations[catalogID] == generation {
                downloads[catalogID] = nil
                generations[catalogID] = nil
            }
            return result
        } catch {
            if generations[catalogID] == generation {
                downloads[catalogID] = task.isCancelled ? nil : .failed(VMImageErrors.message(for: error))
                generations[catalogID] = nil
            }
            throw error
        }
    }

    func cancelDownload(catalogID: String) {
        guard let task = inFlight[catalogID] else { return }
        task.cancel()
        finishing[catalogID] = task
        inFlight[catalogID] = nil
        downloads[catalogID] = nil
        generations[catalogID] = nil
    }

    private func fetch(_ entry: VMImageCatalogEntry, generation: UUID) async throws -> VMImageLibraryEntry {
        guard VMImageNetworkPolicy.allows(entry.downloadURL), !entry.fileName.isEmpty, !entry.fileName.contains("/"),
              !entry.fileName.hasPrefix(".") else {
            throw VMErrors.failure("Låda won't download “\(entry.fileName)” from \(entry.downloadURL.host ?? "that server").")
        }
        let folder = store.folder
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let destination = folder.appendingPathComponent(entry.fileName)
        let partial = folder.appendingPathComponent("\(entry.fileName).\(VMImageLibraryStore.partialExtension)")

        let probe = try await VMImageDownloader.probe(entry.downloadURL)
        if let problem = VMImageDownloadPlan.httpProblem(status: probe.status, entry: entry) { throw VMErrors.failure(problem) }
        let total = probe.length ?? entry.sizeBytes
        let offset = VMImageDownloadPlan.resumeOffset(
            partialSize: VMImageLibraryStore.fileSize(partial) ?? 0, acceptsRanges: probe.acceptsRanges, total: total)
        if offset == 0 { try? FileManager.default.removeItem(at: partial) }
        let available = (try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage
        if let problem = VMImageDownloadPlan.freeSpaceProblem(available: available, remaining: total.map { $0 - offset }) {
            throw VMErrors.failure(problem, remedy: "Free up space on this Mac, then download again.")
        }

        let throttle = LockedProgressThrottle()
        let catalogID = entry.id
        try await VMImageDownloader.download(entry, to: partial, offset: offset, total: total) { [weak self] bytes, expected in
            // With an unknown size, progress is published in 10 MB steps.
            let value = expected.map { Double(bytes) / Double(max($0, 1)) } ?? Double(bytes / 10_000_000)
            guard throttle.shouldPublish(value) else { return }
            Task { @MainActor in self?.publishProgress(catalogID, generation: generation, bytes: bytes, total: expected) }
        }

        // The whole file is checked, including bytes kept from an earlier, interrupted download.
        let checksum = entry.checksum
        let stop = CancellationFlag()
        let matches = try await withTaskCancellationHandler {
            try await Task.detached(priority: .utility) {
                try FileHasher.hash(of: partial, algorithm: checksum, isCancelled: { stop.isSet })
            }.value
        } onCancel: {
            stop.set()
        }
        guard matches else {
            try? FileManager.default.removeItem(at: partial)
            throw VMErrors.failure(VMImageDownloadPlan.checksumMismatch(for: entry.kind), remedy: "Download the image again.")
        }
        try Task.checkCancellation()
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.moveItem(at: partial, to: destination)

        for stale in library where stale.catalogID == entry.id || (stale.customPath == nil && stale.fileName == entry.fileName) {
            try store.remove(id: stale.id, deleteFile: false)
        }
        let added = VMImageLibraryEntry(
            id: UUID(), catalogID: entry.id, kind: entry.kind,
            displayName: entry.build.map { "\(entry.displayName) (\($0))" } ?? entry.displayName,
            version: entry.version, fileName: entry.fileName, customPath: nil, checksum: entry.checksum,
            sizeBytes: VMImageLibraryStore.fileSize(destination), addedAt: Date(), isCustom: false)
        try store.add(added)
        library = store.entries
        return added
    }

    private func publishProgress(_ catalogID: String, generation: UUID, bytes: Int64, total: Int64?) {
        guard generations[catalogID] == generation, case .running = downloads[catalogID] else { return }
        let progress = total.map { $0 > 0 ? min(Double(bytes) / Double($0), 1) : 0 } ?? 0
        downloads[catalogID] = .running(progress: progress, bytes: bytes, total: total)
    }
}

// MARK: - Network

/// Applies `VMImageNetworkPolicy`'s redirect rule for the session's purpose.
final class VMImageRedirectGuard: NSObject, URLSessionTaskDelegate, Sendable {
    private let purpose: VMImageNetworkPolicy.Purpose

    init(purpose: VMImageNetworkPolicy.Purpose) {
        self.purpose = purpose
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        let allowed = VMImageNetworkPolicy.allowsRedirect(from: task.originalRequest?.url, to: request.url, purpose: purpose)
        completionHandler(allowed ? request : nil)
    }
}

/// A cancel request that code running outside the task (the detached hash) can see.
final class CancellationFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    var isSet: Bool { lock.withLock { value } }

    func set() { lock.withLock { value = true } }
}

/// Resolves the catalog over the network: the distributions' checksum files, Fedora's folder
/// listing, Apple's restore-image catalog and HEAD requests for sizes, all in parallel.
enum VMImageCatalogLoader {
    // swiftlint:disable:next force_unwrapping
    static let mesuURL = URL(string: "https://mesu.apple.com/assets/macos/com_apple_macOSIPSW/com_apple_macOSIPSW.xml")!

    static func fetch() async throws -> VMImageCatalogFetch {
        // Checksum lists, the Fedora listing and Apple's catalog follow no redirects; HEADs for
        // image sizes follow the image rule.
        let session = URLSession(configuration: .ephemeral, delegate: VMImageRedirectGuard(purpose: .trustAnchor), delegateQueue: nil)
        let imageSession = URLSession(configuration: .ephemeral, delegate: VMImageRedirectGuard(purpose: .image), delegateQueue: nil)
        defer {
            session.finishTasksAndInvalidate()
            imageSession.finishTasksAndInvalidate()
        }
        async let linux = linuxEntries(session)
        async let mesu = currentMacOS(session)
        async let latest = latestSupportedBuild()
        let (linuxFound, mesuFound, latestBuild) = await (linux, mesu, latest)
        if linuxFound.isEmpty && mesuFound == nil { throw URLError(.notConnectedToInternet) }
        let current = mesuFound ?? []
        let sized = await withSizes(linuxFound + current, imageSession)
        return VMImageCatalogFetch(
            linux: sized.filter { $0.kind == .linux }, macOSCurrent: sized.filter { $0.kind == .macOS },
            latestSupportedBuild: latestBuild)
    }

    /// `nil` when Apple's catalog couldn't be read (the built-in list is still offered).
    private static func currentMacOS(_ session: URLSession) async -> [VMImageCatalogEntry]? {
        guard let data = try? await get(mesuURL, session) else { return nil }
        return MacOSRestoreCatalog.parseMesu(data)
    }

    private static func latestSupportedBuild() async -> String? {
        try? await VZMacOSRestoreImage.latestSupported.buildVersion
    }

    private static func get(_ url: URL, _ session: URLSession) async throws -> Data {
        try await fetch(url, session).data
    }

    /// The body and the URL it finally came from (after a redirect the policy allowed).
    private static func fetch(_ url: URL, _ session: URLSession) async throws -> (data: Data, url: URL) {
        guard VMImageNetworkPolicy.allows(url) else { throw URLError(.unsupportedURL) }
        let (data, response) = try await session.data(from: url)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              let final = http.url, VMImageNetworkPolicy.allows(final) else { throw URLError(.badServerResponse) }
        return (data, final)
    }

    private struct ChecksumList {
        var entries: [(fileName: String, hash: String)]
        /// Where the list was found; the images are beside it.
        var folder: URL
    }

    private static func linuxEntries(_ session: URLSession) async -> [VMImageCatalogEntry] {
        // Sources sharing a checksum file (Ubuntu desktop and server) fetch it once.
        var lists: [URL: ChecksumList] = [:]
        var found: [VMImageCatalogEntry] = []
        for source in LinuxImageSource.all {
            guard let listURL = await checksumListURL(for: source, session) else { continue }
            if lists[listURL] == nil, let (data, final) = try? await fetch(listURL, session) {
                lists[listURL] = ChecksumList(
                    entries: ChecksumListParser.parse(String(decoding: data, as: UTF8.self), algorithm: source.algorithm),
                    folder: final.deletingLastPathComponent())
            }
            guard let list = lists[listURL],
                  let newest = LinuxCatalogResolver.newest(in: list.entries, matching: source.filePattern) else { continue }
            found.append(VMImageCatalogComposer.linuxEntry(source: source, fileName: newest.fileName, hash: newest.hash, folder: list.folder))
        }
        return found
    }

    private static func checksumListURL(for source: LinuxImageSource, _ session: URLSession) async -> URL? {
        switch source.checksum {
        case .list(let url):
            return url
        case .folderChecksumFile:
            guard let data = try? await get(source.folderURL, session),
                  let name = VMImageCatalogComposer.checksumFileName(inFolderListing: String(decoding: data, as: UTF8.self)) else { return nil }
            return source.folderURL.appendingPathComponent(name)
        case .perFile(let suffix):
            guard let data = try? await get(source.folderURL, session),
                  let name = VMImageCatalogComposer.newestFile(inFolderListing: String(decoding: data, as: UTF8.self),
                                                               matching: source.filePattern) else { return nil }
            return source.folderURL.appendingPathComponent(name + suffix)
        }
    }

    private static func withSizes(_ entries: [VMImageCatalogEntry], _ session: URLSession) async -> [VMImageCatalogEntry] {
        await withTaskGroup(of: (Int, Int64?).self) { group in
            for (index, entry) in entries.enumerated() where entry.sizeBytes == nil {
                group.addTask { (index, try? await VMImageDownloader.probe(entry.downloadURL, session: session).length) }
            }
            var sized = entries
            for await (index, length) in group { sized[index].sizeBytes = length }
            return sized
        }
    }
}

/// Streams one image into its `.partial` file with a data task, appending to bytes already there
/// when the server answers a range request with 206.
final class VMImageDownloader: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    struct Probe: Sendable {
        var status: Int
        var length: Int64?
        var acceptsRanges: Bool
    }

    private let entry: VMImageCatalogEntry
    private let destination: URL
    private let offset: Int64
    private let onProgress: @Sendable (Int64, Int64?) -> Void
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Error>?
    private var handle: FileHandle?
    private var written: Int64 = 0
    private var total: Int64?
    /// Bytes this download may write in all (resumed bytes included); see `VMImageDownloadPlan.byteLimit`.
    private var limit: Int64
    /// The limit came from a size known before the request (catalog or HEAD), not from this answer.
    private let limitFromKnownSize: Bool
    private var failure: Error?
    private var overran = false

    /// The first problem this download ran into (tests).
    var recordedFailure: Error? { lock.withLock { failure } }

    init(entry: VMImageCatalogEntry, destination: URL, offset: Int64, total: Int64?,
         onProgress: @escaping @Sendable (Int64, Int64?) -> Void) {
        self.entry = entry
        self.destination = destination
        self.offset = offset
        self.total = total
        self.limit = VMImageDownloadPlan.byteLimit(expected: total, kind: entry.kind)
        self.limitFromKnownSize = total != nil
        self.onProgress = onProgress
    }

    /// A HEAD request: status, `Content-Length` and whether `Accept-Ranges: bytes` is offered.
    static func probe(_ url: URL, session: URLSession? = nil) async throws -> Probe {
        guard VMImageNetworkPolicy.allows(url) else { throw URLError(.unsupportedURL) }
        let owned = session == nil ? URLSession(configuration: .ephemeral, delegate: VMImageRedirectGuard(purpose: .image), delegateQueue: nil) : nil
        defer { owned?.finishTasksAndInvalidate() }
        var request = URLRequest(url: url)
        request.httpMethod = "HEAD"
        // swiftlint:disable:next force_unwrapping
        let (_, response) = try await (session ?? owned!).data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        let ranges = http.value(forHTTPHeaderField: "Accept-Ranges")?.lowercased().contains("bytes") ?? false
        return Probe(status: http.statusCode, length: http.expectedContentLength > 0 ? http.expectedContentLength : nil,
                     acceptsRanges: ranges)
    }

    static func download(_ entry: VMImageCatalogEntry, to destination: URL, offset: Int64, total: Int64?,
                         onProgress: @escaping @Sendable (Int64, Int64?) -> Void) async throws {
        let downloader = VMImageDownloader(entry: entry, destination: destination, offset: offset, total: total, onProgress: onProgress)
        let session = URLSession(configuration: .ephemeral, delegate: downloader, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        var request = URLRequest(url: entry.downloadURL)
        if offset > 0 { request.setValue("bytes=\(offset)-", forHTTPHeaderField: "Range") }
        let task = session.dataTask(with: request)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                downloader.lock.withLock { downloader.continuation = continuation }
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        guard VMImageNetworkPolicy.allowsRedirect(from: task.originalRequest?.url, to: request.url, purpose: .image) else {
            let target = request.url?.host ?? "another server"
            lock.withLock { failure = VMErrors.failure("The server for \(entry.fileName) redirected to \(target), which Låda doesn't download from, so it stopped.") }
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        // A refused redirect arrives here as the redirect answer itself; keep the reason it gave.
        if lock.withLock({ failure != nil }) {
            completionHandler(.cancel)
            return
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let length = response.expectedContentLength > 0 ? response.expectedContentLength : nil
        do {
            if let problem = VMImageDownloadPlan.httpProblem(status: status, entry: entry) {
                if status == 416 { try? FileManager.default.removeItem(at: destination) }
                throw VMErrors.failure(problem)
            }
            let resuming = status == 206 && offset > 0
            if !resuming {
                // A full answer (the server ignored the range, or none was asked): start the file again.
                FileManager.default.createFile(atPath: destination.path, contents: nil)
            }
            let handle = try FileHandle(forWritingTo: destination)
            if resuming { try handle.seekToEnd() } else { try handle.truncate(atOffset: 0) }
            lock.withLock {
                self.handle = handle
                written = resuming ? offset : 0
                if let length { total = resuming ? offset + length : length }
                // Without a size known beforehand, the answer's own length bounds the download.
                if !limitFromKnownSize, let total { limit = VMImageDownloadPlan.byteLimit(expected: total, kind: entry.kind) }
            }
            completionHandler(.allow)
        } catch {
            lock.withLock { failure = error }
            completionHandler(.cancel)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        do {
            let (bytes, expected) = try lock.withLock { () throws -> (Int64, Int64?) in
                if let problem = VMImageDownloadPlan.overrunProblem(
                    written: written + Int64(data.count), limit: limit, fileName: entry.fileName) {
                    overran = true
                    throw VMErrors.failure(problem, remedy: "Download the image again later.")
                }
                try handle?.write(contentsOf: data)
                written += Int64(data.count)
                return (written, total)
            }
            onProgress(bytes, expected)
        } catch {
            lock.withLock { failure = error }
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let (continuation, failure) = lock.withLock { () -> (CheckedContinuation<Void, Error>?, Error?) in
            try? handle?.close()
            handle = nil
            // Too much data: nothing of it is kept, so a retry can't resume from it.
            if overran { try? FileManager.default.removeItem(at: destination) }
            defer { self.continuation = nil }
            return (self.continuation, self.failure)
        }
        if let failure {
            continuation?.resume(throwing: failure)
        } else if let error {
            continuation?.resume(throwing: (error as? URLError)?.code == .cancelled ? CancellationError() : error)
        } else {
            continuation?.resume()
        }
    }
}
