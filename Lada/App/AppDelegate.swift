import AppKit
import Foundation

@MainActor
public final class AppDelegate: NSObject, NSApplicationDelegate {
    public weak var appState: AppState?

    public func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    public func applicationDidBecomeActive(_ notification: Notification) {
        guard let appState else { return }
        Task {
            await appState.refreshAll()
        }
    }

    public func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    /// Virtual machines run in Låda's process, so quitting ends them: ask first.
    public func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let appState, !appState.virtualMachinesSettledForQuit else { return .terminateNow }
        let service = appState.virtualMachines
        return Self.terminateReply(service, inFlight: Self.quitInFlight,
                                   ask: { Self.askAboutActiveMachines($0, purpose: .quit) },
                                   settle: { await Self.settleActiveMachines(service, choice: $0) },
                                   reply: { NSApp.reply(toApplicationShouldTerminate: $0) })
    }

    /// The one quit or update settling the VMs.
    static let quitInFlight = QuitInFlight()

    /// Asks about running VMs and settles them as chosen, replying once. A second Quit while the
    /// first still waits (for a snapshot, say) is refused and brings the waiting window forward, so
    /// there is never a second question or a second reply.
    static func terminateReply(_ service: any VirtualMachineService, inFlight: QuitInFlight,
                               ask: ([VMSummary]) -> ActiveMachinesChoice,
                               settle: @escaping @MainActor (ActiveMachinesChoice) async -> Bool,
                               reply: @escaping @MainActor (Bool) -> Void) -> NSApplication.TerminateReply {
        guard !inFlight.active else {
            SnapshotWaitPanel.bringForward()
            return .terminateCancel
        }
        let active = service.activeMachines
        guard !active.isEmpty else { return .terminateNow }
        _ = inFlight.begin()
        let choice = ask(active)
        guard choice != .cancel else {
            inFlight.end()
            return .terminateCancel
        }
        Task {
            let quit = await settle(choice)
            inFlight.end()
            reply(quit)
        }
        return .terminateLater
    }

    /// Why Låda is about to end its virtual machines.
    enum ActiveMachinesPurpose {
        case quit
        case update

        var verb: String { self == .quit ? "Quit" : "Restart" }
    }

    enum ActiveMachinesChoice {
        case save
        case stop
        case cancel
    }

    /// The Save / Stop / Cancel question for running virtual machines, shared by Quit and by
    /// Install and Restart.
    static func askAboutActiveMachines(_ active: [VMSummary], purpose: ActiveMachinesPurpose) -> ActiveMachinesChoice {
        let alert = NSAlert()
        alert.messageText = active.count == 1
            ? "“\(active[0].name)” is still running"
            : "\(active.count) virtual machines are still running"
        let installing = active.contains { $0.state == .installing }
        let when = purpose == .quit ? "Låda quits" : "Låda restarts to install the update"
        alert.informativeText = "Virtual machines stop when \(when). Save their state to carry on where you left off, or shut them down."
            + (installing ? " A macOS installation in progress is cancelled and has to start again." : "")
            + (VMUSBRules.quitWarning(active).map { "\n\n" + $0 } ?? "")
            + (VMUSBRules.pausedQuitWarning(active, verb: purpose.verb).map { "\n\n" + $0 } ?? "")
        alert.addButton(withTitle: "Save & \(purpose.verb)")
        alert.addButton(withTitle: "Stop & \(purpose.verb)")
        alert.addButton(withTitle: "Cancel")
        switch alert.runModal() {
        case .alertFirstButtonReturn: return .save
        case .alertSecondButtonReturn: return .stop
        default: return .cancel
        }
    }

    /// Saves or stops every active VM as chosen; false when Låda should not go on.
    static func settleActiveMachines(_ service: any VirtualMachineService, choice: ActiveMachinesChoice) async -> Bool {
        switch choice {
        case .save:
            return await saveAll(service)
        case .stop:
            return await stopAll(service)
        case .cancel:
            return false
        }
    }

    /// Before an update replaces Låda: asks about running VMs and saves or stops them. False
    /// when the user cancels, so nothing is installed.
    static func prepareActiveMachinesForUpdate(_ service: any VirtualMachineService,
                                               inFlight: QuitInFlight = quitInFlight) async -> Bool {
        let active = service.activeMachines
        guard !active.isEmpty else { return true }
        // A quit is already settling the VMs.
        guard inFlight.begin() else {
            SnapshotWaitPanel.bringForward()
            return false
        }
        defer { inFlight.end() }
        let choice = askAboutActiveMachines(active, purpose: .update)
        return await settleActiveMachines(service, choice: choice)
    }

    /// While snapshots of running VMs are being taken (state `.saving`), shows a progress window
    /// with Cancel, so quitting saves or stops them afterwards instead of forcing them off
    /// mid-snapshot. When `timeout` runs out, asks: keep waiting, stop anyway (the snapshots are
    /// lost) or cancel. False when the quit is cancelled.
    static func waitForSnapshots(_ service: any VirtualMachineService, timeout: Duration = .seconds(120),
                                 presenter: any SnapshotWaitPresenter) async -> Bool {
        func saving() -> [String] { service.activeMachines.filter { $0.state == .saving }.map(\.name) }
        guard !saving().isEmpty else { return true }
        presenter.showProgress(saving())
        defer { presenter.hideProgress() }
        var deadline = ContinuousClock.now + timeout
        while !saving().isEmpty {
            if presenter.cancelRequested { return false }
            if ContinuousClock.now >= deadline {
                switch await presenter.askAfterTimeout(saving()) {
                case .keepWaiting: deadline = ContinuousClock.now + timeout
                case .stopAnyway: return true
                case .cancelQuit: return false
                }
                continue
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return true
    }

    /// Saves every running or paused VM (USB drives are ejected first, by `saveAndStop`). If one
    /// can't be saved, asks whether to quit anyway.
    static func saveAll(_ service: any VirtualMachineService, presenter: (any SnapshotWaitPresenter)? = nil,
                        timeout: Duration = .seconds(120)) async -> Bool {
        guard await waitForSnapshots(service, timeout: timeout, presenter: presenter ?? SnapshotWaitPanel()) else { return false }
        var failures: [String] = []
        // An installation can't be saved or stopped; quitting cancels it.
        for vm in service.activeMachines where vm.state != .installing {
            do {
                if vm.state == .running || vm.state == .paused {
                    try await service.saveAndStop(id: vm.id)
                } else {
                    try await service.forceStop(id: vm.id)
                }
            } catch {
                failures.append("\(vm.name): \(error.localizedDescription)")
            }
        }
        guard !failures.isEmpty else { return true }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Some virtual machines couldn't be saved"
        alert.informativeText = failures.joined(separator: "\n") + "\n\nQuitting now turns them off without saving."
        alert.addButton(withTitle: "Quit Anyway")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return false }
        await stopAll(service, grace: .zero, waitForSnapshots: false)
        return true
    }

    /// Asks each guest to shut down, waits up to `grace`, then forces the rest off.
    @discardableResult
    static func stopAll(_ service: any VirtualMachineService, grace: Duration = .seconds(15),
                        presenter: (any SnapshotWaitPresenter)? = nil, timeout: Duration = .seconds(120),
                        waitForSnapshots wait: Bool = true) async -> Bool {
        if wait {
            guard await waitForSnapshots(service, timeout: timeout, presenter: presenter ?? SnapshotWaitPanel()) else { return false }
        }
        for vm in service.activeMachines where vm.state == .running || vm.state == .paused {
            // A paused VM can't be shut down while starts are blocked (it would resume): force it off.
            if (try? await service.stop(id: vm.id)) == nil, vm.state == .paused {
                try? await service.forceStop(id: vm.id)
            }
        }
        let deadline = ContinuousClock.now + grace
        let stoppable = { service.activeMachines.filter { $0.state != .installing } }
        while !stoppable().isEmpty && ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(250))
        }
        for vm in stoppable() {
            try? await service.forceStop(id: vm.id)
        }
        return true
    }

    public func application(_ sender: NSApplication, open urls: [URL]) {
        guard let appState, let first = urls.first else { return }
        _ = appState.handleDroppedDockerfile(url: first)
    }
}
