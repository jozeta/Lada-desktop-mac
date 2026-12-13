import SwiftUI
import AppKit

public struct MainWindowView: View {
    @ObservedObject var appState: AppState
    @FocusState private var isSearchFocused: Bool
    @State private var isDockerfileDropTargeted: Bool = false
    @StateObject private var search = UniversalSearchPanel()
    @State private var searchAnchor = ScreenAnchor()
    @Environment(\.openWindow) private var openWindow

    public init(appState: AppState) {
        self.appState = appState
    }

    public var body: some View {
        ZStack {
            NavigationSplitView {
                sidebarView
                    .navigationSplitViewColumnWidth(min: 220, ideal: 230, max: 260)
                    .onDrop(of: [.fileURL, .utf8PlainText], isTargeted: $isDockerfileDropTargeted) { providers in
                        handleWindowDrop(providers: providers)
                    }
            } detail: {
                VStack(spacing: 0) {
                    if let error = appState.activeError {
                        NordicErrorBanner(
                            error: error,
                            onRetry: error.isRetryable ? { Task { await appState.userRefresh() } } : nil,
                            onDismiss: { appState.activeError = nil },
                            onFix: { fix in Task { await appState.perform(fix) } }
                        )
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                    }
                    if let statusMessage = appState.statusFeedbackMessage {
                        statusFeedbackBanner(message: statusMessage)
                    }
                    if appState.preferences.useSimulationWhenCLIMissing && !appState.installation.isInstalled {
                        simulationBanner
                    }
                    contentDetailView
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                // One backdrop behind every section, so glass panels frost the same tint everywhere.
                .nordicPageBackground()
                // On the detail column, so these items sit at the right end of the top bar.
                .toolbar { trailingToolbarContent }
                .onDrop(of: [.fileURL, .utf8PlainText], isTargeted: $isDockerfileDropTargeted) { providers in
                    handleWindowDrop(providers: providers)
                }
            }

            WindowDropPassthroughConfiguringView(
                selectedSection: appState.selectedSection,
                isTargeted: $isDockerfileDropTargeted,
                onFileURLDrop: { url in
                    _ = appState.handleDroppedDockerfile(url: url)
                }
            )
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)

            if isDockerfileDropTargeted {
                dockerfileDropOverlay
            }
        }
        .toolbar {
            ToolbarItem(placement: .navigation) {
                brandHeader
            }
        }
        .sheet(isPresented: $appState.showSetupWizard) {
            SetupWizardView(appState: appState)
        }
        .sheet(item: Binding(
            get: { appState.dnsDomainCreateDraft.map(DNSDomainDraft.init) },
            set: { appState.dnsDomainCreateDraft = $0?.name }
        )) { draft in
            CreateDNSDomainSheet(appState: appState, suggested: draft.name) { appState.dnsDomainCreateDraft = nil }
        }
        .sheet(item: $appState.inspectTarget) { target in
            InspectSheet(appState: appState, target: target) { appState.inspectTarget = nil }
        }
        .sheet(item: Binding(
            get: { appState.saveAsImageContainerID.map(SaveAsImageTarget.init) },
            set: { appState.saveAsImageContainerID = $0?.id }
        )) { target in
            SaveAsImageSheet(appState: appState, containerID: target.id) { appState.saveAsImageContainerID = nil }
        }
        .sheet(isPresented: $appState.showReclaimSheet) {
            ReclaimSpaceSheet(appState: appState) { appState.showReclaimSheet = false }
        }
        .sheet(isPresented: $appState.showCommandPalette) {
            CommandPaletteView(appState: appState) { appState.showCommandPalette = false }
        }
        .sheet(isPresented: $appState.showCreateContainerSheet, onDismiss: { appState.createContainerSheetDismissed() }) {
            CreateContainerWizardView(
                appState: appState,
                initialRequest: appState.createContainerInitialRequest,
                requiresInternalNetwork: appState.createContainerRequiresInternalNetwork,
                initialProblem: appState.createContainerProblem
            )
            .id(appState.createContainerInitialRequest?.name ?? "default-create-sheet")
        }
        .modifier(UpdatePromptPresenter(updates: appState.updates))
        .preferredColorScheme(appState.preferences.appearanceMode.colorScheme)
        .nordicDensity(appState.preferences.uiDensityMode)
        .tint(NordicTheme.accent(for: appState.preferences.accentThemeChoice))
        .onDrop(of: [.fileURL, .utf8PlainText], isTargeted: $isDockerfileDropTargeted) { providers in
            handleWindowDrop(providers: providers)
        }
        .task {
            appState.openVMDisplay = { [openWindow] id in openWindow(id: VMDisplayWindow.windowID, value: id) }
            await appState.performInitialBootstrap()
        }
    }

