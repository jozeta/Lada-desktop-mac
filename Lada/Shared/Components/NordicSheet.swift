import SwiftUI
import AppKit

/// The shared layout of Låda's "create" sheets (network, volume, machine): an icon header, a
/// scrolling form of labelled fields, and a footer that says in plain words what still blocks
/// creating (the primary button stays disabled until it's resolved). A wizard adds a step list on
/// the left (`sidebar`) and a Back button (`onBack`); Cancel then moves to the footer's left edge.
struct NordicSheet<Content: View>: View {
    let icon: LadaIconKind
    let title: String
    let subtitle: String
    let primaryTitle: String
    /// What blocks the primary action, or nil when it's ready.
    let problem: String?
    /// Work in progress (shown with a spinner, primary disabled), or nil.
    let progress: String?
    let width: CGFloat
    /// The secondary button's title; nil shows only the primary button.
    let cancelTitle: String?
    let minHeight: CGFloat
    let idealHeight: CGFloat
    let onCancel: () -> Void
    let onPrimary: () -> Void
    var sidebar: AnyView?
    /// Back to the previous step; nil hides the button (no wizard, or the first step).
    var onBack: (() -> Void)?
    var isWizard = false
    var primaryID: String?
    var backID: String?
    @ViewBuilder let content: () -> Content

    init(icon: LadaIconKind, title: String, subtitle: String, primaryTitle: String, problem: String?, progress: String? = nil,
         primaryID: String? = nil,
         width: CGFloat = 580, cancelTitle: String? = "Cancel", minHeight: CGFloat = 420, idealHeight: CGFloat = 620,
         onCancel: @escaping () -> Void, onPrimary: @escaping () -> Void,
         @ViewBuilder content: @escaping () -> Content) {
        self.icon = icon
        self.title = title
        self.subtitle = subtitle
        self.primaryTitle = primaryTitle
        self.problem = problem
        self.progress = progress
        self.primaryID = primaryID
        self.width = width
        self.cancelTitle = cancelTitle
        self.minHeight = minHeight
        self.idealHeight = idealHeight
        self.onCancel = onCancel
        self.onPrimary = onPrimary
        self.content = content
    }

    var body: some View {
        let accent = NordicTheme.accent()
        VStack(spacing: 0) {
            HStack(spacing: NordicTheme.Spacing.m) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous).fill(accent.opacity(0.16))
                    LadaIcon(icon, size: 20).foregroundStyle(accent)
                }
                .frame(width: 40, height: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(NordicTheme.primaryText)
                    Text(subtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(NordicTheme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
            }
            .padding(NordicTheme.Spacing.l)
            Divider().overlay(NordicTheme.borderSubtle)

            HStack(spacing: 0) {
                if let sidebar {
                    sidebar
                    Divider().overlay(NordicTheme.borderSubtle)
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: NordicTheme.Spacing.l) {
                        content()
                    }
                    .padding(NordicTheme.Spacing.l)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }

            Divider().overlay(NordicTheme.borderSubtle)
            HStack(spacing: NordicTheme.Spacing.s) {
                if isWizard {
                    Button("Cancel", role: .cancel, action: onCancel)
                        .keyboardShortcut(.cancelAction)
                }
                if let problem {
                    Image(systemName: "exclamationmark.circle")
                        .foregroundStyle(NordicTheme.statusAmber)
                    Text(problem)
                        .font(.system(size: 11.5))
                        .foregroundStyle(NordicTheme.statusAmber)
                        .lineLimit(2)
                } else if let progress {
                    ProgressView().controlSize(.small)
                    Text(progress)
                        .font(.system(size: 11.5))
                        .foregroundStyle(NordicTheme.secondaryText)
                        .lineLimit(2)
                }
                Spacer()
                if isWizard {
                    if let onBack {
                        Button("Back", action: onBack)
                            .modifier(OptionalAccessibilityID(id: backID))
                    }
                } else if let cancelTitle {
                    Button(cancelTitle, role: .cancel, action: onCancel)
                        .keyboardShortcut(.cancelAction)
                }
                Button(primaryTitle, action: onPrimary)
                    .buttonStyle(.borderedProminent)
                    .tint(accent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(problem != nil || progress != nil)
                    .modifier(OptionalAccessibilityID(id: primaryID))
            }
            .padding(NordicTheme.Spacing.l)
            .nordicBar()
        }
        .frame(width: width)
        .frame(minHeight: minHeight, idealHeight: idealHeight, maxHeight: 760)
        .nordicPageBackground()
    }

    /// The same sheet as a wizard: `sidebar` lists the steps, Back appears when `onBack` is set.
    func wizard(sidebar: some View, onBack: (() -> Void)?, primaryID: String, backID: String) -> NordicSheet {
        var copy = self
        copy.isWizard = true
        copy.sidebar = AnyView(sidebar)
        copy.onBack = onBack
        copy.primaryID = primaryID
        copy.backID = backID
        return copy
    }
}

/// Sets an accessibility identifier only when there is one.
private struct OptionalAccessibilityID: ViewModifier {
    let id: String?

