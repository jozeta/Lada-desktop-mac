import SwiftUI

/// The ⌘K palette: type to find a page, resource or action; ↑/↓ move, Return runs, Esc closes.
struct CommandPaletteView: View {
    @ObservedObject var appState: AppState
    let onClose: () -> Void

    @State private var query = ""
    @State private var selection = 0
    @State private var confirming: PaletteAction?
    @FocusState private var focused: Bool

    private var items: [PaletteItem] {
        CommandPalette.items(query: query, inputs: appState.searchInputs, context: appState.paletteContext)
    }

    var body: some View {
        let items = items
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "command").foregroundStyle(NordicTheme.secondaryText)
                TextField("Type a command or search…", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 15))
                    .focused($focused)
                    .onSubmit { run(items) }
                    .onKeyPress(.downArrow) { move(1, count: items.count); return .handled }
                    .onKeyPress(.upArrow) { move(-1, count: items.count); return .handled }
                    .onKeyPress(.escape) { onClose(); return .handled }
                    .accessibilityIdentifier(AccessibilityID.paletteField)
            }
            .padding(14)
            Divider().overlay(NordicTheme.borderSubtle)

            if items.isEmpty {
                Text("Nothing matches “\(query)”.")
                    .font(.system(size: 12))
                    .foregroundStyle(NordicTheme.secondaryText)
                    .frame(maxWidth: .infinity, minHeight: 80)
            } else {
                ScrollViewReader { proxy in
                    ScrollView(showsIndicators: false) {
                        VStack(spacing: 0) {
                            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                                row(item, selected: index == selection)
                                    .contentShape(Rectangle())
                                    .onTapGesture { selection = index; run(items) }
                                    .id(index)
                            }
                        }
                        .padding(6)
                    }
                    .onChange(of: selection) { _, new in proxy.scrollTo(new) }
                }
                .accessibilityIdentifier(AccessibilityID.paletteList)
            }

            Divider().overlay(NordicTheme.borderSubtle)
            HStack(spacing: 12) {
                hint("↑↓", "move"); hint("↩", "run"); hint("esc", "close")
                Spacer()
                if query.isEmpty { Text("Recent and suggested").font(.system(size: 10.5)).foregroundStyle(NordicTheme.secondaryText) }
            }
            .padding(.horizontal, 14)
            .frame(height: 28)
        }
        .frame(width: 560, height: 420)
        .nordicPageBackground()
        .confirmationDialog(
            confirming == .stopAll ? "Stop all running containers?" : "Start all stopped containers?",
            isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }),
            presenting: confirming
        ) { action in
            Button(action == .stopAll ? "Stop All" : "Start All", role: action == .stopAll ? .destructive : nil) {
                onClose()
                appState.perform(action, confirmed: true)
            }
            Button("Cancel", role: .cancel) {}
        } message: { action in
            Text(confirmationMessage(action))
        }
        .onAppear { focused = true }
        .onChange(of: query) { _, _ in selection = 0 }
    }

    private func move(_ delta: Int, count: Int) {
        guard count > 0 else { return }
        selection = (selection + delta + count) % count
    }

    private func run(_ items: [PaletteItem]) {
        guard items.indices.contains(selection) else { return }
        let item = items[selection]
        switch item {
        case .navigation(let result):
            onClose()
            appState.open(result.destination)
        case .action(let action):
            // Bulk actions ask first, inside the palette, so the dialog is not lost while the sheet closes.
            if action.needsConfirmation {
                confirming = action
            } else {
                onClose()
                appState.perform(action)
            }
        }
    }

    private func confirmationMessage(_ action: PaletteAction) -> String {
        let n = action == .stopAll
            ? appState.containers.filter { $0.state == .running && !$0.isRuntimeManaged }.count
            : appState.containers.filter { $0.state != .running && !$0.isRuntimeManaged }.count
        return action == .stopAll ? "This stops \(n) running container(s)." : "This starts \(n) stopped container(s)."
    }

    private func row(_ item: PaletteItem, selected: Bool) -> some View {
        let symbol: String, detail: String
        switch item {
        case .navigation(let r): symbol = UniversalSearchPanel.symbol(for: r.kind); detail = r.kind.rawValue + " · " + r.location
        case .action(let a): symbol = a.symbol; detail = "Action"
        }
        return HStack(spacing: 10) {
            Image(systemName: symbol)
                .foregroundStyle(selected ? NordicTheme.accent() : NordicTheme.secondaryText)
                .frame(width: 20)
            Text(item.title).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(NordicTheme.primaryText).lineLimit(1)
            Spacer(minLength: 8)
            Text(detail).font(.system(size: 11)).foregroundStyle(NordicTheme.secondaryText).lineLimit(1).truncationMode(.middle)
        }
        .padding(.horizontal, 10)
        .frame(height: 38)
        .background(RoundedRectangle(cornerRadius: NordicTheme.Radius.control, style: .continuous)
            .fill(selected ? NordicTheme.accent().opacity(0.18) : .clear))
    }

    private func hint(_ key: String, _ label: String) -> some View {
        HStack(spacing: 4) {
            Text(key).font(.system(size: 10, weight: .semibold, design: .monospaced)).padding(.horizontal, 4).nordicChip(cornerRadius: 3)
            Text(label).font(.system(size: 10.5))
        }
        .foregroundStyle(NordicTheme.secondaryText)
    }
}
