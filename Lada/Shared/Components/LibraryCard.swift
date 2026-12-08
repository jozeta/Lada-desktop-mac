import SwiftUI

/// A small coloured label after a library card's title ("Verified", "Downloaded").
struct LibraryCardBadge {
    let title: String
    let color: Color
}

/// A button at the foot of a library card. With menu items it is a split button (`Menu` with a
/// primary action, the arrow lists the items); without, a plain button with no empty arrow.
struct LibraryCardAction: Identifiable {
    struct Item: Identifiable {
        let title: String
        var isDestructive = false
        let perform: () -> Void
        var id: String { title }
    }

    let title: String
    var systemImage: String?
    var isProminent = false
    var isDisabled = false
    var help: String?
    var items: [Item] = []
    let accessibilityID: String
    let perform: () -> Void

    var id: String { accessibilityID }
}

/// The library card shared by Image Library, Compose Stacks and the VM Library page: optional icon,
/// title with one badge, a two-line description, one meta line (with an optional coloured note),
/// an optional progress bar and the actions at the foot.
struct LibraryCard: View {
    var systemImage: String?
    let title: String
    var badge: LibraryCardBadge?
    let description: String
    let metaLine: String
    var metaNote: LibraryCardBadge?
    var progress: Double?
    let accent: Color
    let actions: [LibraryCardAction]
    var isDimmed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(accent)
                        .frame(width: 18)
                        .accessibilityHidden(true)
                }
                Text(title)
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(NordicTheme.primaryText)
                if let badge {
                    Text(badge.title)
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(badge.color)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(Capsule().fill(badge.color.opacity(0.14)))
                }
            }

            Text(description)
                .font(.system(size: 12))
                .foregroundStyle(NordicTheme.secondaryText)
                .lineLimit(2)
                .frame(minHeight: 32, alignment: .topLeading)

            HStack(spacing: 6) {
                Text(metaLine)
                    .font(NordicTheme.monoFontSmall)
                    .foregroundStyle(NordicTheme.secondaryText)
                    .lineLimit(1)
                if let metaNote {
                    Text("· \(metaNote.title)")
                        .font(NordicTheme.monoFontSmall)
                        .foregroundStyle(metaNote.color)
                }
                Spacer()
            }

            if let progress {
                ProgressView(value: progress)
                    .progressViewStyle(.linear)
                    .tint(accent)
            }

            HStack(spacing: 8) {
                Spacer()
                ForEach(actions) { action in
                    actionView(action)
                }
            }
        }
        .padding(14)
        .opacity(isDimmed ? 0.65 : 1)
        .nordicSurface()
    }

    @ViewBuilder
    private func actionView(_ action: LibraryCardAction) -> some View {
        if action.items.isEmpty {
            styled(Button(action: action.perform) { label(action) }, action)
        } else {
            styled(
                Menu(
                    content: {
                        ForEach(action.items) { item in
                            Button(item.title, role: item.isDestructive ? .destructive : nil, action: item.perform)
                        }
                    },
                    label: { label(action) },
                    primaryAction: action.perform
                )
                .menuStyle(.button),
                action
            )
        }
    }

    @ViewBuilder
    private func label(_ action: LibraryCardAction) -> some View {
        let weight: Font.Weight = action.isProminent ? .semibold : .medium
        if let systemImage = action.systemImage {
            Label(action.title, systemImage: systemImage).font(.system(size: 11, weight: weight))
        } else {
            Text(action.title).font(.system(size: 11, weight: weight))
        }
    }

    @ViewBuilder
    private func styled(_ control: some View, _ action: LibraryCardAction) -> some View {
        let base = control
            .controlSize(.small)
            .fixedSize()
            .disabled(action.isDisabled)
            .help(action.help ?? "")
            .accessibilityIdentifier(action.accessibilityID)
        if action.isProminent {
            base.buttonStyle(.borderedProminent).tint(accent)
        } else {
            base.buttonStyle(.bordered)
        }
    }
}

/// A group title above a grid of library cards ("Templates", "macOS").
struct LibrarySectionHeader: View {
    let title: String
    var count: Int?

    init(_ title: String, count: Int? = nil) {
        self.title = title
        self.count = count
    }

    var body: some View {
        HStack(spacing: 6) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(NordicTheme.primaryText)
            if let count {
                Text("\(count)")
                    .font(NordicTheme.monoFontSmall)
                    .foregroundStyle(NordicTheme.secondaryText)
            }
            Spacer()
        }
        .accessibilityAddTraits(.isHeader)
    }
}

/// The adaptive grid Image Library uses for its cards.
enum LibraryCardGrid {
    static let columns = [GridItem(.adaptive(minimum: 340, maximum: 500), spacing: 14)]
    static let spacing: CGFloat = 14
    static let padding: CGFloat = 18
}
