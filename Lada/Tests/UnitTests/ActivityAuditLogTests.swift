import XCTest
@testable import Lada

final class ActivityAuditLogTests: XCTestCase {
    private let home = "/Users/tester"

    private func makeLog(_ storage: ActivityLogStorage = MemoryActivityLogStorage()) -> ActivityAuditLog {
        ActivityAuditLog(storage: storage, user: "tester", version: "9.9.9 (1)", home: home)
    }

    private func date(_ text: String) -> Date {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return ISO8601DateFormatter().date(from: text) ?? fractional.date(from: text)!
    }

    private func event(_ title: String, at time: String = "2026-12-13T10:00:00Z", category: String = "Images",
                       detail: String = "done", command: String? = nil, outcome: ActivityOutcome = .success) -> ActivityEvent {
        ActivityEvent(timestamp: date(time), category: category, title: title, detail: detail,
                      redactedCommand: command, outcome: outcome, durationMs: 12)
    }

    // MARK: Writing and reading

    func testAppendAndReadRoundTripNewestFirst() async {
        let log = makeLog()
        let first = event("Pull alpine", at: "2026-12-13T10:00:00.123Z")
        let second = event("Delete alpine", at: "2026-12-13T10:01:00Z", outcome: .failure)
        log.append(first)
        log.append(second)
        let page = await log.page(filter: ActivityLogFilter())
        XCTAssertEqual(page.entries.map(\.title), ["Delete alpine", "Pull alpine"])
        XCTAssertFalse(page.hasMore)
        let read = page.entries[1]
        XCTAssertEqual(read.id, first.id)
        XCTAssertEqual(read.correlationID, first.correlationID)
        XCTAssertEqual(read.timestamp.timeIntervalSince1970, first.timestamp.timeIntervalSince1970, accuracy: 0.001)
        XCTAssertEqual(read.durationMs, 12)
        XCTAssertEqual(read.user, "tester")
        XCTAssertEqual(read.version, "9.9.9 (1)")
        XCTAssertEqual(read.prev, "", "the first entry has nothing before it")
        XCTAssertEqual(page.entries[0].prev.count, 64)
        XCTAssertEqual(page.entries[0].event.outcome, .failure)
    }

    func testPagingAndFilters() async {
        let log = makeLog()
        for index in 0..<5 {
            log.append(event("Pull \(index)", at: "2026-12-1\(index)T10:00:00Z", category: index.isMultiple(of: 2) ? "Images" : "Volumes",
                             outcome: index == 3 ? .failure : .success))
        }
        let firstPage = await log.page(filter: ActivityLogFilter(), offset: 0, limit: 2)
        XCTAssertEqual(firstPage.entries.map(\.title), ["Pull 4", "Pull 3"])
        XCTAssertTrue(firstPage.hasMore)
        let lastPage = await log.page(filter: ActivityLogFilter(), offset: 4, limit: 2)
        XCTAssertEqual(lastPage.entries.map(\.title), ["Pull 0"])
        XCTAssertFalse(lastPage.hasMore)

        let volumes = await log.page(filter: ActivityLogFilter(category: "Volumes"))
        XCTAssertEqual(volumes.entries.map(\.title), ["Pull 3", "Pull 1"])
        let failed = await log.page(filter: ActivityLogFilter(outcome: .failure))
        XCTAssertEqual(failed.entries.map(\.title), ["Pull 3"])
        let text = await log.page(filter: ActivityLogFilter(text: "pull 2"))
        XCTAssertEqual(text.entries.map(\.title), ["Pull 2"])
        let range = await log.page(filter: ActivityLogFilter(from: date("2026-12-11T00:00:00Z"), to: date("2026-12-12T23:59:59Z")))
        XCTAssertEqual(range.entries.map(\.title), ["Pull 2", "Pull 1"])
    }

