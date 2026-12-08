import AppKit
import SwiftUI

/// The update sheet on the main window: progress of a manual check, "Install and Restart" for a
/// verified download, "View Release" when this copy can't install it, or the check's result.
struct UpdatePromptView: View {
    @ObservedObject var updates: UpdateController

    var body: some View {
        NordicSheet(
            icon: .appIdentity,
            title: title,
            subtitle: subtitle,
            primaryTitle: primaryTitle,
            problem: nil,
            progress: progress,
            width: 520,
            cancelTitle: cancelTitle,
            minHeight: isReady ? 420 : 260,
            idealHeight: isReady ? 520 : 280,
            onCancel: { updates.dismissPrompt() },
            onPrimary: primaryAction
        ) {
            content
        }
        .accessibilityIdentifier(AccessibilityID.updatePrompt)
    }

    private var isReady: Bool {
        if case .ready = updates.state { return true }
        return false
    }

    private var title: String {
        switch updates.state {
        case .idle: return "Check for Updates"
        case .checking: return "Checking for Updates"
        case .upToDate(let version): return "Låda is up to date (\(version))"
        case .downloading(let version, _): return "Downloading Låda \(version)"
        case .installing(let version): return "Installing Låda \(version)"
        case .ready: return "Update Ready"
        case .releasePageOnly(let version, _, _): return "Låda \(version) is available"
        case .failed: return "Update Didn't Complete"
        case .installedNotReopened(let version, _): return "Låda \(version) Is Installed"
        }
    }

    private var subtitle: String { Self.subtitle(for: updates.state) }

    static func subtitle(for state: UpdateController.State) -> String {
        switch state {
        case .idle: return "Låda \(AppVersion.marketing)"
        case .checking: return "Asking GitHub for the latest release."
        case .upToDate: return "There's no newer release on GitHub."
        case .downloading: return "It's checked before anything changes."
        case .installing: return "Låda quits and opens the new version."
        case .ready(let version, _, _): return "Låda \(version) is ready to install."
        case .releasePageOnly: return "This copy of Låda can't install it itself."
        case .failed: return "Låda is unchanged."
        case .installedNotReopened: return "The update is installed. Quit Låda and open it again to finish."
        }
    }

    private var primaryTitle: String {
        switch updates.state {
        case .downloading, .installing, .ready: return "Install and Restart"
        case .releasePageOnly: return "View Release"
        case .idle, .checking, .upToDate, .failed, .installedNotReopened: return "OK"
        }
    }

    private var cancelTitle: String? {
        switch updates.state {
        case .checking, .downloading, .installing: return "Hide"
        case .ready, .releasePageOnly: return "Later"
        case .idle, .upToDate, .failed, .installedNotReopened: return nil
        }
    }

    private var progress: String? {
        switch updates.state {
        case .checking: return "Checking…"
        case .downloading(_, let progress): return "Downloading… \(Int((progress * 100).rounded()))%"
        case .installing: return "Installing…"
        default: return nil
        }
    }

    private func primaryAction() {
        switch updates.state {
        case .ready:
            Task { await updates.installAndRestart() }
        case .releasePageOnly(_, let url, _):
            NSWorkspace.shared.open(url)
            updates.dismissPrompt()
        default:
            updates.dismissPrompt()
        }
    }

    @ViewBuilder private var content: some View {
        switch updates.state {
        case .idle:
            EmptyView()
        case .checking:
            message("Asking GitHub for the latest release.")
        case .installing:
            message("Running virtual machines are saved or stopped first, then Låda replaces itself.")
        case .downloading(_, let progress):
            ProgressView(value: progress)
                .accessibilityIdentifier(AccessibilityID.updateProgress)
        case .upToDate(let version):
            message("You have the newest version, \(version).")
        case .ready(_, let notes, _):
            message("Downloaded and checked: signed with Låda's Developer ID and notarized by Apple. Låda quits, replaces itself and opens the new version. Running virtual machines are saved or stopped first.")
            if !notes.isEmpty {
                NordicFormField(title: "What's New", hint: "From the release on GitHub, first \(UpdateController.maxNoteLines) lines.") {
                    Text(verbatim: notes)
                        .font(.system(size: 12))
                        .foregroundStyle(NordicTheme.primaryText)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier(AccessibilityID.updateNotes)
                }
            }
        case .releasePageOnly(_, _, let reason):
            message(reason)
            message("Download it from the release page on GitHub.")
        case .failed(let reason), .installedNotReopened(_, let reason):
            message(reason)
        }
    }

