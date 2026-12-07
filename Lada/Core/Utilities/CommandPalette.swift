import Foundation

/// Something the ⌘K palette can do besides opening a page.
public enum PaletteAction: Equatable, Hashable, Sendable {
    case newContainer, pullImage, reclaimSpace, startAll, stopAll, buildImage, newStack, settings
    case start(String), stop(String), restart(String), openTerminal(String)

    /// A stable string, used to remember recently run actions.
    public var id: String {
        switch self {
        case .newContainer: return "newContainer"
        case .pullImage: return "pullImage"
        case .reclaimSpace: return "reclaimSpace"
        case .startAll: return "startAll"
        case .stopAll: return "stopAll"
        case .buildImage: return "buildImage"
        case .newStack: return "newStack"
        case .settings: return "settings"
        case .start(let c): return "start:\(c)"
        case .stop(let c): return "stop:\(c)"
        case .restart(let c): return "restart:\(c)"
        case .openTerminal(let c): return "terminal:\(c)"
        }
    }

    public init?(id: String) {
        let parts = id.split(separator: ":", maxSplits: 1).map(String.init)
        guard !parts.isEmpty else { return nil }
        switch (parts[0], parts.count > 1 ? parts[1] : nil) {
        case ("newContainer", nil): self = .newContainer
        case ("pullImage", nil): self = .pullImage
        case ("reclaimSpace", nil): self = .reclaimSpace
        case ("startAll", nil): self = .startAll
        case ("stopAll", nil): self = .stopAll
        case ("buildImage", nil): self = .buildImage
        case ("newStack", nil): self = .newStack
        case ("settings", nil): self = .settings
        case ("start", let c?): self = .start(c)
        case ("stop", let c?): self = .stop(c)
        case ("restart", let c?): self = .restart(c)
        case ("terminal", let c?): self = .openTerminal(c)
        default: return nil
        }
    }

    public var title: String {
        switch self {
        case .newContainer: return "New container…"
        case .pullImage: return "Pull image…"
        case .reclaimSpace: return "Reclaim space…"
        case .startAll: return "Start all stopped containers"
        case .stopAll: return "Stop all running containers"
        case .buildImage: return "Build image…"
        case .newStack: return "New stack"
        case .settings: return "Settings"
        case .start(let c): return "Start \(c)"
        case .stop(let c): return "Stop \(c)"
        case .restart(let c): return "Restart \(c)"
        case .openTerminal(let c): return "Open terminal in \(c)"
        }
    }

    /// Bulk actions that stop or start many containers at once ask first.
    public var needsConfirmation: Bool { self == .stopAll || self == .startAll }

    public var symbol: String {
        switch self {
        case .newContainer: return "plus.square"
        case .pullImage: return "arrow.down.circle"
        case .reclaimSpace: return "sparkles"
        case .startAll, .start: return "play.fill"
        case .stopAll, .stop: return "stop.fill"
        case .buildImage: return "hammer"
        case .newStack: return "square.stack.3d.up"
        case .settings: return "gearshape"
        case .restart: return "arrow.clockwise"
        case .openTerminal: return "terminal"
        }
    }

    /// The container this action is about, if any.
    var containerID: String? {
        switch self {
        case .start(let c), .stop(let c), .restart(let c), .openTerminal(let c): return c
        default: return nil
        }
    }
}

/// What the palette knows about the moment it opens.
public struct PaletteContext: Equatable, Sendable {
    public var selectedContainerID: String?
    /// Identifiers (`PaletteAction.id`) of recently run actions, newest first.
    public var recentActionIDs: [String]
    public init(selectedContainerID: String? = nil, recentActionIDs: [String] = []) {
        self.selectedContainerID = selectedContainerID
        self.recentActionIDs = recentActionIDs
    }
}

/// One row of the palette: a page or resource to open, or an action to run.
public enum PaletteItem: Identifiable, Equatable, Sendable {
    case navigation(UniversalSearchResult)
    case action(PaletteAction)

    public var id: String {
        switch self {
        case .navigation(let r): return "nav:" + r.id
        case .action(let a): return "act:" + a.id
        }
    }

