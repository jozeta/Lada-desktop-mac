import Foundation

/// Drives "Check for Updates": asks GitHub for the latest release, downloads and verifies a newer
/// one in the background, and installs it when the user says so.
///
/// The check at launch stays silent when Låda is up to date or offline; a manual check reports
/// every outcome. Nothing is installed without "Install and Restart".
@MainActor
public final class UpdateController: ObservableObject {
    public enum State: Equatable {
        case idle
        case checking
        case upToDate(String)
        case downloading(version: String, progress: Double)
        /// Install and Restart was chosen: VMs are being saved or stopped, then Låda is replaced.
        case installing(version: String)
        /// Downloaded and verified; `app` is the verified copy in Låda's temporary update folder.
        case ready(version: String, notes: String, app: URL)
        /// Newer, but this copy can't install it (or there's no download): offer the release page.
        case releasePageOnly(version: String, url: URL, reason: String)
        case failed(String)
        /// The new version replaced Låda but couldn't be opened: Låda isn't unchanged any more.
        case installedNotReopened(version: String, reason: String)
    }

    /// The most release-note lines shown in the prompt.
    public static let maxNoteLines = 20
    /// Opened instead of a release's own link when that link isn't on GitHub over HTTPS.
    public static let releasesPageURL = URL(string: "https://github.com/jozeta/Lada-desktop-mac/releases")!

    @Published public internal(set) var state: State = .idle
    /// The update sheet on the main window.
    @Published public var isPromptPresented = false
    /// When GitHub last answered a check.
    @Published public private(set) var lastChecked: Date?

    private let service: any UpdateService
    private let currentVersion: String
    private let installability: () -> Installability
    private let isStartupCheckEnabled: () -> Bool
    /// The quit guard for running virtual machines; false cancels the install.
    var confirmQuit: () async -> Bool
    /// Asked once the new version is installed, right before Låda restarts: VMs started meanwhile
    /// get the quit question again. False keeps Låda open (`.installedNotReopened`).
    var confirmRelaunch: () async -> Bool = { true }
    /// Called when Låda stays open after `confirmQuit` passed (install or relaunch failed).
    var onInstallAborted: (() -> Void)?
    /// Called with every new check time, to keep it in the preferences.
    var onChecked: ((Date) -> Void)?
    /// Called for outcomes worth a line in the Activity log.
    var onActivity: ((_ title: String, _ detail: String, _ outcome: ActivityOutcome) -> Void)?

    public init(
        service: any UpdateService,
        currentVersion: String = AppVersion.marketing,
        lastChecked: Date? = nil,
        installability: @escaping () -> Installability,
        isStartupCheckEnabled: @escaping () -> Bool,
        confirmQuit: @escaping () async -> Bool
    ) {
        self.service = service
        self.currentVersion = currentVersion
        self.lastChecked = lastChecked
        self.installability = installability
        self.isStartupCheckEnabled = isStartupCheckEnabled
        self.confirmQuit = confirmQuit
    }

    public var isBusy: Bool {
        switch state {
        case .checking, .downloading, .installing: return true
        default: return false
        }
    }

    // MARK: Check

    /// `userInitiated` false is the check at launch: skipped when turned off in Settings, and
    /// silent when up to date or GitHub can't be reached.
    public func check(userInitiated: Bool) async {
        if !userInitiated && !isStartupCheckEnabled() { return }
        guard !isBusy else { return }
        if case .ready = state {
            // Already downloaded and verified: offer it again instead of downloading twice.
            isPromptPresented = true
            return
        }

        state = .checking
        let release: ReleaseInfo
        do {
            release = try await service.latestRelease()
        } catch {
            state = userInitiated ? .failed(Self.message(for: error)) : .idle
            return
        }
        let now = Date()
        lastChecked = now
        onChecked?(now)

        guard let current = SemanticVersion(parsing: currentVersion) else {
            state = userInitiated ? .failed("This copy of Låda has no readable version number (\(currentVersion)).") : .idle
            return
        }
        switch UpdateDecisions.availability(current: current, release: release) {
        case .upToDate:
            state = userInitiated ? .upToDate(currentVersion) : .idle
        case .availableWithoutDownload(let info):
            let version = Self.versionText(of: info)
            offerReleasePage(version: version, url: info.htmlURL, reason: "Låda \(version) is out, but has no download for this Mac.")
        case .available(let info, let asset):
            let version = Self.versionText(of: info)
            if case .notInstallable(let reason) = installability() {
                offerReleasePage(version: version, url: info.htmlURL, reason: reason)
                return
            }
            await downloadAndVerify(info, asset: asset, version: version)
        }
    }

