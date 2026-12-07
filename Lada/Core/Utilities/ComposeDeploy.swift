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

    /// The most `retries` a compose file may ask for (more falls back to the default with a warning).
    public static let maximumRetries = 100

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

/// Compose durations: `10s`, `1m30s`, `1h`, `250ms`, or plain seconds, from 0 up to a day.
public enum ComposeDuration {
    /// Longer health timings than this are rejected (they come from untrusted files and would
    /// otherwise overflow sleeps and integer conversions).
    public static let maximumSeconds: Double = 86_400

    /// Seconds, or nil when `raw` isn't a duration from 0 to `maximumSeconds`.
    public static func seconds(_ raw: String) -> Double? {
        guard let value = unboundedSeconds(raw), value.isFinite, value >= 0, value <= maximumSeconds else { return nil }
        return value
    }

    private static func unboundedSeconds(_ raw: String) -> Double? {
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
    /// Any input is clamped to 0…`maximumSeconds` first (NaN counts as 0), so this never traps.
    public static func format(_ seconds: Double) -> String {
        let clamped = seconds.isNaN ? 0 : min(max(seconds, 0), maximumSeconds)
        if clamped == clamped.rounded() { return "\(Int(clamped))s" }
        return "\(Int((clamped * 1000).rounded()))ms"
    }
}

// MARK: - Health wait

public enum ComposeHealthResult: Equatable, Sendable {
    case healthy(attempts: Int)
    case unhealthy(attempts: Int)
    /// The stack start was cancelled while waiting.
    case cancelled
}

/// Waits for a service to pass its health check the way Compose counts it: one probe every
/// interval, failures in the start period don't count, `retries` failures in a row after it mean
/// unhealthy. At least a second passes between probes and the whole wait is capped, whatever the
/// file says.
public enum ComposeHealthWaiter {
    /// The longest Låda waits for one service (30 minutes).
    public static let maximumWaitSeconds: Double = 1_800

    public static func wait(
        check: ComposeHealthcheck,
        probe: @Sendable () async -> Bool,
        sleep: @Sendable (Double) async -> Void
    ) async -> ComposeHealthResult {
        let interval = check.intervalSeconds.isFinite ? min(max(1, check.intervalSeconds), maximumWaitSeconds) : 30
        let retries = min(max(1, check.retries), ComposeHealthcheck.maximumRetries)
        let startPeriod = check.startPeriodSeconds.isFinite ? max(0, check.startPeriodSeconds) : 0
        var elapsed = 0.0
        var attempts = 0
        var failures = 0
        while true {
            if Task.isCancelled { return .cancelled }
            if elapsed + interval > maximumWaitSeconds { return .unhealthy(attempts: attempts) }
            await sleep(interval)
            if Task.isCancelled { return .cancelled }
            elapsed += interval
            attempts += 1
            if await probe() { return .healthy(attempts: attempts) }
            if Task.isCancelled { return .cancelled }
            if elapsed > startPeriod {
                failures += 1
                if failures >= retries { return .unhealthy(attempts: attempts) }
            }
        }
    }
}

// MARK: - Paths and env files

enum ComposePaths {
    /// `path` as a file URL: absolute and `~` paths as they are, relative ones against
    /// `composeDirectory` (nil when the compose file was never saved). Symbolic links are
    /// followed, so a link inside the folder that points elsewhere counts as elsewhere.
    static func resolve(_ path: String, composeDirectory: URL?) -> URL? {
        let expanded = (path as NSString).expandingTildeInPath
        if expanded.hasPrefix("/") { return URL(fileURLWithPath: expanded).standardizedFileURL.resolvingSymlinksInPath() }
        guard let composeDirectory else { return nil }
        return composeDirectory.appendingPathComponent(expanded).standardizedFileURL.resolvingSymlinksInPath()
    }

    /// Whether `url` is `folder` or inside it (a sibling such as `shop-secrets` next to `shop` isn't).
    static func isInside(_ url: URL, folder: URL) -> Bool {
        let base = folder.standardizedFileURL.resolvingSymlinksInPath().path
        let path = url.path
        return path == base || path.hasPrefix(base.hasSuffix("/") ? base : base + "/")
    }
}

/// `env_file:` support: Compose's `.env` format, read by Låda (the values reach the container as
/// `--env`; nothing is evaluated).
public enum ComposeEnvFile {
    /// Env files bigger than this (1 MB) are refused, so a device or a huge file can't stall Låda.
    public static let maximumFileBytes = 1_048_576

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
        var notes: [String] = []
        return environment(for: service, composeDirectory: composeDirectory, notes: &notes)
    }