    private func statusFeedbackBanner(message: String) -> some View {
        HStack(spacing: 10) {
            if !appState.startingContainerIDs.isEmpty {
                ProgressView()
                    .controlSize(.small)
            } else {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(NordicTheme.statusGreen)
            }
            Text(message)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(NordicTheme.primaryText)
            Spacer()
            Button {
                appState.statusFeedbackMessage = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(NordicTheme.secondaryText)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 7)
        .background(NordicTheme.accent(for: appState.preferences.accentThemeChoice).opacity(0.14))
    }

    private var dockerfileDropOverlay: some View {
        ZStack {
            Color.black.opacity(0.45)
                .ignoresSafeArea()
            VStack(spacing: 12) {
                Image(systemName: "arrow.down.doc.fill")
                    .font(.system(size: 42, weight: .semibold))
                    .foregroundStyle(NordicTheme.accent(for: appState.preferences.accentThemeChoice))
                Text("Drop Dockerfile or docker-compose.yml to Deploy")
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(NordicTheme.primaryText)
                Text("Låda will parse Dockerfiles or multi-container Compose stacks and open the pre-populated deployment workspace.")
                    .font(.system(size: 12))
                    .foregroundStyle(NordicTheme.secondaryText)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
            }
            .padding(28)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(
                        NordicTheme.accent(for: appState.preferences.accentThemeChoice),
                        style: StrokeStyle(lineWidth: 2, dash: [8, 5])
                    )
            )
            .shadow(radius: 20)
        }
        .allowsHitTesting(false)
    }

    private func handleWindowDrop(providers: [NSItemProvider]) -> Bool {
        for provider in providers {
            if provider.canLoadObject(ofClass: URL.self) {
                _ = provider.loadObject(ofClass: URL.self) { @Sendable url, _ in
                    guard let url else { return }
                    Task { @MainActor in
                        _ = appState.handleDroppedDockerfile(url: url)
                    }
                }
                return true
            }
            if provider.canLoadObject(ofClass: NSString.self) {
                _ = provider.loadObject(ofClass: NSString.self) { @Sendable item, _ in
                    guard let str = item as? String else { return }
                    Task { @MainActor in
                        appState.handleDroppedDockerfileText(str)
                    }
                }
                return true
            }
        }
        return false
    }

