import Foundation

/// A Trivy severity. Anything Trivy reports that Låda doesn't know counts as Unknown.
public enum TrivySeverity: String, CaseIterable, Sendable, Identifiable {
    case critical, high, medium, low, unknown

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .critical: return "Critical"
        case .high: return "High"
        case .medium: return "Medium"
        case .low: return "Low"
        case .unknown: return "Unknown"
        }
    }

    init(trivy raw: String?) {
        self = raw.flatMap { TrivySeverity(rawValue: $0.lowercased()) } ?? .unknown
    }

    /// Worst first.
    var rank: Int { Self.allCases.firstIndex(of: self) ?? Self.allCases.count }
}

public struct TrivyFinding: Identifiable, Sendable, Equatable {
    public let id: String
    public let vulnerabilityID: String
    public let packageName: String
    public let installedVersion: String
    /// nil when no fixed version is known.
    public let fixedVersion: String?
    public let severity: TrivySeverity
    public let title: String
    /// The part of the image the finding is in (an OS package set or a lockfile).
    public let target: String
}

/// The parsed JSON of `trivy image --format json`.
public struct TrivyReport: Sendable, Equatable {
    public let findings: [TrivyFinding]

    public func count(for severity: TrivySeverity) -> Int {
        findings.filter { $0.severity == severity }.count
    }

    public func filtered(severities: Set<TrivySeverity>, text: String) -> [TrivyFinding] {
        let needle = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return findings.filter { finding in
            guard severities.contains(finding.severity) else { return false }
            if needle.isEmpty { return true }
            return [finding.vulnerabilityID, finding.packageName, finding.title, finding.installedVersion, finding.fixedVersion ?? ""]
                .contains { $0.lowercased().contains(needle) }
        }
    }

    private struct Raw: Decodable {
        struct Result: Decodable {
            let Target: String?
            /// `null` (or missing) when the target has no findings.
            let Vulnerabilities: [Vulnerability]?
        }
        struct Vulnerability: Decodable {
            let VulnerabilityID: String?
            let PkgName: String?
            let InstalledVersion: String?
            let FixedVersion: String?
            let Severity: String?
            let Title: String?
        }
        let Results: [Result]?
    }

    public static func parse(json: String) throws -> TrivyReport {
        guard let data = json.trimmingCharacters(in: .whitespacesAndNewlines).data(using: .utf8), !data.isEmpty else {
            throw parseError("The scanner returned no output.")
        }
        let raw: Raw
        do {
            raw = try JSONDecoder().decode(Raw.self, from: data)
        } catch {
            throw parseError("The scanner's output isn't a Trivy JSON report.")
        }
        var findings: [TrivyFinding] = []
        for result in raw.Results ?? [] {
            for (index, vuln) in (result.Vulnerabilities ?? []).enumerated() {
                let target = result.Target ?? ""
                let fixed = vuln.FixedVersion?.trimmingCharacters(in: .whitespaces)
                findings.append(TrivyFinding(
                    id: "\(target)#\(index)#\(vuln.VulnerabilityID ?? "")#\(vuln.PkgName ?? "")",
                    vulnerabilityID: vuln.VulnerabilityID ?? "",
                    packageName: vuln.PkgName ?? "",
                    installedVersion: vuln.InstalledVersion ?? "",
                    fixedVersion: (fixed?.isEmpty ?? true) ? nil : fixed,
                    severity: TrivySeverity(trivy: vuln.Severity),
                    title: vuln.Title ?? "",
                    target: target
                ))
            }
        }
        // Worst first; stable within a severity.
        let ordered = findings.enumerated().sorted {
            ($0.element.severity.rank, $0.offset) < ($1.element.severity.rank, $1.offset)
        }.map(\.element)
        return TrivyReport(findings: ordered)
    }

    private static func parseError(_ message: String) -> LadaError {
        LadaError(
            category: .internalError,
            explanation: message,
            suggestedRemediation: "Check the scanner image in Settings and run the scan again.",
            isRetryable: true
        )
    }
}

/// Where a scan is: shown as progress in the scan sheet.
public enum ImageScanPhase: Sendable, Equatable {
    case saving
    case scanning

    public var label: String {
        switch self {
        case .saving: return "Saving image…"
        case .scanning: return "Scanning…"
        }
    }
}

/// The two `container` commands behind a scan, built as argument arrays (Låda never uses a shell).
public enum ImageScanCommands {
    public static let defaultScanner = "docker.io/aquasec/trivy:latest"
    public static let cacheVolume = "lada-trivy-cache"
    /// Marks the throwaway scanner container so it is recognisable in the container list.
    public static let roleLabel = "com.lada.role=scanner"
    public static let namePrefix = "lada-scan-"

    public static func containerName() -> String {
        namePrefix + UUID().uuidString.prefix(8).lowercased()
    }

    public static func saveArguments(reference: String, tarPath: String) -> [String] {
        ["image", "save", "--output", tarPath, reference]
    }

    public static func scanArguments(containerName: String, scanDirectory: String, scanner: String, offline: Bool) -> [String] {
        var args = baseRun(containerName: containerName)
        args += ["-v", "\(scanDirectory):/scan:ro", "-v", "\(cacheVolume):/root/.cache/trivy"]
        args += [scanner, "image", "--input", "/scan/image.tar", "--format", "json", "--quiet"] + privacyFlags
        // Offline: no database refresh, including the Java index database.
        if offline { args += ["--skip-db-update", "--skip-java-db-update"] }
        return args
    }

    public static func updateDatabaseArguments(containerName: String, scanner: String) -> [String] {
        baseRun(containerName: containerName)
            + ["-v", "\(cacheVolume):/root/.cache/trivy", scanner, "image", "--download-db-only", "--quiet"] + privacyFlags
    }

    /// Trivy otherwise checks for new versions and sends anonymous usage data to its maker.
    static let privacyFlags = ["--skip-version-check", "--disable-telemetry"]

    private static func baseRun(containerName: String) -> [String] {
        ["run", "--rm", "--name", containerName, "--label", roleLabel]
    }

    /// A plain-words problem with the scanner image reference, or nil.
    public static func validate(scanner: String) -> String? {
        let ref = scanner.trimmingCharacters(in: .whitespacesAndNewlines)
        if ref.hasPrefix("-") { return "The scanner image name can't start with a dash." }
        return ValidationUtils.validateImageReference(ref)
    }

    /// The scan folder goes into `-v src:dst:ro`, so it can't contain a colon.
    public static func isSafeMountPath(_ path: String) -> Bool {
        !path.isEmpty && !path.contains(":") && path.hasPrefix("/")
    }

    /// A private (0700) per-scan folder under the user's temp folder.
    public static func makeScanDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("lada-scan-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        return url
    }
}
