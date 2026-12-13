import Foundation

/// Something the VM image list offers for one image.
enum VMLibraryAction: Equatable, Hashable {
    case download(String)
    case retry(String)
    case cancel(String)
    /// Deletes a downloaded (or adopted) file and its library entry.
    case delete(UUID)
    /// Deletes an adopted restore image that a later download duplicated.
    case deleteDuplicate(UUID)
    /// Forgets a custom entry; the owner's file is kept.
    case remove(UUID)
    /// Points a missing image at its file again.
    case locate(UUID)

    var title: String {
        switch self {
        case .download: return "Download"
        case .retry: return "Retry"
        case .cancel: return "Cancel"
        case .delete: return "Delete"
        case .deleteDuplicate: return "Delete Duplicate"
        case .remove: return "Remove"
        case .locate: return "Locate…"
        }
    }

    /// Deleting files asks first.
    var isDestructive: Bool {
        switch self {
        case .delete, .deleteDuplicate: return true
        default: return false
        }
    }
}

/// One image in Settings → VM Images and on the VM Library page. Built on the wizard's image rows,
/// so both lists show the same images with the same status texts and sizes.
struct VMLibraryRow: Identifiable, Equatable {
    var image: VMWizardImageRow
    var detail: String
    var statusText: String
    /// 0...1 while downloading.
    var progress: Double?
    var isDuplicate: Bool
    var actions: [VMLibraryAction]
    /// The version the catalog or the library entry reports.
    var version: String?
    /// "16.8 GB" or "size unknown"; nil when the image isn't available.
    var sizeText: String?
    /// Where a catalog image downloads from.
    var downloadURL: URL?

    var id: String { image.id }
    var title: String { image.title }
    var status: VMWizardImageRow.Status { image.status }
    var libraryID: UUID? { image.libraryEntry?.id }
}

/// The VM image list as data: rows, duplicates, the in-use warning and the notes around it. Pure,
/// so it is unit-tested and any view (the Settings list, the VM Library page) can draw it.
enum VMLibraryModel {
    static let duplicateText = "Duplicate of a downloaded image"

    static func rows(
        catalog: [VMImageCatalogEntry], library: [VMImageLibraryEntry],
        downloads: [String: VMImageDownloadState], isMissing: (VMImageLibraryEntry) -> Bool
    ) -> [VMLibraryRow] {
        let duplicates = duplicateIDs(in: library)
        return [VMKind.linux, .macOS].flatMap { kind in
            VMWizardImageRow.rows(kind: kind, catalog: catalog, library: library, downloads: downloads, isMissing: isMissing)
                .map { image in
                    var row = row(for: image, duplicates: duplicates)
                    let offered = catalog.first { $0.id == image.catalogID }
                    row.version = offered?.version ?? image.libraryEntry?.version
                    row.downloadURL = offered?.downloadURL
                    return row
                }
        }
    }

    private static func row(for image: VMWizardImageRow, duplicates: Set<UUID>) -> VMLibraryRow {
        let entry = image.libraryEntry
        let isDuplicate = entry.map { duplicates.contains($0.id) } ?? false
        let isAdopted = entry.map(isAdoptedRestoreImage) ?? false
        let origin: String
        if entry?.isCustom == true {
            origin = "Added by you"
        } else if isAdopted {
            origin = "\(image.kind.displayName) · downloaded earlier"
        } else {
            origin = image.kind.displayName
        }
        let size = image.status == .unavailable ? nil : (image.sizeBytes.map(VMWizardModel.sizeText) ?? "size unknown")
        let detail = [origin, size].compactMap { $0 }.joined(separator: " · ")

        var statusText = image.status.text
        var progress: Double?
        var actions: [VMLibraryAction] = []
        switch image.status {
        case .downloaded:
            if let entry { actions = [.delete(entry.id)] }
        case .inLibrary:
            guard let entry else { break }
            if isDuplicate {
                statusText = duplicateText
                actions = [.deleteDuplicate(entry.id)]
            } else {
                actions = [entry.isCustom ? .remove(entry.id) : .delete(entry.id)]
            }
        case .download:
            statusText = "Not downloaded"
            if let catalogID = image.catalogID { actions = [.download(catalogID)] }
        case .downloading(let value):
            progress = value
            if let catalogID = image.catalogID { actions = [.cancel(catalogID)] }
        case .failed:
            if let catalogID = image.catalogID { actions = [.retry(catalogID)] }
        case .missing:
            if let entry { actions = [.locate(entry.id), .remove(entry.id)] }
        case .unavailable:
            break
        }
        return VMLibraryRow(image: image, detail: detail, statusText: statusText, progress: progress,
                            isDuplicate: isDuplicate, actions: actions, sizeText: size)
    }