    func testRunningEventsAreNotStoredByAppState() async {
        let state = await MainActor.run { AppState(preferences: AppPreferences(), injectedService: MockContainerRuntimeService()) }
        await MainActor.run {
            state.recordActivity(category: "Runtime", title: "Waiting", detail: "in Terminal", outcome: .running)
            state.recordActivity(category: "Runtime", title: "Done", detail: "finished")
        }
        let log = await MainActor.run { state.activityLog }
        XCTAssertNil(log.location, "the mock runtime keeps the log in memory, never in the user's folder")
        let page = await log.page(filter: ActivityLogFilter(category: "Runtime"))
        XCTAssertEqual(page.entries.map(\.title), ["Done"])
    }

    // MARK: Files

    func testMonthlyFilesWithPrivatePermissions() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("lada-activity-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let storage = FileActivityLogStorage(folder: folder)
        let log = makeLog(storage)
        log.append(event("November", at: "2026-11-30T23:59:59Z"))
        log.append(event("December", at: "2026-12-01T00:00:00Z"))
        await log.flush()

        XCTAssertEqual(try storage.months(), ["2026-11", "2026-12"])
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
        XCTAssertEqual(names, [".lock", "activity-2026-11.jsonl", "activity-2026-12.jsonl", "activity-genesis", "activity-head", "activity-pruned"])
        let folderMode = try FileManager.default.attributesOfItem(atPath: folder.path)[.posixPermissions] as? Int
        XCTAssertEqual(folderMode, 0o700)
        for name in names {
            let mode = try FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent(name).path)[.posixPermissions] as? Int
            XCTAssertEqual(mode, 0o600, name)
        }
        XCTAssertEqual(try storage.lines(month: "2026-12").count, 1)
        // A new log on the same folder continues the chain.
        let reopened = makeLog(storage)
        reopened.append(event("Later", at: "2026-12-02T00:00:00Z"))
        let verification = await reopened.verify()
        XCTAssertEqual(verification, .intact(entries: 3))
    }

    func testRetentionDeletesOnlyWholeMonthsOlderThanTheSetting() async {
        let storage = MemoryActivityLogStorage()
        let log = makeLog(storage)
        log.append(event("Old", at: "2026-08-15T10:00:00Z"))
        log.append(event("September", at: "2026-09-20T10:00:00Z"))
        log.append(event("Now", at: "2026-12-13T10:00:00Z"))
        let now = date("2026-12-13T12:00:00Z")

        let kept = await log.prune(retention: .forever, now: now)
        XCTAssertEqual(kept, [])
        // 90 days before 13 Dec is 14 Sep: August has ended, September hasn't.
        let deleted = await log.prune(retention: .days90, now: now)
        XCTAssertEqual(deleted, ["2026-08"])
        XCTAssertEqual(try storage.months(), ["2026-09", "2026-12"])
        let verification = await log.verify()
        XCTAssertEqual(verification, .intact(entries: 2), "the oldest kept entry may point at a deleted month")
        XCTAssertEqual(ActivityRetention.defaultValue, .days90)
    }

    func testDeleteAllStartsANewChain() async throws {
        let storage = MemoryActivityLogStorage()
        let log = makeLog(storage)
        log.append(event("Before"))
        try await log.deleteAll()
        var verification = await log.verify()
        XCTAssertEqual(verification, .empty)
        log.append(event("After"))
        let page = await log.page(filter: ActivityLogFilter())
        XCTAssertEqual(page.entries.map(\.prev), [""])
        verification = await log.verify()
        XCTAssertEqual(verification, .intact(entries: 1))
    }

    // MARK: Hash chain

    private func chainedLog() async -> (ActivityAuditLog, MemoryActivityLogStorage) {
        let storage = MemoryActivityLogStorage()
        let log = makeLog(storage)
        for index in 1...4 { log.append(event("Step \(index)", at: "2026-12-13T10:0\(index):00Z")) }
        await log.flush()
        return (log, storage)
    }

    func testIntactChainVerifies() async {
        let (log, _) = await chainedLog()
        let verification = await log.verify()
        XCTAssertEqual(verification, .intact(entries: 4))
        XCTAssertTrue(verification.message.contains("intact"))
    }

    func testEditedLineIsReported() async throws {
        let (log, storage) = await chainedLog()
        storage.files["2026-12"]![1] = storage.files["2026-12"]![1].replacingOccurrences(of: "Step 2", with: "Step X")
        let verification = await log.verify()
        XCTAssertEqual(verification, .broken(file: "activity-2026-12.jsonl", line: 3,
                                             reason: "it doesn't follow the entry before it: that entry was changed, or entries between them were removed."))
        XCTAssertFalse(verification.isIntact)
    }

    func testRemovedLineIsReported() async {
        let (log, storage) = await chainedLog()
        storage.files["2026-12"]!.remove(at: 1)
        let verification = await log.verify()
        guard case .broken(_, let line, _) = verification else { return XCTFail("\(verification)") }
        XCTAssertEqual(line, 2)
    }

    func testCutOffEndAndEditedLastLineAreReported() async {
        let (log, storage) = await chainedLog()
        storage.files["2026-12"]!.removeLast()
        var verification = await log.verify()
        XCTAssertEqual(verification, .broken(file: "activity-2026-12.jsonl", line: 3,
                                             reason: "it isn't the last entry written: it was changed, or entries after it were removed."))
        // An unreadable last line is a damaged line, not an entry: the end the head names is
        // still missing, so the log is still reported as changed.
        storage.files["2026-12"]![2] = "not json"
        verification = await log.verify()
        guard case .broken(_, 2, let reason) = verification else { return XCTFail("\(verification)") }
        XCTAssertTrue(reason.contains("isn't the last entry written"))
    }

    // MARK: Redaction and export

    func testStoredLinesAreRedactedWithHomeAsTilde() async throws {
        let storage = MemoryActivityLogStorage()
        let log = makeLog(storage)
        log.append(event("Login", detail: "Saved to /Users/tester/Projects/app",
                         command: "container registry login --password hunter2secret --username me ghcr.io")) // secret-scan:allow
        await log.flush()
        let line = try XCTUnwrap(storage.files["2026-12"]?.first)
        XCTAssertFalse(line.contains("hunter2secret"), line)
        XCTAssertFalse(line.contains("/Users/tester"), line)
        XCTAssertTrue(line.contains("~/Projects/app"), line)
    }

    func testExportFormats() async throws {
        let log = makeLog()
        log.append(event("Plain", at: "2026-12-13T10:00:00Z"))
        log.append(event("=SUM(A1)", at: "2026-12-13T10:01:00Z", detail: "said \"hi\", then\nleft"))

        let jsonLines = String(decoding: await log.export(.jsonLines, filter: ActivityLogFilter()), as: UTF8.self)
        let lines = jsonLines.split(separator: "\n")
        XCTAssertEqual(lines.count, 2)
        let decoded = try ActivityAuditLog.decoder().decode(ActivityLogEntry.self, from: Data(lines[0].utf8))
        XCTAssertEqual(decoded.title, "Plain", "oldest first")

        let csv = String(decoding: await log.export(.csv, filter: ActivityLogFilter()), as: UTF8.self)
        let rows = csv.components(separatedBy: "\r\n")
        XCTAssertEqual(rows[0], "timestamp,started_at,id,correlation_id,category,title,detail,command,outcome,duration_ms,user,version")
        XCTAssertTrue(rows[1].hasPrefix("2026-12-13T10:00:00.000Z,"), rows[1])
        XCTAssertTrue(csv.contains(",'=SUM(A1),\"said \"\"hi\"\", then\nleft\","), csv)
        XCTAssertEqual(ActivityAuditLog.csvCell("+cmd"), "'+cmd")
        XCTAssertEqual(ActivityAuditLog.csvCell("plain"), "plain")

        let filtered = String(decoding: await log.export(.csv, filter: ActivityLogFilter(text: "Plain")), as: UTF8.self)
        XCTAssertEqual(filtered.components(separatedBy: "\r\n").filter { !$0.isEmpty }.count, 2)
    }
}

