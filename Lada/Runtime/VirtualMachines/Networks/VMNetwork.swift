import Foundation

/// A Låda private VM network: VMs on it reach each other and the Mac, and the internet only with
/// `internetAccess` (vmnet shared mode; host-only without). Needs macOS 26.
public struct VMNetwork: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    /// IPv4 subnet in CIDR form, e.g. 192.168.70.0/24 (the Mac takes the second address).
    public var subnet: String
    public var internetAccess: Bool

    public init(id: UUID = UUID(), name: String, subnet: String, internetAccess: Bool) {
        self.id = id
        self.name = name
        self.subnet = subnet
        self.internetAccess = internetAccess
    }

    /// "Shared (internet)" or "Host-only".
    public var modeName: String { internetAccess ? "Shared (internet)" : "Host-only" }

    /// The Mac's address on a network with internet access (the guests' router); nil for host-only
    /// networks, whose DHCP offers no router.
    public var gateway: String? {
        guard internetAccess, let subnet = VMNetworkStore.vmnetSubnet(subnet) else { return nil }
        return IPv4.string(subnet.gateway)
    }
}

/// `~/Library/Application Support/Lada/VMNetworks.json`: the private VM networks.
public struct VMNetworkStore: Sendable {
    public let url: URL

    public init(url: URL = VMNetworkStore.defaultURL()) {
        self.url = url
    }

    public static func defaultURL() -> URL {
        VMBundle.defaultRoot().deletingLastPathComponent().appendingPathComponent("VMNetworks.json")
    }

    /// The networks on disk; a missing file is no networks, and a damaged one is no networks plus
    /// a problem in plain words (for Activity).
    public func load() -> (networks: [VMNetwork], problem: String?) {
        guard FileManager.default.fileExists(atPath: url.path) else { return ([], nil) }
        do {
            return (try JSONDecoder().decode([VMNetwork].self, from: Data(contentsOf: url)), nil)
        } catch {
            return ([], "The private VM network list (\(url.lastPathComponent)) couldn't be read, so it starts empty: \(error.localizedDescription)")
        }
    }

    public func save(_ networks: [VMNetwork]) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(networks).write(to: url, options: .atomic)
    }

    /// What vmnet's `vmnet_network_configuration_set_ipv4_subnet` takes: the gateway (the
    /// subnet's first host, which is the Mac) and the mask, both in host byte order. vmnet refuses
    /// the network address itself at run time ("can't have the gateway at the subnet address").
    public static func vmnetSubnet(_ cidr: String) -> (gateway: UInt32, mask: UInt32)? {
        guard let range = ValidationUtils.ipv4Range(cidr),
              let prefix = cidr.split(separator: "/").last.flatMap({ UInt32($0.trimmingCharacters(in: .whitespaces)) }),
              prefix <= 30 else { return nil }
        let mask: UInt32 = prefix == 0 ? 0 : ~UInt32(0) << (32 - prefix)
        return (range.lowerBound &+ 1, mask)
    }

    /// Smallest and largest subnets allowed: /29 leaves 5 addresses for VMs after vmnet reserves
    /// the network address, the gateway (the first host, which is the Mac) and the broadcast address.
    public static let prefixLengths = 16...29

    /// What's wrong with a network's name or subnet, in plain words, or nil. `excluding` is the
    /// network being edited; `containerSubnets` are the `container` networks' IPv4 subnets.
    public static func problem(name rawName: String, subnet rawSubnet: String, excluding: UUID?,
                               existing: [VMNetwork], containerSubnets: [String]) -> String? {
        nameProblem(rawName, excluding: excluding, existing: existing)
            ?? subnetProblem(rawSubnet, excluding: excluding, existing: existing, containerSubnets: containerSubnets)
    }

    /// What's wrong with a network's name, or nil.
    public static func nameProblem(_ rawName: String, excluding: UUID?, existing: [VMNetwork]) -> String? {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty { return "Give the network a name." }
        if name.count > 64 { return "Use a name of at most 64 characters." }
        if existing.contains(where: { $0.id != excluding && $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
            return "A VM network called \(name) already exists."
        }
        return nil
    }

    /// What's wrong with a network's subnet, or nil.
    public static func subnetProblem(_ rawSubnet: String, excluding: UUID?, existing: [VMNetwork],
                                     containerSubnets: [String]) -> String? {
        let subnet = rawSubnet.trimmingCharacters(in: .whitespacesAndNewlines)
        let others = existing.filter { $0.id != excluding }
        guard ValidationUtils.isValidIPv4CIDR(subnet), let prefix = Int(subnet.split(separator: "/")[1]) else {
            return "Enter the subnet as an IPv4 range, like 192.168.70.0/24."
        }
        guard prefixLengths.contains(prefix) else {
            return "Use a subnet from /\(prefixLengths.lowerBound) to /\(prefixLengths.upperBound)."
        }
        guard ValidationUtils.isIPv4NetworkAddress(subnet) else {
            return "Start the subnet at its first address, like 192.168.70.0/24."
        }
        guard ValidationUtils.isPrivateIPv4CIDR(subnet) else {
            return "Use a private range: 10.0.0.0/8, 172.16.0.0/12 or 192.168.0.0/16."
        }
        if let clash = others.first(where: { ValidationUtils.ipv4CIDRsOverlap($0.subnet, subnet) }) {
            return "It overlaps the VM network \(clash.name) (\(clash.subnet))."
        }
        if let clash = containerSubnets.first(where: { ValidationUtils.ipv4CIDRsOverlap($0, subnet) }) {
            return "It overlaps a container network (\(clash))."
        }
        return nil
    }
}

