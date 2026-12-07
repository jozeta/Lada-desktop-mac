import Foundation

// MARK: - Compose service extras

/// A plain-words reason a stack can't be started as written.
public struct ComposeProblem: Error, Equatable, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
}

/// One `env_file:` entry. `required: false` (long form) skips a missing file.
public struct ComposeEnvFileReference: Codable, Sendable, Equatable {
    public var path: String
    public var required: Bool

    public init(path: String, required: Bool = true) {
        self.path = path
        self.required = required
    }
}

/// `depends_on:` long-form `condition:`.
public enum ComposeDependsCondition: String, Codable, Sendable, Equatable {
    case serviceStarted = "service_started"
    case serviceHealthy = "service_healthy"
    case serviceCompletedSuccessfully = "service_completed_successfully"
}

/// A service's `healthcheck:`. `container` has no health checks of its own, so Låda runs `test`
/// with `container exec` while a stack starts. The defaults are Compose's.
public struct ComposeHealthcheck: Codable, Sendable, Equatable {
    /// The command run inside the container. `CMD-SHELL` and string tests are `sh -c <text>`
    /// (the container's shell; Låda never starts one on the Mac).
    public var test: [String]
    public var intervalSeconds: Double
    public var timeoutSeconds: Double
    public var retries: Int
    public var startPeriodSeconds: Double

    public init(
        test: [String],
        intervalSeconds: Double = 30,
        timeoutSeconds: Double = 30,
        retries: Int = 3,
        startPeriodSeconds: Double = 0
    ) {
        self.test = test
        self.intervalSeconds = intervalSeconds
        self.timeoutSeconds = timeoutSeconds
        self.retries = retries
        self.startPeriodSeconds = startPeriodSeconds
    }
}

/// Compose durations: `10s`, `1m30s`, `1h`, `250ms`, or plain seconds.
public enum ComposeDuration {
    public static func seconds(_ raw: String) -> Double? {
        let text = raw.trimmingCharacters(in: .whitespaces).lowercased()
        guard !text.isEmpty else { return nil }
        if let plain = Double(text) { return plain }
        let units: [(String, Double)] = [("ms", 0.001), ("us", 0.000_001), ("h", 3600), ("m", 60), ("s", 1)]
        var total = 0.0
        var rest = Substring(text)
        while !rest.isEmpty {
            let number = rest.prefix { $0.isNumber || $0 == "." }
            guard let value = Double(number) else { return nil }
            rest = rest.dropFirst(number.count)
            guard let unit = units.first(where: { rest.hasPrefix($0.0) }) else { return nil }
            total += value * unit.1
            rest = rest.dropFirst(unit.0.count)
        }
        return total
    }

    /// The shortest Compose spelling of `seconds` (`5s`, `90s`, `500ms`).
    public static func format(_ seconds: Double) -> String {
        if seconds == seconds.rounded() { return "\(Int(seconds))s" }
        return "\(Int((seconds * 1000).rounded()))ms"
    }
}

// MARK: - Health wait

public enum ComposeHealthResult: Equatable, Sendable {
    case healthy(attempts: Int)
    case unhealthy(attempts: Int)
}

/// Waits for a service to pass its health check the way Compose counts it: one probe every
/// interval, failures in the start period don't count, `retries` failures in a row after it mean
/// unhealthy.
public enum ComposeHealthWaiter {
    public static func wait(
        check: ComposeHealthcheck,
        probe: @Sendable () async -> Bool,
        sleep: @Sendable (Double) async -> Void
    ) async -> ComposeHealthResult {
        let interval = max(0, check.intervalSeconds)
        let retries = max(1, check.retries)
        var elapsed = 0.0
        var attempts = 0
        var failures = 0
        while !Task.isCancelled {
            await sleep(interval)
            elapsed += interval
            attempts += 1
            if await probe() { return .healthy(attempts: attempts) }
            if elapsed > check.startPeriodSeconds {
                failures += 1
                if failures >= retries { return .unhealthy(attempts: attempts) }
            }
        }
        return .unhealthy(attempts: attempts)
    }
}

// MARK: - Paths and env files

enum ComposePaths {
    /// `path` as a file URL: absolute and `~` paths as they are, relative ones against
    /// `composeDirectory` (nil when the compose file was never saved).
    static func resolve(_ path: String, composeDirectory: URL?) -> URL? {
        let expanded = (path as NSString).expandingTildeInPath
        if expanded.hasPrefix("/") { return URL(fileURLWithPath: expanded).standardizedFileURL }
        guard let composeDirectory else { return nil }
        return composeDirectory.appendingPathComponent(expanded).standardizedFileURL
    }
}

