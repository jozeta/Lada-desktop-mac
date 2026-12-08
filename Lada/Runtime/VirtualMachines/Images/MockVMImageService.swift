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
    @ObservationIgnored private var inFlight: [String: Task<VMImageLibraryEntry, Error>] = [:]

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
        downloadsStarted += 1
        downloads[catalogID] = .running(progress: 0, bytes: 0, total: entry.sizeBytes)
        let duration = downloadDuration
        let task = Task<VMImageLibraryEntry, Error> {
            try await Task.sleep(for: duration)
            return VMImageLibraryEntry(
                id: UUID(), catalogID: entry.id, kind: entry.kind,
                displayName: entry.build.map { "\(entry.displayName) (\($0))" } ?? entry.displayName, version: entry.version,
                fileName: entry.fileName, customPath: nil, checksum: entry.checksum, sizeBytes: entry.sizeBytes,
                addedAt: Date(), isCustom: false)
        }
        inFlight[catalogID] = task
        defer { if inFlight[catalogID] == task { inFlight[catalogID] = nil } }
        do {
            let result = try await task.value
            library.append(result)
            downloads[catalogID] = nil
            return result
        } catch {
            downloads[catalogID] = task.isCancelled ? nil : .failed(VMImageErrors.message(for: error))
            throw error
        }
    }

    func cancelDownload(catalogID: String) {
        inFlight[catalogID]?.cancel()
        inFlight[catalogID] = nil
        downloads[catalogID] = nil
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
