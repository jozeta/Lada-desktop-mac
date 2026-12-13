import CryptoKit
import Foundation

/// How long Activity keeps its history (Settings → General). A setting, not a measurement.
public enum ActivityRetention: String, CaseIterable, Identifiable, Sendable {
    case days30 = "30"
    case days90 = "90"
    case days365 = "365"
    case forever

    public static let defaultValue = ActivityRetention.days90

    public var id: String { rawValue }

    /// Nil keeps everything.
    public var days: Int? {
        switch self {
        case .days30: return 30
        case .days90: return 90
        case .days365: return 365
        case .forever: return nil
        }
    }

    public var title: String {
        switch self {
        case .days30: return "30 days"
        case .days90: return "90 days"
        case .days365: return "365 days"
        case .forever: return "Forever"
        }
    }
}

/// One line of the audit log: an activity event, who ran Låda and which version, and the SHA-256
/// of the line before it (`prev`), so a changed or removed line breaks the chain.
public struct ActivityLogEntry: Codable, Equatable, Sendable, Identifiable {
    public let id: UUID
    public let correlationID: String
    /// When the entry was finished and written.
    public let timestamp: Date
    /// When the operation began (the same as `timestamp` for a moment). Missing in entries
    /// written before 1.26.2.
    public let startedAt: Date?
    public let category: String
    public let title: String
    public let detail: String
    public let redactedCommand: String?
    public let outcome: ActivityOutcome
    public let durationMs: Int?
    public let user: String
    public let version: String
    public let prev: String

    public init(id: UUID, correlationID: String, timestamp: Date, startedAt: Date?, category: String, title: String,
                detail: String, redactedCommand: String?, outcome: ActivityOutcome, durationMs: Int?, user: String,
                version: String, prev: String) {
        self.id = id
        self.correlationID = correlationID
        self.timestamp = timestamp
        self.startedAt = startedAt
        self.category = category
        self.title = title
        self.detail = detail
        self.redactedCommand = redactedCommand
        self.outcome = outcome
        self.durationMs = durationMs
        self.user = user
        self.version = version
        self.prev = prev
    }

    public var event: ActivityEvent {
        ActivityEvent(id: id, correlationID: correlationID, timestamp: timestamp, category: category, title: title,
                      detail: detail, redactedCommand: redactedCommand, outcome: outcome, durationMs: durationMs,
                      startedAt: startedAt)
    }
}

/// What the Activity page shows: a period, a category, an outcome and search text.
public struct ActivityLogFilter: Equatable, Sendable {
    public static let allCategories = "All"

    public var from: Date?
    public var to: Date?
    public var category: String = ActivityLogFilter.allCategories
    public var outcome: ActivityOutcome?
    public var text: String = ""

    public init(from: Date? = nil, to: Date? = nil, category: String = ActivityLogFilter.allCategories,
                outcome: ActivityOutcome? = nil, text: String = "") {
        self.from = from
        self.to = to
        self.category = category
        self.outcome = outcome
        self.text = text
    }

    /// Categories compare whole (ignoring case), so "Container Machines" doesn't also match
    /// "Virtual Machines". Events from before the rename were logged as "Machines".
    public static func matches(category: String, filter: String) -> Bool {
        if filter == allCategories { return true }
        let category = category.lowercased()
        if filter == "Container Machines", category == "machines" { return true }
        return category == filter.lowercased()
    }

    public func matches(_ entry: ActivityLogEntry) -> Bool {
        if let from, entry.timestamp < from { return false }
        if let to, entry.timestamp > to { return false }
        if let outcome, entry.outcome != outcome { return false }
        guard Self.matches(category: entry.category, filter: category) else { return false }
        let needle = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return true }
        return [entry.title, entry.detail, entry.category, entry.redactedCommand ?? "", entry.correlationID]
            .contains { $0.localizedCaseInsensitiveContains(needle) }
    }
}

/// The result of "Verify log", in plain words.
public enum ActivityLogVerification: Equatable, Sendable {
    case empty
    case intact(entries: Int)
    case broken(file: String, line: Int, reason: String)
    /// Every entry follows the one before, but `count` lines can't be read (the first in `file`
    /// at `line`): usually a write cut off by a crash or a full disk.
    case damaged(file: String, line: Int, count: Int, entries: Int)
    /// A file or the folder couldn't be read, so the log can't be checked.
    case unreadable(file: String, reason: String)

