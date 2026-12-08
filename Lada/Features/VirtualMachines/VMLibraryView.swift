import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The VM image library: catalog and custom installer images with their status and size,
/// Download / Cancel / Delete / Remove, Add Custom Image…, the space used and Show in Finder.
/// Shown in Settings → VM Images and as the VM Library page; the data comes from `VMLibraryModel`.
struct VMLibraryView: View {
    @ObservedObject var appState: AppState
    var title = "VM Images"
    @State private var problem: String?
    @State private var pendingDelete: PendingDelete?

    private struct PendingDelete: Identifiable {
        let action: VMLibraryAction
        let name: String
        let warning: String?
        var id: String { "\(action)" }
    }

    private var images: any VMImageService { appState.vmImages }
    private var accent: Color { NordicTheme.accent(for: appState.preferences.accentThemeChoice) }

    var body: some View {
        let rows = VMLibraryModel.rows(catalog: images.catalog, library: images.library,
                                       downloads: images.downloads, isMissing: images.isMissing)
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                NordicSectionHeader(
                    title,
                    subtitle: "Stored in \(folderForDisplay) · \(VMLibraryModel.usedText(images.usedBytes()))",
                    info: "Installer images for virtual machines. Downloaded images stay here and are reused by later VMs; custom images are used where they are and never copied or deleted.")
                Spacer()
                Button {
                    showFolderInFinder()
                } label: {
                    Label("Show in Finder", systemImage: "folder")
                }
                .controlSize(.small)
                .accessibilityIdentifier(AccessibilityID.vmLibraryShowInFinder)
            }

            VStack(spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                    if index > 0 { Divider().overlay(NordicTheme.borderSubtle) }
                    VMLibraryRowView(row: row, accent: accent, perform: perform, showInFinder: showInFinder)
                }
            }
            .accessibilityIdentifier(AccessibilityID.vmLibraryList)

            if let note = images.catalogNote {
                Label(note, systemImage: "wifi.slash")
                    .font(.system(size: 11.5))
                    .foregroundStyle(NordicTheme.statusAmber)
            }
            if let problem {
                Text(problem)
                    .font(.system(size: 11.5))
                    .foregroundStyle(NordicTheme.statusAmber)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Button {
                    addCustom()
                } label: {
                    Label("Add Custom Image…", systemImage: "plus")
                }
                .controlSize(.small)
                .accessibilityIdentifier(AccessibilityID.vmLibraryAddCustom)
                Spacer()
            }

            Text(VMLibraryModel.serversNote)
                .font(.system(size: 11))
                .foregroundStyle(NordicTheme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .nordicSurface()
        .accessibilityIdentifier(AccessibilityID.vmLibraryPage)
        .task { await images.refreshCatalog() }
        .confirmationDialog(
            "Delete “\(pendingDelete?.name ?? "")”?",
            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
            titleVisibility: .visible,
            presenting: pendingDelete
        ) { pending in
            Button("Delete", role: .destructive) {
                pendingDelete = nil
                run(pending.action)
            }
            .accessibilityIdentifier(AccessibilityID.vmLibraryConfirmDelete)
        } message: { pending in
            Text([pending.warning, "The file is deleted from this Mac."].compactMap { $0 }.joined(separator: " "))
        }
    }

    private var folderForDisplay: String {
        images.libraryFolder.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")
    }

    // MARK: Actions

    private func perform(_ action: VMLibraryAction, _ row: VMLibraryRow) {
        guard action.isDestructive else { return run(action) }
        let warning = row.image.libraryEntry.flatMap { entry in
            VMLibraryModel.inUseWarning(path: images.fileURL(for: entry).path, kind: entry.kind,
                                        machines: appState.virtualMachines.machines)
        }
        if warning == nil, !appState.preferences.confirmDestructiveActions { return run(action) }
        pendingDelete = PendingDelete(action: action, name: row.title, warning: warning)
    }

    private func run(_ action: VMLibraryAction) {
        problem = nil
        switch action {
        case .download(let id), .retry(let id):
            Task {
                do {
                    _ = try await images.download(catalogID: id)
                } catch is CancellationError {
                    // Cancelled from this list or a VM row: nothing to report.
                } catch {
                    problem = VMImageErrors.message(for: error)
                }
            }
        case .cancel(let id):
            images.cancelDownload(catalogID: id)
        case .delete(let id), .deleteDuplicate(let id), .remove(let id):
            do {
                try images.delete(libraryID: id)
            } catch {
                problem = VMImageErrors.message(for: error)
            }
        case .locate(let id):
            locate(id)
        }
    }

    /// Choose the missing file again: the new place replaces the old entry.
    private func locate(_ id: UUID) {
        guard let old = images.library.first(where: { $0.id == id }), let url = pickImage(kind: old.kind) else { return }
        Task {
            do {
                let entry = try await images.addCustom(url: url)
                guard entry.kind == old.kind else {
                    problem = "That file installs \(entry.kind.displayName), not \(old.kind.displayName)."
                    return
                }
                if entry.id != old.id { try images.delete(libraryID: old.id) }
            } catch {
                problem = VMImageErrors.message(for: error)
            }
        }
    }

    private func addCustom() {
        guard let url = pickImage(kind: nil) else { return }
        Task {
            do {
                _ = try await images.addCustom(url: url)
                problem = nil
            } catch {
                problem = VMImageErrors.message(for: error)
            }
        }
    }

    private func pickImage(kind: VMKind?) -> URL? {
        let linux = [UTType(filenameExtension: "iso") ?? .diskImage, UTType(filenameExtension: "img") ?? .diskImage]
        let mac = [UTType(filenameExtension: "ipsw") ?? .data]
        switch kind {
        case .linux?: return VMDetailView.pickFile(types: linux, title: "Locate the Linux Installer ISO")
        case .macOS?: return VMDetailView.pickFile(types: mac, title: "Locate the macOS Restore Image")
        case nil: return VMDetailView.pickFile(types: linux + mac, title: "Add a Custom Installer Image")
        }
    }

    private func showFolderInFinder() {
        let folder = images.libraryFolder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        NSWorkspace.shared.activateFileViewerSelecting([folder])
    }

    private func showInFinder(_ entry: VMImageLibraryEntry) {
        NSWorkspace.shared.activateFileViewerSelecting([images.fileURL(for: entry)])
    }
}

