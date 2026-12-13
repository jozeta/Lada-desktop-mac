import SwiftUI
import UniformTypeIdentifiers

/// One installer image the wizard offers for a kind: a catalog image (downloaded or not), an image
/// in the library that the catalog doesn't list (custom or adopted), or a distribution the catalog
/// couldn't resolve right now.
struct VMWizardImageRow: Identifiable, Equatable {
    enum Status: Equatable {
        case downloaded
        case inLibrary
        case download(sizeBytes: Int64?)
        case downloading(progress: Double)
        case failed(String)
        case missing(path: String)
        case unavailable

        var text: String {
            switch self {
            case .downloaded: return "Downloaded"
            case .inLibrary: return "In library"
            case .download(let size): return "Download · \(size.map(VMWizardModel.sizeText) ?? "size unknown")"
            case .downloading(let progress): return "Downloading \(Int((progress * 100).rounded()))%"
            case .failed(let reason): return "Download failed: \(reason)"
            case .missing(let path): return "Missing: \(path)"
            case .unavailable: return "Not available right now"
            }
        }

        var isReady: Bool { self == .downloaded || self == .inLibrary }
    }

    var id: String
    var title: String
    var detail: String?
    var status: Status
    /// What selecting the row picks; nil when it can't be picked (missing file, unavailable).
    var choice: VMImageChoice?
    var kind: VMKind
    /// The catalog image the row stands for, if any.
    var catalogID: String?
    /// The image on this Mac the row stands for, if any.
    var libraryEntry: VMImageLibraryEntry?
    /// Reported by the catalog or measured on disk; never guessed.
    var sizeBytes: Int64?

    static func rows(
        kind: VMKind, catalog: [VMImageCatalogEntry], library: [VMImageLibraryEntry],
        downloads: [String: VMImageDownloadState], isMissing: (VMImageLibraryEntry) -> Bool
    ) -> [VMWizardImageRow] {
        var rows: [VMWizardImageRow] = []
        var listed = Set<UUID>()
        let offered = catalog.filter { $0.kind == kind }
        for entry in offered {
            let status: Status
            let stored = VMImageLibraryEntry.matching(catalogID: entry.id, catalog: catalog, library: library)
            if let stored, !isMissing(stored) {
                status = .downloaded
            } else {
                switch downloads[entry.id] {
                case .running(let progress, _, _)?: status = .downloading(progress: progress)
                case .failed(let reason)?: status = .failed(reason)
                case nil: status = .download(sizeBytes: entry.sizeBytes)
                }
            }
            if let stored { listed.insert(stored.id) }
            rows.append(VMWizardImageRow(
                id: "catalog:\(entry.id)", title: entry.displayName, detail: detail(entry), status: status,
                choice: .catalog(entry.id), kind: kind, catalogID: entry.id,
                libraryEntry: status == .downloaded ? stored : nil, sizeBytes: entry.sizeBytes ?? stored?.sizeBytes))
        }
        // Distributions Låda knows but couldn't resolve (offline, no cached catalog). One already
        // downloaded is listed once, as downloaded, and can still be picked from the library.
        if kind == .linux {
            for source in LinuxImageSource.all where !offered.contains(where: { $0.id == source.id }) {
                if let stored = library.first(where: { $0.catalogID == source.id && $0.kind == kind }), !isMissing(stored) {
                    listed.insert(stored.id)
                    rows.append(VMWizardImageRow(
                        id: "catalog:\(source.id)", title: source.displayName, detail: stored.fileName, status: .downloaded,
                        choice: .library(stored.id), kind: kind, catalogID: source.id, libraryEntry: stored,
                        sizeBytes: stored.sizeBytes))
                } else {
                    rows.append(VMWizardImageRow(
                        id: "catalog:\(source.id)", title: source.displayName, detail: nil, status: .unavailable,
                        choice: nil, kind: kind, catalogID: source.id, libraryEntry: nil, sizeBytes: nil))
                }
            }
        }
        for entry in library where entry.kind == kind && !listed.contains(entry.id) {
            let missing = isMissing(entry)
            rows.append(VMWizardImageRow(
                id: "library:\(entry.id.uuidString)", title: entry.displayName,
                detail: entry.isCustom ? "Added by you" : entry.version,
                status: missing ? .missing(path: entry.customPath ?? entry.fileName ?? "") : .inLibrary,
                choice: missing ? nil : .library(entry.id), kind: kind, catalogID: nil, libraryEntry: entry,
                sizeBytes: entry.sizeBytes))
        }
        return rows
    }

