import XCTest
@testable import Lada

final class VMImageLibraryStoreTests: XCTestCase {
    private var root: URL!
    private var folder: URL { root.appendingPathComponent("VMImages", isDirectory: true) }
    private var restoreFolder: URL { root.appendingPathComponent("RestoreImages", isDirectory: true) }

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("lada-library-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func catalogEntry(_ name: String = "ubuntu-26.04.1-desktop-arm64.iso") -> VMImageLibraryEntry {
        VMImageLibraryEntry(
            id: UUID(), catalogID: "ubuntu-26.04-desktop", kind: .linux, displayName: "Ubuntu 26.04 LTS Desktop",
            version: "26.04.1", fileName: name, customPath: nil,
            checksum: .sha256(String(repeating: "a", count: 64)), sizeBytes: 5, addedAt: Date(timeIntervalSince1970: 1_800_000_000),
            isCustom: false)
    }

    private func write(_ bytes: Int, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 1, count: bytes).write(to: url)
    }

    func testRoundTrip() throws {
        let store = VMImageLibraryStore(folder: folder)
        let entry = catalogEntry()
        try store.add(entry)
        let reloaded = VMImageLibraryStore(folder: folder)
        XCTAssertEqual(reloaded.entries, [entry])
        XCTAssertNil(reloaded.loadProblem)
        XCTAssertEqual(reloaded.fileURL(for: entry), folder.appendingPathComponent("ubuntu-26.04.1-desktop-arm64.iso"))
    }

    func testCorruptIndexIsBackedUpAndRebuiltFromFolder() throws {
        try write(10, to: folder.appendingPathComponent("debian-13.8.0-arm64-netinst.iso"))
        try write(10, to: folder.appendingPathComponent("UniversalMac_15.6.1_24G90_Restore.ipsw"))
        try write(3, to: folder.appendingPathComponent("ubuntu-26.04-desktop-arm64.iso.partial"))
        try write(3, to: folder.appendingPathComponent("catalog-cache.json"))
        try Data("{ not json".utf8).write(to: folder.appendingPathComponent("library.json"))

        let store = VMImageLibraryStore(folder: folder)

        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        let backups = names.filter { $0.hasPrefix("library.json.corrupt-") }
        XCTAssertEqual(backups.count, 1)
        XCTAssertNotNil(backups.first?.range(of: #"^library\.json\.corrupt-\d{8}-\d{6}$"#, options: .regularExpression))
        XCTAssertNotNil(store.loadProblem)
        XCTAssertEqual(store.entries.compactMap(\.fileName).sorted(), ["UniversalMac_15.6.1_24G90_Restore.ipsw", "debian-13.8.0-arm64-netinst.iso"])
        XCTAssertEqual(store.entries.first { $0.fileName?.hasSuffix(".ipsw") == true }?.kind, .macOS)
        XCTAssertEqual(store.entries.first { $0.fileName?.hasSuffix(".iso") == true }?.kind, .linux)
        // The rebuilt index is saved.
        XCTAssertEqual(VMImageLibraryStore(folder: folder).entries.count, 2)
    }

    func testAdoptionRunsOnce() throws {
        try write(4, to: restoreFolder.appendingPathComponent("UniversalMac_26.6.2_25G83_Restore.ipsw"))
        try write(4, to: restoreFolder.appendingPathComponent("Something.ipsw"))
        let store = VMImageLibraryStore(folder: folder)
        try store.adoptRestoreImages(from: restoreFolder)
        XCTAssertEqual(store.entries.count, 2)
        let named = try XCTUnwrap(store.entries.first { $0.version == "26.6.2" })
        XCTAssertEqual(named.displayName, "macOS 26.6.2 (25G83)")
        XCTAssertEqual(named.kind, .macOS)
        XCTAssertFalse(named.isCustom)
        XCTAssertEqual(store.fileURL(for: named).resolvingSymlinksInPath(),
                       restoreFolder.appendingPathComponent("UniversalMac_26.6.2_25G83_Restore.ipsw").resolvingSymlinksInPath())
        XCTAssertTrue(store.entries.contains { $0.displayName == "macOS restore image (downloaded earlier)" })

        try write(4, to: restoreFolder.appendingPathComponent("UniversalMac_15.6.1_24G90_Restore.ipsw"))
        try store.adoptRestoreImages(from: restoreFolder)
        XCTAssertEqual(store.entries.count, 2)
        try VMImageLibraryStore(folder: folder).adoptRestoreImages(from: restoreFolder)
        XCTAssertEqual(VMImageLibraryStore(folder: folder).entries.count, 2)
    }

    func testRemoveWithAndWithoutDeletingTheFile() throws {
        let store = VMImageLibraryStore(folder: folder)
        let kept = catalogEntry("kept.iso")
        let deleted = catalogEntry("deleted.iso")
        try write(5, to: store.fileURL(for: kept))
        try write(5, to: store.fileURL(for: deleted))
        try store.add(kept)
        try store.add(deleted)

        try store.remove(id: kept.id, deleteFile: false)
        try store.remove(id: deleted.id, deleteFile: true)

        XCTAssertTrue(store.entries.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.fileURL(for: kept).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.fileURL(for: deleted).path))
        XCTAssertTrue(VMImageLibraryStore(folder: folder).entries.isEmpty)
    }

    func testCustomEntryMissingDetection() throws {
        let path = root.appendingPathComponent("elsewhere/my.iso")
        try write(7, to: path)
        let custom = VMImageLibraryEntry(
            id: UUID(), catalogID: nil, kind: .linux, displayName: "my.iso", version: nil, fileName: nil,
            customPath: path.path, checksum: nil, sizeBytes: 7, addedAt: Date(), isCustom: true)
        let store = VMImageLibraryStore(folder: folder)
        try store.add(custom)
        XCTAssertEqual(store.fileURL(for: custom), path)
        XCTAssertFalse(store.isMissing(custom))
        try FileManager.default.removeItem(at: path)
        XCTAssertTrue(store.isMissing(custom))
    }

    func testUsedBytesCountsOnlyInFolderFiles() throws {
        let store = VMImageLibraryStore(folder: folder)
        let inFolder = catalogEntry("a.iso")
        try write(100, to: store.fileURL(for: inFolder))
        try store.add(inFolder)
        let missing = catalogEntry("gone.iso")
        try store.add(missing)
        let outside = root.appendingPathComponent("outside.iso")
        try write(1_000, to: outside)
        try store.add(VMImageLibraryEntry(
            id: UUID(), catalogID: nil, kind: .linux, displayName: "outside.iso", version: nil, fileName: nil,
            customPath: outside.path, checksum: nil, sizeBytes: 1_000, addedAt: Date(), isCustom: true))
        XCTAssertEqual(store.usedBytes(), 100)
    }

    func testKindByFileExtension() {
        XCTAssertEqual(VMImageLibraryEntry.kind(forFileExtension: "ISO"), .linux)
        XCTAssertEqual(VMImageLibraryEntry.kind(forFileExtension: "img"), .linux)
        XCTAssertEqual(VMImageLibraryEntry.kind(forFileExtension: "ipsw"), .macOS)
        XCTAssertNil(VMImageLibraryEntry.kind(forFileExtension: "dmg"))
    }
}