/// One image: name and origin · size, its status, and the buttons for what it offers.
struct VMLibraryRowView: View {
    let row: VMLibraryRow
    let accent: Color
    let perform: (VMLibraryAction, VMLibraryRow) -> Void
    let showInFinder: (VMImageLibraryEntry) -> Void

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(row.title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(NordicTheme.primaryText)
                Text(row.detail)
                    .font(.system(size: 11))
                    .foregroundStyle(NordicTheme.secondaryText)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 3) {
                Text(row.statusText)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(statusColor)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .multilineTextAlignment(.trailing)
                if let progress = row.progress {
                    ProgressView(value: progress)
                        .progressViewStyle(.linear)
                        .tint(accent)
                        .frame(width: 120)
                }
            }
            .frame(maxWidth: 260, alignment: .trailing)
            HStack(spacing: 6) {
                ForEach(row.actions, id: \.self) { action in
                    Button(action.title, role: action.isDestructive ? .destructive : nil) { perform(action, row) }
                        .controlSize(.small)
                        .accessibilityIdentifier(AccessibilityID.vmLibraryAction)
                }
            }
            .frame(minWidth: 70, alignment: .trailing)
        }
        .padding(.vertical, 8)
        .opacity(row.status == .unavailable ? 0.65 : 1)
        .contentShape(Rectangle())
        .contextMenu {
            if let entry = row.image.libraryEntry, row.status.isReady {
                Button("Show in Finder") { showInFinder(entry) }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(AccessibilityID.vmLibraryRow)
    }

    private var statusColor: Color {
        if row.isDuplicate { return NordicTheme.statusAmber }
        switch row.status {
        case .downloaded, .inLibrary: return NordicTheme.statusGreen
        case .downloading: return accent
        case .failed, .missing: return NordicTheme.statusAmber
        case .download, .unavailable: return NordicTheme.secondaryText
        }
    }
}

/// The VM Library page in the sidebar's Library group.
struct VMLibraryPage: View {
    @ObservedObject var appState: AppState

    var body: some View {
        ScrollView {
            VMLibraryView(appState: appState, title: "VM Library")
                .frame(maxWidth: 900, alignment: .leading)
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