@MainActor
final class ActivityLogModelTests: XCTestCase {
    private func makeState() -> AppState {
        AppState(preferences: AppPreferences(), injectedService: MockContainerRuntimeService())
    }

    func testPageShowsSavedHistoryAndLoadsMore() async {
        let state = makeState()
        for index in 0..<5 { state.recordActivity(category: "Images", title: "Pull \(index)", detail: "") }
        let model = ActivityLogModel(log: state.activityLog, pageSize: 2)
        await model.reload()
        XCTAssertEqual(model.entries.map(\.title), ["Pull 4", "Pull 3"])
        XCTAssertTrue(model.hasMore)
        await model.loadMore()
        await model.loadMore()
        XCTAssertEqual(model.entries.count, 5)
        XCTAssertFalse(model.hasMore)
        // A new event keeps what is shown and adds itself on top.
        state.recordActivity(category: "Images", title: "Pull 5", detail: "")
        await model.reload()
        XCTAssertEqual(model.entries.first?.title, "Pull 5")
        XCTAssertEqual(model.entries.count, 6)
    }

    func testFiltersAndVerify() async {
        let state = makeState()
        state.recordActivity(category: "Images", title: "Pull", detail: "")
        state.recordActivity(category: "Volumes", title: "Create", detail: "", outcome: .failure)
        let model = ActivityLogModel(log: state.activityLog)
        model.outcome = .failure
        await model.filtersChanged()
        XCTAssertEqual(model.entries.map(\.title), ["Create"])
        model.outcome = nil
        model.category = "Images"
        await model.filtersChanged()
        XCTAssertEqual(model.entries.map(\.title), ["Pull"])
        await model.verify()
        XCTAssertEqual(model.verification, .intact(entries: 2))
    }