    private func message(_ text: String) -> some View {
        Text(verbatim: text)
            .font(.system(size: 12.5))
            .foregroundStyle(NordicTheme.primaryText)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Presents `UpdatePromptView` from the main window whenever the controller asks for it.
struct UpdatePromptPresenter: ViewModifier {
    @ObservedObject var updates: UpdateController

    func body(content: Content) -> some View {
        content.sheet(isPresented: $updates.isPromptPresented) {
            UpdatePromptView(updates: updates)
        }
    }
}

/// Settings › General › Updates: the startup check, Check Now, and where the last check left off.
struct UpdateSettingsSection: View {
    @ObservedObject var updates: UpdateController
    @ObservedObject var preferences: AppPreferences

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            NordicSectionHeader("Updates", info: "Låda asks GitHub for its latest release. A newer version is downloaded and only installed when it's signed with Låda's Developer ID and notarized by Apple, and only after you choose Install and Restart.")
            Form {
                Toggle("Check for Updates at Startup", isOn: $preferences.checkForUpdatesAtStartup)
                    .accessibilityIdentifier(AccessibilityID.updatesStartupToggle)
                    .nordicInfo("Checks once each time Låda starts, after its first refresh. Silent when Låda is up to date or offline.")
                HStack(spacing: 10) {
                    Button("Check Now") {
                        Task { await updates.check(userInitiated: true) }
                    }
                    .disabled(updates.isBusy)
                    .accessibilityIdentifier(AccessibilityID.updatesCheckNow)
                    if hasUpdateToShow {
                        Button("Show Update") { updates.isPromptPresented = true }
                            .accessibilityIdentifier(AccessibilityID.updatesShowPrompt)
                    }
                    if updates.isBusy {
                        ProgressView().controlSize(.small)
                    }
                }
                if let status {
                    Text(verbatim: status.text)
                        .font(.system(size: 11.5))
                        .foregroundStyle(status.isProblem ? NordicTheme.statusRed : NordicTheme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier(AccessibilityID.updatesStatus)
                }
                if case .downloading(_, let progress) = updates.state {
                    ProgressView(value: progress)
                }
                LabeledContent("Last Checked") {
                    Text(verbatim: updates.lastChecked.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? "Never")
                }
                LabeledContent("This Version") {
                    Text(verbatim: AppVersion.marketing)
                }
            }
            .nordicFormPanel()
        }
    }

    private var hasUpdateToShow: Bool {
        switch updates.state {
        case .ready, .releasePageOnly, .installing: return true
        default: return false
        }
    }

    private var status: (text: String, isProblem: Bool)? {
        switch updates.state {
        case .idle: return nil
        case .checking: return ("Checking GitHub…", false)
        case .upToDate(let version): return ("Låda is up to date (\(version)).", false)
        case .downloading(let version, let progress): return ("Downloading Låda \(version)… \(Int((progress * 100).rounded()))%", false)
        case .installing(let version): return ("Installing Låda \(version)…", false)
        case .ready(let version, _, _): return ("Låda \(version) is ready to install.", false)
        case .releasePageOnly(let version, _, let reason): return ("Låda \(version) is available. \(reason)", false)
        case .failed(let reason): return (reason, true)
        case .installedNotReopened(_, let reason): return (reason, true)
        }
    }
}