    private static func detail(_ entry: VMImageCatalogEntry) -> String? {
        if entry.kind == .macOS { return entry.build.map { "Build \($0)" } }
        return entry.version.isEmpty ? nil : entry.fileName
    }
}

/// The System step's image list: radio rows with each image's status, and "Add a custom …".
struct VMWizardImageList: View {
    @ObservedObject var appState: AppState
    let kind: VMKind
    @Binding var selection: VMImageChoice?
    @State private var addProblem: String?

    private var images: any VMImageService { appState.vmImages }
    private var accent: Color { NordicTheme.accent(for: appState.preferences.accentThemeChoice) }

    var body: some View {
        let rows = VMWizardImageRow.rows(kind: kind, catalog: images.catalog, library: images.library,
                                         downloads: images.downloads, isMissing: images.isMissing)
        VStack(alignment: .leading, spacing: 4) {
            ForEach(rows) { row in rowView(row) }
            if let note = images.catalogNote {
                Text(note).font(.system(size: 11)).foregroundStyle(NordicTheme.secondaryText)
            }
            Button {
                addCustom()
            } label: {
                Label(kind == .macOS ? "Add a custom .ipsw…" : "Add a custom ISO…", systemImage: "plus")
            }
            .buttonStyle(.borderless)
            .padding(.top, 4)
            .accessibilityIdentifier(AccessibilityID.vmCreateAddCustomImage)
            if let addProblem {
                Text(addProblem).font(.system(size: 11)).foregroundStyle(NordicTheme.statusAmber)
            }
        }
        .accessibilityIdentifier(AccessibilityID.vmCreateImageList)
        .task { await images.refreshCatalog() }
    }

    private func rowView(_ row: VMWizardImageRow) -> some View {
        let selected = row.choice != nil && row.choice == selection
        return Button {
            if let choice = row.choice { selection = choice }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                    .foregroundStyle(selected ? accent : NordicTheme.secondaryText)
                VStack(alignment: .leading, spacing: 1) {
                    Text(row.title).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(NordicTheme.primaryText)
                    if let detail = row.detail {
                        Text(detail).font(.system(size: 11)).foregroundStyle(NordicTheme.secondaryText)
                            .lineLimit(1).truncationMode(.middle)
                    }
                }
                Spacer(minLength: 8)
                if kind == .linux, quickInstallType(row) != nil {
                    Text("Quick Install")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(accent)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(accent.opacity(0.12)))
                        .help("This installer can set itself up from a username and password (Quick Install).")
                }
                statusLabel(row.status)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .frame(minHeight: 40)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(selected ? accent.opacity(0.14) : Color.clear))
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(selected ? accent.opacity(0.7) : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(row.choice == nil)
        .opacity(row.choice == nil ? 0.6 : 1)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(AccessibilityID.vmCreateImageRow)
    }

    private func quickInstallType(_ row: VMWizardImageRow) -> QuickInstallType? {
        guard let choice = row.choice else { return nil }
        return QuickInstallSupport.support(for: choice, kind: kind, library: images.library,
                                           customTypes: appState.quickInstallProfiles.customImageTypes).type
    }

    private func statusLabel(_ status: VMWizardImageRow.Status) -> some View {
        let color: Color
        switch status {
        case .downloaded, .inLibrary: color = NordicTheme.statusGreen
        case .download, .downloading: color = accent
        case .failed, .missing: color = NordicTheme.statusAmber
        case .unavailable: color = NordicTheme.secondaryText
        }
        return HStack(spacing: 4) {
            if status.isReady { Image(systemName: "checkmark") }
            Text(status.text).lineLimit(1).truncationMode(.middle)
        }
        .font(.system(size: 11.5, weight: .medium))
        .foregroundStyle(color)
        .frame(maxWidth: 220, alignment: .trailing)
    }

    private func addCustom() {
        let types: [UTType] = kind == .macOS
            ? [UTType(filenameExtension: "ipsw") ?? .data]
            : [UTType(filenameExtension: "iso") ?? .diskImage, UTType(filenameExtension: "img") ?? .diskImage]
        guard let url = VMDetailView.pickFile(types: types, title: kind == .macOS ? "Add a macOS Restore Image" : "Add a Linux Installer ISO") else { return }
        Task {
            do {
                let entry = try await images.addCustom(url: url)
                guard entry.kind == kind else {
                    addProblem = "That file installs \(entry.kind.displayName), not \(kind.displayName)."
                    return
                }
                addProblem = nil
                selection = .library(entry.id)
            } catch {
                addProblem = VMImageErrors.message(for: error)
            }
        }
    }
}
