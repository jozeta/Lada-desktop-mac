import SwiftUI
import AppKit
import UniformTypeIdentifiers

public struct ContainerFileEntry: Identifiable, Equatable, Sendable {
    public var id: String { fullPath }
    public let name: String
    public let fullPath: String
    public let permissions: String
    public let owner: String
    public let sizeBytes: Int64
    public let modifiedText: String
    public let isDirectory: Bool
    public let isSymlink: Bool
    public let symlinkTarget: String?

    public var formattedSize: String {
        if isDirectory { return "—" }
        return NordicFormat.bytes(fromByteCount: sizeBytes, countStyle: .file)
    }
}

/// What the Files tab browses: a container, or a machine through its underlying container
/// (`container exec` and `container copy` take the machine's `containerId`).
public struct FileBrowserTarget: Equatable, Sendable {
    /// The ID that `container exec` / `container copy` accept.
    public let execID: String
    /// Shown to the user.
    public let name: String
    public let isRunning: Bool
    /// A virtual machine: commands over `ssh`, copies over `scp` (instead of `container exec/copy`).
    public let ssh: VMSSHEndpoint?

    public init(execID: String, name: String, isRunning: Bool, ssh: VMSSHEndpoint? = nil) {
        self.execID = execID
        self.name = name
        self.isRunning = isRunning
        self.ssh = ssh
    }
}

public struct ContainerFileBrowserView: View {
    @ObservedObject var appState: AppState
    public let target: FileBrowserTarget

    @State private var isLoadingDirectory: Bool = false
    @State private var directoryError: String?

    // File Editor / Preview state
    @State private var isSavingFile: Bool = false
    @State private var fileStatusBanner: String?
    @State private var isFileDropTargeted: Bool = false
    @State private var showNewFolderSheet: Bool = false
    @State private var newFolderName: String = ""

    /// Folder, listing, open file and unsaved edits, owned by the container's workspace so they
    /// survive switching containers and sections.
    @ObservedObject private var state: ContainerFilesState

    public init(appState: AppState, container: ContainerModel, state: ContainerFilesState) {
        self.init(appState: appState, target: FileBrowserTarget(execID: container.id, name: container.id, isRunning: container.state == .running), state: state)
    }

    public init(appState: AppState, target: FileBrowserTarget, state: ContainerFilesState) {
        self.appState = appState
        self.target = target
        self.state = state
    }

    /// A VM's user's home folder first; container favourites otherwise.
    private var quickJumps: [String] {
        if let ssh = target.ssh { return ["/", VMSSHEndpoint.homeFolder(user: ssh.user), "/etc", "/var/log", "/tmp"] }
        return ["/", "/etc", "/var/log", "/usr/share/nginx/html", "/app", "/tmp"]
    }

    private var breadcrumbSegments: [(label: String, path: String)] {
        let trimmed = state.currentPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if trimmed.isEmpty {
            return [("/", "/")]
        }
        var result: [(String, String)] = [("/", "/")]
        var running = ""
        for comp in trimmed.split(separator: "/").map(String.init) {
            running += "/\(comp)"
            result.append((comp, running))
        }
        return result
    }