/// The add / update / remove rules both network services share, on a plain list.
enum VMNetworkRules {
    static func add(_ network: VMNetwork, to list: [VMNetwork], containerSubnets: [String]) throws -> [VMNetwork] {
        var network = network
        network.name = network.name.trimmingCharacters(in: .whitespacesAndNewlines)
        network.subnet = network.subnet.trimmingCharacters(in: .whitespacesAndNewlines)
        if let problem = VMNetworkStore.problem(name: network.name, subnet: network.subnet, excluding: network.id,
                                                existing: list, containerSubnets: containerSubnets) {
            throw VMErrors.failure(problem, remedy: "Change the network's settings.")
        }
        return list.filter { $0.id != network.id } + [network]
    }

    static func update(_ network: VMNetwork, in list: [VMNetwork], active: Set<UUID>, containerSubnets: [String]) throws -> [VMNetwork] {
        guard let index = list.firstIndex(where: { $0.id == network.id }) else {
            throw VMErrors.failure("That VM network no longer exists.")
        }
        let old = list[index]
        if active.contains(network.id), old.subnet != network.subnet.trimmingCharacters(in: .whitespacesAndNewlines)
            || old.internetAccess != network.internetAccess {
            throw VMErrors.failure("\(old.name) is in use by a running virtual machine.",
                                   remedy: "Stop the virtual machines on it, then change its subnet or internet access.")
        }
        var updated = try add(network, to: list.filter { $0.id != network.id }, containerSubnets: containerSubnets)
        // Keep the order the user made them in.
        if let new = updated.popLast() {
            updated.insert(new, at: min(index, updated.count))
        }
        return updated
    }

    static func remove(id: UUID, from list: [VMNetwork], active: Set<UUID>, usedBy: [String]) throws -> [VMNetwork] {
        guard let network = list.first(where: { $0.id == id }) else { return list }
        if active.contains(id) {
            throw VMErrors.failure("\(network.name) is in use by a running virtual machine.", remedy: "Stop it first.")
        }
        if !usedBy.isEmpty {
            let names = usedBy.sorted().map { "“\($0)”" }.joined(separator: ", ")
            throw VMErrors.failure("\(network.name) is still used by \(names).",
                                   remedy: "Move those virtual machines to another network first.")
        }
        return list.filter { $0.id != id }
    }
}