    // MARK: Duplicates

    /// Restore images adopted in place from the old `RestoreImages` folder (not custom, not downloaded here).
    static func isAdoptedRestoreImage(_ entry: VMImageLibraryEntry) -> Bool {
        entry.kind == .macOS && !entry.isCustom && entry.catalogID == nil && entry.customPath != nil
    }

    /// Adopted restore images whose build a catalog download also brought into the library.
    static func duplicateIDs(in library: [VMImageLibraryEntry]) -> Set<UUID> {
        let downloadedBuilds = Set(library.filter { $0.kind == .macOS && $0.catalogID != nil }.compactMap(build(of:)))
        return Set(library.filter { isAdoptedRestoreImage($0) && build(of: $0).map(downloadedBuilds.contains) == true }.map(\.id))
    }

    /// The macOS build of a library entry: from its catalog id (`macos-<version>-<build>`), Apple's
    /// file name (`UniversalMac_<version>_<build>_Restore.ipsw`), or a name ending in `(<build>)`.
    static func build(of entry: VMImageLibraryEntry) -> String? {
        if let catalogID = entry.catalogID, catalogID.hasPrefix("macos-"), let last = catalogID.split(separator: "-").last {
            return String(last)
        }
        if let path = entry.customPath ?? entry.fileName,
           let parsed = VMImageLibraryStore.restoreImageName(URL(fileURLWithPath: path).lastPathComponent) {
            return parsed.build
        }
        guard entry.displayName.hasSuffix(")"), let open = entry.displayName.lastIndex(of: "(") else { return nil }
        let build = entry.displayName[entry.displayName.index(after: open)..<entry.displayName.index(before: entry.displayName.endIndex)]
        return build.isEmpty ? nil : String(build)
    }

    // MARK: Notes

    /// Deleting an image a VM still boots its installer from is allowed, but says which VMs.
    static func inUseWarning(path: String, kind: VMKind, machines: [VMSummary]) -> String? {
        let target = URL(fileURLWithPath: path).standardizedFileURL.path
        let names = machines.filter { summary in
            summary.config?.installerPath.map { URL(fileURLWithPath: $0).standardizedFileURL.path == target } ?? false
        }.map(\.name).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        guard !names.isEmpty else { return nil }
        let what = kind == .linux ? "ISO" : "image"
        if names.count == 1 { return "\(names[0]) still uses this \(what) as its installer." }
        let list = names.dropLast().joined(separator: ", ") + " and " + (names.last ?? "")
        return "\(list) still use this \(what) as their installer."
    }

    static func usedText(_ bytes: Int64) -> String {
        bytes > 0 ? "\(VMWizardModel.sizeText(bytes)) used" : "Nothing downloaded yet"
    }

    /// Which servers the list and its downloads contact, and when.
    static let serversNote = "Låda contacts Apple (mesu.apple.com, updates.cdn-apple.com) and the distributions "
        + "(cdimage.ubuntu.com, dl.fedoraproject.org, cdimage.debian.org, download.rockylinux.org, repo.almalinux.org, "
        + "download.opensuse.org, dl-cdn.alpinelinux.org, kali.download, channels.nixos.org and releases.nixos.org, "
        + "and the HTTPS mirrors Debian and openSUSE send downloads to) only while this list is open and when you "
        + "download an image. "
        + "Every download is checked against the checksum its publisher lists before it's kept."
}
