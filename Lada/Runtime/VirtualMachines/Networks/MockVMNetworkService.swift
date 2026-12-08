import Foundation
import Observation

/// In-memory private VM networks for tests, snapshots and the Mock Sandbox: the same rules as the
/// live service, no file and no vmnet.
@MainActor
@Observable
public final class MockVMNetworkService: VMNetworkService {
    public private(set) var networks: [VMNetwork]
    public private(set) var activeNetworkIDs: Set<UUID> = []
    public var supportsPrivateNetworks: Bool
    public var unsupportedReason: String? { supportsPrivateNetworks ? nil : Self.unsupportedText }
    public let loadProblem: String? = nil
    @ObservationIgnored private var leases: [UUID: UUID] = [:]

    public init(networks: [VMNetwork] = [], supportsPrivateNetworks: Bool = true) {
        self.networks = networks
        self.supportsPrivateNetworks = supportsPrivateNetworks
    }

    @discardableResult
    public func add(name: String, subnet: String, internetAccess: Bool, containerSubnets: [String]) throws -> VMNetwork {
        let network = VMNetwork(name: name, subnet: subnet, internetAccess: internetAccess)
        networks = try VMNetworkRules.add(network, to: networks, containerSubnets: containerSubnets)
        return networks.last ?? network
    }

    public func update(_ network: VMNetwork, containerSubnets: [String]) throws {
        networks = try VMNetworkRules.update(network, in: networks, active: activeNetworkIDs, containerSubnets: containerSubnets)
    }

    public func remove(id: UUID, usedBy: [String]) throws {
        networks = try VMNetworkRules.remove(id: id, from: networks, active: activeNetworkIDs, usedBy: usedBy)
    }

    public func acquire(networkID: UUID, for vm: UUID) throws -> VMNetworkLease {
        guard network(networkID) != nil else {
            throw VMErrors.failure("The virtual machine's private network no longer exists.", remedy: "Choose another network in its settings.")
        }
        leases[vm] = networkID
        activeNetworkIDs = Set(leases.values)
        return VMNetworkLease(networkID: networkID, pointer: nil)
    }

    public func release(vm: UUID) {
        guard leases.removeValue(forKey: vm) != nil else { return }
        activeNetworkIDs = Set(leases.values)
    }
}
