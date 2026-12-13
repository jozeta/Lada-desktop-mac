import SwiftUI
import AppKit

public struct ImageLibraryView: View {
    @ObservedObject var appState: AppState

    @State private var searchQuery: String = ""
    @State private var selectedCategory: DockerHubCategory = .all
    @State private var selectedBadgeFilter: DockerHubBadgeFilter = .all
    @State private var selectedSort: DockerHubSortOption = .mostPulls
    @State private var repositories: [DockerHubRepositoryItem] = DockerHubService.curatedCatalog
    @State private var isSearching: Bool = false
    @State private var pullingSlug: String?
    @State private var pullStatusMessage: String = ""

    public init(appState: AppState) {
        self.appState = appState
    }

    /// Opens on one category (screenshots).
    init(appState: AppState, category: DockerHubCategory) {
        self.appState = appState
        _selectedCategory = State(initialValue: category)
    }

    private var filteredAndSortedRepositories: [DockerHubRepositoryItem] {
        var list = repositories

        if selectedCategory != .all {
            list = list.filter { $0.category == selectedCategory }
        }

        switch selectedBadgeFilter {
        case .all:
            break
        case .officialOnly:
            list = list.filter { $0.isOfficial }
        case .verifiedOnly:
            list = list.filter { $0.isVerifiedPublisher || $0.isOfficial }
        case .arm64Native:
            list = list.filter { $0.architectures.contains("arm64") }
        }

        switch selectedSort {
        case .mostPulls:
            list.sort { $0.pullCount > $1.pullCount }
        case .mostStars:
            list.sort { $0.starCount > $1.starCount }
        case .nameAZ:
            list.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        case .recentlyUpdated:
            list.sort { $0.updatedAt > $1.updatedAt }
        }

        return list
    }

    public var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider().overlay(NordicTheme.borderSubtle)
            categoryStrip
            Divider().overlay(NordicTheme.borderSubtle)

            if let pullingSlug, !pullStatusMessage.isEmpty {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Pulling \(pullingSlug): \(pullStatusMessage)")
                        .font(NordicTheme.monoFontSmall)
                        .foregroundStyle(NordicTheme.primaryText)
                        .lineLimit(1)
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .nordicBar()
                Divider().overlay(NordicTheme.borderSubtle)
            }

