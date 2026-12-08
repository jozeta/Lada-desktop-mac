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
    /// While set, starting, resuming and installing macOS are refused with this text (Låda is
    /// installing an update and would end the VM when it restarts).
    var startBlockedReason: String? { get set }
    /// Re-reads the bundles on disk (keeps the state of VMs that are running).
    func refresh()
    func create(_ config: VMConfig) async throws
    func installMacOS(id: UUID, ipsw: URL, progress: @escaping @MainActor (Double) -> Void) async throws
    /// Downloads the newest macOS this Mac supports. The VM shows `.downloading` with progress
    /// meanwhile; concurrent callers share one download.
    func downloadLatestRestoreImage(for id: UUID) async throws -> URL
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
    /// A VM waiting for its image: the download isn't running, for this reason. Kept across
    /// `refresh()`. Ignored for VMs without a pending image.
    func markWaiting(id: UUID, reason: String)
    /// A VM waiting for its image: the download is running. Kept across `refresh()`. Ignored for
    /// VMs without a pending image.
    func markDownloading(id: UUID, progress: Double)
    /// The image arrived: forgets the pending image (and attaches `installerPath`, when given) so
    /// the VM can be installed or started. The VM is stopped afterwards.
    func clearPendingImage(id: UUID, installerPath: String?) async throws
    /// A waiting VM's image is no longer offered: it waits for `catalogID` instead. Ignored for
    /// VMs without a pending image.
    func replacePendingImage(id: UUID, with catalogID: String) async throws
    func virtualMachine(for id: UUID) -> VZVirtualMachine?
    /// The IPv4 address macOS's NAT gave each running VM, as reported in its DHCP leases (matched
    /// by the VM's MAC address). VMs with no lease are left out; never fails.
    func networkAddresses() async -> [UUID: String]
}

extension VirtualMachineService {
    public func machine(_ id: UUID) -> VMSummary? { machines.first { $0.id == id } }

    public var activeMachines: [VMSummary] { machines.filter { $0.state.isActive } }
}

/// Lets through only progress worth redrawing: a step of at least 0.5 %, any change after 0.25 s,
/// and completion. A 15 GB download reports ~10^5 chunks; this keeps it to a few hundred updates.
public struct ProgressThrottle: Sendable {
    public var minimumStep = 0.005
    public var minimumInterval: TimeInterval = 0.25
    private var lastValue: Double?
    private var lastTime: Date?

    public init() {}

    public mutating func shouldPublish(_ value: Double, at time: Date = Date()) -> Bool {
        let publish: Bool
        if let lastValue, let lastTime {
            publish = value != lastValue
                && (value >= 1 || abs(value - lastValue) >= minimumStep || time.timeIntervalSince(lastTime) >= minimumInterval)
        } else {
            publish = true
        }
        if publish {
            lastValue = value
            lastTime = time
        }
        return publish
    }
}
