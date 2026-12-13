import Foundation

/// The Activity page's period choices.
enum ActivityPeriod: String, CaseIterable, Identifiable {
    case day, week, month, quarter, year, all, custom

    var id: String { rawValue }

    var title: String {
        switch self {
        case .day: return "Last 24 hours"
        case .week: return "Last 7 days"
        case .month: return "Last 30 days"
        case .quarter: return "Last 90 days"
        case .year: return "Last 365 days"
        case .all: return "All time"
        case .custom: return "Custom range"
        }
    }

    /// The start of the period ending `now`; nil for All time and Custom (Custom uses its own dates).
    func start(now: Date) -> Date? {
        let days: Double
        switch self {
        case .day: days = 1
        case .week: days = 7
        case .month: days = 30
        case .quarter: days = 90
        case .year: days = 365
        case .all, .custom: return nil
        }
        return now.addingTimeInterval(-days * 86_400)
    }
}

/// The Activity page's state: one page of saved history at a time, newest first, filtered.
@MainActor
final class ActivityLogModel: ObservableObject {
    @Published private(set) var entries: [ActivityLogEntry] = []
    @Published private(set) var hasMore = false
    @Published private(set) var isLoading = false
    @Published private(set) var verification: ActivityLogVerification?
    @Published private(set) var isVerifying = false
    @Published private(set) var writeProblem: String?
    /// Files, the folder or lines the latest load couldn't read.
    @Published private(set) var readProblem: String?

    @Published var period: ActivityPeriod = .all
    @Published var customFrom = Calendar.current.startOfDay(for: Date().addingTimeInterval(-7 * 86_400))
    @Published var customTo = Date()
    @Published var category = ActivityLogFilter.allCategories
    @Published var outcome: ActivityOutcome?
    @Published var searchText = ""

    private let log: ActivityAuditLog
    private let pageSize: Int
    private var generation = 0

    init(log: ActivityAuditLog, pageSize: Int = ActivityAuditLog.pageSize) {
        self.log = log
        self.pageSize = pageSize
    }

    func filter(now: Date = Date()) -> ActivityLogFilter {
        var filter = ActivityLogFilter(category: category, outcome: outcome, text: searchText)
        if period == .custom {
            filter.from = Calendar.current.startOfDay(for: min(customFrom, customTo))
            // The whole last day.
            let lastDay = Calendar.current.startOfDay(for: max(customFrom, customTo))
            filter.to = lastDay.addingTimeInterval(86_400 - 0.001)
        } else {
            filter.from = period.start(now: now)
        }
        return filter
    }

    /// Reloads from the newest entry: whole pages, enough to keep every row shown plus new ones.
    func reload() async {
        generation += 1
        let mine = generation
        isLoading = true
        await log.flush()
        let pages = entries.count / pageSize + 1
        let page = await log.page(filter: filter(), offset: 0, limit: pages * pageSize)
        let problem = await log.writeProblem()
        let unreadable = await log.readProblem()
        guard mine == generation else { return }
        entries = page.entries
        hasMore = page.hasMore
        writeProblem = problem
        readProblem = unreadable
        isLoading = false
    }

    /// Filters changed: start again from the first page.
    func filtersChanged() async {
        entries = []
        await reload()
    }

    func loadMore() async {
        guard hasMore, !isLoading else { return }
        let mine = generation
        isLoading = true
        let page = await log.page(filter: filter(), offset: entries.count, limit: pageSize)
        let unreadable = await log.readProblem()
        guard mine == generation else { return }
        readProblem = unreadable
        // Entries recorded since the last load shift the offset: skip what is already shown.
        let shown = Set(entries.map(\.id))
        entries += page.entries.filter { !shown.contains($0.id) }
        hasMore = page.hasMore
        isLoading = false
    }

    func verify() async {
        isVerifying = true
        await log.flush()
        verification = await log.verify()
        isVerifying = false
    }

    func export(_ format: ActivityExportFormat) async -> Data {
        await log.flush()
        let data = await log.export(format, filter: filter())
        // An export that left out unreadable lines says so on the page.
        readProblem = await log.readProblem()
        return data
    }
}