    func body(content: Content) -> some View {
        if let id { content.accessibilityIdentifier(id) } else { content }
    }
}

/// One labelled field: title (with an optional ⓘ), the control, and a hint below.
struct NordicFormField<Content: View>: View {
    let title: String
    var hint: String?
    var info: String?
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(NordicTheme.primaryText)
                if let info { NordicInfoTip(info, title: title) }
            }
            content()
            if let hint {
                Text(hint)
                    .font(.system(size: 11))
                    .foregroundStyle(NordicTheme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// A group of fields on a glass panel.
struct NordicFormSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: NordicTheme.Spacing.m) {
            Text(title.uppercased())
                .font(NordicTheme.sectionHeaderFont)
                .tracking(0.6)
                .foregroundStyle(NordicTheme.secondaryText)
            VStack(alignment: .leading, spacing: NordicTheme.Spacing.l) {
                content()
            }
            .padding(NordicTheme.Spacing.l)
            .frame(maxWidth: .infinity, alignment: .leading)
            .nordicSurface()
        }
    }
}

/// The exact command a sheet will run, selectable, with a copy button. Secrets are redacted.
struct NordicCommandPreview: View {
    let arguments: [String]
    /// The command runs with `sudo` in Terminal.app instead of directly from Låda.
    var withSudoInTerminal = false

    var body: some View {
        let command = (withSudoInTerminal ? "sudo " : "") + SecretRedactor.formatCommandPreview(executable: "container", arguments: arguments)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                Text("COMMAND")
                    .font(NordicTheme.sectionHeaderFont)
                    .tracking(0.6)
                    .foregroundStyle(NordicTheme.secondaryText)
                NordicInfoTip(withSudoInTerminal
                              ? "Terminal runs exactly this, with sudo, after you type your Mac password. Låda never sees the password."
                              : "Låda runs exactly this with Apple's `container` CLI, without a shell.", title: "Command")
                Spacer()
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(command, forType: .string)
                } label: {
                    Label("Copy", systemImage: "doc.on.doc").font(.system(size: 11))
                }
                .buttonStyle(.borderless)
                .help("Copy the command")
            }
            Text(command)
                .font(NordicTheme.monoFontSmall)
                .foregroundStyle(NordicTheme.primaryText)
                .textSelection(.enabled)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .nordicChip()
        }
    }
}

/// A row of selectable chips (presets such as sizes or subnets).
struct NordicChoiceChips: View {
    let options: [String]
    let selected: String?
    let onSelect: (String) -> Void

    var body: some View {
        HStack(spacing: 6) {
            ForEach(options, id: \.self) { option in
                let isOn = option == selected
                Button { onSelect(option) } label: {
                    Text(option)
                        .font(.system(size: 11.5, weight: isOn ? .semibold : .regular))
                        .foregroundStyle(isOn ? NordicTheme.accent() : NordicTheme.primaryText)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(
                            RoundedRectangle(cornerRadius: NordicTheme.Radius.control, style: .continuous)
                                .fill(isOn ? NordicTheme.accent().opacity(0.16) : Color.primary.opacity(0.06))
                        )
                }
                .buttonStyle(.plain)
            }
        }
    }
}
