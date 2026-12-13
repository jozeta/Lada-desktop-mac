import Foundation

/// Which cards the Compose Stacks gallery shows.
enum StackLibraryFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case templates = "Templates"
    case recent = "Recent"

    var id: String { rawValue }
}

/// What a Compose Stacks gallery card shows: a bundled template or a recently opened compose file.
/// Kept free of SwiftUI so it is unit tested.
struct StackLibraryCardModel: Identifiable, Equatable {
    enum Source: Equatable {
        case template(String)
        case recent(URL)
    }

    let source: Source
    let title: String
    let description: String
    let metaLine: String
    /// "Intentionally vulnerable" for lab templates.
    var badge: String?

    var isRecent: Bool {
        if case .recent = source { return true }
        return false
    }

    var id: String {
        switch source {
        case .template(let id): return "template:\(id)"
        case .recent(let url): return "recent:\(url.path)"
        }
    }

    /// "<n> services · :<host ports>", read from the template's compose file.
    init(template: ComposeStackTemplate) {
        let services = ComposeParser.parse(yaml: template.yamlContent).services
        source = .template(template.id)
        title = template.title
        description = template.subtitle
        badge = template.isVulnerableLab ? VulnerableLab.badge : nil
        metaLine = Self.metaLine(serviceCount: services.count,
                                 hostPorts: services.flatMap { $0.publishedPorts.map(\.hostPort) })
    }

    /// The folder name as title, the path as description and the file name as meta line.
    init(recent url: URL, homeDirectory: String = NSHomeDirectory()) {
        source = .recent(url)
        title = url.deletingLastPathComponent().lastPathComponent
        let path = url.path
        if !homeDirectory.isEmpty, path.hasPrefix(homeDirectory + "/") {
            description = "~" + path.dropFirst(homeDirectory.count)
        } else {
            description = path
        }
        metaLine = url.lastPathComponent
    }

    static func metaLine(serviceCount: Int, hostPorts: [UInt16]) -> String {
        var seen = Set<UInt16>()
        let ports = hostPorts.filter { seen.insert($0).inserted }.map { ":\($0)" }
        let services = "\(serviceCount) service\(serviceCount == 1 ? "" : "s")"
        return ports.isEmpty ? services : services + " · " + ports.joined(separator: " ")
    }

    func matches(query: String, filter: StackLibraryFilter) -> Bool {
        switch (filter, source) {
        case (.templates, .recent), (.recent, .template): return false
        default: break
        }
        let needle = query.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else { return true }
        return [title, description, metaLine].contains { $0.localizedCaseInsensitiveContains(needle) }
    }
}
