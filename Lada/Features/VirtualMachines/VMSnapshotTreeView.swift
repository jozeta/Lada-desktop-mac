import SwiftUI

/// A VM's snapshots as a left-to-right tree, like VMware's Snapshot Manager: "Base" on the left,
/// each snapshot after its parent, forks as separate rows, and "You are here" (the VM's current
/// state) after the snapshot it descends from. Lines are drawn in a Canvas in the Node Graph's
/// style; nodes are buttons, and the arrow keys move the selection along the tree.
struct VMSnapshotTreeView: View {
    typealias Kind = VMSnapshotTree.LayoutNode.Kind

    let vm: VMSummary
    @Binding var selection: Kind?
    var accent: Color
    /// Takes the keyboard focus when it appears (the Snapshot Manager), so the arrow keys work at once.
    var focusOnAppear = false
    /// Double-click (or Return) on a snapshot.
    var onOpen: (Kind) -> Void = { _ in }
    @FocusState private var focused: Bool

    var body: some View {
        let geometry = VMSnapshotTreeGeometry(tree: vm.snapshots)
        ScrollViewReader { proxy in
            ScrollView([.horizontal, .vertical]) {
                ZStack(alignment: .topLeading) {
                    edges(geometry)
                    ForEach(geometry.nodes, id: \.kind) { node in
                        nodeButton(node)
                            .frame(width: node.frame.width, height: node.frame.height)
                            .position(x: node.frame.midX, y: node.frame.midY)
                        // A target for scrolling: its bottom-right corner is the node's.
                        Color.clear
                            .frame(width: node.frame.maxX + VMSnapshotTreeGeometry.padding,
                                   height: node.frame.maxY + VMSnapshotTreeGeometry.padding)
                            .allowsHitTesting(false)
                            .id(node.kind)
                    }
                }
                .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
            }
            // Show the selection (or where the VM is now) when the tree is wider or taller than its space.
            .onAppear { proxy.scrollTo(selection ?? .current, anchor: .bottomTrailing) }
            .onChange(of: selection) { _, kind in
                guard let kind else { return }
                withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(kind, anchor: .bottomTrailing) }
            }
        }
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onKeyPress(.leftArrow) { move(.left, geometry) }
        .onKeyPress(.rightArrow) { move(.right, geometry) }
        .onKeyPress(.upArrow) { move(.up, geometry) }
        .onKeyPress(.downArrow) { move(.down, geometry) }
        .onKeyPress(.return) {
            // Only snapshots open; on Base and "You are here" Return goes on to the default button.
            guard case .snapshot = selection, let selection else { return .ignored }
            onOpen(selection)
            return .handled
        }
        .onAppear { if focusOnAppear { focused = true } }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Snapshots of \(vm.name)")
        .accessibilityHint("Use the arrow keys to move between snapshots.")
        .accessibilityIdentifier(AccessibilityID.vmSnapshotTree)
    }

    private func move(_ direction: VMSnapshotTreeGeometry.Direction, _ geometry: VMSnapshotTreeGeometry) -> KeyPress.Result {
        selection = geometry.move(from: selection ?? .current, direction)
        return .handled
    }

    private func edges(_ geometry: VMSnapshotTreeGeometry) -> some View {
        let line = NordicTheme.secondaryText
        let accent = accent
        return Canvas { context, _ in
            for edge in geometry.edges {
                var path = Path()
                path.move(to: edge.from)
                // A smooth S from the parent's right edge to the child's left edge.
                let bend = (edge.to.x - edge.from.x) * 0.5
                path.addCurve(to: edge.to,
                              control1: CGPoint(x: edge.from.x + bend, y: edge.from.y),
                              control2: CGPoint(x: edge.to.x - bend, y: edge.to.y))
                context.stroke(path,
                               with: .color(edge.toCurrent ? accent.opacity(0.9) : line.opacity(0.55)),
                               style: StrokeStyle(lineWidth: 1.4, lineCap: .round, dash: edge.toCurrent ? [4, 4] : []))
            }
        }
        .frame(width: geometry.size.width, height: geometry.size.height)
        .allowsHitTesting(false)
    }

    private func nodeButton(_ node: VMSnapshotTreeGeometry.Node) -> some View {
        let selected = selection == node.kind
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        let isCurrent = node.kind == .current
        return Button {
            selection = node.kind
            focused = true
        } label: {
            HStack(spacing: 8) {
                ZStack {
                    Circle().fill((isCurrent ? accent : NordicTheme.secondaryText).opacity(isCurrent ? 0.2 : 0.12))
                    nodeIcon(node.kind)
                }
                .frame(width: 26, height: 26)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title(node.kind))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(NordicTheme.primaryText)
                        .lineLimit(1)
                    Text(subtitle(node.kind))
                        .font(.system(size: 10.5))
                        .foregroundStyle(NordicTheme.secondaryText)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(shape.fill(selected ? accent.opacity(0.16) : Color(nsColor: .windowBackgroundColor).opacity(0.78)))
            .overlay(shape.strokeBorder(selected ? accent : (isCurrent ? accent.opacity(0.6) : NordicTheme.borderSubtle),
                                        style: StrokeStyle(lineWidth: selected ? 1.8 : 1, dash: isCurrent && !selected ? [4, 3] : [])))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .simultaneousGesture(TapGesture(count: 2).onEnded { onOpen(node.kind) })
        .help(help(node.kind))
        .accessibilityLabel("\(title(node.kind)), \(subtitle(node.kind))\(hasState(node.kind) ? ", with memory" : "")")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(AccessibilityID.vmSnapshotNode(identifier(node.kind)))
    }

    @ViewBuilder
    private func nodeIcon(_ kind: Kind) -> some View {
        switch kind {
        case .base:
            LadaIcon(.virtualMachines, size: 13).foregroundStyle(NordicTheme.secondaryText)
        case .snapshot(let id):
            let hasState = vm.snapshots.snapshot(id)?.hasState == true
            Image(systemName: hasState ? "camera.badge.clock" : "camera")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(hasState ? accent : NordicTheme.secondaryText)
        case .current:
            Image(systemName: "location.fill")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(accent)
        }
    }

    private func hasState(_ kind: Kind) -> Bool {
        if case .snapshot(let id) = kind { return vm.snapshots.snapshot(id)?.hasState == true }
        return false
    }

    private func title(_ kind: Kind) -> String {
        switch kind {
        case .base: return "Base"
        case .snapshot(let id): return vm.snapshots.snapshot(id)?.name ?? "Snapshot"
        case .current: return "You are here"
        }
    }

    private func subtitle(_ kind: Kind) -> String {
        switch kind {
        case .base: return "Starting point"
        case .snapshot(let id):
            guard let snapshot = vm.snapshots.snapshot(id) else { return "" }
            return VMSnapshotManagerText.shortDate(snapshot.createdAt)
        case .current: return "Now: \(vm.state.displayName.lowercased())"
        }
    }

    private func help(_ kind: Kind) -> String {
        switch kind {
        case .base: return "The virtual machine as it was before its first snapshot (not a snapshot itself)."
        case .snapshot(let id):
            let snapshot = vm.snapshots.snapshot(id)
            let state = snapshot?.hasState == true ? "Holds the memory too: reverting resumes from that moment." : "Disk only (taken while shut down)."
            return [snapshot?.name, snapshot?.note, state].compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: "\n")
        case .current: return "The virtual machine's current state; a new snapshot is added here."
        }
    }

    private func identifier(_ kind: Kind) -> String {
        switch kind {
        case .base: return "base"
        case .snapshot(let id): return id.uuidString
        case .current: return "current"
        }
    }
}

