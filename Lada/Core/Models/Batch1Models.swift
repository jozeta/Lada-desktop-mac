import Foundation

// MARK: - Inspect

/// What `container … inspect` is asked about; the raw JSON is shown in the Inspect sheet.
public enum InspectKind: Sendable, Equatable, CaseIterable {
    case container, network, volume, image

    public var title: String {
        switch self {
        case .container: return "Container"
        case .network: return "Network"
        case .volume: return "Volume"
        case .image: return "Image"
        }
    }

    public func cliArguments(id: String) -> [String] {
        switch self {
        case .container: return ["inspect", id]
        case .network: return ["network", "inspect", id]
        case .volume: return ["volume", "inspect", id]
        case .image: return ["image", "inspect", id]
        }
    }
}

// MARK: - Kill

/// Signals offered for `container kill --signal`. TERM is the menu default; KILL is the separate
/// destructive item (it is also what the CLI sends when no signal is given).
public enum KillSignal: String, CaseIterable, Sendable, Identifiable {
    case kill = "KILL", term = "TERM", int = "INT", hup = "HUP", usr1 = "USR1", usr2 = "USR2", quit = "QUIT"

    public var id: String { rawValue }
    public static let menuDefault: KillSignal = .term
    public static let destructive: KillSignal = .kill
    /// The signals listed under the Kill submenu, after the default (TERM) and before KILL.
    public static var others: [KillSignal] { allCases.filter { $0 != .kill && $0 != .term } }

    public var explanation: String {
        switch self {
        case .kill: return "Stop it immediately; the process can't clean up"
        case .term: return "Ask it to shut down cleanly"
        case .int: return "Interrupt, like pressing Ctrl-C"
        case .hup: return "Hang up; many servers reload their configuration"
        case .usr1: return "User-defined signal 1"
        case .usr2: return "User-defined signal 2"
        case .quit: return "Quit and dump core, where the program does that"
        }
    }
}

// MARK: - Commit ("Save as Image")

public enum ContainerCommit {
    public static func cliArguments(id: String, reference: String) -> [String] {
        ["commit", id, reference]
    }
}

// MARK: - Builder start

public enum BuilderStart {
    /// `container builder start`, with `--cpus` / `--memory` only for values the runtime reported;
    /// without them the runtime applies its own configuration (`config.toml` `[build]`).
    public static func cliArguments(cpus: Int?, memoryMB: Int?) -> [String] {
        var args = ["builder", "start"]
        if let cpus { args += ["--cpus", "\(cpus)"] }
        if let memoryMB { args += ["--memory", "\(memoryMB)M"] }
        return args
    }
}

// MARK: - Internal networks

extension NetworkModel {
    /// A network created with `--internal` reports a host-only mode.
    public var isInternal: Bool {
        ["hostonly", "host-only", "internal"].contains(mode.lowercased())
    }

    /// Measured on this Mac with container 1.7.1 (a throwaway Alpine container on a throwaway
    /// `--internal` network, 2026-12-13).
    public static let internalOutboundNote = "Checked on container 1.7.1: containers on an internal network reached no outside address (TCP, HTTP and ping) and got no DNS answers. apple/container #2062 reported outbound TCP getting through on internal networks."
}

// MARK: - Advanced build options

/// The build options beyond the container's own settings, from the Dockerfile editor's "Advanced"
/// disclosure. Applied to the `ImageBuildRequest` before the build.
public struct BuildAdvancedOptions: Equatable, Sendable {
    public var buildArgs: [KeyValueEntry] = []
    public var targetStage: String = ""
    public var noCache = false
    public var pullLatest = false
    public var labels: [KeyValueEntry] = []
    public var secrets: [BuildSecretSpec] = []
    public var forwardSSH = false
    public var outputSpec: String = ""

    public init() {}

    public func apply(to request: inout ImageBuildRequest) {
        request.buildArgs = buildArgs
        request.targetStage = targetStage
        request.noCache = noCache
        request.pullLatest = pullLatest
        request.labels = labels
        request.secrets = secrets
        request.forwardSSH = forwardSSH
        request.outputSpec = outputSpec
    }

    public var isDefault: Bool { self == BuildAdvancedOptions() }
}

extension ValidationUtils {
    /// A plain-words problem with an image reference (`[host[:port]/]name[:tag][@digest]`), or nil.
    public static func validateImageReference(_ reference: String) -> String? {
        let ref = reference.trimmingCharacters(in: .whitespacesAndNewlines)
        if ref.isEmpty { return "Enter a name for the image, e.g. local/my-app:snapshot." }
        if ref.contains("://") { return "Leave out http:// or https:// in the image name." }
        if ref.range(of: #"\s"#, options: .regularExpression) != nil { return "The image name can't contain spaces." }
        var name = ref
        if let at = name.firstIndex(of: "@") {
            let digest = String(name[name.index(after: at)...])
            name = String(name[..<at])
            if digest.range(of: #"^[a-z0-9]+:[A-Fa-f0-9]{32,}$"#, options: .regularExpression) == nil {
                return "The digest after @ should look like sha256:… (64 hex characters)."
            }
        }
        var tag: String?
        if let colon = name.lastIndex(of: ":"), !name[colon...].contains("/") {
            tag = String(name[name.index(after: colon)...])
            name = String(name[..<colon])
        }
        if let tag, tag.range(of: #"^[A-Za-z0-9_][A-Za-z0-9_.-]{0,127}$"#, options: .regularExpression) == nil {
            return "The tag after the colon is empty or has characters a tag can't have."
        }
        let parts = name.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        if parts.contains(where: \.isEmpty) { return "The image name has an empty part between slashes." }
        var pathParts = parts
        if parts.count > 1, let first = parts.first, first.contains(".") || first.contains(":") || first == "localhost" {
            if first.range(of: #"^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?(:[0-9]{1,5})?$"#, options: .regularExpression) == nil {
                return "That registry host doesn't look right, e.g. ghcr.io or localhost:5000."
            }
            pathParts.removeFirst()
        }
        for part in pathParts where part.range(of: #"^[a-z0-9]+([._-]{1,2}[a-z0-9]+)*$"#, options: .regularExpression) == nil {
            return "Image names use lowercase letters, digits and . _ - only (no capitals or spaces)."
        }
        return nil
    }
}