    public var message: String {
        switch self {
        case .empty: return "The log is empty: nothing to verify."
        case .intact(let count): return "The log is intact: all \(count) entr\(count == 1 ? "y follows" : "ies follow") the one before, and nothing is missing at the end."
        case .broken(let file, let line, let reason): return "The log was changed: \(file), line \(line): \(reason)"
        case .damaged(let file, let line, let count, _):
            return "The log has \(count) damaged line\(count == 1 ? "" : "s") that can't be read (the first is \(file), line \(line)), usually a write cut off when Låda stopped or the disk was full. Every readable entry follows the one before it."
        case .unreadable(let file, let reason): return "The log can't be checked: \(file) couldn't be read (\(reason))."
        }
    }

    public var isIntact: Bool {
        switch self {
        case .empty, .intact: return true
        case .broken, .damaged, .unreadable: return false
        }
    }
}

public enum ActivityExportFormat: String, CaseIterable, Sendable {
    case jsonLines = "jsonl"
    case csv

    public var title: String { self == .jsonLines ? "JSON Lines" : "CSV" }
}

/// Where the log's lines are kept: monthly files on disk, or memory (tests, the mock runtime).
/// Only `ActivityAuditLog`'s serial queue calls it.
public protocol ActivityLogStorage: AnyObject {
    /// "YYYY-MM", oldest first.
    func months() throws -> [String]
    /// The month's lines as stored bytes, without their line breaks, so one damaged line can't
    /// hide the others.
    func lines(month: String) throws -> [Data]
    /// The last line stored, in the newest month that has one.
    func lastLine() throws -> Data?
    func append(line: String, month: String) throws
    /// Runs `body` holding the log's lock, which other Låda processes on the same folder respect.
    func withLock<T>(_ body: () throws -> T) throws -> T
    /// The same lock shared with other readers (Verify), so no write lands half-way through.
    /// Runs unlocked when the lock can't be taken (an unreadable folder is then reported).
    func withSharedLock<T>(_ body: () -> T) -> T
    func deleteMonth(_ month: String) throws
    /// The hash of the last line written, kept apart so a cut-off end shows.
    func readHead() -> String?
    func writeHead(_ hash: String) throws
    func deleteAll() throws
    /// The folder, for Show in Finder; nil in memory.
    var location: URL? { get }
    static func fileName(month: String) -> String
}

public extension ActivityLogStorage {
    static func fileName(month: String) -> String { "activity-\(month).jsonl" }

    func lastLine() throws -> Data? {
        for month in try months().reversed() {
            if let line = try lines(month: month).last { return line }
        }
        return nil
    }
}

/// Splits stored bytes on line feeds; a missing final line feed still ends a line.
func splitLines(_ data: Data) -> [Data] {
    var lines = data.split(separator: 0x0A, omittingEmptySubsequences: false).map { Data($0) }
    if lines.last?.isEmpty == true { lines.removeLast() }
    return lines
}

/// `activity-YYYY-MM.jsonl` files in a private folder (0700, files 0600).
public final class FileActivityLogStorage: ActivityLogStorage {
    public let folder: URL
    private let fileManager = FileManager.default
    private var headURL: URL { folder.appendingPathComponent("activity-head") }

    public init(folder: URL) {
        self.folder = folder
    }

    public var location: URL? { folder }