    private func offerReleasePage(version: String, url: URL, reason: String) {
        // The release JSON is untrusted: only a GitHub link is ever opened.
        let page = ReleaseInfo.isAllowedUpdateURL(url) && url.host?.lowercased() == "github.com" ? url : Self.releasesPageURL
        state = .releasePageOnly(version: version, url: page, reason: reason)
        isPromptPresented = true
    }

    private func downloadAndVerify(_ release: ReleaseInfo, asset: ReleaseInfo.Asset, version: String) async {
        state = .downloading(version: version, progress: 0)
        let zip: URL
        do {
            zip = try await service.download(asset) { [weak self] fraction in
                // Reports can arrive out of order (the last one is delivered directly); never go back.
                guard let self, case .downloading(_, let shown) = self.state else { return }
                let value = min(max(fraction, 0), 1)
                guard value > shown else { return }
                self.state = .downloading(version: version, progress: value)
            }
        } catch {
            let message = Self.message(for: error)
            state = .failed(message)
            onActivity?("Update \(version) Not Downloaded", message, .failure)
            return
        }
        do {
            let app = try await service.extractAndVerify(zip: zip, release: release)
            state = .ready(version: version, notes: Self.plainNotes(release.body), app: app)
            isPromptPresented = true
        } catch {
            let message = Self.message(for: error)
            state = .failed(message)
            onActivity?("Update \(version) Refused", message, .failure)
        }
    }

    // MARK: Install

    /// Asks about running virtual machines (Save / Stop / Cancel), then replaces Låda with the
    /// verified download and opens the new copy. Runs once: while `.installing`, further calls
    /// do nothing. A failure ends in `.failed` (the download is gone, so only a new check offers
    /// the update again) and calls `onInstallAborted`.
    public func installAndRestart() async {
        guard case .ready(let version, let notes, let app) = state else { return }
        guard case .installable(let bundleURL) = installability() else {
            if case .notInstallable(let reason) = installability() { state = .failed(reason) }
            return
        }
        state = .installing(version: version)
        guard await confirmQuit() else {
            state = .ready(version: version, notes: notes, app: app)
            return
        }
        do {
            try await service.install(app, replacing: bundleURL)
        } catch {
            abortInstall(version: version, title: "Not Installed", error: error)
            return
        }
        guard await confirmRelaunch() else {
            let reason = "Låda wasn't restarted because a virtual machine is still running."
            state = .installedNotReopened(version: version, reason: reason)
            isPromptPresented = true
            onInstallAborted?()
            onActivity?("Update \(version) Installed, Not Reopened", reason, .warning)
            return
        }
        onActivity?("Updated to \(version)", "Låda restarts with the new version.", .success)
        do {
            try await service.relaunch(bundleURL)
        } catch {
            abortInstall(version: version, title: "Installed, Not Reopened", error: error)
            state = .installedNotReopened(version: version, reason: Self.message(for: error))
        }
    }

    private func abortInstall(version: String, title: String, error: Error) {
        let message = Self.message(for: error)
        state = .failed(message)
        isPromptPresented = true
        onInstallAborted?()
        onActivity?("Update \(version) \(title)", message, .failure)
    }

    /// Closes the prompt; a ready update is offered again at the next launch.
    public func dismissPrompt() {
        isPromptPresented = false
        switch state {
        case .upToDate, .failed, .installedNotReopened: state = .idle
        default: break
        }
    }

    // MARK: Text

    /// The release body as plain text: Markdown stays literal, control characters are dropped,
    /// and only the first `maxNoteLines` lines are kept.
    static func plainNotes(_ body: String?) -> String {
        guard let body else { return "" }
        let normalized = body.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let scalars = normalized.unicodeScalars.filter { scalar in
            scalar == "\n" || scalar == "\t" || !CharacterSet.controlCharacters.contains(scalar)
        }
        let text = String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "" }
        return text.components(separatedBy: "\n").prefix(maxNoteLines).joined(separator: "\n")
    }

    private static func versionText(of release: ReleaseInfo) -> String {
        release.version?.description ?? release.tagName
    }

    private static func message(for error: Error) -> String {
        if let update = error as? UpdateError, let text = update.errorDescription { return text }
        if let url = error as? URLError {
            switch url.code {
            case .notConnectedToInternet, .networkConnectionLost, .cannotFindHost, .cannotConnectToHost, .timedOut:
                return "GitHub can't be reached. Check your internet connection and try again."
            default:
                break
            }
        }
        return error.localizedDescription
    }
}