    func testPeriods() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(ActivityPeriod.week.start(now: now), now.addingTimeInterval(-7 * 86_400))
        XCTAssertNil(ActivityPeriod.all.start(now: now))
        let model = ActivityLogModel(log: ActivityAuditLog(storage: MemoryActivityLogStorage()))
        model.period = .custom
        model.customFrom = now
        model.customTo = now
        let filter = model.filter(now: now)
        XCTAssertEqual(filter.from, Calendar.current.startOfDay(for: now))
        XCTAssertEqual(filter.to!.timeIntervalSince(filter.from!), 86_400 - 0.001, accuracy: 0.0001)
    }

    func testLaunchPrunesOldMonthsAndLogsIt() async {
        let state = makeState()
        let old = ActivityEvent(timestamp: Date(timeIntervalSince1970: 1_700_000_000), category: "Images", title: "Ancient", detail: "")
        state.activityLog.append(old)
        let saved = state.preferences.activityRetentionRaw
        defer { state.preferences.activityRetentionRaw = saved }
        state.preferences.activityRetention = .days30
        await state.pruneActivityLog(now: Date(timeIntervalSince1970: 1_800_000_000))
        let page = await state.activityLog.page(filter: ActivityLogFilter())
        XCTAssertEqual(page.entries.map(\.title), ["Old Activity Deleted"])
        XCTAssertTrue(page.entries[0].detail.contains("2023-11"), page.entries[0].detail)
    }

    func testDeleteLogRecordsThatItWasDeleted() async {
        let state = makeState()
        state.recordActivity(category: "Images", title: "Pull", detail: "")
        await state.deleteActivityLog()
        let page = await state.activityLog.page(filter: ActivityLogFilter())
        XCTAssertEqual(page.entries.map(\.title), ["Activity Log Deleted"])
        let verification = await state.activityLog.verify()
        XCTAssertEqual(verification, .intact(entries: 1))
    }
}
