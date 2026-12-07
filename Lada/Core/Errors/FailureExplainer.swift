import Foundation

/// Something Låda can do about a failure, shown as a button next to the error.
public enum FixAction: Hashable, Sendable {
    /// Open the Create DNS Domain sheet with this name filled in.
    case createDNSDomain(String)
    /// Write `[dns] domain` in the user's `config.toml`.
    case setDefaultDNSDomain(String)
    case startRuntime
    case startBuilder
    case pullImage(String)
    case openSettings
    /// Look for a free host port above this one.
    case chooseOtherPort(Int)

    public var title: String {
        switch self {
        case .createDNSDomain(let name): return "Create DNS Domain '\(name)'…"
        case .setDefaultDNSDomain(let name): return "Make '\(name)' the Default Domain"
        case .startRuntime: return "Start Container System"
        case .startBuilder: return "Start Builder"
        case .pullImage(let reference): return "Pull \(reference)"
        case .openSettings: return "Open Settings"
        case .chooseOtherPort: return "Find a Free Port"
        }
    }

    /// Stable suffix for the button's accessibility identifier.
    public var identifierSuffix: String {
        switch self {
        case .createDNSDomain: return "createDNSDomain"
        case .setDefaultDNSDomain: return "setDefaultDNSDomain"
        case .startRuntime: return "startRuntime"
        case .startBuilder: return "startBuilder"
        case .pullImage: return "pullImage"
        case .openSettings: return "openSettings"
        case .chooseOtherPort: return "chooseOtherPort"
        }
    }
}

/// A deterministic rule table over the runtime's error output: a cause in plain words and the
/// fixes Låda can run. No guessing beyond the patterns below; an unknown failure gets nil and the
/// error is shown as before.
public enum FailureExplainer {
    public struct Explanation: Equatable, Sendable {
        public let cause: String
        public let fixes: [FixAction]
    }

    /// The domain upstream's own docs use in their examples; only ever a prefilled suggestion in
    /// the Create sheet, which the user can change.
    static let suggestedDomain = "test"

    public static func explain(_ error: LadaError) -> Explanation? {
        let text = [error.diagnosticOutput ?? "", error.explanation].joined(separator: "\n")
        let lower = text.lowercased()

        if let domain = firstMatch(domainNotFound, in: lower),
           ValidationUtils.isValidDNSDomainName(domain) {
            return Explanation(
                cause: "The local DNS domain '\(domain)' doesn't exist on this Mac.",
                fixes: [.createDNSDomain(domain)]
            )
        }

        if lower.contains("configure a default dns domain") || lower.contains("no default dns domain") {
            return Explanation(
                cause: "A single-word name (such as db) needs a default DNS domain, and none is set. Create a local DNS domain, then make it the default.",
                fixes: [.createDNSDomain(suggestedDomain)]
            )
        }

        if lower.contains("xpc connection error") || lower.contains("connection interrupted") || lower.contains("connection invalid")
            || lower.contains("apiserver is not running")
            || (lower.contains("connection refused") && (lower.contains("apiserver") || lower.contains("xpc")))
            || (lower.contains("xpc") && lower.contains("unregistered")) {
            return Explanation(
                cause: "Låda can't reach the container system's services: they are stopped, or still run an older release after an upgrade.",
                fixes: [.startRuntime]
            )
        }

        if lower.contains("builder is not running") {
            return Explanation(
                cause: "Builds run in the BuildKit builder, and it isn't running.",
                fixes: [.startBuilder]
            )
        }

        if lower.contains("address already in use") {
            let line = text.components(separatedBy: .newlines).first { $0.lowercased().contains("address already in use") } ?? text
            if let portText = lastMatch(portNumber, in: line), let port = Int(portText), (1...65535).contains(port) {
                return Explanation(
                    cause: "Host port \(port) is already used by another program or container.",
                    fixes: [.chooseOtherPort(port)]
                )
            }
            return Explanation(cause: "A host port this container publishes is already in use.", fixes: [])
        }

        if let reference = firstMatch(imageNotFound, in: text) {
            let cleaned = reference.trimmingCharacters(in: CharacterSet(charactersIn: "\"'.,"))
            let fixes: [FixAction] = ValidationUtils.validateImageReference(cleaned) == nil ? [.pullImage(cleaned)] : []
            return Explanation(cause: "The image isn't on this Mac yet.", fixes: fixes)
        }

        return nil
    }

    // Compiled once: the error banner asks for an explanation on every render.
    private static let domainNotFound = try? NSRegularExpression(pattern: #"domain\s+"?([a-z0-9][a-z0-9.-]*)"?\s+(?:was\s+)?not found"#, options: [.caseInsensitive])
    private static let portNumber = try? NSRegularExpression(pattern: #"(?:port\s+|:)(\d{1,5})\b"#, options: [.caseInsensitive])
    private static let imageNotFound = try? NSRegularExpression(pattern: #"image not found:\s*(\S+)"#, options: [.caseInsensitive])

    private static func matches(_ regex: NSRegularExpression?, in text: String) -> [String] {
        guard let regex else { return [] }
        let range = NSRange(text.startIndex..., in: text)
        return regex.matches(in: text, range: range).compactMap { match in
            Range(match.range(at: 1), in: text).map { String(text[$0]) }
        }
    }

    private static func firstMatch(_ regex: NSRegularExpression?, in text: String) -> String? { matches(regex, in: text).first }
    private static func lastMatch(_ regex: NSRegularExpression?, in text: String) -> String? { matches(regex, in: text).last }
}