    public static func defaultFolder() -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: ("~/Library/Application Support" as NSString).expandingTildeInPath)
        return appSupport.appendingPathComponent("Lada/Activity", isDirectory: true)
    }

    private func ensureFolder() throws {
        if !fileManager.fileExists(atPath: folder.path) {
            try fileManager.createDirectory(at: folder, withIntermediateDirectories: true,
                                            attributes: [.posixPermissions: 0o700])
        }
        try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
    }

    private func url(_ month: String) -> URL { folder.appendingPathComponent(Self.fileName(month: month)) }

    public func months() throws -> [String] {
        guard fileManager.fileExists(atPath: folder.path) else { return [] }
        return try fileManager.contentsOfDirectory(atPath: folder.path)
            .compactMap { name -> String? in
                guard name.hasPrefix("activity-"), name.hasSuffix(".jsonl") else { return nil }
                let month = String(name.dropFirst("activity-".count).dropLast(".jsonl".count))
                return ActivityAuditLog.isMonth(month) ? month : nil
            }
            .sorted()
    }

    public func lines(month: String) throws -> [Data] {
        let url = url(month)
        guard fileManager.fileExists(atPath: url.path) else { return [] }
        return splitLines(try Data(contentsOf: url))
    }

    /// Reads only the end of the newest file, unless its last line is longer than that.
    public func lastLine() throws -> Data? {
        for month in try months().reversed() {
            let handle = try FileHandle(forReadingFrom: url(month))
            defer { try? handle.close() }
            let size = try handle.seekToEnd()
            let start = size > 65_536 ? size - 65_536 : 0
            try handle.seek(toOffset: start)
            var tail = try handle.readToEnd() ?? Data()
            if tail.last == 0x0A { tail.removeLast() }
            if tail.isEmpty { continue }
            if let newline = tail.lastIndex(of: 0x0A) { return Data(tail[tail.index(after: newline)...]) }
            if start == 0 { return tail }
            return try lines(month: month).last
        }
        return nil
    }

    private static func posixError() -> Error { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }

    /// `O_APPEND`, so a write from another process can't land on top of this one. A file that
    /// doesn't end in a line feed (a write cut off by a crash or a full disk) gets one first, so
    /// the cut-off part stays one damaged line instead of swallowing this entry.
    public func append(line: String, month: String) throws {
        try ensureFolder()
        let fd = open(url(month).path, O_RDWR | O_APPEND | O_CREAT | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw Self.posixError() }
        defer { close(fd) }
        fchmod(fd, 0o600)
        var bytes = Array((line + "\n").utf8)
        var info = stat()
        if fstat(fd, &info) == 0, info.st_size > 0 {
            var last: UInt8 = 0
            if pread(fd, &last, 1, info.st_size - 1) == 1, last != 0x0A { bytes.insert(0x0A, at: 0) }
        }
        var written = 0
        while written < bytes.count {
            let count = bytes[written...].withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
            if count < 0 {
                if errno == EINTR { continue }
                throw Self.posixError()
            }
            written += count
        }
    }

    public func withSharedLock<T>(_ body: () -> T) -> T {
        let fd = open(folder.appendingPathComponent(".lock").path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { return body() }
        defer { close(fd) }
        var locked = flock(fd, LOCK_SH) == 0
        while !locked && errno == EINTR { locked = flock(fd, LOCK_SH) == 0 }
        defer { if locked { flock(fd, LOCK_UN) } }
        return body()
    }

    public func withLock<T>(_ body: () throws -> T) throws -> T {
        try ensureFolder()
        let fd = open(folder.appendingPathComponent(".lock").path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw Self.posixError() }
        defer { close(fd) }
        while flock(fd, LOCK_EX) != 0 {
            guard errno == EINTR else { throw Self.posixError() }
        }
        defer { flock(fd, LOCK_UN) }
        return try body()
    }

    public func deleteMonth(_ month: String) throws {
        let url = url(month)
        if fileManager.fileExists(atPath: url.path) { try fileManager.removeItem(at: url) }
    }

    public func readHead() -> String? {
        (try? String(contentsOf: headURL, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Written to a private temporary file and renamed over the head, so it is never half written.
    public func writeHead(_ hash: String) throws {
        try ensureFolder()
        let temp = folder.appendingPathComponent(".activity-head.\(getpid()).tmp")
        try? fileManager.removeItem(at: temp)
        guard fileManager.createFile(atPath: temp.path, contents: Data(hash.utf8),
                                     attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        guard rename(temp.path, headURL.path) == 0 else {
            let error = Self.posixError()
            try? fileManager.removeItem(at: temp)
            throw error
        }
    }

    public func deleteAll() throws {
        for month in try months() { try deleteMonth(month) }
        if fileManager.fileExists(atPath: headURL.path) { try fileManager.removeItem(at: headURL) }
    }
}

/// The same lines in memory (tests and the mock runtime never touch the user's log).
public final class MemoryActivityLogStorage: ActivityLogStorage {
    public var files: [String: [String]] = [:]
    public var head: String?

    public init() {}

    public var location: URL? { nil }
    public func months() throws -> [String] { files.keys.sorted() }
    public func lines(month: String) throws -> [Data] { (files[month] ?? []).map { Data($0.utf8) } }
    public func append(line: String, month: String) throws { files[month, default: []].append(line) }
    public func withLock<T>(_ body: () throws -> T) throws -> T { try body() }
    public func withSharedLock<T>(_ body: () -> T) -> T { body() }
    public func deleteMonth(_ month: String) throws { files[month] = nil }
    public func readHead() -> String? { head }
    public func writeHead(_ hash: String) throws { head = hash }
    public func deleteAll() throws { files = [:]; head = nil }
}

/// Activity as an append-only, hash-chained audit log in monthly JSON Lines files. All file work
/// runs on one serial queue, off the main actor, in the order events were recorded.
public final class ActivityAuditLog: @unchecked Sendable {
    public static let pageSize = 200

    private let storage: ActivityLogStorage
    private let queue = DispatchQueue(label: "app.lada.activity-log")
    private let user: String
    private let version: String
    private let home: String
    private var problem: String?
    private var readIssue: String?
    /// The time now (a test sets it), for telling a month file dated in the future.
    private let clock: @Sendable () -> Date

    public init(storage: ActivityLogStorage, user: String = NSUserName(), version: String = AppVersion.display,
                home: String = NSHomeDirectory(), clock: @escaping @Sendable () -> Date = { Date() }) {
        self.storage = storage
        self.clock = clock
        self.user = user
        self.version = version
        self.home = home
    }

    public var location: URL? { storage.location }

    // MARK: Format

    private static let utc = TimeZone(identifier: "UTC") ?? .gmt
    private static let dateStyle = Date.ISO8601FormatStyle(includingFractionalSeconds: true, timeZone: utc)

    static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .custom { date, enc in
            var container = enc.singleValueContainer()
            try container.encode(date.formatted(dateStyle))
        }
        return encoder
    }

    static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { dec in
            let text = try dec.singleValueContainer().decode(String.self)
            return try Date(text, strategy: dateStyle)
        }
        return decoder
    }

    public static func hash(_ line: String) -> String {
        hash(Data(line.utf8))
    }

    public static func hash(_ line: Data) -> String {
        SHA256.hash(data: line).map { String(format: "%02x", $0) }.joined()
    }

    /// "YYYY-MM" of a moment, in UTC.
    public static func month(of date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = utc
        let parts = calendar.dateComponents([.year, .month], from: date)
        return String(format: "%04d-%02d", parts.year ?? 0, parts.month ?? 0)
    }

    static func isMonth(_ text: String) -> Bool {
        text.count == 7 && text.wholeMatch(of: /\d{4}-\d{2}/) != nil
    }

    /// The first moment after the month ("2026-12" → 2027-01-01T00:00Z).
    static func endOfMonth(_ month: String) -> Date? {
        let parts = month.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 2 else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = utc
        guard let start = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: 1)) else { return nil }
        return calendar.date(byAdding: .month, value: 1, to: start)
    }

    /// Secrets redacted and the home folder shown as `~`.
    public static func scrub(_ text: String, home: String) -> String {
        let redacted = SecretRedactor.redact(text)
        guard !home.isEmpty, home != "/" else { return redacted }
        return redacted.replacingOccurrences(of: home, with: "~")
    }

    // MARK: Writing

    /// Appends the event (queued; returns at once). Lines are never rewritten.
    public func append(_ event: ActivityEvent) {
        queue.async { self.write(event) }
    }

    /// What the next entry's `prev` is: read under the lock from what is stored, so another Låda
    /// process's entries are followed. A head one entry behind the last line (Låda stopped between
    /// writing the line and the head) is repaired by this write; a head that doesn't match for any
    /// other reason (entries cut off the end) is kept, so the next entry shows the break.
    private func chainTip() throws -> String {
        let (kept, future) = try splitMonths()
        // Entries in a file dated in the future (written while the clock was set ahead) are a side
        // branch: when the head is the last of them, the chain goes on from this month's files.
        let futureTails = Set(try future.compactMap { try lastReadableLine(in: [$0]) }.map { Self.hash($0) })
        let head = storage.readHead().flatMap { $0.isEmpty || futureTails.contains($0) ? nil : $0 }
        let found = future.isEmpty ? try lastReadableLine() : try lastReadableLine(in: kept)
        guard let last = found else { return head ?? "" }
        let lastHash = Self.hash(last)
        guard let head, head != lastHash else { return lastHash }
        let lastPrev = (try? Self.decoder().decode(ActivityLogEntry.self, from: last))?.prev
        return lastPrev == head ? lastHash : head
    }

    /// The last stored line that is an entry: a damaged last line (cut off by a crash) is skipped,
    /// so the chain continues from the entry before it.
    private func lastReadableLine() throws -> Data? {
        guard let last = try storage.lastLine() else { return nil }
        if (try? Self.decoder().decode(ActivityLogEntry.self, from: last)) != nil { return last }
        return try lastReadableLine(in: storage.months())
    }

    /// The last line that is an entry, in the newest of `months` that has one.
    private func lastReadableLine(in months: [String]) throws -> Data? {
        let decoder = Self.decoder()
        for month in months.reversed() {
            if let line = try storage.lines(month: month).last(where: {
                (try? decoder.decode(ActivityLogEntry.self, from: $0)) != nil
            }) { return line }
        }
        return nil
    }

    /// The month files up to this month, and those dated after it (written while the Mac's clock
    /// was set ahead).
    private func splitMonths(now: Date? = nil) throws -> (kept: [String], future: [String]) {
        let current = Self.month(of: now ?? clock())
        let months = try storage.months()
        return (months.filter { $0 <= current }, months.filter { $0 > current })
    }

    private func write(_ event: ActivityEvent) {
        do {
            try storage.withLock {
                let entry = ActivityLogEntry(
                    id: event.id, correlationID: event.correlationID, timestamp: event.timestamp,
                    startedAt: event.startedAt ?? event.timestamp,
                    category: Self.scrub(event.category, home: home), title: Self.scrub(event.title, home: home),
                    detail: Self.scrub(event.detail, home: home),
                    redactedCommand: event.redactedCommand.map { Self.scrub($0, home: home) },
                    outcome: event.outcome, durationMs: event.durationMs, user: user, version: version,
                    prev: try chainTip())
                let line = String(decoding: try Self.encoder().encode(entry), as: UTF8.self)
                // Write order is chain order: never into a month older than the newest file (a
                // clock set back, or another Låda's entry from the next month written first), but
                // never past this month either, so a file dated in the future (the clock was set
                // ahead) doesn't take every later entry and stop retention.
                let newest = try splitMonths().kept.last ?? ""
                let month = min(max(Self.month(of: event.timestamp), newest), Self.month(of: clock()))
                try storage.append(line: line, month: month)
                try storage.writeHead(Self.hash(line))
            }
            problem = nil
        } catch {
            problem = "Couldn't save to the activity log: \(error.localizedDescription)"
        }
    }

    /// Waits until every queued write is done.
    public func flush() async {
        await run { }
    }

    private func run<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: work()) }
        }
    }

    /// The last write problem, if the latest write failed.
    public func writeProblem() async -> String? {
        await run { self.problem }
    }

    /// What the latest page or export couldn't read (a file, the folder or damaged lines), if anything.
    public func readProblem() async -> String? {
        await run { self.readIssue }
    }

    // MARK: Reading

    private func allEntriesNewestFirst(filter: ActivityLogFilter, limit: Int) -> [ActivityLogEntry] {
        let decoder = Self.decoder()
        var result: [ActivityLogEntry] = []
        var issues: [String] = []
        defer { readIssue = issues.isEmpty ? nil : issues.joined(separator: " ") }
        let months: [String]
        do {
            let split = try splitMonths()
            months = split.kept + split.future
            if !split.future.isEmpty {
                let names = split.future.map { FileActivityLogStorage.fileName(month: $0) }.joined(separator: ", ")
                issues.append("\(names) \(split.future.count == 1 ? "is" : "are") dated after this month: the Mac's clock was set ahead "
                              + "when \(split.future.count == 1 ? "it was" : "they were") written. New entries go into this month's file.")
            }
        } catch {
            issues.append("Couldn't read the activity log folder (\(error.localizedDescription)).")
            return []
        }
        for month in months.reversed() {
            if let from = filter.from, let end = Self.endOfMonth(month), end <= from { break }
            let file = FileActivityLogStorage.fileName(month: month)
            let lines: [Data]
            do {
                lines = try storage.lines(month: month)
            } catch {
                issues.append("Couldn't read \(file) (\(error.localizedDescription)): its entries aren't shown.")
                continue
            }
            var damaged = 0
            for line in lines.reversed() {
                guard let entry = try? decoder.decode(ActivityLogEntry.self, from: line) else {
                    damaged += 1
                    continue
                }
                guard filter.matches(entry) else { continue }
                result.append(entry)
                if result.count >= limit { break }
            }
            if damaged > 0 {
                issues.append("\(damaged) damaged line\(damaged == 1 ? "" : "s") in \(file) couldn't be read and \(damaged == 1 ? "isn't" : "aren't") shown.")
            }
            if result.count >= limit { break }
        }
        return result
    }

    /// Newest first: `limit` entries after skipping `offset`, and whether more match.
    public func page(filter: ActivityLogFilter, offset: Int = 0, limit: Int = ActivityAuditLog.pageSize)
        async -> (entries: [ActivityLogEntry], hasMore: Bool) {
        await run {
            let found = self.allEntriesNewestFirst(filter: filter, limit: offset + limit + 1)
            let slice = Array(found.dropFirst(offset).prefix(limit))
            return (slice, found.count > offset + limit)
        }
    }

    /// Walks every line: each must follow the one before (its `prev` is that line's SHA-256), and
    /// the last must match the saved head, or be the one entry written after it (Låda stopped
    /// before the head was updated; the next entry repairs it). The oldest line kept may point at
    /// a month that retention deleted.
    public func verify() async -> ActivityLogVerification {
        await run { self.storage.withSharedLock { self.verifyNow() } }
    }

    private func verifyNow() -> ActivityLogVerification {
        let decoder = Self.decoder()
        var previous: String?
        var count = 0
        var lastFile = ""
        var lastLine = 0
        var lastPrev: String?
        var damaged: (file: String, line: Int)?
        var damagedCount = 0
        // Files dated in the future (written while the clock was set ahead) are side branches: each
        // starts from an entry already checked and is a chain of its own.
        var known: Set<String> = []
        var firstPrev: String?
        var branchEnds: Set<String> = []
        let kept: [String], future: [String]
        do {
            (kept, future) = try splitMonths()
        } catch {
            return .unreadable(file: "the activity log folder", reason: error.localizedDescription)
        }
        for month in kept + future {
            let isBranch = future.contains(month)
            let file = FileActivityLogStorage.fileName(month: month)
            let lines: [Data]
            do {
                lines = try storage.lines(month: month)
            } catch {
                return .unreadable(file: file, reason: error.localizedDescription)
            }
            var branchPrevious: String?
            var branchLastPrev: String?
            for (index, line) in lines.enumerated() {
                // A damaged line isn't an entry: it is reported, and the chain is checked across it
                // (a line edited into garbage still breaks the chain at the next entry).
                guard let entry = try? decoder.decode(ActivityLogEntry.self, from: line) else {
                    if damaged == nil { damaged = (file, index + 1) }
                    damagedCount += 1
                    continue
                }
                let hash = Self.hash(line)
                if isBranch {
                    // The first may also start where this month's chain started afresh (every file
                    // was dated ahead of the clock, so nothing before it was this month's).
                    let follows = branchPrevious.map { entry.prev == $0 }
                        ?? (known.contains(entry.prev) || known.isEmpty || (firstPrev == "" && branchEnds.isEmpty))
                    guard follows else {
                        return .broken(file: file, line: index + 1,
                                       reason: "it doesn't follow the entry before it: that entry was changed, or entries between them were removed.")
                    }
                    branchPrevious = hash
                    branchLastPrev = entry.prev
                } else {
                    if let previous, entry.prev != previous {
                        return .broken(file: file, line: index + 1,
                                       reason: "it doesn't follow the entry before it: that entry was changed, or entries between them were removed.")
                    }
                    if firstPrev == nil { firstPrev = entry.prev }
                    previous = hash
                    lastPrev = entry.prev
                }
                if !isBranch || previous == nil {
                    lastFile = file
                    lastLine = index + 1
                }
                known.insert(hash)
                count += 1
            }
            // The head may be a branch's last entry (or the one before it, the head not yet updated).
            branchEnds.formUnion([branchPrevious, branchLastPrev].compactMap { $0 })
        }
        guard count > 0 else {
            if let damaged {
                return .damaged(file: damaged.file, line: damaged.line, count: damagedCount, entries: 0)
            }
            if let head = storage.readHead(), !head.isEmpty {
                return .broken(file: "activity log", line: 1, reason: "every entry is missing, but entries were written.")
            }
            return .empty
        }
        if let head = storage.readHead(), !head.isEmpty, head != previous, head != lastPrev, !branchEnds.contains(head) {
            return .broken(file: lastFile, line: lastLine,
                           reason: "it isn't the last entry written: it was changed, or entries after it were removed.")
        }
        if let damaged {
            return .damaged(file: damaged.file, line: damaged.line, count: damagedCount, entries: count)
        }
        return .intact(entries: count)
    }

    // MARK: Retention and deleting

    /// Deletes the monthly files that end before `now` minus the retention. Returns their months.
    public func prune(retention: ActivityRetention, now: Date = Date()) async -> [String] {
        guard let days = retention.days else { return [] }
        let cutoff = now.addingTimeInterval(-Double(days) * 86_400)
        return await run {
            var deleted: [String] = []
            _ = try? self.storage.withLock {
                // Only files up to this month: one dated in the future (the clock was set ahead)
                // is the newest file and is kept.
                for month in try self.splitMonths(now: now).kept {
                    guard let end = Self.endOfMonth(month), end <= cutoff else { continue }
                    if (try? self.storage.deleteMonth(month)) != nil { deleted.append(month) }
                }
            }
            return deleted
        }
    }

    /// Deletes the whole log (Settings → Delete Log…). The next entry starts a new chain.
    public func deleteAll() async throws {
        let failure: String? = await run {
            do {
                try self.storage.withLock { try self.storage.deleteAll() }
                return nil
            } catch {
                return error.localizedDescription
            }
        }
        if let failure { throw LadaError(category: .internalError, explanation: "Couldn't delete the activity log: \(failure)",
                                         suggestedRemediation: "Check the folder's permissions, then try again.") }
    }

    // MARK: Export

    /// The matching entries, oldest first, redacted again for safety.
    public func export(_ format: ActivityExportFormat, filter: ActivityLogFilter) async -> Data {
        await run {
            let entries = Array(self.allEntriesNewestFirst(filter: filter, limit: .max).reversed())
            return Self.render(entries, format: format, home: self.home)
        }
    }

    static func render(_ entries: [ActivityLogEntry], format: ActivityExportFormat, home: String) -> Data {
        let clean = entries.map { entry in
            ActivityLogEntry(id: entry.id, correlationID: entry.correlationID, timestamp: entry.timestamp,
                             startedAt: entry.startedAt, category: scrub(entry.category, home: home), title: scrub(entry.title, home: home),
                             detail: scrub(entry.detail, home: home),
                             redactedCommand: entry.redactedCommand.map { scrub($0, home: home) },
                             outcome: entry.outcome, durationMs: entry.durationMs, user: entry.user,
                             version: entry.version, prev: entry.prev)
        }
        switch format {
        case .jsonLines:
            let encoder = encoder()
            let lines = clean.compactMap { try? encoder.encode($0) }.map { String(decoding: $0, as: UTF8.self) }
            return Data(lines.map { $0 + "\n" }.joined().utf8)
        case .csv:
            let header = ["timestamp", "started_at", "id", "correlation_id", "category", "title", "detail", "command",
                          "outcome", "duration_ms", "user", "version"]
            var rows = [header.joined(separator: ",")]
            for entry in clean {
                let cells = [entry.timestamp.formatted(dateStyle), entry.startedAt?.formatted(dateStyle) ?? "",
                             entry.id.uuidString, entry.correlationID,
                             entry.category, entry.title, entry.detail, entry.redactedCommand ?? "",
                             entry.outcome.rawValue, entry.durationMs.map(String.init) ?? "", entry.user, entry.version]
                rows.append(cells.map(csvCell).joined(separator: ","))
            }
            return Data((rows.joined(separator: "\r\n") + "\r\n").utf8)
        }
    }

    /// RFC 4180 quoting; a cell a spreadsheet would run as a formula gets a leading quote.
    static func csvCell(_ value: String) -> String {
        var text = value
        if let first = text.first, "=+-@\t\r".contains(first) { text = "'" + text }
        guard text.contains(where: { $0 == "," || $0 == "\"" || $0 == "\n" || $0 == "\r" }) else { return text }
        return "\"" + text.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}
