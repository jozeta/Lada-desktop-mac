import Foundation
import Observation
// `compiler(>=6.2)` stands for "built with the macOS 26 SDK" (Xcode 26 ships Swift 6.2). A
// Swift 6.2 toolchain on an older SDK wouldn't compile this; Låda builds with Xcode 16 or 26+.
#if compiler(>=6.2)
import vmnet
#endif

/// Private VM networks on vmnet (macOS 26): the list lives in `VMNetworks.json`; a network's
/// `vmnet_network_ref` is created in Låda's process (`vmnet_network_create`, shared mode with
/// internet access, host mode without, on the stored IPv4 subnet) when its first VM starts, and
/// released when its last VM stops. Only VMs in this process can use it (Apple's rule for
/// `VZVmnetNetworkDeviceAttachment`).
@MainActor
@Observable
public final class LiveVMNetworkService: VMNetworkService {
    public private(set) var networks: [VMNetwork]
    public private(set) var activeNetworkIDs: Set<UUID> = []
    @ObservationIgnored public let loadProblem: String?
    @ObservationIgnored private let store: VMNetworkStore
    /// VM → network it holds.
    @ObservationIgnored private var leases: [UUID: UUID] = [:]
    /// Network → its live vmnet network.
    @ObservationIgnored private var handles: [UUID: OpaquePointer] = [:]

    public init(store: VMNetworkStore = VMNetworkStore()) {
        self.store = store
        let loaded = store.load()
        networks = loaded.networks
        loadProblem = loaded.problem
    }

    public var supportsPrivateNetworks: Bool { Self.hostSupportsPrivateNetworks }
    public var unsupportedReason: String? { supportsPrivateNetworks ? nil : Self.unsupportedText }

    /// The running macOS and the SDK Låda was built with both have vmnet's network API.
    public nonisolated static var hostSupportsPrivateNetworks: Bool {
        #if compiler(>=6.2)
        if #available(macOS 26, *) { return true }
        #endif
        return false
    }

    // MARK: List

    @discardableResult
    public func add(name: String, subnet: String, internetAccess: Bool, containerSubnets: [String]) throws -> VMNetwork {
        let network = VMNetwork(name: name, subnet: subnet, internetAccess: internetAccess)
        try commit(VMNetworkRules.add(network, to: networks, containerSubnets: containerSubnets))
        return networks.last ?? network
    }

    public func update(_ network: VMNetwork, containerSubnets: [String]) throws {
        try commit(VMNetworkRules.update(network, in: networks, active: activeNetworkIDs, containerSubnets: containerSubnets))
    }

    public func remove(id: UUID, usedBy: [String]) throws {
        try commit(VMNetworkRules.remove(id: id, from: networks, active: activeNetworkIDs, usedBy: usedBy))
    }

    /// Saved first, so the list on screen never shows a change that isn't on disk.
    private func commit(_ list: [VMNetwork]) throws {
        do {
            try store.save(list)
        } catch {
            throw VMErrors.failure("Couldn't save the VM network list: \(error.localizedDescription)")
        }
        networks = list
    }

    // MARK: vmnet

    public func acquire(networkID: UUID, for vm: UUID) throws -> VMNetworkLease {
        guard let network = network(networkID) else {
            throw VMErrors.failure("The virtual machine's private network no longer exists.", remedy: "Choose another network in its settings.")
        }
        let handle: OpaquePointer
        if let existing = handles[networkID] {
            handle = existing
        } else {
            handle = try Self.createVmnetNetwork(network)
            handles[networkID] = handle
        }
        leases[vm] = networkID
        activeNetworkIDs = Set(leases.values)
        return VMNetworkLease(networkID: networkID, pointer: handle)
    }

    public func release(vm: UUID) {
        guard let networkID = leases.removeValue(forKey: vm) else { return }
        activeNetworkIDs = Set(leases.values)
        if !activeNetworkIDs.contains(networkID), let handle = handles.removeValue(forKey: networkID) {
            Self.releaseObject(handle)
        }
    }

    /// `CFRelease` for a vmnet object (`vmnet_network_ref` / `vmnet_network_configuration_ref`).
    private static func releaseObject(_ pointer: OpaquePointer) {
        // The ref is an opaque pointer in Swift, so it isn't released automatically; a retained CF
        // object's `release()` is CFRelease.
        Unmanaged<CFTypeRef>.fromOpaque(UnsafeRawPointer(pointer)).release()
    }

    private static func createVmnetNetwork(_ network: VMNetwork) throws -> OpaquePointer {
        #if compiler(>=6.2)
        if #available(macOS 26, *) {
            guard let subnet = VMNetworkStore.vmnetSubnet(network.subnet) else {
                throw VMErrors.failure("\(network.name) has an invalid subnet (\(network.subnet)).", remedy: "Fix it in the VM network settings.")
            }
            var status: vmnet_return_t = .VMNET_SUCCESS
            guard let configuration = vmnet_network_configuration_create(network.internetAccess ? .VMNET_SHARED_MODE : .VMNET_HOST_MODE, &status) else {
                throw failure(network, status)
            }
            defer { releaseObject(configuration) }
            // The gateway address, not the network address: with x.x.x.0 the VM starts and its
            // network device is disconnected a moment later ("Internal Network Error").
            var subnetAddress = in_addr(s_addr: subnet.gateway.bigEndian)
            var subnetMask = in_addr(s_addr: subnet.mask.bigEndian)
            status = vmnet_network_configuration_set_ipv4_subnet(configuration, &subnetAddress, &subnetMask)
            guard status == .VMNET_SUCCESS else { throw failure(network, status) }
            guard let created = vmnet_network_create(configuration, &status) else { throw failure(network, status) }
            return created
        }
        #endif
        throw VMErrors.failure(unsupportedText, remedy: "Use NAT, or update macOS.")
    }

    #if compiler(>=6.2)
    @available(macOS 26, *)
    private static func failure(_ network: VMNetwork, _ status: vmnet_return_t) -> LadaError {
        let reason: String
        switch status {
        case .VMNET_NOT_AUTHORIZED, .VMNET_INVALID_ACCESS: reason = "macOS didn't allow Låda to create it"
        case .VMNET_INVALID_ARGUMENT: reason = "macOS refused its settings (subnet \(network.subnet))"
        case .VMNET_SHARING_SERVICE_BUSY: reason = "macOS's network sharing service is busy"
        default: reason = "vmnet error \(status.rawValue)"
        }
        return VMErrors.failure("Couldn't create the private network \(network.name): \(reason).",
                                remedy: "Try another subnet, or use NAT for this virtual machine.")
    }
    #endif
}