/// `env_file:` support: Compose's `.env` format, read by Låda (the values reach the container as
/// `--env`; nothing is evaluated).
public enum ComposeEnvFile {
    /// `KEY=value` lines. Blank lines and `#` comments are skipped, an `export ` prefix is dropped,
    /// double-quoted values take `\n`, `\t`, `\"` and `\\` escapes, single-quoted values are literal,
    /// unquoted values lose a ` #` comment and surrounding spaces. Lines without `=` (Compose would
    /// copy the Mac's own variable) are skipped.
    public static func parse(_ text: String) -> [KeyValueEntry] {
        var entries: [KeyValueEntry] = []
        for rawLine in text.components(separatedBy: .newlines) {
            var line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }
            if line.hasPrefix("export ") { line = String(line.dropFirst("export ".count)).trimmingCharacters(in: .whitespaces) }
            guard let eq = line.firstIndex(of: "=") else { continue }
            let key = line[..<eq].trimmingCharacters(in: .whitespaces)
            guard !key.isEmpty else { continue }
            let rawValue = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            entries.append(KeyValueEntry(key: key, value: value(rawValue), isSecret: SecretRedactor.isSensitiveKey(key)))
        }
        return entries
    }

    private static func value(_ raw: String) -> String {
        if raw.hasPrefix("\""), let close = closingQuote(in: raw) {
            var out = ""
            var escaping = false
            for ch in raw[raw.index(after: raw.startIndex)..<close] {
                if escaping {
                    switch ch {
                    case "n": out.append("\n")
                    case "t": out.append("\t")
                    case "r": out.append("\r")
                    default: out.append(ch)
                    }
                    escaping = false
                } else if ch == "\\" {
                    escaping = true
                } else {
                    out.append(ch)
                }
            }
            return out
        }
        if raw.hasPrefix("'"), let close = raw.dropFirst().firstIndex(of: "'") {
            return String(raw[raw.index(after: raw.startIndex)..<close])
        }
        var plain = raw
        if let comment = plain.range(of: " #") { plain = String(plain[..<comment.lowerBound]) }
        return plain.trimmingCharacters(in: .whitespaces)
    }

    /// The closing `"` of a double-quoted value, skipping escaped quotes.
    private static func closingQuote(in raw: String) -> String.Index? {
        var escaping = false
        var index = raw.index(after: raw.startIndex)
        while index < raw.endIndex {
            let ch = raw[index]
            if escaping {
                escaping = false
            } else if ch == "\\" {
                escaping = true
            } else if ch == "\"" {
                return index
            }
            index = raw.index(after: index)
        }
        return nil
    }

    /// The service's environment: its env files in order, then `environment:`, later values
    /// replacing earlier ones (as in Compose). Missing required files and relative paths without
    /// a saved compose file are problems, not crashes.
    public static func environment(for service: ComposeServiceSpec, composeDirectory: URL?) -> Result<[KeyValueEntry], ComposeProblem> {
        var merged: [KeyValueEntry] = []
        func set(_ entry: KeyValueEntry) {
            if let index = merged.firstIndex(where: { $0.key == entry.key }) {
                merged[index] = entry
            } else {
                merged.append(entry)
            }
        }
        for ref in service.envFiles {
            let path = ref.path.trimmingCharacters(in: .whitespaces)
            guard !path.isEmpty else { continue }
            guard let url = ComposePaths.resolve(path, composeDirectory: composeDirectory) else {
                if !ref.required { continue }
                return .failure(ComposeProblem("Service '\(service.serviceName)' reads env file '\(path)', a path relative to the compose file. Save the compose file first so Låda knows which folder it is in."))
            }
            guard let text = try? String(contentsOf: url, encoding: .utf8) else {
                if !ref.required { continue }
                let exists = FileManager.default.fileExists(atPath: url.path)
                return .failure(ComposeProblem(exists
                    ? "Service '\(service.serviceName)' can't read env file '\(path)' (\(url.path)). Check that it is a UTF-8 text file you can open."
                    : "Service '\(service.serviceName)' needs env file '\(path)', but there is no file at \(url.path)."))
            }
            parse(text).forEach(set)
        }
        service.environment.forEach(set)
        return .success(merged)
    }
}
