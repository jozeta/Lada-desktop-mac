import Foundation
@preconcurrency import Virtualization

/// Linux and macOS virtual machines on Apple's Virtualization framework.
///
/// This is the one part of Låda that doesn't go through the `container` CLI: VMs run in-process
/// (`VZVirtualMachine` on the main actor) and stop when Låda quits. Implementations are
/// `@Observable`, so views reading `machines` update when it changes.
@MainActor
public protocol VirtualMachineService: AnyObject {
    var machines: [VMSummary] { get }
    /// Re-reads the bundles on disk (keeps the state of VMs that are running).
    func refresh()
    func create(_ config: VMConfig) async throws
    func installMacOS(id: UUID, ipsw: URL, progress: @escaping @MainActor (Double) -> Void) async throws
    func downloadLatestRestoreImage(progress: @escaping @MainActor (Double) -> Void) async throws -> URL
    func start(id: UUID) async throws
    func pause(id: UUID) async throws
    func resume(id: UUID) async throws
    func saveAndStop(id: UUID) async throws
    /// Asks the guest to shut down.
    func stop(id: UUID) async throws
    func forceStop(id: UUID) async throws
    func duplicate(id: UUID, newName: String) async throws -> UUID
    func delete(id: UUID) async throws
    func detachInstaller(id: UUID) async throws
    func virtualMachine(for id: UUID) -> VZVirtualMachine?
}

extension VirtualMachineService {
    public func machine(_ id: UUID) -> VMSummary? { machines.first { $0.id == id } }

    public var activeMachines: [VMSummary] { machines.filter { $0.state.isActive } }
}