    private var sidebarView: some View {
        VStack(spacing: 0) {
            // Keeps the scroll view off the column's top edge: there AppKit gives it a scroll-edge
            // effect that offscreen renders (the README and view snapshots) draw as an empty sidebar.
            Color.clear.frame(height: 1)
            // Nordic navigation (same style as Settings) instead of the system's translucent
            // sidebar list. Badges only count live resources.
            ScrollView {
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(SidebarLayout.groups, id: \.title) { group in
                        if group.collapsible {
                            collapsibleSidebarGroup(group)
                        } else {
                            sidebarGroup(group.title)
                        }
                        ForEach(SidebarLayout.visibleSections(of: group, collapsed: isCollapsed(group)), id: \.self) { section in
                            sidebarRow(for: section)
                                .transition(.opacity.combined(with: .move(edge: .top)))
                        }
                    }
                }
                .padding(.horizontal, NordicTheme.Spacing.s)
                .padding(.bottom, NordicTheme.Spacing.m)
            }
            .accessibilityIdentifier(AccessibilityID.sidebar)

            Divider().overlay(NordicTheme.borderSubtle)

            sidebarFooter
        }
        .background(NordicSidebarMaterial().ignoresSafeArea())
    }

    /// Running / total, the number that matters at a glance.
    private var containerBadge: String? {
        guard !appState.containers.isEmpty else { return nil }
        let running = appState.containers.filter { $0.state == .running }.count
        return "\(running)/\(appState.containers.count)"
    }

    /// Running / total virtual machines.
    private var virtualMachineBadge: String? {
        let machines = appState.virtualMachines.machines
        guard !machines.isEmpty else { return nil }
        return "\(machines.filter { $0.state.isActive }.count)/\(machines.count)"
    }

    private func sidebarGroup(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 10.5, weight: .semibold))
            .tracking(0.5)
            .textCase(.uppercase)
            .foregroundStyle(NordicTheme.secondaryText.opacity(0.8))
            .padding(.horizontal, NordicTheme.Spacing.s + 2)
            .padding(.top, NordicTheme.Spacing.l)
            .padding(.bottom, NordicTheme.Spacing.xs)
    }

    /// Only the Library group folds away; its state is kept in preferences.
    private func isCollapsed(_ group: SidebarGroup) -> Bool {
        group.collapsible && appState.preferences.sidebarLibraryCollapsed
    }

    /// A group heading that folds its rows away (chevron down when open, right when folded). Folded
    /// with the open page inside, it shows the selected style so it's clear where that page lives.
    private func collapsibleSidebarGroup(_ group: SidebarGroup) -> some View {
        let collapsed = isCollapsed(group)
        let holdsSelection = SidebarLayout.headerShowsSelection(group, collapsed: collapsed, selected: appState.selectedSection)
        let accent = NordicTheme.accent(for: appState.preferences.accentThemeChoice)
        return Button {
            withAnimation(.easeInOut(duration: 0.18)) {
                appState.preferences.objectWillChange.send()
                appState.preferences.sidebarLibraryCollapsed.toggle()
            }
        } label: {
            HStack(spacing: 5) {
                Text(group.title)
                    .font(.system(size: 10.5, weight: .semibold))
                    .tracking(0.5)
                    .textCase(.uppercase)
                    .foregroundStyle(holdsSelection ? accent : NordicTheme.secondaryText.opacity(0.8))
                Spacer(minLength: 4)
                Image(systemName: collapsed ? "chevron.right" : "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(holdsSelection ? accent : NordicTheme.secondaryText.opacity(0.8))
            }
            .padding(.horizontal, NordicTheme.Spacing.s + 2)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: NordicTheme.Radius.control, style: .continuous)
                    .fill(holdsSelection ? accent.opacity(0.14) : .clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.top, NordicTheme.Spacing.l - 4)
        .padding(.bottom, NordicTheme.Spacing.xs - 2)
        .accessibilityLabel(SidebarLayout.headerAccessibilityLabel(group, collapsed: collapsed))
        .accessibilityAddTraits(holdsSelection ? [.isSelected, .isButton] : .isButton)
        .accessibilityIdentifier(AccessibilityID.sidebarLibraryGroup)
    }

    private func sidebarIcon(_ section: NavigationSection) -> LadaIconKind {
        switch section {
        case .overview: return .overview
        case .containers: return .containers
        case .stacks: return .stacks
        case .images: return .images
        case .imageLibrary: return .imageLibrary
        case .vmLibrary: return .vmLibrary
        case .dockerfileEditor: return .dockerfileEditor
        case .networks: return .networks
        case .volumes: return .volumes
        case .machines: return .machines
        case .vmOverview: return .overview
        case .virtualMachines: return .virtualMachines
        case .nodeGraph: return .nodeGraph
        case .registries: return .registries
        case .activity: return .activity
        case .settings: return .settings
        }
    }

    /// Badges count live resources only.
    private func sidebarBadge(_ section: NavigationSection) -> String? {
        switch section {
        case .containers: return containerBadge
        case .images: return appState.images.isEmpty ? nil : "\(appState.images.count)"
        case .networks: return appState.networks.isEmpty ? nil : "\(appState.networks.count)"
        case .volumes: return appState.volumes.isEmpty ? nil : "\(appState.volumes.count)"
        case .machines: return appState.machines.isEmpty ? nil : "\(appState.machines.count)"
        case .virtualMachines: return virtualMachineBadge
        case .registries: return appState.registries.isEmpty ? nil : "\(appState.registries.count)"
        default: return nil
        }
    }

    private func sidebarRow(for section: NavigationSection) -> some View {
        SidebarNavRow(
            title: section.rawValue,
            icon: sidebarIcon(section),
            badge: sidebarBadge(section),
            isSelected: appState.selectedSection == section,
            accent: NordicTheme.accent(for: appState.preferences.accentThemeChoice)
        ) {
            appState.selectedSection = section
        }
        .accessibilityIdentifier(AccessibilityID.sidebarRow(section))
    }

    private var sidebarFooter: some View {
        Button {
            appState.showSetupWizard = true
        } label: {
            HStack(spacing: 8) {
                Circle()
                    .fill(runtimeDotColor)
                    .frame(width: 8, height: 8)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Runtime: \(appState.systemStatus.state.displayTitle)")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(NordicTheme.primaryText)
                    Text(appState.installation.cliVersion.map { "container v\($0.description)" } ?? "CLI Not Installed")
                        .font(NordicTheme.monoFontSmall)
                        .foregroundStyle(NordicTheme.secondaryText)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 10))
                    .foregroundStyle(NordicTheme.secondaryText)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(AccessibilityID.runtimeStatusBadge)
    }

    private var runtimeDotColor: Color {
        switch appState.systemStatus.state {
        case .running:
            return NordicTheme.statusGreen
        case .starting, .stopping:
            return NordicTheme.statusAmber
        case .stopped, .unregistered:
            return NordicTheme.secondaryText
        case .missingCLI, .error:
            return NordicTheme.statusRed
        }
    }

    @ViewBuilder
    private var contentDetailView: some View {
        switch appState.selectedSection {
        case .overview:
            DashboardView(appState: appState)
        case .containers:
            ContainersView(appState: appState)
        case .stacks:
            StacksView(appState: appState)
        case .images:
            ImagesView(appState: appState)
        case .imageLibrary:
            ImageLibraryView(appState: appState)
        case .vmLibrary:
            VMLibraryPage(appState: appState)
        case .dockerfileEditor:
            DockerfileEditorView(appState: appState)
        case .networks:
            NetworksView(appState: appState)
        case .volumes:
            VolumesView(appState: appState)
        case .machines:
            MachinesView(appState: appState)
        case .vmOverview:
            VMOverviewView(appState: appState, telemetry: appState.vmTelemetry)
        case .virtualMachines:
            VirtualMachinesView(appState: appState)
        case .nodeGraph:
            NodeGraphView(appState: appState)
        case .registries:
            RegistriesView(appState: appState)
        case .activity:
            ActivityView(appState: appState)
        case .settings:
            SettingsView(appState: appState)
        }
    }

    @ToolbarContentBuilder
    private var trailingToolbarContent: some ToolbarContent {
        // Pushes the items after it to the right end of the top bar. `ToolbarSpacer` comes with the
        // macOS 26 SDK (Swift 6.2); older toolchains and systems rely on the detail column's
        // `.automatic` placement, which already sits at the trailing end there.
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            ToolbarSpacer(.flexible)
        }
        #endif

        ToolbarItemGroup(placement: .automatic) {
            Button {
                Task { await appState.userRefresh() }
            } label: {
                if appState.isUserRefreshing {
                    ProgressView().controlSize(.small)
                } else {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
            }
            .disabled(appState.isUserRefreshing)
            .help("Refresh everything, including the open page's logs and files (⌘R)")
            .accessibilityIdentifier(AccessibilityID.refreshButton)

            Button {
                appState.selectedSection = .settings
            } label: {
                Label("Settings", systemImage: "gearshape")
            }
            .help("Open Settings (⌘,)")
        }

        // Last, so the search field ends the top bar at its right edge.
        ToolbarItem(placement: .automatic) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(isSearchFocused ? NordicTheme.accent(for: appState.preferences.accentThemeChoice) : NordicTheme.secondaryText)
                TextField("Search everything…", text: $appState.globalSearchQuery)
                    .textFieldStyle(.plain)
                    .frame(width: 240)
                    .focused($isSearchFocused)
                    .onSubmit { search.openSelection() }
                    .onKeyPress(.downArrow) { search.moveSelection(by: 1); return .handled }
                    .onKeyPress(.upArrow) { search.moveSelection(by: -1); return .handled }
                    .onKeyPress(.escape) { clearSearch(); return .handled }
                    .accessibilityIdentifier(AccessibilityID.globalSearchField)
                    .help("Search containers, stacks, images, container machines, volumes, networks, registries, Image Library presets and pages")
                if !appState.globalSearchQuery.isEmpty {
                    Button(action: clearSearch) {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(NordicTheme.secondaryText)
                    }
                    .buttonStyle(.plain)
                    .help("Clear search")
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .nordicChip()
            .background(ScreenAnchorReader(anchor: searchAnchor))
            .onChange(of: appState.globalSearchQuery) { _, query in updateSearch(query) }
            .onChange(of: isSearchFocused) { _, focused in
                if focused {
                    updateSearch(appState.globalSearchQuery)
                } else {
                    // Let a click on a result land before the list closes.
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(200))
                        if !isSearchFocused { search.hide() }
                    }
                }
            }
            .onAppear {
                search.onOpen = { result in
                    appState.open(result.destination)
                    appState.globalSearchQuery = ""
                    isSearchFocused = false
                }
            }
        }
    }

    /// The app's icon and name at the left end of the top bar.
    private var brandHeader: some View {
        HStack(spacing: 8) {
            LadaIcon(.appIdentity, size: 20)
                .foregroundStyle(NordicTheme.accent(for: appState.preferences.accentThemeChoice))
            VStack(alignment: .leading, spacing: 0) {
                Text("Låda")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(NordicTheme.primaryText)
                Text("Apple Container Studio")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(NordicTheme.secondaryText)
            }
        }
        .padding(.horizontal, 4)
        .fixedSize()
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Låda, Apple Container Studio")
        .accessibilityIdentifier(AccessibilityID.brandHeader)
    }

    private func updateSearch(_ query: String) {
        guard isSearchFocused || !query.isEmpty else { search.hide(); return }
        search.update(query: query, inputs: appState.searchInputs, anchor: searchAnchor)
    }

    private func clearSearch() {
        appState.globalSearchQuery = ""
        search.hide()
    }

    private var simulationBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "sparkles.rectangle.stack")
                .foregroundStyle(NordicTheme.statusAmber)
            Text("Simulation Mode Active: Apple's `container` CLI is not installed on this Mac. Showing simulated runtime data.")
                .font(.system(size: 12))
            Spacer()
            Button("Install Official Runtime…") {
                appState.showSetupWizard = true
            }
            .controlSize(.small)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .background(NordicTheme.statusAmber.opacity(0.14))
    }
}

