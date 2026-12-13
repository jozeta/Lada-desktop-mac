import XCTest
@testable import Lada

/// Crashes between the line and the head, two Låda processes on one folder, damaged lines and
/// unreadable files.
final class ActivityAuditLogRobustnessTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("lada-activity-\(UUID().uuidString)")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] {
            try? FileManager.default.setAttributes([.posixPermissions: 0o600],
                                                   ofItemAtPath: folder.appendingPathComponent(name).path)
        }
        try? FileManager.default.removeItem(at: folder)
    }

    private func makeLog() -> ActivityAuditLog {
        ActivityAuditLog(storage: FileActivityLogStorage(folder: folder), user: "tester", version: "9.9.9 (1)",
                         home: "/Users/tester")
    }

    private func event(_ title: String, started: Date? = nil) -> ActivityEvent {
        ActivityEvent(timestamp: Date(timeIntervalSince1970: 1_797_000_000), category: "Images", title: title,
                      detail: "done", outcome: .success, durationMs: 12, startedAt: started)
    }

    private var monthFile: URL {
        folder.appendingPathComponent(FileActivityLogStorage.fileName(
            month: ActivityAuditLog.month(of: Date(timeIntervalSince1970: 1_797_000_000))))
    }

    private var headFile: URL { folder.appendingPathComponent("activity-head") }

    func testAHeadLeftBehindByACrashIsRepairedNotReportedAsTampering() async throws {
        let log = makeLog()
        log.append(event("one"))
        log.append(event("two"))
        await log.flush()
        // Låda stopped after writing "two" but before the head was updated.
        let lines = try String(contentsOf: monthFile, encoding: .utf8).split(separator: "\n").map(String.init)
        try Data(ActivityAuditLog.hash(lines[0]).utf8).write(to: headFile)

        let afterCrash = makeLog()
        let lagging = await afterCrash.verify()
        XCTAssertTrue(lagging.isIntact, lagging.message)
        afterCrash.append(event("three"))
        await afterCrash.flush()
        let result = await afterCrash.verify()
        XCTAssertEqual(result, .intact(entries: 3))
        let mode = try FileManager.default.attributesOfItem(atPath: headFile.path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)
    }

    func testACutOffEndIsStillReportedAfterTheNextWrite() async throws {
        let log = makeLog()
        log.append(event("one"))
        log.append(event("two"))
        await log.flush()
        let lines = try String(contentsOf: monthFile, encoding: .utf8).split(separator: "\n").map(String.init)
        try (lines[0] + "\n").write(to: monthFile, atomically: false, encoding: .utf8)
        let later = makeLog()
        later.append(event("three"))
        await later.flush()
        let result = await later.verify()
        XCTAssertFalse(result.isIntact, "removing the last line must not be hidden by the next entry")
    }

    func testALineCutOffByACrashStaysOneDamagedLineAndTheNextEntryIsKept() async throws {
        let log = makeLog()
        log.append(event("one"))
        log.append(event("two"))
        await log.flush()
        // Power lost half-way through writing "two": the file ends without its line feed.
        var data = try Data(contentsOf: monthFile)
        data.removeLast(data.count - (data.firstIndex(of: 0x0A)! + 1) - 20)
        try data.write(to: monthFile)
        try Data(ActivityAuditLog.hash(String(decoding: data.prefix(upTo: data.firstIndex(of: 0x0A)!), as: UTF8.self)).utf8)
            .write(to: headFile)

        let later = makeLog()
        later.append(event("three"))
        await later.flush()
        let page = await later.page(filter: ActivityLogFilter())
        XCTAssertEqual(page.entries.map(\.title), ["three", "one"])
        let result = await later.verify()
        XCTAssertEqual(result, .damaged(file: monthFile.lastPathComponent, line: 2, count: 1, entries: 2))
        XCTAssertFalse(result.isIntact)
        XCTAssertFalse(result.message.contains("was changed"), result.message)
    }

    func testWithoutAHeadTheChainContinuesFromTheLastReadableEntry() async throws {
        let log = makeLog()
        log.append(event("one"))
        await log.flush()
        var data = try Data(contentsOf: monthFile)
        data.append(Data("{\"cut off".utf8))
        try data.write(to: monthFile)
        try FileManager.default.removeItem(at: headFile)

        let later = makeLog()
        later.append(event("two"))
        await later.flush()
        let result = await later.verify()
        XCTAssertEqual(result, .damaged(file: monthFile.lastPathComponent, line: 2, count: 1, entries: 2))
    }

    func testTwoLadaProcessesOnOneFolderKeepOneChain() async {
        let first = makeLog()
        let second = makeLog()
        for index in 0..<20 {
            first.append(event("first \(index)"))
            second.append(event("second \(index)"))
        }
        await first.flush()
        await second.flush()
        let result = await first.verify()
        XCTAssertEqual(result, .intact(entries: 40))
    }

    func testOneDamagedLineLosesOnlyThatLine() async throws {
        let log = makeLog()
        log.append(event("one"))
        await log.flush()
        var data = try Data(contentsOf: monthFile)
        data.append(contentsOf: [0xFF, 0xFE, 0x0A])
        try data.write(to: monthFile)
        log.append(event("three"))
        await log.flush()

        let page = await log.page(filter: ActivityLogFilter())
        XCTAssertEqual(page.entries.map(\.title), ["three", "one"])
        let problem = await log.readProblem()
        XCTAssertEqual(problem?.contains(monthFile.lastPathComponent), true, problem ?? "no problem reported")
        let result = await log.verify()
        XCTAssertEqual(result, .damaged(file: monthFile.lastPathComponent, line: 2, count: 1, entries: 2))
    }

    func testAnUnreadableFileOrFolderIsNeverReportedAsEmptyOrFine() async throws {
        let log = makeLog()
        log.append(event("one"))
        await log.flush()
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: monthFile.path)
        var result = await log.verify()
        XCTAssertFalse(result.isIntact)
        XCTAssertTrue(result.message.contains(monthFile.lastPathComponent), result.message)
        _ = await log.page(filter: ActivityLogFilter())
        let fileProblem = await log.readProblem()
        XCTAssertEqual(fileProblem?.contains(monthFile.lastPathComponent), true)

        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: monthFile.path)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: folder.path)
        result = await log.verify()
        XCTAssertFalse(result.isIntact)
        XCTAssertNotEqual(result, .empty)
        _ = await log.page(filter: ActivityLogFilter())
        let folderProblem = await log.readProblem()
        XCTAssertNotNil(folderProblem)
    }

    func testEntriesKeepTheirStartTime() async {
        let log = makeLog()
        let started = Date(timeIntervalSince1970: 1_796_999_990)
        log.append(event("timed", started: started))
        log.append(event("instant"))
        let entries = await log.page(filter: ActivityLogFilter()).entries
        XCTAssertEqual(entries.first { $0.title == "timed" }?.startedAt, started)
        XCTAssertEqual(entries.first { $0.title == "instant" }?.startedAt, Date(timeIntervalSince1970: 1_797_000_000))
    }
}