    /// As above; optional (`required: false`) files that can't be used are skipped and explained
    /// in `notes`.
    public static func environment(
        for service: ComposeServiceSpec,
        composeDirectory: URL?,
        notes: inout [String]
    ) -> Result<[KeyValueEntry], ComposeProblem> {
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
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path) else {
                if !ref.required { continue }
                return .failure(ComposeProblem("Service '\(service.serviceName)' needs env file '\(path)', but there is no file at \(url.path)."))
            }
            guard attributes[.type] as? FileAttributeType == .typeRegular else {
                let message = "Service '\(service.serviceName)' reads env file '\(path)', but \(url.path) isn't a regular file"
                if !ref.required { notes.append(message + "; skipped (it is optional)."); continue }
                return .failure(ComposeProblem(message + "."))
            }
            guard ((attributes[.size] as? NSNumber)?.intValue ?? 0) <= maximumFileBytes else {
                let message = "Service '\(service.serviceName)' reads env file '\(path)', which is larger than 1 MB"
                if !ref.required { notes.append(message + "; skipped (it is optional)."); continue }
                return .failure(ComposeProblem(message + "; env files are short lists of settings."))
            }
            guard let text = try? String(contentsOf: url, encoding: .utf8) else {
                let message = "Service '\(service.serviceName)' can't read env file '\(path)' (\(url.path))"
                if !ref.required { notes.append(message + " as UTF-8 text; skipped (it is optional)."); continue }
                return .failure(ComposeProblem(message + ". Check that it is a UTF-8 text file you can open."))
            }
            parse(text).forEach(set)
        }
        service.environment.forEach(set)
        return .success(merged)
    }
}

// MARK: - Files outside the stack's folder

extension ComposeParser {
    /// The service with relative bind sources (`./data`) resolved against the compose file's
    /// folder, as Compose does. Without a folder they stay as written (`relativeBindProblem`).
    public static func resolvingBindSources(of service: ComposeServiceSpec, composeDirectory: URL?) -> ComposeServiceSpec {
        var svc = service
        for index in svc.volumes.indices where svc.volumes[index].kind == .bind {
            if let url = ComposePaths.resolve(svc.volumes[index].source, composeDirectory: composeDirectory) {
                svc.volumes[index].source = url.path
            }
        }
        return svc
    }

    /// Checked right before a service runs, on the sources `resolvingBindSources` produced (the same
    /// ones the outside-folder check saw): each must still be the real path it was (no link swapped
    /// in since) and be inside the compose folder or one of the `allowed` outside paths.
    public static func verifyBindMounts(of service: ComposeServiceSpec, composeDirectory: URL?, allowed: [String]) -> ComposeProblem? {
        for mount in service.volumes where mount.kind == .bind && !mount.source.isEmpty {
            let source = mount.source
            guard source.hasPrefix("/") else {
                return ComposeProblem("Service '\(service.serviceName)' mounts '\(source)', which isn't a resolved path.")
            }
            let real = URL(fileURLWithPath: source).standardizedFileURL.resolvingSymlinksInPath().path
            guard real == source else {
                return ComposeProblem("Service '\(service.serviceName)' mounts \(source), which changed since it was checked (it now leads to \(real)). Start the stack again to check it.")
            }
            if let composeDirectory, ComposePaths.isInside(URL(fileURLWithPath: real), folder: composeDirectory) { continue }
            guard allowed.contains("\(service.serviceName): bind mount \(real)") else {
                return ComposeProblem("Service '\(service.serviceName)' mounts \(real), outside the stack's folder, which wasn't allowed.")
            }
        }
        return nil
    }

    /// A plain-words problem when a never-saved compose file bind-mounts a relative path.
    public static func relativeBindProblem(of service: ComposeServiceSpec, composeDirectory: URL?) -> ComposeProblem? {
        guard composeDirectory == nil,
              let mount = service.volumes.first(where: { $0.kind == .bind && ComposePaths.resolve($0.source, composeDirectory: nil) == nil })
        else { return nil }
        return ComposeProblem("Service '\(service.serviceName)' mounts '\(mount.source)', a path relative to the compose file. Save the compose file first so Låda knows which folder it is in.")
    }

    /// Build contexts, Dockerfiles, env files and bind mounts that resolve outside the compose file's folder,
    /// as `service: what path` lines. Låda shows these and asks before it reads or builds them,
    /// since a downloaded compose file could point at, say, `~/.aws/credentials`. Relative paths
    /// in a never-saved file can't be resolved (that is a separate problem) and aren't listed.
    public static func pathsOutsideFolder(of stack: ParsedComposeStack, composeDirectory: URL?) -> [String] {
        var lines: [String] = []
        func check(_ url: URL?, _ what: String, _ service: String) {
            guard let url else { return }
            if let composeDirectory, ComposePaths.isInside(url, folder: composeDirectory) { return }
            lines.append("\(service): \(what) \(url.path)")
        }
        for svc in stack.services {
            if let context = svc.buildContext?.trimmingCharacters(in: .whitespaces), !context.isEmpty {
                let contextURL = ComposePaths.resolve(context, composeDirectory: composeDirectory)
                check(contextURL, "build context", svc.serviceName)
                if let dockerfile = svc.dockerfile?.trimmingCharacters(in: .whitespaces), !dockerfile.isEmpty, let contextURL {
                    check(ComposePaths.resolve(dockerfile, composeDirectory: contextURL), "Dockerfile", svc.serviceName)
                }
            }
            for ref in svc.envFiles {
                let path = ref.path.trimmingCharacters(in: .whitespaces)
                guard !path.isEmpty else { continue }
                check(ComposePaths.resolve(path, composeDirectory: composeDirectory), "env file", svc.serviceName)
            }
            // Bind mounts expose Mac folders to the container, so they count too (without a saved
            // file, every absolute or `~` bind is outside).
            for mount in svc.volumes where mount.kind == .bind && !mount.source.isEmpty {
                check(ComposePaths.resolve(mount.source, composeDirectory: composeDirectory), "bind mount", svc.serviceName)
            }
        }
        return lines
    }
}