            if filteredAndSortedRepositories.isEmpty {
                NordicEmptyState(
                    icon: .images,
                    title: "No Matching Docker Hub Images",
                    description: "Try adjusting your search query, category filter, or badge filter.",
                    primaryActionTitle: "Reset Filters",
                    onPrimaryAction: {
                        searchQuery = ""
                        selectedCategory = .all
                        selectedBadgeFilter = .all
                        Task { await performSearch() }
                    }
                )
            } else {
                ScrollView {
                    LazyVGrid(columns: LibraryCardGrid.columns, spacing: LibraryCardGrid.spacing) {
                        ForEach(filteredAndSortedRepositories) { item in
                            repositoryCard(for: item)
                        }
                    }
                    .padding(LibraryCardGrid.padding)
                }
            }
        }
        .onAppear(perform: consumePendingSearch)
        .onChange(of: appState.pendingLibrarySearch) { _, _ in consumePendingSearch() }
        .task(id: searchQuery) {
            try? await Task.sleep(for: .milliseconds(280))
            guard !Task.isCancelled else { return }
            await performSearch()
        }
    }

    // MARK: - Subviews

    private var headerBar: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text("Docker Hub Image Library")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(NordicTheme.primaryText)
                        Text("hub.docker.com")
                            .font(NordicTheme.monoFontSmall)
                            .foregroundStyle(NordicTheme.secondaryText)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(
                                Capsule().fill(Color.primary.opacity(0.06))
                            )
                    }
                    Text("Search, filter, and deploy official and community OCI images directly into Apple containers.")
                        .font(.system(size: 11))
                        .foregroundStyle(NordicTheme.secondaryText)
                }
                Spacer()
            }

            HStack(spacing: 12) {
                searchField
                Spacer()
                Picker("Filter:", selection: $selectedBadgeFilter) {
                    ForEach(DockerHubBadgeFilter.allCases) { filter in
                        Text(filter.rawValue).tag(filter)
                    }
                }
                .frame(width: 195)
                .controlSize(.small)

                Picker("Sort:", selection: $selectedSort) {
                    ForEach(DockerHubSortOption.allCases) { sort in
                        Text(sort.rawValue).tag(sort)
                    }
                }
                .frame(width: 165)
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .nordicBar()
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(NordicTheme.secondaryText)
            TextField("Search hub.docker.com (e.g. postgres, redis, nginx, python)…", text: $searchQuery)
                .textFieldStyle(.plain)
                .frame(minWidth: 240, maxWidth: 360)
            if isSearching {
                ProgressView().controlSize(.small)
            } else if !searchQuery.isEmpty {
                Button {
                    searchQuery = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(NordicTheme.secondaryText)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .nordicSurface(cornerRadius: NordicTheme.Radius.control)
    }

    private var categoryStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(DockerHubCategory.allCases) { category in
                    let isSelected = selectedCategory == category
                    Button {
                        selectedCategory = category
                    } label: {
                        Text(category.rawValue)
                            .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                            .foregroundStyle(isSelected ? .white : NordicTheme.primaryText)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(
                                Capsule()
                                    .fill(
                                        isSelected
                                            ? NordicTheme.accent(for: appState.preferences.accentThemeChoice)
                                            : Color.primary.opacity(0.06)
                                    )
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 8)
    }

    private var pulledReferences: Set<String> {
        Set(appState.images.map(\.fullReference))
    }

    private func badgeColor(_ badge: ImageLibraryCardModel.Badge) -> Color {
        switch badge {
        case .verified: return NordicTheme.statusGreen
        case .amd64Only, .vulnerableLab: return NordicTheme.statusAmber
        }
    }

    private func repositoryCard(for item: DockerHubRepositoryItem) -> some View {
        let model = ImageLibraryCardModel(item: item, pulledReferences: pulledReferences)
        let recommended = item.imageReference(forTag: model.recommendedTag)
        let pull = LibraryCardAction(
            title: "Pull",
            isDisabled: pullingSlug != nil,
            help: model.otherTags.isEmpty ? "Pull \(recommended)" : "Pull \(recommended); the arrow lists other tags",
            items: model.otherTags.map { tag in .init(title: tag) { pullImageDirectly(item: item, tag: tag) } },
            accessibilityID: AccessibilityID.imageLibraryPullMenu(item.slug),
            perform: { pullImageDirectly(item: item, tag: model.recommendedTag) }
        )
        let deploy = LibraryCardAction(
            title: "Deploy",
            systemImage: "play.fill",
            isProminent: true,
            help: model.otherTags.isEmpty ? "Deploy \(recommended)" : "Deploy \(recommended); the arrow lists other tags",
            items: model.otherTags.map { tag in .init(title: tag) { deployRepository(item: item, tag: tag) } },
            accessibilityID: AccessibilityID.imageLibraryDeployMenu(item.slug),
            perform: { deployRepository(item: item, tag: model.recommendedTag) }
        )
        return LibraryCard(
            title: item.slug,
            badge: model.badge.map { LibraryCardBadge(title: $0.title, color: badgeColor($0)) },
            description: item.description,
            metaLine: model.metaLine,
            metaNote: model.isPulled ? LibraryCardBadge(title: "Pulled", color: NordicTheme.statusGreen) : nil,
            accent: NordicTheme.accent(for: appState.preferences.accentThemeChoice),
            actions: [pull, deploy]
        )
    }

    // MARK: - Actions

    private func performSearch() async {
        isSearching = true
        let results = await DockerHubService.shared.searchRepositories(query: searchQuery)
        repositories = results
        isSearching = false
    }

    private func deployRepository(item: DockerHubRepositoryItem, tag: String) {
        var req = item.buildDeployRequest(
            selectedTag: tag,
            defaultCPUs: appState.preferences.defaultContainerCPUs,
            defaultMemoryMB: appState.preferences.defaultContainerMemoryMB
        )
        guard item.isVulnerableLab else {
            appState.presentCreateContainer(with: appState.resolveCreateRequestConflicts(req))
            return
        }
        Task {
            let lab = await appState.prepareVulnerableLabNetwork()
            req.networkName = lab.name
            appState.presentCreateContainer(with: appState.resolveCreateRequestConflicts(req),
                                            requiresInternalNetwork: true, problem: lab.problem)
        }
    }

    private func pullImageDirectly(item: DockerHubRepositoryItem, tag: String) {
        let reference = item.imageReference(forTag: tag)
        pullingSlug = reference
        pullStatusMessage = "Starting pull for \(reference)…"
        let pullReq = ImagePullRequest(reference: reference)
        let preview = SecretRedactor.formatCommandPreview(
            executable: appState.installation.executablePath ?? "container",
            arguments: pullReq.buildCLIArguments()
        )
        Task {
            await appState.performOperation(
                category: "Images",
                title: "Pull Docker Hub Image",
                redactedCommand: preview
            ) {
                try await appState.runtimeService.pullImage(request: pullReq) { line in
                    Task { @MainActor in
                        self.pullStatusMessage = line
                    }
                }
                return "Pulled \(reference) from Docker Hub."
            }
            pullingSlug = nil
            pullStatusMessage = ""
        }
    }

    /// Runs a search handed over by the toolbar's universal search.
    private func consumePendingSearch() {
        guard let pending = appState.pendingLibrarySearch else { return }
        searchQuery = pending
        appState.pendingLibrarySearch = nil
    }
}