    public var title: String {
        switch self {
        case .navigation(let r): return r.title
        case .action(let a): return a.title
        }
    }
}

/// The ⌘K palette's ranking. Pure, so it is unit-tested without views.
public enum CommandPalette {
    public static func items(query: String, inputs: UniversalSearch.Inputs, context: PaletteContext,
                             limit: Int = 30) -> [PaletteItem] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let actions = availableActions(inputs: inputs, context: context)

        guard !q.isEmpty else {
            let byID = Dictionary(actions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let recent = context.recentActionIDs.compactMap { byID[$0] }
            if !recent.isEmpty { return recent.prefix(limit).map(PaletteItem.action) }
            return actions.filter { $0.containerID == context.selectedContainerID || $0.containerID == nil }
                .prefix(limit).map(PaletteItem.action)
        }

        struct Scored { let item: PaletteItem; let rank: Int; let group: Int }
        var scored: [Scored] = []
        for action in actions {
            guard let rank = matchRank(query: q, title: action.title) else { continue }
            let group = action.containerID != nil && action.containerID == context.selectedContainerID ? 0 : 1
            scored.append(Scored(item: .action(action), rank: rank, group: group))
        }
        for result in UniversalSearch.results(for: q, in: inputs, limit: limit) {
            scored.append(Scored(item: .navigation(result), rank: result.rank, group: 2))
        }
        return scored.enumerated()
            .sorted { ($0.element.rank, $0.element.group, $0.offset) < ($1.element.rank, $1.element.group, $1.offset) }
            .prefix(limit).map(\.element.item)
    }

    /// Every action that makes sense right now, selected container's first.
    static func availableActions(inputs: UniversalSearch.Inputs, context: PaletteContext) -> [PaletteAction] {
        func actions(for c: ContainerModel) -> [PaletteAction] {
            c.state == .running ? [.stop(c.id), .restart(c.id), .openTerminal(c.id)] : [.start(c.id)]
        }
        var list: [PaletteAction] = []
        if let selected = inputs.containers.first(where: { $0.id == context.selectedContainerID }) {
            list += actions(for: selected)
        }
        list += [.newContainer, .pullImage, .reclaimSpace, .buildImage, .newStack, .settings]
        if inputs.containers.contains(where: { $0.state != .running && !$0.isRuntimeManaged }) { list.append(.startAll) }
        if inputs.containers.contains(where: { $0.state == .running && !$0.isRuntimeManaged }) { list.append(.stopAll) }
        for c in inputs.containers where c.id != context.selectedContainerID { list += actions(for: c) }
        return list
    }

    /// 0 the whole title starts with the query, 1 a word does, 2 the title contains it, 3 the
    /// letters appear in order starting at a word ("stp" in "Stop nginx"). A query of several
    /// words needs every word to match; the rank is the weakest.
    public static func matchRank(query: String, title: String) -> Int? {
        let t = title.lowercased()
        let q = query.lowercased().trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return nil }
        if t.hasPrefix(q) { return 0 }
        var worst = 0
        for token in q.split(separator: " ").map(String.init) {
            guard let r = tokenRank(token, in: t) else { return nil }
            worst = max(worst, r)
        }
        return max(worst, 1)
    }

    private static func tokenRank(_ token: String, in title: String) -> Int? {
        let words = title.split(whereSeparator: { "-_./: …".contains($0) })
        if title.hasPrefix(token) { return 0 }
        if words.contains(where: { $0.hasPrefix(token) }) { return 1 }
        if title.contains(token) { return 2 }
        for word in words where word.first == token.first {
            if isSubsequence(token, of: String(word)) { return 3 }
        }
        // Letters spread over several words ("ncr" in "New container").
        if isSubsequence(token, of: title), let first = token.first, words.contains(where: { $0.first == first }) { return 3 }
        return nil
    }

    private static func isSubsequence(_ needle: String, of haystack: String) -> Bool {
        var it = haystack.makeIterator()
        for ch in needle {
            var found = false
            while let next = it.next() {
                if next == ch { found = true; break }
            }
            if !found { return false }
        }
        return true
    }
}