/// Ensures AppKit `NSTableView` (`Table`) and `NSOutlineView` (`List`) subviews inside the window do not swallow Finder file drag events, allowing `.onDrop` to accept Dockerfiles anywhere in the window.
private struct WindowDropPassthroughConfiguringView: NSViewRepresentable {
    var selectedSection: NavigationSection
    @Binding var isTargeted: Bool
    var onFileURLDrop: (URL) -> Void

    func makeNSView(context: Context) -> PassthroughHelperNSView {
        let view = PassthroughHelperNSView()
        view.configureWindowSubviews()
        return view
    }

    /// Runs on every window re-render, so it only walks the view tree when the section (and so
    /// its tables) changed; walking it on every poll was a measurable share of idle CPU.
    func updateNSView(_ nsView: PassthroughHelperNSView, context: Context) {
        guard nsView.lastConfiguredSection != selectedSection else { return }
        nsView.lastConfiguredSection = selectedSection
        nsView.configureWindowSubviews()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            nsView.configureWindowSubviews()
        }
    }

    final class PassthroughHelperNSView: NSView {
        var lastConfiguredSection: NavigationSection?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            configureWindowSubviews()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
                self?.configureWindowSubviews()
            }
        }

        func configureWindowSubviews() {
            guard let rootView = window?.contentView else { return }
            unregisterBlockingDragDestinations(in: rootView)
        }

        private func unregisterBlockingDragDestinations(in view: NSView) {
            if view is NSTableView || view is NSOutlineView {
                view.unregisterDraggedTypes()
            }
            for subview in view.subviews {
                unregisterBlockingDragDestinations(in: subview)
            }
        }
    }
}

