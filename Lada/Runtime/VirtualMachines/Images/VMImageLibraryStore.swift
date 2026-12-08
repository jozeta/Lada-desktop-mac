import Foundation

/// An installer image Låda keeps for reuse: downloaded from the catalog into the library folder,
/// adopted in place from `RestoreImages`, or a custom file referenced where it is.
public struct VMImageLibraryEntry: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    /// The catalog entry it was downloaded for (`nil` for custom, adopted or rebuilt entries).
    public var catalogID: String?
    public var kind: VMKind
    public var displayName: String
    public var version: String?
    /// File name inside the library folder.
    public var fileName: String?
    /// Absolute path of a file outside the library folder (custom images, adopted restore images).
    public var customPath: String?
    public var checksum: ImageChecksum?
    public var sizeBytes: Int64?
    public var addedAt: Date
    /// Added by the owner from a file of their own: removing it never deletes the file.
    public var isCustom: Bool

    /// `.iso`/`.img` are Linux installers, `.ipsw` macOS restore images; anything else isn't offered.
    static func kind(forFileExtension ext: String) -> VMKind? {
        switch ext.lowercased() {
        case "iso", "img": return .linux
        case "ipsw": return .macOS
        default: return nil
        }
    }
}

/// The image library index, `library.json` in the library folder.
final class VMImageLibraryStore {
    static let indexName = "library.json"
    static let catalogCacheName = "catalog-cache.json"
    static let partialExtension = "partial"
    static let adoptedFallbackName = "macOS restore image (downloaded earlier)"

    private struct Index: Codable {
        var adoptedRestoreImages = false
        var entries: [VMImageLibraryEntry] = []
    }

    let folder: URL
    private(set) var entries: [VMImageLibraryEntry] = []
    /// Why the index couldn't be read (it was moved aside and rebuilt), for Activity.
    var loadProblem: String?
    private var adoptedRestoreImages = false

    private var indexURL: URL { folder.appendingPathComponent(Self.indexName) }

    init(folder: URL) {
        self.folder = folder
        guard FileManager.default.fileExists(atPath: indexURL.path) else { return }
        do {
            let index = try Self.decoder.decode(Index.self, from: Data(contentsOf: indexURL))
            entries = index.entries
            adoptedRestoreImages = index.adoptedRestoreImages
        } catch {
            recoverFromCorruptIndex(error)
        }
    }

    // MARK: Files

    func fileURL(for entry: VMImageLibraryEntry) -> URL {
        if let customPath = entry.customPath { return URL(fileURLWithPath: customPath) }
        return folder.appendingPathComponent(entry.fileName ?? "")
    }

    func isMissing(_ entry: VMImageLibraryEntry) -> Bool {
        !FileManager.default.fileExists(atPath: fileURL(for: entry).path)
    }

    /// Bytes on disk of the library's own files (custom and adopted files elsewhere don't count).
    func usedBytes() -> Int64 {
        entries.reduce(0) { total, entry in
            guard entry.customPath == nil, entry.fileName != nil else { return total }
            return total + (Self.fileSize(fileURL(for: entry)) ?? 0)
        }
    }

    static func fileSize(_ url: URL) -> Int64? {
        (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
    }

    // MARK: Changes

    func add(_ entry: VMImageLibraryEntry) throws {
        var updated = entries.filter { $0.id != entry.id }
        updated.append(entry)
        try save(updated, adopted: adoptedRestoreImages)
    }

    func remove(id: UUID, deleteFile: Bool) throws {
        guard let entry = entries.first(where: { $0.id == id }) else { return }
        if deleteFile {
            let url = fileURL(for: entry)
            if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
        }
        try save(entries.filter { $0.id != id }, adopted: adoptedRestoreImages)
    }

    /// Adds the `.ipsw` files of the old restore-image folder as in-place entries. Runs once: the
    /// index remembers that it did. Without that folder there is nothing to adopt and nothing is written.
    func adoptRestoreImages(from restoreFolder: URL) throws {
        guard !adoptedRestoreImages, FileManager.default.fileExists(atPath: restoreFolder.path) else { return }
        let known = Set(entries.map { fileURL(for: $0).standardizedFileURL.path })
        let files = (try? FileManager.default.contentsOfDirectory(at: restoreFolder, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        var updated = entries
        for file in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent })
        where file.pathExtension.lowercased() == "ipsw" && !known.contains(file.standardizedFileURL.path) {
            let parsed = Self.restoreImageName(file.lastPathComponent)
            updated.append(VMImageLibraryEntry(
                id: UUID(), catalogID: nil, kind: .macOS,
                displayName: parsed.map { "macOS \($0.version) (\($0.build))" } ?? Self.adoptedFallbackName,
                version: parsed?.version, fileName: nil, customPath: file.path, checksum: nil,
                sizeBytes: Self.fileSize(file), addedAt: Date(), isCustom: false))
        }
        try save(updated, adopted: true)
    }

    /// Version and build from Apple's file names, such as `UniversalMac_26.6.2_25G83_Restore.ipsw`.
    static func restoreImageName(_ fileName: String) -> (version: String, build: String)? {
        let parts = fileName.split(separator: "_").map(String.init)
        guard parts.count >= 4, parts[0] == "UniversalMac",
              parts[1].range(of: #"^\d+(\.\d+)*$"#, options: .regularExpression) != nil,
              parts[2].range(of: #"^[0-9A-Za-z]+$"#, options: .regularExpression) != nil else { return nil }
        return (parts[1], parts[2])
    }

    private func save(_ updated: [VMImageLibraryEntry], adopted: Bool) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let data = try Self.encoder.encode(Index(adoptedRestoreImages: adopted, entries: updated))
        try data.write(to: indexURL, options: .atomic)
        entries = updated
        adoptedRestoreImages = adopted
    }

    // MARK: Corrupt index

    /// Keeps the unreadable index as `library.json.corrupt-<yyyyMMdd-HHmmss>` and lists the image
    /// files in the folder instead (their catalog ids and hashes are lost; the files stay usable).
    private func recoverFromCorruptIndex(_ error: Error) {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let backup = folder.appendingPathComponent("\(Self.indexName).corrupt-\(formatter.string(from: Date()))")
        var problem = "Couldn't read the VM image library (\(error.localizedDescription)); it was rebuilt from the files in \(folder.lastPathComponent)."
        do {
            try FileManager.default.moveItem(at: indexURL, to: backup)
            problem += " The old index was kept as \(backup.lastPathComponent)."
        } catch {
            problem += " Moving the old index aside failed too: \(error.localizedDescription)"
        }
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        let rebuilt = files.sorted { $0.lastPathComponent < $1.lastPathComponent }.compactMap { file -> VMImageLibraryEntry? in
            guard let kind = VMImageLibraryEntry.kind(forFileExtension: file.pathExtension) else { return nil }
            let parsed = Self.restoreImageName(file.lastPathComponent)
            return VMImageLibraryEntry(
                id: UUID(), catalogID: nil, kind: kind,
                displayName: parsed.map { "macOS \($0.version) (\($0.build))" } ?? file.lastPathComponent,
                version: parsed?.version, fileName: file.lastPathComponent, customPath: nil, checksum: nil,
                sizeBytes: Self.fileSize(file), addedAt: Date(), isCustom: false)
        }
        do {
            try save(rebuilt, adopted: false)
        } catch {
            entries = rebuilt
            problem += " Saving the rebuilt index failed: \(error.localizedDescription)"
        }
        loadProblem = problem
        StructuredLogger.shared.log(.error, subsystem: "Virtual Machines", problem)
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }()

    private static let decoder = JSONDecoder()
}
