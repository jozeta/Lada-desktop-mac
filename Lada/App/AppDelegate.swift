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
        let active = service.activeMachines
        guard !active.isEmpty else { return .terminateNow }

        let choice = Self.askAboutActiveMachines(active, purpose: .quit)
        guard choice != .cancel else { return .terminateCancel }
        Task { NSApp.reply(toApplicationShouldTerminate: await Self.settleActiveMachines(service, choice: choice)) }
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
            await stopAll(service)
            return true
        case .cancel:
            return false
        }
    }

    /// Before an update replaces Låda: asks about running VMs and saves or stops them. False
    /// when the user cancels, so nothing is installed.
    static func prepareActiveMachinesForUpdate(_ service: any VirtualMachineService) async -> Bool {
        let active = service.activeMachines
        guard !active.isEmpty else { return true }
        let choice = askAboutActiveMachines(active, purpose: .update)
        return await settleActiveMachines(service, choice: choice)
    }

    /// Waits (up to `timeout`) while snapshots of running VMs are being taken (state `.saving`),
    /// so quitting saves or stops them afterwards instead of forcing them off mid-snapshot.
    static func waitForSnapshots(_ service: any VirtualMachineService, timeout: Duration = .seconds(120)) async {
        let deadline = ContinuousClock.now + timeout
        while service.activeMachines.contains(where: { $0.state == .saving }) && ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    /// Saves every running or paused VM (USB drives are ejected first, by `saveAndStop`). If one
    /// can't be saved, asks whether to quit anyway.
    static func saveAll(_ service: any VirtualMachineService) async -> Bool {
        await waitForSnapshots(service)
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
        await stopAll(service, grace: .zero)
        return true
    }

    /// Asks each guest to shut down, waits up to `grace`, then forces the rest off.
    static func stopAll(_ service: any VirtualMachineService, grace: Duration = .seconds(15)) async {
        await waitForSnapshots(service)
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
    }

    public func application(_ sender: NSApplication, open urls: [URL]) {
        guard let appState, let first = urls.first else { return }
        _ = appState.handleDroppedDockerfile(url: first)
    }
}
