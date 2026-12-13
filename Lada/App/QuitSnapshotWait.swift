import AppKit
import SwiftUI

/// What to do when snapshots of running VMs are still being taken after Quit has waited a while.
public enum SnapshotWaitDecision: Equatable, Sendable {
    case keepWaiting
    /// Force the VMs off: their snapshots are lost.
    case stopAnyway
    case cancelQuit

    static func list(_ names: [String]) -> String {
        let quoted = names.map { "“\($0)”" }
        guard quoted.count > 1 else { return quoted.first ?? "" }
        return quoted.dropLast().joined(separator: ", ") + " and " + (quoted.last ?? "")
    }

    /// The progress window's line.
    static func progressText(_ names: [String]) -> String {
        "Waiting for the snapshot\(names.count == 1 ? "" : "s") of \(list(names)) to finish…"
    }

    /// The question asked when the wait runs out.
    static func timeoutQuestion(_ names: [String]) -> (message: String, detail: String) {
        let one = names.count == 1
        return ("The snapshot\(one ? "" : "s") of \(list(names)) \(one ? "is" : "are") still being taken",
                "Keep waiting, or stop \(one ? "the virtual machine" : "them") anyway: the snapshot\(one ? " is" : "s are") then lost. "
                + "Cancel keeps Låda open.")
    }
}

/// Shows Quit's wait for snapshots and asks what to do when it runs out (a fake in tests).
@MainActor
public protocol SnapshotWaitPresenter: AnyObject {
    func showProgress(_ names: [String])
    func hideProgress()
    /// The user clicked Cancel in the progress window.
    var cancelRequested: Bool { get }
    func askAfterTimeout(_ names: [String]) async -> SnapshotWaitDecision
}

/// Whether a quit (or an update) is settling the running VMs right now.
@MainActor
final class QuitInFlight {
    private(set) var active = false

    /// False when one is already in flight.
    func begin() -> Bool {
        guard !active else { return false }
        active = true
        return true
    }

    func end() { active = false }
}

/// A small window with a spinner and Cancel, and an alert when the wait runs out.
@MainActor
final class SnapshotWaitPanel: SnapshotWaitPresenter {
    private var panel: NSPanel?
    private(set) var cancelRequested = false
    private static weak var shown: SnapshotWaitPanel?

    /// A second Quit while waiting: show the waiting window again.
    static func bringForward() {
        guard let panel = shown?.panel else { return }
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
    }

    func showProgress(_ names: [String]) {
        let view = SnapshotWaitView(text: SnapshotWaitDecision.progressText(names)) { [weak self] in
            self?.cancelRequested = true
        }
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 380, height: 120), styleMask: [.titled],
                            backing: .buffered, defer: false)
        panel.title = "Waiting for Snapshots"
        panel.contentView = NSHostingView(rootView: view)
        panel.level = .modalPanel
        panel.isReleasedWhenClosed = false
        panel.center()
        panel.makeKeyAndOrderFront(nil)
        self.panel = panel
        Self.shown = self
    }

    func hideProgress() {
        panel?.orderOut(nil)
        panel = nil
    }

    func askAfterTimeout(_ names: [String]) async -> SnapshotWaitDecision {
        let question = SnapshotWaitDecision.timeoutQuestion(names)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = question.message
        alert.informativeText = question.detail
        alert.addButton(withTitle: "Keep Waiting")
        alert.addButton(withTitle: "Stop Anyway")
        alert.addButton(withTitle: "Cancel")
        switch alert.runModal() {
        case .alertFirstButtonReturn: return .keepWaiting
        case .alertSecondButtonReturn: return .stopAnyway
        default: return .cancelQuit
        }
    }
}

private struct SnapshotWaitView: View {
    let text: String
    let cancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text(text).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Cancel", action: cancel)
                    .keyboardShortcut(.cancelAction)
                    .help("Keep Låda open; the snapshot goes on")
                    .accessibilityIdentifier(AccessibilityID.quitSnapshotWaitCancel)
            }
        }
        .padding(20)
        .frame(width: 380)
        .nordicPageBackground()
    }
}
