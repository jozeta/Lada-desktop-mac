import Foundation

/// Which VMs marked "Start when Låda opens" start at launch, and why the others don't. Pure.
public struct VMLaunchSelection: Equatable, Sendable {
    public struct Skipped: Equatable, Sendable {
        public let id: UUID
        public let name: String
        public let reason: String
    }

    /// In name order.
    public var start: [UUID] = []
    public var skipped: [Skipped] = []

    /// `blockedReason`: the service's `startBlockedReason` (an update is installing): nothing starts.
    /// macOS VMs stop at Apple's limit of two running, counting those already running.
    public static func make(machines: [VMSummary], blockedReason: String?) -> VMLaunchSelection {
        var result = VMLaunchSelection()
        // Running ones are already up; the rest is started or skipped with a reason.
        let wanted = machines.filter { $0.config?.startAtLaunch == true && !$0.state.isActive }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        var macOSRunning = machines.filter { $0.kind == .macOS && $0.state.isActive }.count
        for vm in wanted {
            func skip(_ reason: String) { result.skipped.append(Skipped(id: vm.id, name: vm.name, reason: reason)) }
            if let blockedReason { skip(blockedReason); continue }
            if let damage = vm.damageReason { skip(damage); continue }
            if vm.pendingImageID != nil { skip("It's waiting for its installer image."); continue }
            if vm.needsInstall { skip("macOS isn't installed in it yet."); continue }
            if vm.kind == .macOS {
                guard macOSRunning < VMLimits.runningMacOS else {
                    skip("macOS lets at most two macOS virtual machines run at the same time.")
                    continue
                }
                macOSRunning += 1
            }
            result.start.append(vm.id)
        }
        return result
    }
}
