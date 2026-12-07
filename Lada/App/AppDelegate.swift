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
        guard let service = appState?.virtualMachines else { return .terminateNow }
        let active = service.activeMachines
        guard !active.isEmpty else { return .terminateNow }

        let alert = NSAlert()
        alert.messageText = active.count == 1
            ? "“\(active[0].name)” is still running"
            : "\(active.count) virtual machines are still running"
        let installing = active.contains { $0.state == .installing }
        alert.informativeText = "Virtual machines stop when Låda quits. Save their state to carry on where you left off, or shut them down."
            + (installing ? " A macOS installation in progress is cancelled and has to start again." : "")
        alert.addButton(withTitle: "Save & Quit")
        alert.addButton(withTitle: "Stop & Quit")
        alert.addButton(withTitle: "Cancel")
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            Task { NSApp.reply(toApplicationShouldTerminate: await Self.saveAll(service)) }
            return .terminateLater
        case .alertSecondButtonReturn:
            Task {
                await Self.stopAll(service)
                NSApp.reply(toApplicationShouldTerminate: true)
            }
            return .terminateLater
        default:
            return .terminateCancel
        }
    }

    /// Saves every running or paused VM. If one can't be saved, asks whether to quit anyway.
    static func saveAll(_ service: any VirtualMachineService) async -> Bool {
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
        for vm in service.activeMachines where vm.state == .running || vm.state == .paused {
            try? await service.stop(id: vm.id)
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
