import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The VM image library: catalog and custom installer images with their status and size,
/// Download / Cancel / Delete / Remove, Add Custom Image…, the space used and Show in Finder.
/// Settings → VM Images shows it as a compact table, the VM Library page as library cards; the
/// data comes from `VMLibraryModel` either way.
struct VMLibraryView: View {
    enum Layout { case table, cards }

    @ObservedObject var appState: AppState
    var title = "VM Images"
    var layout: Layout = .table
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
        Group {
            switch layout {
            case .table: table(rows)
            case .cards: cardsPage(rows)
            }
        }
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

    private var storedText: String {
        "Stored in \(folderForDisplay) · \(VMLibraryModel.usedText(images.usedBytes()))"
    }

    // MARK: Table (Settings)

    private func table(_ rows: [VMLibraryRow]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                NordicSectionHeader(
                    title,
                    subtitle: storedText,
                    info: "Installer images for virtual machines. Downloaded images stay here and are reused by later VMs; custom images are used where they are and never copied or deleted.")
                Spacer()
                showFolderButton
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
                addCustomButton
                Spacer()
            }

            Text(VMLibraryModel.serversNote)
                .font(.system(size: 11))
                .foregroundStyle(NordicTheme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .nordicSurface()
    }

    // MARK: Cards (VM Library page)

    private func cardsPage(_ rows: [VMLibraryRow]) -> some View {
        let groups = VMLibraryCardModel.groups(rows.map(VMLibraryCardModel.init(row:)))
        return VStack(spacing: 0) {
            pageHeader
            Divider().overlay(NordicTheme.borderSubtle)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    notes
                    VStack(alignment: .leading, spacing: 14) {
                        ForEach(groups, id: \.group) { group in
                            LibrarySectionHeader(group.group.title, count: group.cards.count)
                            LazyVGrid(columns: LibraryCardGrid.columns, spacing: LibraryCardGrid.spacing) {
                                ForEach(group.cards) { card in libraryCard(card) }
                            }
                        }
                    }
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier(AccessibilityID.vmLibraryList)
                    unsupportedSystems
                    Text(VMLibraryModel.serversNote)
                        .font(.system(size: 11))
                        .foregroundStyle(NordicTheme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(LibraryCardGrid.padding)
            }
        }
    }

    /// Title and one-line description like the other pages, with where the images are stored.
    private var pageHeader: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(NordicTheme.primaryText)
                Text("Installer images for virtual machines: download macOS and Linux once, then reuse them for every new VM.")
                    .font(.system(size: 11))
                    .foregroundStyle(NordicTheme.secondaryText)
                Text(storedText)
                    .font(NordicTheme.monoFontSmall)
                    .foregroundStyle(NordicTheme.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer()
            addCustomButton
            showFolderButton
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .nordicBar()
    }

    @ViewBuilder
    private var notes: some View {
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
    }

    private var addCustomButton: some View {
        Button {
            addCustom()
        } label: {
            Label("Add Custom Image…", systemImage: "plus")
        }
        .controlSize(.small)
        .accessibilityIdentifier(AccessibilityID.vmLibraryAddCustom)
    }

    private var showFolderButton: some View {
        Button {
            showFolderInFinder()
        } label: {
            Label("Show in Finder", systemImage: "folder")
        }
        .controlSize(.small)
        .accessibilityIdentifier(AccessibilityID.vmLibraryShowInFinder)
    }