    public var body: some View {
        VStack(spacing: 0) {
            browserToolbar
            Divider().overlay(NordicTheme.borderSubtle)

            if !target.isRunning {
                NordicEmptyState(
                    icon: .volumes,
                    title: "\(target.name) Is Not Running",
                    description: "Start '\(target.name)' to browse, edit, upload, or download files inside the container filesystem."
                )
            } else {
                HSplitView {
                    // Left: Directory Listing Table
                    // Minimums must fit together in the container inspector (about 590 pt at
                    // the default window size), or the whole tab overflows and is clipped.
                    directoryListPane
                        .frame(minWidth: 260, idealWidth: 330)

                    // Right: In-Place File Preview & Editor
                    fileInspectorPane
                        .frame(minWidth: 220, idealWidth: 300)
                }
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $isFileDropTargeted) { providers in
            handleDroppedHostFiles(providers: providers)
        }
        .overlay {
            if isFileDropTargeted && target.isRunning {
                ZStack {
                    Color.black.opacity(0.38)
                    VStack(spacing: 8) {
                        Image(systemName: "arrow.up.doc.fill")
                            .font(.system(size: 32, weight: .semibold))
                            .foregroundStyle(NordicTheme.accent(for: appState.preferences.accentThemeChoice))
                        Text("Drop File to Upload into \(state.currentPath)")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(NordicTheme.primaryText)
                    }
                    .padding(20)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .allowsHitTesting(false)
            }
        }
        .sheet(isPresented: $showNewFolderSheet) {
            newFolderSheetView
        }
        .onChange(of: appState.refreshGeneration) { _, _ in
            if target.isRunning { Task { await loadDirectory(path: state.currentPath) } }
        }
        .task(id: "\(target.execID)-\(target.isRunning)") {
            if target.isRunning {
                await loadDirectory(path: state.currentPath)
            }
        }
    }

    // MARK: - Browser Toolbar

    private var browserToolbar: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                Button {
                    navigateUp()
                } label: {
                    Image(systemName: "chevron.up")
                }
                .controlSize(.small)
                .disabled(state.currentPath == "/" || !target.isRunning)
                .help("Go to Parent Directory")

                // Breadcrumbs
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(Array(breadcrumbSegments.enumerated()), id: \.offset) { idx, seg in
                            if idx > 0 {
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 9))
                                    .foregroundStyle(NordicTheme.secondaryText)
                            }
                            Button(seg.label) {
                                Task { await loadDirectory(path: seg.path) }
                            }
                            .buttonStyle(.plain)
                            .font(NordicTheme.monoFontSmall)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(
                                RoundedRectangle(cornerRadius: 4)
                                    .fill(seg.path == state.currentPath ? Color.primary.opacity(0.12) : Color.clear)
                            )
                        }
                    }
                }

                Spacer()

                if let fileStatusBanner {
                    Text(fileStatusBanner)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(NordicTheme.statusGreen)
                        .lineLimit(1)
                }

                // Full labels when there is room, icons when the inspector is narrow.
                ViewThatFits(in: .horizontal) {
                    toolbarActions(iconOnly: false)
                    toolbarActions(iconOnly: true)
                }
            }

            // Quick Jump Bar
            HStack(spacing: 6) {
                Text("Quick Jump:")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(NordicTheme.secondaryText)
                    .fixedSize()
                // Scrolls instead of pushing the toolbar wider than the pane.
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(quickJumps, id: \.self) { preset in
                            Button(preset) {
                                Task { await loadDirectory(path: preset) }
                            }
                            .controlSize(.mini)
                            .buttonStyle(.bordered)
                            .disabled(!target.isRunning)
                        }
                    }
                }
                Text(verbatim: "\(state.entries.count) items")
                    .font(NordicTheme.monoFontSmall)
                    .foregroundStyle(NordicTheme.secondaryText)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .nordicBar()
    }

    private func toolbarActions(iconOnly: Bool) -> some View {
        HStack(spacing: 8) {
            Button {
                newFolderName = ""
                showNewFolderSheet = true
            } label: {
                if iconOnly { Image(systemName: "folder.badge.plus") } else { Label("New Folder", systemImage: "folder.badge.plus") }
            }
            .help("New Folder")
            Button {
                uploadFileViaOpenPanel()
            } label: {
                if iconOnly { Image(systemName: "square.and.arrow.up") } else { Label("Upload File…", systemImage: "square.and.arrow.up") }
            }
            .help("Upload a file from your Mac")
            Button {
                Task { await loadDirectory(path: state.currentPath) }
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .help("Refresh Directory")
        }
        .controlSize(.small)
        .disabled(!target.isRunning)
        .fixedSize()
    }

    // MARK: - Directory List Pane

    private var directoryListPane: some View {
        VStack(spacing: 0) {
            if isLoadingDirectory && state.entries.isEmpty {  // cached listing stays visible while refreshing
                VStack(spacing: 8) {
                    ProgressView()
                    Text("Listing \(state.currentPath)…")
                        .font(NordicTheme.monoFontSmall)
                        .foregroundStyle(NordicTheme.secondaryText)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let directoryError {
                VStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 24))
                        .foregroundStyle(NordicTheme.statusAmber)
                    Text(directoryError)
                        .font(.system(size: 12))
                        .foregroundStyle(NordicTheme.secondaryText)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 16)
                    Button("Return to /") {
                        Task { await loadDirectory(path: "/") }
                    }
                    .controlSize(.small)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                // Same table design as the Containers list (icon + semibold name, 12 pt secondary
                // columns, transparent, no stripes). Single click previews, double click opens.
                Table(state.entries, selection: $state.selectedEntryID) {
                    TableColumn("Name") { entry in
                        HStack(spacing: 7) {
                            Image(systemName: entry.isDirectory ? "folder.fill" : (entry.isSymlink ? "arrow.turn.down.right" : "doc.text"))
                                .font(.system(size: 12))
                                .foregroundStyle(entry.isDirectory ? NordicTheme.accent(for: appState.preferences.accentThemeChoice) : NordicTheme.secondaryText)
                                .frame(width: 16)
                            Text(entry.name)
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(NordicTheme.primaryText)
                                .lineLimit(1)
                                .help(entry.symlinkTarget.map { "→ \($0)" } ?? entry.fullPath)
                        }
                    }
                    .width(min: 140, ideal: 200)
                    TableColumn("Size") { entry in
                        Text(entry.formattedSize)
                            .font(.system(size: 12).monospacedDigit())
                            .foregroundStyle(NordicTheme.secondaryText)
                    }
                    .width(min: 60, ideal: 75)
                    TableColumn("Modified") { entry in
                        Text(entry.modifiedText)
                            .font(.system(size: 12).monospacedDigit())
                            .foregroundStyle(NordicTheme.secondaryText)
                    }
                    .width(min: 85, ideal: 100)
                    TableColumn("Permissions") { entry in
                        Text(entry.permissions)
                            .font(NordicTheme.monoFontSmall)
                            .foregroundStyle(NordicTheme.secondaryText)
                    }
                    .width(min: 85, ideal: 95)
                    TableColumn("Owner") { entry in
                        Text(entry.owner)
                            .font(.system(size: 12))
                            .foregroundStyle(NordicTheme.secondaryText)
                    }
                    .width(min: 50, ideal: 70)
                }
                .nordicTransparentTable()
                .contextMenu(forSelectionType: String.self) { ids in
                    if let id = ids.first, let entry = state.entries.first(where: { $0.id == id }) {
                        if entry.isDirectory {
                            Button("Open Folder") { Task { await loadDirectory(path: entry.fullPath) } }
                        } else {
                            Button("Preview / Edit File") { Task { await loadFileContent(for: entry) } }
                            Button("Download to Mac…") { Task { await downloadFileToMac(entry: entry) } }
                        }
                        Divider()
                        Button("Delete", role: .destructive) { Task { await deleteEntry(entry) } }
                    }
                } primaryAction: { ids in
                    if let id = ids.first, let entry = state.entries.first(where: { $0.id == id }) {
                        handleDoubleClick(on: entry)
                    }
                }
                .onChange(of: state.selectedEntryID) { _, id in
                    if let id, let entry = state.entries.first(where: { $0.id == id }) {
                        handleSingleClick(on: entry)
                    }
                }
            }
        }
    }

    // MARK: - Right File Inspector / Editor

    private var fileInspectorPane: some View {
        VStack(spacing: 0) {
            if let entry = state.previewingEntry {
                HStack(spacing: 8) {
                    Image(systemName: "doc.text")
                        .foregroundStyle(NordicTheme.accent(for: appState.preferences.accentThemeChoice))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(entry.name)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(NordicTheme.primaryText)
                            .lineLimit(1)
                        Text(entry.fullPath)
                            .font(NordicTheme.monoFontSmall)
                            .foregroundStyle(NordicTheme.secondaryText)
                            .lineLimit(1)
                    }
                    Spacer()

                    Button {
                        Task { await downloadFileToMac(entry: entry) }
                    } label: {
                        Label("Download…", systemImage: "square.and.arrow.down")
                    }
                    .controlSize(.small)
                    .fixedSize(horizontal: true, vertical: false)

                    Button {
                        Task { await saveEditedFileContent(for: entry) }
                    } label: {
                        if isSavingFile {
                            ProgressView().controlSize(.small)
                        } else {
                            Label("Save to Container", systemImage: "checkmark.circle")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(isSavingFile || state.editorNotice != nil)
                    .fixedSize(horizontal: true, vertical: false)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .nordicBar()
                .overlay(alignment: .bottom) {
                    Divider().overlay(NordicTheme.borderSubtle)
                }

                if let editorNotice = state.editorNotice {
                    Text(editorNotice)
                        .font(.system(size: 12))
                        .foregroundStyle(NordicTheme.secondaryText)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .padding(16)
                        .background(NordicTheme.codeSurface)
                        .accessibilityIdentifier(AccessibilityID.filesEditorNotice)
                } else {
                    TextEditor(text: $state.fileEditorText)
                        .font(NordicTheme.monoFontRegular)
                        .scrollContentBackground(.hidden)
                        .padding(8)
                        .background(NordicTheme.codeSurface)
                }
            } else {
                NordicEmptyState(
                    icon: .dockerfileEditor,
                    title: "Select a File to Inspect or Edit",
                    description: "Single-click any file to view and edit its contents in place, double-click a folder to navigate inside, or drag files from Finder to upload."
                )
            }
        }
        .background(Color.clear)
    }

    private var newFolderSheetView: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Create New Directory in \(state.currentPath)")
                .font(.system(size: 14, weight: .semibold))
            TextField("Folder name (e.g. config)", text: $newFolderName)
                .textFieldStyle(.roundedBorder)
                .frame(width: 300)
            HStack {
                Spacer()
                Button("Cancel") { showNewFolderSheet = false }
                Button("Create") {
                    let name = newFolderName.trimmingCharacters(in: .whitespacesAndNewlines)
                    showNewFolderSheet = false
                    guard !name.isEmpty else { return }
                    Task { await createNewDirectory(named: name) }
                }
                .buttonStyle(.borderedProminent)
                .disabled(newFolderName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
    }

    // MARK: - Filesystem Operations via `container exec`

    private func navigateUp() {
        guard state.currentPath != "/" else { return }
        let parent = (state.currentPath as NSString).deletingLastPathComponent
        Task { await loadDirectory(path: parent.isEmpty ? "/" : parent) }
    }

    private func handleSingleClick(on entry: ContainerFileEntry) {
        if !entry.isDirectory {
            Task { await loadFileContent(for: entry) }
        }
    }

    private func handleDoubleClick(on entry: ContainerFileEntry) {
        if entry.isDirectory {
            state.previewingEntry = nil
            Task { await loadDirectory(path: entry.fullPath) }
        } else {
            Task { await loadFileContent(for: entry) }
        }
    }

    private var fileOps: ContainerFileOperations {
        if let ssh = target.ssh {
            return ContainerFileOperations(transport: VMSSHFileTransport(shell: appState.vmGuestShell, endpoint: ssh))
        }
        return ContainerFileOperations(runtime: appState.runtimeService, containerID: target.execID)
    }

    private func loadDirectory(path: String) async {
        isLoadingDirectory = true
        directoryError = nil
        defer { isLoadingDirectory = false }

        let normalizedPath = path.isEmpty ? "/" : path
        do {
            state.entries = try await fileOps.listDirectory(normalizedPath)
            state.currentPath = normalizedPath
        } catch {
            directoryError = Self.message(for: error)
        }
    }

    private func loadFileContent(for entry: ContainerFileEntry) async {
        do {
            switch try await fileOps.loadText(entry) {
            case .text(let text):
                state.editorNotice = nil
                state.fileEditorText = text
            case .tooLarge(let bytes):
                state.editorNotice = "\(NordicFormat.bytes(fromByteCount: bytes, countStyle: .file)) is too large to edit here (limit \(NordicFormat.bytes(fromByteCount: ContainerFileOperations.maxEditableBytes, countStyle: .file))). Use Download… instead."
                state.fileEditorText = ""
            case .binary:
                state.editorNotice = "This looks like a binary file, so it can't be edited as text. Use Download… instead."
                state.fileEditorText = ""
            }
            state.previewingEntry = entry
        } catch {
            showBanner("Failed to read \(entry.name): \(Self.message(for: error))")
        }
    }

    private func saveEditedFileContent(for entry: ContainerFileEntry) async {
        guard state.editorNotice == nil else { return }
        isSavingFile = true
        defer { isSavingFile = false }
        do {
            try await fileOps.saveText(state.fileEditorText, to: entry.fullPath)
            showBanner("Saved \(entry.name)")
            await loadDirectory(path: state.currentPath)
        } catch {
            showBanner("Save failed: \(Self.message(for: error))")
        }
    }

    private func downloadFileToMac(entry: ContainerFileEntry) async {
        let panel = NSSavePanel()
        panel.title = "Save '\(entry.name)' to Mac"
        panel.nameFieldStringValue = entry.name
        guard panel.runModal() == .OK, let destURL = panel.url else { return }
        do {
            try await fileOps.download(entry.fullPath, to: destURL)
            showBanner("Downloaded \(entry.name)")
        } catch {
            showBanner("Download failed: \(Self.message(for: error))")
        }
    }

    private func createNewDirectory(named folderName: String) async {
        do {
            try await fileOps.makeDirectory(named: folderName, in: state.currentPath)
            showBanner("Created folder \(folderName)")
        } catch {
            showBanner("Create folder failed: \(Self.message(for: error))")
        }
        await loadDirectory(path: state.currentPath)
    }

    private func deleteEntry(_ entry: ContainerFileEntry) async {
        do {
            try await fileOps.remove(entry.fullPath)
            if state.previewingEntry?.id == entry.id {
                state.previewingEntry = nil
            }
            showBanner("Deleted \(entry.name)")
        } catch {
            showBanner("Delete failed: \(Self.message(for: error))")
        }
        await loadDirectory(path: state.currentPath)
    }

    private static func message(for error: Error) -> String {
        if let lada = error as? LadaError {
            let detail = lada.diagnosticOutput?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return detail.isEmpty ? lada.explanation : "\(lada.explanation) \(detail)"
        }
        return error.localizedDescription
    }

    private func uploadFileViaOpenPanel() {
        let panel = NSOpenPanel()
        panel.title = "Upload File to Container (\(state.currentPath))"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        if panel.runModal() == .OK {
            let urls = panel.urls
            Task {
                for url in urls {
                    await uploadHostFile(url: url)
                }
                await loadDirectory(path: state.currentPath)
            }
        }
    }

    private func handleDroppedHostFiles(providers: [NSItemProvider]) -> Bool {
        guard target.isRunning else { return false }
        var handled = false
        for provider in providers where provider.canLoadObject(ofClass: URL.self) {
            handled = true
            _ = provider.loadObject(ofClass: URL.self) { @Sendable url, _ in
                guard let url else { return }
                Task { @MainActor in
                    await uploadHostFile(url: url)
                    await loadDirectory(path: state.currentPath)
                }
            }
        }
        return handled
    }

    private func uploadHostFile(url: URL) async {
        do {
            try await fileOps.upload(url, into: state.currentPath)
            showBanner("Uploaded \(url.lastPathComponent)")
        } catch {
            showBanner("Upload of \(url.lastPathComponent) failed: \(Self.message(for: error))")
        }
    }

    private func showBanner(_ text: String) {
        fileStatusBanner = text
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(3))
            if self.fileStatusBanner == text {
                self.fileStatusBanner = nil
            }
        }
    }
}
