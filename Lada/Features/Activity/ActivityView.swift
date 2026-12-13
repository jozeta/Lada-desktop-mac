import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Activity: the saved audit log (newest first, paged and filtered), with Verify and Export.
public struct ActivityView: View {
    @ObservedObject var appState: AppState
    @StateObject private var model: ActivityLogModel
    @State private var exportProblem: String?

    public init(appState: AppState) {
        self.init(appState: appState, model: ActivityLogModel(log: appState.activityLog))
    }

    /// With a model that already loaded (snapshots).
    init(appState: AppState, model: ActivityLogModel) {
        self.appState = appState
        _model = StateObject(wrappedValue: model)
    }

    static let allFilter = ActivityLogFilter.allCategories

    static func matches(category: String, filter: String) -> Bool {
        ActivityLogFilter.matches(category: category, filter: filter)
    }

    static let categories = ["Runtime", "Containers", "Images", "Builds", "Networks", "Volumes", "Container Machines",
                             "Virtual Machines", "Registries", "Stacks", "Updates", "Activity"]

    /// "Running" notes are never saved; the page shows this session's as a live tail above the log.
    private var inProgress: [ActivityEvent] {
        appState.activityEvents.filter { $0.outcome == .running && Self.matches(category: $0.category, filter: model.category) }
    }

    private var accent: Color { NordicTheme.accent(for: appState.preferences.accentThemeChoice) }

    public var body: some View {
        VStack(spacing: 0) {
            header
            filterBar
            if let verification = model.verification { banner(verification.message, ok: verification.isIntact) }
            if let problem = model.writeProblem ?? exportProblem { banner(problem, ok: false) }
            if let problem = model.readProblem { banner(problem, ok: false) }
            content
        }
        .accessibilityIdentifier(AccessibilityID.activityPage)
        .task { if model.entries.isEmpty { await model.reload() } }
        .onChange(of: appState.activityEvents.first?.id) { _, _ in Task { await model.reload() } }
        .onChange(of: model.period) { _, _ in Task { await model.filtersChanged() } }
        .onChange(of: model.customFrom) { _, _ in Task { await model.filtersChanged() } }
        .onChange(of: model.customTo) { _, _ in Task { await model.filtersChanged() } }
        .onChange(of: model.category) { _, _ in Task { await model.filtersChanged() } }
        .onChange(of: model.outcome) { _, _ in Task { await model.filtersChanged() } }
        .onChange(of: model.searchText) { _, _ in Task { await model.filtersChanged() } }
    }

