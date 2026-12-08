import Foundation

/// A private VM network a running VM holds. Live: wraps the `vmnet_network_ref` (macOS 26) that
/// `VZVmnetNetworkDeviceAttachment` is made from; mock: no network (`pointer` is nil).
public final class VMNetworkLease: @unchecked Sendable {
    public let networkID: UUID
    /// The `vmnet_network_ref`, owned by the network service (released when its last VM stops).
    let pointer: OpaquePointer?

    init(networkID: UUID, pointer: OpaquePointer?) {
        self.networkID = networkID
        self.pointer = pointer
    }
}

/// Låda's private VM networks: the list in `VMNetworks.json` (CRUD with plain-words validation)
/// and, live, the vmnet networks behind them. A vmnet network is created in-process when the
/// first VM on it starts and released when the last one stops.
@MainActor
public protocol VMNetworkService: AnyObject {
    var networks: [VMNetwork] { get }
    /// macOS 26 or later (and an SDK that has vmnet's network API): private networks can be used.
    var supportsPrivateNetworks: Bool { get }
    /// Why private networks are unavailable here, in one line; nil when they are.
    var unsupportedReason: String? { get }
    /// Networks a running VM holds right now (their subnet and mode can't change, and they can't be removed).
    var activeNetworkIDs: Set<UUID> { get }
    /// Why the stored list couldn't be read at launch, for Activity.
    var loadProblem: String? { get }

    /// What's wrong with these settings, or nil (`excluding`: the network being edited).
    func problem(name: String, subnet: String, excluding: UUID?, containerSubnets: [String]) -> String?
    @discardableResult
    func add(name: String, subnet: String, internetAccess: Bool, containerSubnets: [String]) throws -> VMNetwork
    func update(_ network: VMNetwork, containerSubnets: [String]) throws
    /// Refused while a running VM holds it or `usedBy` (names of VMs set to use it) isn't empty.
    func remove(id: UUID, usedBy: [String]) throws

    /// The network for a VM that is starting; creates the vmnet network for the first one.
    func acquire(networkID: UUID, for vm: UUID) throws -> VMNetworkLease
    /// The VM stopped: the vmnet network goes when no VM holds it any more. Ignores unknown VMs.
    func release(vm: UUID)
}

extension VMNetworkService {
    public func network(_ id: UUID) -> VMNetwork? { networks.first { $0.id == id } }

    public func problem(name: String, subnet: String, excluding: UUID?, containerSubnets: [String]) -> String? {
        VMNetworkStore.problem(name: name, subnet: subnet, excluding: excluding, existing: networks, containerSubnets: containerSubnets)
    }

    /// The one-line reason private networks are hidden before macOS 26.
    public static var unsupportedText: String { "Private VM networks need macOS 26 or later." }
}