    private func libraryCard(_ card: VMLibraryCardModel) -> some View {
        let primary = card.primary.map { action in
            LibraryCardAction(
                title: action.title,
                isProminent: true,
                items: card.secondary.map { item in
                    LibraryCardAction.Item(title: item.title, isDestructive: item.isDestructive) { perform(item, card.row) }
                },
                accessibilityID: AccessibilityID.vmLibraryAction,
                perform: { perform(action, card.row) }
            )
        }
        return LibraryCard(
            systemImage: card.group == .macOS ? "apple.logo" : (card.group == .linux ? "terminal" : "opticaldiscdrive"),
            title: card.title,
            badge: card.badge.map { LibraryCardBadge(title: $0.title, color: badgeColor($0)) },
            description: card.description,
            metaLine: card.metaLine,
            progress: card.progress,
            accent: accent,
            actions: primary.map { [$0] } ?? [],
            isDimmed: card.isDimmed
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(AccessibilityID.vmLibraryRow)
    }

    /// Systems people ask for that Apple's framework can't run (Windows), greyed out with the reason.
    private var unsupportedSystems: some View {
        VStack(alignment: .leading, spacing: 14) {
            LibrarySectionHeader("Windows", count: VMUnsupportedSystem.all.count)
            LazyVGrid(columns: LibraryCardGrid.columns, spacing: LibraryCardGrid.spacing) {
                ForEach(VMUnsupportedSystem.all) { system in
                    LibraryCard(
                        systemImage: "nosign",
                        title: system.title,
                        badge: LibraryCardBadge(title: "Not supported", color: NordicTheme.secondaryText),
                        description: system.summary,
                        metaLine: "arm64 · runs in other virtualization apps",
                        accent: accent,
                        actions: [LibraryCardAction(
                            title: system.linkTitle, systemImage: "arrow.up.right.square",
                            help: system.linkURL.absoluteString,
                            accessibilityID: AccessibilityID.vmLibraryUnsupportedLink,
                            perform: { NSWorkspace.shared.open(system.linkURL) })],
                        isDimmed: true
                    )
                    .help(system.reason)
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier(AccessibilityID.vmLibraryUnsupported)
                }
            }
        }
    }

    private func badgeColor(_ badge: VMLibraryCardModel.Badge) -> Color {
        switch badge {
        case .downloaded, .inLibrary: return NordicTheme.statusGreen
        case .downloading: return accent
        case .failed, .missing, .duplicate: return NordicTheme.statusAmber
        case .unavailable: return NordicTheme.secondaryText
        }
    }

    private var folderForDisplay: String {
        images.libraryFolder.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")
    }

    // MARK: Actions

    private func perform(_ action: VMLibraryCardModel.Action, _ row: VMLibraryRow) {
        switch action {
        case .library(let libraryAction):
            perform(libraryAction, row)
        case .useForNewVM(let choice):
            appState.presentNewVM(kind: row.image.kind, image: choice)
        case .showInFinder:
            if let entry = row.image.libraryEntry { showInFinder(entry) }
        case .copyURL(let url):
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(url.absoluteString, forType: .string)
        }
    }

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
        guard let url = VMImageLocator.pickReplacement(for: id, in: images) else { return }
        Task { problem = await VMImageLocator.replace(id, with: url, in: images) }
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

    private func pickImage(kind: VMKind?) -> URL? { VMImageLocator.pickImage(kind: kind) }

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
        VMLibraryView(appState: appState, title: "VM Library", layout: .cards)
    }
}

/// Finds a library image's file again after it was moved or deleted (VM Library and VM Overview).
@MainActor
enum VMImageLocator {
    /// Asks for the file of the entry `id`; nil when cancelled or the entry is gone.
    static func pickReplacement(for id: UUID, in images: any VMImageService) -> URL? {
        guard let old = images.library.first(where: { $0.id == id }) else { return nil }
        return pickImage(kind: old.kind)
    }

    /// The new place replaces the old entry. Returns a plain-words problem, or nil when it worked.
    static func replace(_ id: UUID, with url: URL, in images: any VMImageService) async -> String? {
        guard let old = images.library.first(where: { $0.id == id }) else { return nil }
        do {
            let entry = try await images.addCustom(url: url)
            guard entry.kind == old.kind else {
                return "That file installs \(entry.kind.displayName), not \(old.kind.displayName)."
            }
            if entry.id != old.id { try images.delete(libraryID: old.id) }
            return nil
        } catch {
            return VMImageErrors.message(for: error)
        }
    }

    static func pickImage(kind: VMKind?) -> URL? {
        let linux = [UTType(filenameExtension: "iso") ?? .diskImage, UTType(filenameExtension: "img") ?? .diskImage]
        let mac = [UTType(filenameExtension: "ipsw") ?? .data]
        switch kind {
        case .linux?: return VMDetailView.pickFile(types: linux, title: "Locate the Linux Installer ISO")
        case .macOS?: return VMDetailView.pickFile(types: mac, title: "Locate the macOS Restore Image")
        case nil: return VMDetailView.pickFile(types: linux + mac, title: "Add a Custom Installer Image")
        }
    }
}