    private var header: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Activity & Command Audit Log")
                    .font(NordicTheme.subtitleFont)
                    .foregroundStyle(NordicTheme.primaryText)
                Text("Saved on this Mac and kept for \(appState.preferences.activityRetention.title.lowercased()) (Settings → General).")
                    .font(.system(size: 11))
                    .foregroundStyle(NordicTheme.secondaryText)
            }
            Spacer()
            Button {
                Task { await model.verify() }
            } label: {
                Label(model.isVerifying ? "Verifying…" : "Verify Log", systemImage: "checkmark.shield")
            }
            .disabled(model.isVerifying)
            .help("Checks that no saved entry was changed or removed")
            .accessibilityIdentifier(AccessibilityID.activityVerify)
            Menu {
                ForEach(ActivityExportFormat.allCases, id: \.self) { format in
                    Button("Export as \(format.title)…") { export(format) }
                }
            } label: {
                Label("Export", systemImage: "square.and.arrow.up")
            }
            .fixedSize()
            .help("Saves the entries the filters show, with secrets removed")
            .accessibilityIdentifier(AccessibilityID.activityExport)
        }
        .controlSize(.small)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .nordicBar()
    }

    private var filterBar: some View {
        HStack(spacing: 10) {
            TextField("Search title, detail, command", text: $model.searchText)
                .textFieldStyle(.roundedBorder)
                .frame(minWidth: 160, maxWidth: 260)
                .accessibilityIdentifier(AccessibilityID.activitySearch)
            Picker("Period", selection: $model.period) {
                ForEach(ActivityPeriod.allCases) { Text($0.title).tag($0) }
            }
            .frame(width: 190)
            .accessibilityIdentifier(AccessibilityID.activityPeriod)
            if model.period == .custom {
                DatePicker("From", selection: $model.customFrom, displayedComponents: .date)
                    .accessibilityIdentifier(AccessibilityID.activityFrom)
                DatePicker("To", selection: $model.customTo, displayedComponents: .date)
                    .accessibilityIdentifier(AccessibilityID.activityTo)
            }
            Picker("Category", selection: $model.category) {
                Text("All").tag(ActivityView.allFilter)
                ForEach(Self.categories, id: \.self) { Text($0).tag($0) }
            }
            .frame(width: 200)
            .accessibilityIdentifier(AccessibilityID.activityCategory)
            Picker("Outcome", selection: $model.outcome) {
                Text("All").tag(ActivityOutcome?.none)
                Text("Succeeded").tag(ActivityOutcome?.some(.success))
                Text("Failed").tag(ActivityOutcome?.some(.failure))
                Text("Warning").tag(ActivityOutcome?.some(.warning))
            }
            .frame(width: 150)
            .accessibilityIdentifier(AccessibilityID.activityOutcome)
            Spacer(minLength: 0)
        }
        .controlSize(.small)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .overlay(alignment: .bottom) { Divider().overlay(NordicTheme.borderSubtle) }
    }

    private func banner(_ text: String, ok: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: ok ? "checkmark.shield" : "exclamationmark.triangle")
                .foregroundStyle(ok ? NordicTheme.statusGreen : NordicTheme.statusRed)
            Text(text).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(10)
        .nordicChip()
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .accessibilityIdentifier(AccessibilityID.activityBanner)
    }

    @ViewBuilder
    private var content: some View {
        if model.entries.isEmpty && inProgress.isEmpty {
            if model.isLoading {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                NordicEmptyState(
                    icon: .activity,
                    title: "No Activity Found",
                    description: "What you do in Låda is saved here with the command it ran (secrets removed), how long it took and when. Change the filters to see more."
                )
            }
        } else {
            List {
                if !inProgress.isEmpty {
                    Section("In progress") {
                        ForEach(inProgress) { row($0) }
                    }
                }
                Section {
                    ForEach(model.entries) { row($0.event, user: $0.user) }
                    if model.hasMore {
                        Button(model.isLoading ? "Loading…" : "Load More") { Task { await model.loadMore() } }
                            .disabled(model.isLoading)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .accessibilityIdentifier(AccessibilityID.activityLoadMore)
                    }
                }
            }
            .listStyle(.inset)
            .scrollContentBackground(.hidden)
            .accessibilityIdentifier(AccessibilityID.activityList)
        }
    }

    private func tone(_ outcome: ActivityOutcome) -> OperationalBadgeTone {
        switch outcome {
        case .success: return .positive
        case .failure: return .critical
        case .warning, .running: return .warning
        }
    }

    private func row(_ ev: ActivityEvent, user: String? = nil) -> some View {
        HStack(alignment: .top, spacing: 12) {
            NordicStatusBadge(label: ev.outcome.rawValue, tone: tone(ev.outcome))
                .frame(width: 95, alignment: .leading)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(ev.category)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(NordicTheme.secondaryText)
                    Text("•").foregroundStyle(NordicTheme.secondaryText)
                    Text(ev.title)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(NordicTheme.primaryText)
                }
                if !ev.detail.isEmpty {
                    Text(ev.detail)
                        .font(.system(size: 11))
                        .foregroundStyle(NordicTheme.secondaryText)
                        .textSelection(.enabled)
                }
                if let cmd = ev.redactedCommand {
                    Text(cmd)
                        .font(NordicTheme.monoFontSmall)
                        .foregroundStyle(accent)
                        .textSelection(.enabled)
                }
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text(ev.timestamp.formatted(date: .abbreviated, time: .standard))
                    .font(NordicTheme.monoFontSmall)
                    .foregroundStyle(NordicTheme.secondaryText)
                if let ms = ev.durationMs {
                    Text(verbatim: "\(ms) ms")
                        .font(NordicTheme.monoFontSmall)
                        .foregroundStyle(NordicTheme.secondaryText)
                }
                if let user {
                    Text(user)
                        .font(NordicTheme.monoFontSmall)
                        .foregroundStyle(NordicTheme.secondaryText)
                }
            }
        }
        .padding(.vertical, 4)
    }

    private func export(_ format: ActivityExportFormat) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "lada-activity-\(Date().formatted(.iso8601.year().month().day())).\(format.rawValue)"
        panel.allowedContentTypes = [format == .csv ? .commaSeparatedText : UTType(filenameExtension: "jsonl") ?? .json]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            let data = await model.export(format)
            do {
                try data.write(to: url, options: .atomic)
                exportProblem = nil
                appState.recordActivity(category: "Activity", title: "Activity Exported",
                                        detail: "Saved the shown entries as \(format.title) to \(url.path).")
            } catch {
                exportProblem = "Couldn't save the export: \(error.localizedDescription)"
            }
        }
    }
}
