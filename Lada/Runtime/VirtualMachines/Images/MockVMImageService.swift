import Foundation
import Observation

/// Installer images for tests, snapshots and the Mock Sandbox: a small catalog, instant (or timed)
/// fake downloads and an in-memory library. No disk and no network.
@MainActor
@Observable
final class MockVMImageService: VMImageService {
    private(set) var catalog: [VMImageCatalogEntry]
    private(set) var catalogNote: String?
    private(set) var library: [VMImageLibraryEntry] = []
    private(set) var downloads: [String: VMImageDownloadState] = [:]

    /// Test hooks: how long a fake download takes, how many really started, and how many callers
    /// joined one already running.
    @ObservationIgnored var downloadDuration: Duration = .zero
    @ObservationIgnored private(set) var downloadsStarted = 0
    @ObservationIgnored private(set) var joins = 0
    /// Test hook: how long a cancelled fake download keeps going before it stops.
    @ObservationIgnored var cancelLatency: Duration = .zero
    /// Test hook: when set, fake downloads fail with this message.
    @ObservationIgnored var downloadFailure: String?
    /// Test hook: how often two fake downloads of one image ran at the same time (should stay 0).
    @ObservationIgnored private(set) var overlappingRuns = 0
    @ObservationIgnored private var activeRuns: [String: Int] = [:]
    @ObservationIgnored private var inFlight: [String: Task<VMImageLibraryEntry, Error>] = [:]
    @ObservationIgnored private var finishing: [String: Task<VMImageLibraryEntry, Error>] = [:]
    @ObservationIgnored private var generations: [String: UUID] = [:]

    private static let folder = URL(fileURLWithPath: "/tmp/lada-mock-vm-images", isDirectory: true)

    init(catalog: [VMImageCatalogEntry] = MockVMImageService.sampleCatalog) {
        self.catalog = catalog
    }

    /// One Linux entry (mock only) and Apple's built-in older releases.
    static let sampleCatalog: [VMImageCatalogEntry] = [
        VMImageCatalogEntry(
            id: "ubuntu-26.04-desktop", kind: .linux, displayName: "Ubuntu 26.04 LTS Desktop", version: "26.04", build: nil,
            // swiftlint:disable:next force_unwrapping
            downloadURL: URL(string: "https://cdimage.ubuntu.com/ubuntu/releases/26.04/release/ubuntu-26.04-desktop-arm64.iso")!,
            fileName: "ubuntu-26.04-desktop-arm64.iso", sizeBytes: nil, checksum: .sha256(String(repeating: "0", count: 64)))
    ] + MacOSRestoreCatalog.builtIn

    func refreshCatalog() async {}

    func libraryEntry(forCatalogID catalogID: String) -> VMImageLibraryEntry? {
        library.first { $0.catalogID == catalogID }
    }

    func download(catalogID: String) async throws -> VMImageLibraryEntry {
        if let existing = libraryEntry(forCatalogID: catalogID) { return existing }
        if let running = inFlight[catalogID] {
            joins += 1
            return try await running.value
        }
        guard let entry = catalog.first(where: { $0.id == catalogID }) else { throw VMImageErrors.unknownCatalogID(catalogID) }
        let generation = UUID()
        generations[catalogID] = generation
        downloads[catalogID] = .running(progress: 0, bytes: 0, total: entry.sizeBytes)
        let duration = downloadDuration
        let latency = cancelLatency
        let failure = downloadFailure
        let previous = finishing[catalogID]
        let task = Task<VMImageLibraryEntry, Error> {
            if let previous { _ = await previous.result }
            try Task.checkCancellation()
            if let existing = self.libraryEntry(forCatalogID: catalogID) { return existing }
            if let failure { throw VMErrors.failure(failure) }
            return try await self.fakeDownload(entry, duration: duration, cancelLatency: latency)
        }
        inFlight[catalogID] = task
        defer {
            if inFlight[catalogID] == task { inFlight[catalogID] = nil }
            if finishing[catalogID] == task { finishing[catalogID] = nil }
        }
        do {
            let result = try await task.value
            if !library.contains(where: { $0.id == result.id }) { library.append(result) }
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

    private func fakeDownload(_ entry: VMImageCatalogEntry, duration: Duration, cancelLatency: Duration) async throws -> VMImageLibraryEntry {
        downloadsStarted += 1
        activeRuns[entry.id, default: 0] += 1
        if activeRuns[entry.id, default: 0] > 1 { overlappingRuns += 1 }
        defer { activeRuns[entry.id, default: 1] -= 1 }
        do {
            try await Task.sleep(for: duration)
        } catch {
            // A cancelled download that takes a while to stop, like a URLSession task or a hash.
            await Task.detached { try? await Task.sleep(for: cancelLatency) }.value
            throw error
        }
        return VMImageLibraryEntry(
            id: UUID(), catalogID: entry.id, kind: entry.kind,
            displayName: entry.build.map { "\(entry.displayName) (\($0))" } ?? entry.displayName, version: entry.version,
            fileName: entry.fileName, customPath: nil, checksum: entry.checksum, sizeBytes: entry.sizeBytes,
            addedAt: Date(), isCustom: false)
    }

    func cancelDownload(catalogID: String) {
        guard let task = inFlight[catalogID] else { return }
        task.cancel()
        finishing[catalogID] = task
        inFlight[catalogID] = nil
        downloads[catalogID] = nil
        generations[catalogID] = nil
    }

    func delete(libraryID: UUID) throws {
        library.removeAll { $0.id == libraryID }
    }

    func addCustom(url: URL) async throws -> VMImageLibraryEntry {
        guard let kind = VMImageLibraryEntry.kind(forFileExtension: url.pathExtension) else {
            throw VMImageErrors.unsupportedCustomFile(url.lastPathComponent)
        }
        if let existing = library.first(where: { $0.customPath == url.path }) { return existing }
        let entry = VMImageLibraryEntry(
            id: UUID(), catalogID: nil, kind: kind, displayName: url.lastPathComponent, version: nil, fileName: nil,
            customPath: url.path, checksum: nil, sizeBytes: nil, addedAt: Date(), isCustom: true)
        library.append(entry)
        return entry
    }

    func fileURL(for entry: VMImageLibraryEntry) -> URL {
        if let customPath = entry.customPath { return URL(fileURLWithPath: customPath) }
        return Self.folder.appendingPathComponent(entry.fileName ?? "")
    }

    func isMissing(_ entry: VMImageLibraryEntry) -> Bool { false }
}
