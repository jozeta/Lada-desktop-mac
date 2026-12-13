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
    public let timestamp: Date
    public let category: String
    public let title: String
    public let detail: String
    public let redactedCommand: String?
    public let outcome: ActivityOutcome
    public let durationMs: Int?
    public let user: String
    public let version: String
    public let prev: String

    public var event: ActivityEvent {
        ActivityEvent(id: id, correlationID: correlationID, timestamp: timestamp, category: category, title: title,
                      detail: detail, redactedCommand: redactedCommand, outcome: outcome, durationMs: durationMs)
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

    public var message: String {
        switch self {
        case .empty: return "The log is empty: nothing to verify."
        case .intact(let count): return "The log is intact: all \(count) entr\(count == 1 ? "y follows" : "ies follow") the one before, and nothing is missing at the end."
        case .broken(let file, let line, let reason): return "The log was changed: \(file), line \(line): \(reason)"
        }
    }

    public var isIntact: Bool {
        switch self {
        case .empty, .intact: return true
        case .broken: return false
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
    func lines(month: String) throws -> [String]
    func append(line: String, month: String) throws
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

    public func lines(month: String) throws -> [String] {
        let url = url(month)
        guard fileManager.fileExists(atPath: url.path) else { return [] }
        let text = try String(contentsOf: url, encoding: .utf8)
        var lines = text.components(separatedBy: "\n")
        if lines.last == "" { lines.removeLast() }
        return lines
    }

    public func append(line: String, month: String) throws {
        try ensureFolder()
        let url = url(month)
        if !fileManager.fileExists(atPath: url.path) {
            guard fileManager.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
                throw CocoaError(.fileWriteUnknown)
            }
        }
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data((line + "\n").utf8))
    }

    public func deleteMonth(_ month: String) throws {
        let url = url(month)
        if fileManager.fileExists(atPath: url.path) { try fileManager.removeItem(at: url) }
    }

    public func readHead() -> String? {
        (try? String(contentsOf: headURL, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func writeHead(_ hash: String) throws {
        try ensureFolder()
        if !fileManager.fileExists(atPath: headURL.path) {
            fileManager.createFile(atPath: headURL.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        try Data(hash.utf8).write(to: headURL)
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
    public func lines(month: String) throws -> [String] { files[month] ?? [] }
    public func append(line: String, month: String) throws { files[month, default: []].append(line) }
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
    /// Hash of the last line, loaded on first use.
    private var lastHash: String?
    private var lastHashLoaded = false
    private var problem: String?

    public init(storage: ActivityLogStorage, user: String = NSUserName(), version: String = AppVersion.display,
                home: String = NSHomeDirectory()) {
        self.storage = storage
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
        SHA256.hash(data: Data(line.utf8)).map { String(format: "%02x", $0) }.joined()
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

    private func loadLastHashIfNeeded() {
        guard !lastHashLoaded else { return }
        lastHashLoaded = true
        if let head = storage.readHead(), !head.isEmpty {
            lastHash = head
        } else if let month = (try? storage.months())?.last, let line = (try? storage.lines(month: month))?.last {
            lastHash = Self.hash(line)
        }
    }

    private func write(_ event: ActivityEvent) {
        loadLastHashIfNeeded()
        let entry = ActivityLogEntry(
            id: event.id, correlationID: event.correlationID, timestamp: event.timestamp,
            category: Self.scrub(event.category, home: home), title: Self.scrub(event.title, home: home),
            detail: Self.scrub(event.detail, home: home),
            redactedCommand: event.redactedCommand.map { Self.scrub($0, home: home) },
            outcome: event.outcome, durationMs: event.durationMs, user: user, version: version,
            prev: lastHash ?? "")
        do {
            let data = try Self.encoder().encode(entry)
            let line = String(decoding: data, as: UTF8.self)
            try storage.append(line: line, month: Self.month(of: event.timestamp))
            let hash = Self.hash(line)
            lastHash = hash
            try storage.writeHead(hash)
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

    // MARK: Reading

    private func allEntriesNewestFirst(filter: ActivityLogFilter, limit: Int) -> [ActivityLogEntry] {
        let decoder = Self.decoder()
        var result: [ActivityLogEntry] = []
        for month in ((try? storage.months()) ?? []).reversed() {
            if let from = filter.from, let end = Self.endOfMonth(month), end <= from { break }
            for line in ((try? storage.lines(month: month)) ?? []).reversed() {
                guard let entry = try? decoder.decode(ActivityLogEntry.self, from: Data(line.utf8)),
                      filter.matches(entry) else { continue }
                result.append(entry)
                if result.count >= limit { return result }
            }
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
    /// the last must match the saved head. The oldest line kept may point at a month that
    /// retention deleted.
    public func verify() async -> ActivityLogVerification {
        await run { self.verifyNow() }
    }

    private func verifyNow() -> ActivityLogVerification {
        let decoder = Self.decoder()
        var previous: String?
        var count = 0
        var lastFile = ""
        var lastLine = 0
        for month in (try? storage.months()) ?? [] {
            let file = FileActivityLogStorage.fileName(month: month)
            for (index, line) in ((try? storage.lines(month: month)) ?? []).enumerated() {
                guard let entry = try? decoder.decode(ActivityLogEntry.self, from: Data(line.utf8)) else {
                    return .broken(file: file, line: index + 1, reason: "it isn't a readable entry (edited or damaged).")
                }
                if let previous, entry.prev != previous {
                    return .broken(file: file, line: index + 1,
                                   reason: "it doesn't follow the entry before it: that entry was changed, or entries between them were removed.")
                }
                previous = Self.hash(line)
                count += 1
                lastFile = file
                lastLine = index + 1
            }
        }
        guard count > 0 else {
            if let head = storage.readHead(), !head.isEmpty {
                return .broken(file: "activity log", line: 1, reason: "every entry is missing, but entries were written.")
            }
            return .empty
        }
        if let head = storage.readHead(), !head.isEmpty, head != previous {
            return .broken(file: lastFile, line: lastLine,
                           reason: "it isn't the last entry written: it was changed, or entries after it were removed.")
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
            for month in (try? self.storage.months()) ?? [] {
                guard let end = Self.endOfMonth(month), end <= cutoff else { continue }
                if (try? self.storage.deleteMonth(month)) != nil { deleted.append(month) }
            }
            return deleted
        }
    }

    /// Deletes the whole log (Settings → Delete Log…). The next entry starts a new chain.
    public func deleteAll() async throws {
        let failure: String? = await run {
            do {
                try self.storage.deleteAll()
                self.lastHash = nil
                self.lastHashLoaded = true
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
                             category: scrub(entry.category, home: home), title: scrub(entry.title, home: home),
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
            let header = ["timestamp", "id", "correlation_id", "category", "title", "detail", "command",
                          "outcome", "duration_ms", "user", "version"]
            var rows = [header.joined(separator: ",")]
            for entry in clean {
                let cells = [entry.timestamp.formatted(dateStyle), entry.id.uuidString, entry.correlationID,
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