/// The "Snapshots" panel on the VM page: the tree, Take Snapshot and the Snapshot Manager.
struct VMSnapshotsSection: View {
    @ObservedObject var appState: AppState
    let vm: VMSummary
    var onTake: () -> Void
    var onOpenManager: (VMSnapshotTree.LayoutNode.Kind?) -> Void
    @State private var ownBytes: Int64?

    var body: some View {
        let accent = NordicTheme.accent(for: appState.preferences.accentThemeChoice)
        let takeProblem = VMSnapshotRules.takeProblem(vm)
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                NordicSectionHeader("Snapshots", info: "A snapshot keeps the VM's disk, boot storage and settings (and its memory, when taken while it runs) as APFS clones, so it takes space only as the VM changes afterwards. Revert to one, fork from it, or clone it into a new VM.")
                Spacer()
                Button {
                    onTake()
                } label: {
                    Label("Take Snapshot…", systemImage: "camera")
                }
                .disabled(takeProblem != nil)
                .help(takeProblem ?? "Keep the current state so you can return to it")
                .accessibilityIdentifier(AccessibilityID.vmTakeSnapshot)
                Button("Snapshot Manager…") { onOpenManager(nil) }
                    .accessibilityIdentifier(AccessibilityID.vmSnapshotManagerButton)
            }
            if let reason = vm.snapshotsDamageReason {
                Label(reason, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(NordicTheme.statusAmber)
            } else if vm.interruptedRevertID != nil {
                VMInterruptedRevertNotice(appState: appState, vm: vm)
            }
            if vm.snapshots.isEmpty {
                Text("No snapshots yet. Take one before trying something risky; you can come back to it later.")
                    .font(.system(size: 12))
                    .foregroundStyle(NordicTheme.secondaryText)
            } else {
                Text("Where “\(vm.name)” is now").font(.system(size: 11, weight: .semibold)).foregroundStyle(NordicTheme.secondaryText)
                branch(accent)
                Text(summary)
                    .font(.system(size: 11))
                    .foregroundStyle(NordicTheme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .nordicSurface()
        .accessibilityIdentifier(AccessibilityID.vmSnapshotsSection)
        .task(id: vm.snapshots) {
            let sizes = await appState.virtualMachines.snapshotSizes(id: vm.id)
            let own = sizes.values.compactMap(\.privateBytes)
            ownBytes = own.isEmpty || own.count != sizes.count ? nil : own.reduce(0, +)
        }
    }

    /// Base → … → the snapshot the VM descends from → You are here, as chips that open the
    /// Snapshot Manager on that node (the whole fork tree lives there).
    private func branch(_ accent: Color) -> some View {
        let tree = vm.snapshots
        let path = (tree.currentParentID.map { [$0] + tree.ancestors(of: $0) } ?? []).reversed()
        let kinds: [VMSnapshotTree.LayoutNode.Kind] = [.base] + path.map { .snapshot($0) } + [.current]
        return VMSnapshotFlowLayout(spacing: 6) {
            ForEach(Array(kinds.enumerated()), id: \.offset) { index, kind in
                HStack(spacing: 6) {
                    if index > 0 {
                        Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(NordicTheme.secondaryText)
                    }
                    Button { onOpenManager(kind) } label: { chip(kind, accent: accent) }
                        .buttonStyle(.plain)
                        .help("Open in the Snapshot Manager")
                        .accessibilityIdentifier(AccessibilityID.vmSnapshotNode(chipID(kind)))
                }
            }
        }
    }

    private func chip(_ kind: VMSnapshotTree.LayoutNode.Kind, accent: Color) -> some View {
        let label: (String, String)
        switch kind {
        case .base: label = ("Base", "square.stack.3d.up")
        case .snapshot(let id):
            let snapshot = vm.snapshots.snapshot(id)
            label = (snapshot?.name ?? "Snapshot", snapshot?.hasState == true ? "camera.badge.clock" : "camera")
        case .current: label = ("You are here", "location.fill")
        }
        let isCurrent = kind == .current
        return Label(label.0, systemImage: label.1)
            .font(.system(size: 11.5, weight: isCurrent ? .semibold : .regular))
            .foregroundStyle(isCurrent ? accent : NordicTheme.primaryText)
            .lineLimit(1)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Capsule().fill(isCurrent ? accent.opacity(0.14) : Color.primary.opacity(0.06)))
            .overlay(Capsule().strokeBorder(isCurrent ? accent.opacity(0.6) : .clear, style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
    }

    private func chipID(_ kind: VMSnapshotTree.LayoutNode.Kind) -> String {
        switch kind {
        case .base: return "branch.base"
        case .snapshot(let id): return "branch.\(id.uuidString)"
        case .current: return "branch.current"
        }
    }

    private var summary: String {
        let count = vm.snapshots.snapshots.count
        var text = "\(count) snapshot\(count == 1 ? "" : "s")"
        if let ownBytes {
            text += " · \(ByteCountFormatter.string(fromByteCount: ownBytes, countStyle: .file)) of their own (measured)"
        }
        let forks = Set(vm.snapshots.snapshots.compactMap(\.parentID)).filter { vm.snapshots.children(of: $0).count > 1 }.count
            + (vm.snapshots.roots.count > 1 ? 1 : 0)
        if forks > 0 { text += " · \(forks) fork\(forks == 1 ? "" : "s")" }
        return text + ". The Snapshot Manager shows the whole tree."
    }
}

/// An interrupted revert: what happened, and the last way out besides reverting again (keep the
/// files as they are, after a plain-words confirmation).
struct VMInterruptedRevertNotice: View {
    @ObservedObject var appState: AppState
    let vm: VMSummary
    @State private var confirmKeep = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(VMSnapshotRules.interruptedRevertProblem(vm) ?? "", systemImage: "exclamationmark.triangle.fill")
                .font(.system(size: 12))
                .foregroundStyle(NordicTheme.statusAmber)
                .fixedSize(horizontal: false, vertical: true)
            Button("Keep Current Files…") { confirmKeep = true }
                .disabled(vm.state != .stopped)
                .help("Let the VM start with the files as they are, without reverting")
                .accessibilityIdentifier(AccessibilityID.vmSnapshotKeepCurrentFiles)
        }
        .confirmationDialog("Keep the current files of “\(vm.name)”?", isPresented: $confirmKeep) {
            Button("Keep Current Files", role: .destructive) {
                Task { await VMSnapshotActions.keepCurrentFiles(appState: appState, id: vm.id) }
            }
            .accessibilityIdentifier(AccessibilityID.vmSnapshotKeepCurrentFilesConfirm)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(VMSnapshotRules.keepCurrentFilesWarning(vm))
        }
    }
}

/// Lays its children out left to right, wrapping onto new lines.
struct VMSnapshotFlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        let width = rows.map { $0.width }.max() ?? 0
        let height = rows.reduce(0) { $0 + $1.height } + spacing * CGFloat(max(rows.count - 1, 0))
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(width: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: y + (row.height - size.height) / 2), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row {
        var indices: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = [Row()]
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            let extra = rows[rows.count - 1].indices.isEmpty ? size.width : rows[rows.count - 1].width + spacing + size.width
            if extra > width, !rows[rows.count - 1].indices.isEmpty {
                rows.append(Row())
            }
            var row = rows[rows.count - 1]
            row.width = row.indices.isEmpty ? size.width : row.width + spacing + size.width
            row.height = max(row.height, size.height)
            row.indices.append(index)
            rows[rows.count - 1] = row
        }
        return rows.filter { !$0.indices.isEmpty }
    }
}