/// One sidebar destination: custom icon, title and an optional count, with an accent pill that
/// slides between rows (matched geometry) and a soft hover state.
private struct SidebarNavRow: View {
    let title: String
    let icon: LadaIconKind
    let badge: String?
    let isSelected: Bool
    let accent: Color
    let action: () -> Void
    @State private var hovered = false
    @Environment(\.nordicDensity) private var density

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                LadaIcon(icon, size: 15)
                    .foregroundStyle(isSelected ? accent : NordicTheme.secondaryText)
                    .frame(width: 18)
                Text(title)
                    .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(NordicTheme.primaryText)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if let badge {
                    Text(verbatim: badge)
                        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(isSelected ? accent : NordicTheme.secondaryText)
                        .contentTransition(.numericText())
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, density == .compact ? 3.5 : 6.5)
            .background(
                RoundedRectangle(cornerRadius: NordicTheme.Radius.control, style: .continuous)
                    .fill(isSelected ? accent.opacity(0.14) : (hovered ? NordicTheme.borderSubtle.opacity(0.55) : .clear))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .animation(NordicTheme.Motion.quick, value: hovered)
        .animation(NordicTheme.Motion.quick, value: isSelected)
        .animation(NordicTheme.Motion.data, value: badge)
        .accessibilityAddTraits(isSelected ? [.isSelected, .isButton] : .isButton)
    }
}

/// Identifies the container the Save as Image sheet is for.
private struct SaveAsImageTarget: Identifiable { let id: String }
