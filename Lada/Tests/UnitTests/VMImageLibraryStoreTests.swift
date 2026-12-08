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

    func testLoadDropsEntriesWhoseFileNameLeavesTheFolder() throws {
        func entry(_ fileName: String?, customPath: String? = nil) -> [String: Any] {
            var json: [String: Any] = ["id": UUID().uuidString, "kind": "linux", "displayName": "x", "addedAt": 0, "isCustom": customPath != nil]
            if let fileName { json["fileName"] = fileName }
            if let customPath { json["customPath"] = customPath }
            return json
        }
        let custom = root.appendingPathComponent("elsewhere/my.iso").path
        let index: [String: Any] = ["adoptedRestoreImages": false, "entries": [
            entry(nil), entry(""), entry("../outside.iso"), entry("sub/inner.iso"), entry(".hidden.iso"), entry(".."),
            entry("good.iso"), entry(nil, customPath: custom)
        ]]
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: index).write(to: folder.appendingPathComponent("library.json"))

        let store = VMImageLibraryStore(folder: folder)

        XCTAssertEqual(store.entries.map { $0.fileName ?? $0.customPath ?? "" }, ["good.iso", custom])
        for entry in store.entries where entry.customPath == nil {
            XCTAssertEqual(store.fileURL(for: entry).deletingLastPathComponent().standardizedFileURL, folder.standardizedFileURL)
        }
    }

    func testRemoveDeletesOnlyARegularFileDirectlyInsideTheFolder() throws {
        let store = VMImageLibraryStore(folder: folder)
        let outside = root.appendingPathComponent("outside.iso")
        try write(5, to: outside)
        let escaping = catalogEntry("../outside.iso")
        let directory = catalogEntry("folder.iso")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("folder.iso"), withIntermediateDirectories: true)
        let link = catalogEntry("link.iso")
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("link.iso"), withDestinationURL: outside)
        let noName = catalogEntry("x.iso")
        var nameless = noName
        nameless.fileName = nil
        let regular = catalogEntry("regular.iso")
        try write(5, to: store.fileURL(for: regular))
        let adoptedFile = root.appendingPathComponent("RestoreImages/UniversalMac_26.6.2_25G83_Restore.ipsw")
        try write(5, to: adoptedFile)
        let adopted = VMImageLibraryEntry(
            id: UUID(), catalogID: nil, kind: .macOS, displayName: "macOS 26.6.2 (25G83)", version: "26.6.2", fileName: nil,
            customPath: adoptedFile.path, checksum: nil, sizeBytes: 5, addedAt: Date(), isCustom: false)
        let adoptedFolder = VMImageLibraryEntry(
            id: UUID(), catalogID: nil, kind: .macOS, displayName: "a folder", version: nil, fileName: nil,
            customPath: root.path, checksum: nil, sizeBytes: nil, addedAt: Date(), isCustom: false)
        for entry in [escaping, directory, link, nameless, regular, adopted, adoptedFolder] { try store.add(entry) }

        for entry in [escaping, directory, link, nameless, regular, adopted, adoptedFolder] {
            try store.remove(id: entry.id, deleteFile: true)
        }

        XCTAssertTrue(store.entries.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: outside.path), "a path out of the folder is never deleted")
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.path), "the folder itself is never deleted")
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent("folder.iso").path))
        XCTAssertNotNil(try? FileManager.default.destinationOfSymbolicLink(atPath: folder.appendingPathComponent("link.iso").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("regular.iso").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: adoptedFile.path), "adopted restore images are still deleted")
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
