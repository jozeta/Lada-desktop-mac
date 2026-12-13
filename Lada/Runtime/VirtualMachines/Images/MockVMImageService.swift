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
    /// Test hook: library entries whose file `isMissing` reports as gone.
    @ObservationIgnored var missingEntryIDs: Set<UUID> = []
    @ObservationIgnored private var activeRuns: [String: Int] = [:]
    @ObservationIgnored private var inFlight: [String: Task<VMImageLibraryEntry, Error>] = [:]
    @ObservationIgnored private var finishing: [String: Task<VMImageLibraryEntry, Error>] = [:]
    @ObservationIgnored private var generations: [String: UUID] = [:]

    private static let folder = URL(fileURLWithPath: "/tmp/lada-mock-vm-images", isDirectory: true)

    init(catalog: [VMImageCatalogEntry] = MockVMImageService.sampleCatalog) {
        self.catalog = catalog
    }

    /// Every Linux distribution, resolved with a file name and size (mock data, so the Mock Sandbox
    /// and screenshots show the list as it looks online), and Apple's built-in older releases.
    static let sampleCatalog: [VMImageCatalogEntry] = [
        mockLinux("ubuntu-26.04-desktop", "Ubuntu 26.04 LTS Desktop", "26.04", "ubuntu-26.04-desktop-arm64.iso", 6_340_000_000),
        mockLinux("ubuntu-26.04-server", "Ubuntu 26.04 LTS Server", "26.04", "ubuntu-26.04-live-server-arm64.iso", 2_680_000_000),
        mockLinux("ubuntu-24.04-server", "Ubuntu 24.04 LTS Server", "24.04.3", "ubuntu-24.04.3-live-server-arm64.iso", 2_870_000_000),
        mockLinux("fedora-workstation-43", "Fedora Workstation 43", "43-1.6", "Fedora-Workstation-Live-43-1.6.aarch64.iso", 2_610_000_000),
        mockLinux("fedora-server-45", "Fedora Server 45 (netinst)", "45-1.4", "Fedora-Server-netinst-aarch64-45-1.4.iso", 1_436_913_664),
        mockLinux("debian-13-netinst", "Debian 13 (netinst)", "13.2.0", "debian-13.2.0-arm64-netinst.iso", 762_000_000),
        // Names and sizes as the publishers' servers reported them on 2026-12-13.
        mockLinux("rocky-10-minimal", "Rocky Linux 10 (minimal)", "10.3", "Rocky-10.3-aarch64-minimal.iso", 1_646_985_216),
        mockLinux("almalinux-10-minimal", "AlmaLinux 10 (minimal)", "10.3", "AlmaLinux-10.3-aarch64-minimal.iso", 1_618_739_200),
        mockLinux("opensuse-leap-16.1", "openSUSE Leap 16.1", "16.1", "Leap-16.1-offline-installer-aarch64.install.iso", 4_607_442_944),
        mockLinux("opensuse-tumbleweed", "openSUSE Tumbleweed (network installer)", "20261207",
                  "openSUSE-Tumbleweed-NET-aarch64-Snapshot20261207-Media.iso", 459_735_040),
        mockLinux("alpine-virt", "Alpine Linux (virtual)", "3.25.0", "alpine-virt-3.25.0-aarch64.iso", 106_803_200),
        mockLinux("kali-installer", "Kali Linux (installer)", "2026.3", "kali-linux-2026.3-installer-arm64.iso", 4_051_513_344),
        mockLinux("nixos-26.11-minimal", "NixOS 26.11 (minimal)", "26.11.2320",
                  "nixos-minimal-26.11.2320.ff8c1669a92f-aarch64-linux.iso", 1_842_065_408)
    ] + MacOSRestoreCatalog.builtIn

    private static func mockLinux(_ id: String, _ name: String, _ version: String, _ fileName: String, _ size: Int64) -> VMImageCatalogEntry {
        let source = LinuxImageSource.all.first { $0.id == id }
        // swiftlint:disable:next force_unwrapping
        let folder = source?.folderURL ?? URL(string: "https://cdimage.ubuntu.com/")!
        return VMImageCatalogEntry(
            id: id, kind: .linux, displayName: name, version: version, build: nil,
            downloadURL: folder.appendingPathComponent(fileName), fileName: fileName, sizeBytes: size,
            checksum: .sha256(String(repeating: "0", count: 64)))
    }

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

    /// Test hook: a running fake download reports this progress (0...1).
    func reportProgress(catalogID: String, _ progress: Double) {
        guard case .running(_, _, let total)? = downloads[catalogID] else { return }
        downloads[catalogID] = .running(progress: progress, bytes: Int64(Double(total ?? 0) * progress), total: total)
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

    func isMissing(_ entry: VMImageLibraryEntry) -> Bool { missingEntryIDs.contains(entry.id) }

    /// Test hook: puts an entry straight into the library, as an earlier session would have left it.
    func addLibraryEntryForTesting(_ entry: VMImageLibraryEntry) {
        library.removeAll { $0.id == entry.id }
        library.append(entry)
    }

    var libraryFolder: URL { Self.folder }

    func libraryStats() async -> VMImageLibraryStats {
        VMImageLibraryStats(usedBytes: usedBytes(), missingIDs: Set(library.filter(isMissing).map(\.id)))
    }

    func usedBytes() -> Int64 {
        library.filter { $0.customPath == nil }.reduce(0) { $0 + ($1.sizeBytes ?? 0) }
    }
}
