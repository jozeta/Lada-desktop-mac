import CoreGraphics
import Foundation

/// What the Network Map shows: one zone per network (plus Låda's VM NAT), the containers,
/// container machines and virtual machines on them, and the address each one has on each
/// network. Only reported values: an address the runtime (or macOS's DHCP leases) didn't report
/// stays nil. Pure, so it is unit-tested.
public struct NetworkMapModel: Equatable, Sendable {
    public enum ZoneKind: Equatable, Sendable {
        /// A `container network` (the built-in `default` included).
        case containerNetwork
        /// The NAT macOS gives Låda's virtual machines.
        case vmNAT
        /// A Låda private VM network (vmnet).
        case vmPrivate
        /// A network a workload names that the runtime doesn't list (deleted), or workloads with
        /// no network reported at all.
        case unknown
    }

    public struct Zone: Identifiable, Equatable, Sendable {
        public let id: String
        public let name: String
        public let subnet: String?
        public let ipv6Subnet: String?
        public let gateway: String?
        /// The network's mode as reported (`nat`, `hostOnly`…); nil when there is no network.
        public let mode: String?
        public let kind: ZoneKind
        /// Reaches the Mac and the internet (not an internal / host-only network).
        public let hasUplink: Bool
    }

    public enum WorkloadKind: String, Equatable, Sendable {
        case container = "Container"
        case containerMachine = "Container Machine"
        case virtualMachine = "Virtual Machine"
    }

    public struct Workload: Identifiable, Equatable, Sendable {
        public let id: String
        public let kind: WorkloadKind
        public let name: String
        public let isActive: Bool
        /// The state in words ("Running", "Stopped"…).
        public let state: String
        public let destination: UniversalSearchResult.Destination?
    }

    public struct Attachment: Equatable, Sendable {
        public let workloadID: String
        public let zoneID: String
        /// The IPv4 address on that network, without the prefix length.
        public let address: String?
    }

    public static let vmNATZoneID = "vm-nat"
    public static let unreportedZoneID = "unreported"

    public static func vmNetworkZoneID(_ id: UUID) -> String { "vmnet:\(id.uuidString)" }

    public var zones: [Zone] = []
    public var workloads: [Workload] = []
    public var attachments: [Attachment] = []

    public func attachments(of workloadID: String) -> [Attachment] { attachments.filter { $0.workloadID == workloadID } }
    public func attachments(in zoneID: String) -> [Attachment] { attachments.filter { $0.zoneID == zoneID } }

    /// Without stopped workloads. Network and VM zones stay; zones for missing networks go when
    /// nothing is left in them.
    public func withoutInactive() -> NetworkMapModel {
        let kept = workloads.filter(\.isActive)
        let ids = Set(kept.map(\.id))
        let links = attachments.filter { ids.contains($0.workloadID) }
        let used = Set(links.map(\.zoneID))
        return NetworkMapModel(zones: zones.filter { $0.kind != .unknown || used.contains($0.id) }, workloads: kept, attachments: links)
    }

    public static func build(
        networks: [NetworkModel],
        containers: [ContainerModel],
        machines: [MachineModel],
        virtualMachines: [VMSummary],
        vmAddresses: [UUID: String],
        vmNetworks: [VMNetwork] = []
    ) -> NetworkMapModel {
        var zones: [String: Zone] = [:]
        var workloads: [Workload] = []
        var attachments: [Attachment] = []
        let known = Dictionary(networks.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
        for net in networks {
            zones["net:\(net.name)"] = Zone(id: "net:\(net.name)", name: net.name, subnet: net.ipv4Subnet.nonEmpty, ipv6Subnet: net.ipv6Subnet?.nonEmpty,
                                           gateway: net.ipv4Gateway.nonEmpty, mode: net.mode.nonEmpty, kind: .containerNetwork, hasUplink: !net.isInternal)
        }

        func zoneID(forNetwork name: String) -> String {
            if known[name] != nil { return "net:\(name)" }
            let id = "unknown:\(name)"
            if zones[id] == nil {
                zones[id] = Zone(id: id, name: name, subnet: nil, ipv6Subnet: nil, gateway: nil, mode: nil, kind: .unknown, hasUplink: false)
            }
            return id
        }
        func unreported() -> String {
            if zones[unreportedZoneID] == nil {
                zones[unreportedZoneID] = Zone(id: unreportedZoneID, name: "No network reported", subnet: nil, ipv6Subnet: nil, gateway: nil,
                                               mode: nil, kind: .unknown, hasUplink: false)
            }
            return unreportedZoneID
        }
        func address(_ text: String?) -> String? {
            guard let ip = text?.split(separator: "/").first.map(String.init)?.trimmingCharacters(in: .whitespaces), !ip.isEmpty else { return nil }
            return ip
        }

        // A machine's own container is the machine: shown once, as the machine.
        let machineContainers = Set(machines.compactMap(\.containerID))
        for c in containers where !machineContainers.contains(c.id) && !c.isRuntimeManaged {
            let wid = "container:\(c.id)"
            workloads.append(Workload(id: wid, kind: .container, name: c.id, isActive: c.state == .running, state: c.state.displayTitle,
                                      destination: .container(c.id)))
            var seen = Set<String>()
            for net in c.networks where seen.insert(net.network).inserted {
                attachments.append(Attachment(workloadID: wid, zoneID: zoneID(forNetwork: net.network), address: address(net.ipv4Address)))
            }
            // Stopped containers report no attachments; their configured networks still say where they belong.
            for name in c.configuration.configuredNetworks where seen.insert(name).inserted {
                attachments.append(Attachment(workloadID: wid, zoneID: zoneID(forNetwork: name), address: nil))
            }
            if seen.isEmpty { attachments.append(Attachment(workloadID: wid, zoneID: unreported(), address: nil)) }
        }

        let subnets = networks.filter { !$0.ipv4Subnet.isEmpty }.sorted { $0.name < $1.name }
        for m in machines {
            let wid = "machine:\(m.id)"
            workloads.append(Workload(id: wid, kind: .containerMachine, name: m.id, isActive: m.status == .running, state: m.status.displayTitle,
                                      destination: .machine(m.id)))
            let ip = address(m.ipAddress)
            let zone = ip.flatMap { ip in subnets.first { IPv4.contains(cidr: $0.ipv4Subnet, address: ip) } }.map { "net:\($0.name)" } ?? unreported()
            attachments.append(Attachment(workloadID: wid, zoneID: zone, address: ip))
        }

        let vmNetworksByID = Dictionary(vmNetworks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        /// The zone a VM's network choice puts it in.
        func vmZoneID(_ vm: VMSummary) -> String {
            switch vm.config?.network ?? .nat {
            case .nat:
                if zones[vmNATZoneID] == nil {
                    zones[vmNATZoneID] = Zone(id: vmNATZoneID, name: "VM NAT (Låda)", subnet: nil, ipv6Subnet: nil, gateway: nil, mode: "NAT",
                                              kind: .vmNAT, hasUplink: true)
                }
                return vmNATZoneID
            case .none:
                return unreported()
            case .privateNetwork(let id):
                guard let net = vmNetworksByID[id] else { return zoneID(forNetwork: "VM network \(id.uuidString.prefix(8))") }
                let zid = vmNetworkZoneID(id)
                if zones[zid] == nil {
                    zones[zid] = Zone(id: zid, name: net.name, subnet: net.subnet, ipv6Subnet: nil, gateway: net.gateway, mode: net.modeName,
                                      kind: .vmPrivate, hasUplink: net.internetAccess)
                }
                return zid
            }
        }
        for vm in virtualMachines {
            let wid = "vm:\(vm.id.uuidString)"
            workloads.append(Workload(id: wid, kind: .virtualMachine, name: vm.name, isActive: vm.state.isActive, state: vm.state.displayName,
                                      destination: .virtualMachine(vm.id)))
            // A stopped VM's last lease is history, not its address.
            var ip = vm.state.isActive ? vmAddresses[vm.id].flatMap { address($0) } : nil
            // Leases are matched by MAC only, so an unexpired lease from the VM's previous network
            // can still be there: keep only an address that fits the network it is on now.
            if let found = ip {
                switch vm.config?.network ?? .nat {
                case .none:
                    ip = nil
                case .nat:
                    if vmNetworks.contains(where: { IPv4.contains(cidr: $0.subnet, address: found) }) { ip = nil }
                case .privateNetwork(let networkID):
                    if let net = vmNetworksByID[networkID], !IPv4.contains(cidr: net.subnet, address: found) { ip = nil }
                }
            }
            attachments.append(Attachment(workloadID: wid, zoneID: vmZoneID(vm), address: ip))
        }

        workloads.sort { ($0.name, $0.id) < ($1.name, $1.id) }
        attachments.sort { ($0.workloadID, $0.zoneID) < ($1.workloadID, $1.zoneID) }
        return NetworkMapModel(zones: zones.values.sorted { $0.id < $1.id }, workloads: workloads, attachments: attachments)
    }
}

private extension String {
    var nonEmpty: String? {
        let trimmed = trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? nil : trimmed
    }
}

// MARK: - Layout

/// Where everything on the Network Map goes, in map coordinates: zones stacked as bands, a wire
/// through each, workloads on one network in rows under their wire, and workloads on several
/// networks in the gap between the zones they join, with one drop line per wire. Deterministic and
/// pure (tested); the view only draws it and adds the user's drags with `offset(zones:chips:)`.
public struct NetworkMapLayout: Equatable, Sendable {
    public struct ZoneBox: Equatable, Sendable {
        public let id: String
        public var frame: CGRect
        public var wireY: CGFloat
        public var wireStartX: CGFloat
        public var wireEndX: CGFloat
        /// The gateway pill at the start of the wire.
        public var pill: CGRect
    }

    public struct ChipBox: Equatable, Sendable {
        public let workloadID: String
        public var frame: CGRect
        /// The zone the chip sits in (moves with it); nil for a workload between zones.
        public let ownerZoneID: String?
    }

    public enum DropStyle: Equatable, Sendable {
        /// Straight down (or up) from the wire to the chip.
        case straight
        /// Down the gap left of the chip, then across into its side (chips in later rows).
        case elbow
    }

    public struct Drop: Equatable, Sendable {
        public let workloadID: String
        public let zoneID: String
        public var wirePoint: CGPoint
        public var anchor: CGPoint
        public let style: DropStyle
        public let address: String?
        /// Where the line crosses the wire of a zone the workload isn't on (drawn with a gap, so
        /// it doesn't read as an attachment).
        public var crossings: [CGPoint] = []

        public var points: [CGPoint] {
            switch style {
            case .straight: return [wirePoint, anchor]
            case .elbow: return [wirePoint, CGPoint(x: wirePoint.x, y: anchor.y), anchor]
            }
        }
    }

    public struct Uplink: Equatable, Sendable {
        public let zoneID: String
        public let laneX: CGFloat
    }

    public var zones: [ZoneBox] = []
    public var chips: [ChipBox] = []
    public var drops: [Drop] = []
    public var uplinks: [Uplink] = []
    public var macBox: CGRect = .zero
    public var size: CGSize = .zero
    /// The zones each workload is on.
    public var joined: [String: Set<String>] = [:]

    // Metrics.
    public static let margin: CGFloat = 20
    public static let chipSize = CGSize(width: 190, height: 42)
    static let columnGap: CGFloat = 28
    static let rowGap: CGFloat = 18
    static let pillSize = CGSize(width: 124, height: 24)
    static let headerHeight: CGFloat = 50      // zone top → wire
    static let dropLength: CGFloat = 30        // wire → first row
    static let zoneBottomPadding: CGFloat = 16
    static let emptyZoneDepth: CGFloat = 34    // wire → bottom of an empty zone
    static let zoneGap: CGFloat = 18
    static let bandDrop: CGFloat = 26          // zone edge → chip between zones
    static let laneSpacing: CGFloat = 12

    public func zone(_ id: String) -> ZoneBox? { zones.first { $0.id == id } }

    /// The dashed line from the Mac box down its lane to a zone's gateway pill.
    public func points(for uplink: Uplink) -> [CGPoint] {
        guard let pill = zone(uplink.zoneID)?.pill else { return [] }
        return [CGPoint(x: uplink.laneX, y: macBox.maxY), CGPoint(x: uplink.laneX, y: pill.midY), CGPoint(x: pill.minX, y: pill.midY)]
    }

    /// Zones top to bottom: `default` first, then each next zone the one sharing the most
    /// workloads with the one before it (ties by kind and name), missing networks after real
    /// ones, Låda private VM networks next and VM NAT last.
    public static func zoneOrder(_ model: NetworkMapModel) -> [String] {
        func rank(_ z: NetworkMapModel.Zone) -> Int {
            switch z.kind {
            case .containerNetwork: return 0
            case .unknown: return z.id == NetworkMapModel.unreportedZoneID ? 2 : 1
            case .vmPrivate: return 3
            case .vmNAT: return 4
            }
        }
        func key(_ z: NetworkMapModel.Zone) -> (Int, String, String) { (rank(z), z.name, z.id) }
        var shared: [String: [String: Int]] = [:]
        for (_, links) in Dictionary(grouping: model.attachments, by: \.workloadID) {
            let ids = Set(links.map(\.zoneID))
            for a in ids { for b in ids where a != b { shared[a, default: [:]][b, default: 0] += 1 } }
        }
        // VM zones go last (private networks by name, then VM NAT); the rest is chained by shared workloads.
        var remaining = model.zones.filter { $0.kind != .vmNAT && $0.kind != .vmPrivate }.sorted { key($0) < key($1) }
        var order: [String] = []
        if let first = remaining.firstIndex(where: { $0.id == "net:default" }) ?? (remaining.isEmpty ? nil : 0) {
            order.append(remaining.remove(at: first).id)
        }
        while !remaining.isEmpty {
            let last = order.last ?? ""
            var best = 0
            for (i, z) in remaining.enumerated() {
                let score = shared[last]?[z.id] ?? 0, bestScore = shared[last]?[remaining[best].id] ?? 0
                if score > bestScore { best = i }
            }
            order.append(remaining.remove(at: best).id)
        }
        order += model.zones.filter { $0.kind == .vmPrivate }.sorted { key($0) < key($1) }.map(\.id)
        order += model.zones.filter { $0.kind == .vmNAT }.map(\.id)
        return order
    }

    public static func layout(_ model: NetworkMapModel, width: CGFloat) -> NetworkMapLayout {
        var result = NetworkMapLayout()
        let order = zoneOrder(model)
        guard !order.isEmpty else { return result }
        let zonesByID = Dictionary(uniqueKeysWithValues: model.zones.map { ($0.id, $0) })
        let index = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($1, $0) })
        let byWorkload = Dictionary(grouping: model.attachments, by: \.workloadID)

        // Workloads on one zone, and on several (spanning zone indices lo...hi).
        var singles: [String: [NetworkMapModel.Workload]] = [:]
        var multis: [(workload: NetworkMapModel.Workload, lo: Int, hi: Int)] = []
        for w in model.workloads {
            let zoneIndices = Set((byWorkload[w.id] ?? []).compactMap { index[$0.zoneID] })
            guard let lo = zoneIndices.min(), let hi = zoneIndices.max() else { continue }
            if lo == hi { singles[order[lo], default: []].append(w) } else { multis.append((w, lo, hi)) }
        }
        multis.sort { ($0.lo, $0.hi, $0.workload.name, $0.workload.id) < ($1.lo, $1.hi, $1.workload.name, $1.workload.id) }

        // Each workload between zones gets a column of its own along everything its lines cross
        // (from the right, so the zone labels on the left stay clear).
        var slot: [String: Int] = [:]
        var placed: [(lo: Int, hi: Int, slot: Int)] = []
        for m in multis {
            let taken = Set(placed.filter { $0.lo <= m.hi && m.lo <= $0.hi }.map(\.slot))
            let s = (0...).first { !taken.contains($0) }!
            slot[m.workload.id] = s
            placed.append((m.lo, m.hi, s))
        }
        let slotsUsed = (slot.values.max() ?? -1) + 1

        let uplinked = order.filter { zonesByID[$0]?.hasUplink == true }
        let zoneX = max(60, 30 + CGFloat(uplinked.count) * laneSpacing + 10)
        let columnStart = zoneX + 12 + pillSize.width + 16
        let pitch = chipSize.width + columnGap
        let rightPad: CGFloat = 20
        let fit = Int(floor((width - margin - rightPad - columnStart + columnGap) / pitch))
        let columns = max(fit, slotsUsed + (slotsUsed > 0 ? 1 : 0), 1)
        let zoneWidth = columnStart - zoneX + CGFloat(columns) * pitch - columnGap + rightPad
        func columnX(_ c: Int) -> CGFloat { columnStart + CGFloat(c) * pitch }
        func slotColumn(_ s: Int) -> Int { columns - 1 - s }

        result.macBox = CGRect(x: margin, y: 16, width: 140, height: 34)
        var y = result.macBox.maxY + 14
        var zoneBoxes: [ZoneBox] = []
        for (i, id) in order.enumerated() {
            let top = y
            let wireY = top + headerHeight
            let pill = CGRect(x: zoneX + 12, y: wireY - pillSize.height / 2, width: pillSize.width, height: pillSize.height)
            // Columns that lines of workloads between zones run through.
            let blocked = Set(multis.filter { $0.lo <= i && i < $0.hi }.map { slotColumn(slot[$0.workload.id]!) })
            let free = (0..<columns).filter { !blocked.contains($0) }
            let members = singles[id] ?? []
            var bottom = wireY + emptyZoneDepth
            for (k, w) in members.enumerated() {
                let row = k / free.count, column = free[k % free.count]
                let frame = CGRect(x: columnX(column), y: wireY + dropLength + CGFloat(row) * (chipSize.height + rowGap),
                                   width: chipSize.width, height: chipSize.height)
                result.chips.append(ChipBox(workloadID: w.id, frame: frame, ownerZoneID: id))
                let address = byWorkload[w.id]?.first?.address
                if row == 0 {
                    result.drops.append(Drop(workloadID: w.id, zoneID: id, wirePoint: CGPoint(x: frame.midX, y: wireY),
                                             anchor: CGPoint(x: frame.midX, y: frame.minY), style: .straight, address: address))
                } else {
                    result.drops.append(Drop(workloadID: w.id, zoneID: id, wirePoint: CGPoint(x: frame.minX - columnGap / 2, y: wireY),
                                             anchor: CGPoint(x: frame.minX, y: frame.midY), style: .elbow, address: address))
                }
                bottom = max(bottom, frame.maxY + zoneBottomPadding)
            }
            let frame = CGRect(x: zoneX, y: top, width: zoneWidth, height: bottom - top)
            zoneBoxes.append(ZoneBox(id: id, frame: frame, wireY: wireY, wireStartX: pill.maxX, wireEndX: frame.maxX - rightPad, pill: pill))
            y = frame.maxY
            // The band below this zone: the workloads whose top zone it is.
            let band = multis.filter { $0.lo == i }
            if band.isEmpty {
                y += zoneGap
            } else {
                for m in band {
                    let frame = CGRect(x: columnX(slotColumn(slot[m.workload.id]!)), y: y + bandDrop, width: chipSize.width, height: chipSize.height)
                    result.chips.append(ChipBox(workloadID: m.workload.id, frame: frame, ownerZoneID: nil))
                }
                y += bandDrop * 2 + chipSize.height
            }
        }
        result.zones = zoneBoxes

        // Lines of the workloads between zones: up into their top zone, down into the others.
        for m in multis {
            guard let frame = result.chips.first(where: { $0.workloadID == m.workload.id })?.frame else { continue }
            for link in byWorkload[m.workload.id] ?? [] {
                guard let zi = index[link.zoneID] else { continue }
                let wireY = zoneBoxes[zi].wireY
                let anchor = CGPoint(x: frame.midX, y: zi == m.lo ? frame.minY : frame.maxY)
                result.drops.append(Drop(workloadID: m.workload.id, zoneID: link.zoneID, wirePoint: CGPoint(x: frame.midX, y: wireY),
                                         anchor: anchor, style: .straight, address: link.address))
            }
        }
        result.drops.sort { ($0.workloadID, $0.zoneID) < ($1.workloadID, $1.zoneID) }
        result.joined = byWorkload.mapValues { Set($0.map(\.zoneID)) }
        result.markCrossings()

        // Lanes nest: the top zone's uplink is innermost, so the dashed lines never cross.
        result.uplinks = uplinked.enumerated().map { k, id in
            Uplink(zoneID: id, laneX: 30 + CGFloat(uplinked.count - 1 - k) * laneSpacing)
        }
        result.size = CGSize(width: zoneX + zoneWidth + margin, height: (zoneBoxes.last?.frame.maxY ?? 0) + margin)
        return result
    }

    /// The layout with zones and chips moved by the user (map units). A zone takes its own chips
    /// and the ends of every line on its wire with it.
    /// Where a dragged chip was put: inside its zone (relative to the zone's top-left corner, so
    /// it moves with the zone), or on the map for a chip between zones.
    public struct ChipPin: Codable, Equatable, Sendable {
        public var zoneID: String?
        public var x: Double
        public var y: Double

        public init(zoneID: String?, x: Double, y: Double) {
            self.zoneID = zoneID
            self.x = x
            self.y = y
        }
    }

    /// The pin for putting a chip's top-left corner at `origin` (map coordinates) in this layout.
    public func chipPin(for workloadID: String, at origin: CGPoint) -> ChipPin {
        let owner = chips.first { $0.workloadID == workloadID }?.ownerZoneID
        guard let owner, let zone = zones.first(where: { $0.id == owner }) else {
            return ChipPin(zoneID: nil, x: origin.x, y: origin.y)
        }
        return ChipPin(zoneID: owner, x: origin.x - zone.frame.minX, y: origin.y - zone.frame.minY)
    }

    /// The layout with dragged zones and chips where they were put. Zones are pinned by their
    /// top-left corner on the map; chips as `ChipPin`s. Pins don't depend on the automatic places,
    /// so they hold when workloads or networks come and go. A chip pin made in another zone than
    /// the chip's zone now is ignored.
    public func pinned(zones zonePins: [String: CGPoint], chips chipPins: [String: ChipPin]) -> NetworkMapLayout {
        guard !zonePins.isEmpty || !chipPins.isEmpty else { return self }
        var zoneOffsets: [String: CGSize] = [:]
        var zoneOrigins: [String: CGPoint] = [:]
        for z in zones {
            let origin = zonePins[z.id] ?? z.frame.origin
            zoneOrigins[z.id] = origin
            if zonePins[z.id] != nil { zoneOffsets[z.id] = CGSize(width: origin.x - z.frame.minX, height: origin.y - z.frame.minY) }
        }
        var chipOffsets: [String: CGSize] = [:]
        for c in chips {
            guard let pin = chipPins[c.workloadID], pin.zoneID == c.ownerZoneID else { continue }
            let target: CGPoint
            if let owner = c.ownerZoneID {
                guard let base = zoneOrigins[owner] else { continue }
                target = CGPoint(x: base.x + pin.x, y: base.y + pin.y)
            } else {
                target = CGPoint(x: pin.x, y: pin.y)
            }
            let shift = c.ownerZoneID.flatMap { zoneOffsets[$0] } ?? .zero
            chipOffsets[c.workloadID] = CGSize(width: target.x - c.frame.minX - shift.width, height: target.y - c.frame.minY - shift.height)
        }
        return offset(zones: zoneOffsets, chips: chipOffsets)
    }

    public func offset(zones zoneOffsets: [String: CGSize], chips chipOffsets: [String: CGSize]) -> NetworkMapLayout {
        guard !zoneOffsets.isEmpty || !chipOffsets.isEmpty else { return self }
        var copy = self
        copy.zones = zones.map { z in
            guard let d = zoneOffsets[z.id] else { return z }
            var z = z
            z.frame = z.frame.offsetBy(dx: d.width, dy: d.height)
            z.pill = z.pill.offsetBy(dx: d.width, dy: d.height)
            z.wireY += d.height; z.wireStartX += d.width; z.wireEndX += d.width
            return z
        }
        var chipShift: [String: CGSize] = [:]
        copy.chips = chips.map { c in
            let zone = c.ownerZoneID.flatMap { zoneOffsets[$0] } ?? .zero
            let own = chipOffsets[c.workloadID] ?? .zero
            let d = CGSize(width: zone.width + own.width, height: zone.height + own.height)
            chipShift[c.workloadID] = d
            var c = c
            c.frame = c.frame.offsetBy(dx: d.width, dy: d.height)
            return c
        }
        let movedZones = Dictionary(uniqueKeysWithValues: copy.zones.map { ($0.id, $0) })
        copy.drops = drops.map { drop in
            var drop = drop
            let d = chipShift[drop.workloadID] ?? .zero
            drop.anchor = CGPoint(x: drop.anchor.x + d.width, y: drop.anchor.y + d.height)
            guard let zone = movedZones[drop.zoneID] else { return drop }
            let x = drop.style == .straight ? drop.anchor.x : drop.wirePoint.x + d.width
            drop.wirePoint = CGPoint(x: min(max(x, zone.wireStartX), zone.wireEndX), y: zone.wireY)
            return drop
        }
        copy.markCrossings()
        return copy
    }

    /// Finds, for every drop line, the wires of other zones its vertical run passes through.
    mutating func markCrossings() {
        for i in drops.indices {
            let drop = drops[i]
            let joinedZones = joined[drop.workloadID] ?? []
            let top = min(drop.wirePoint.y, drop.anchor.y), bottom = max(drop.wirePoint.y, drop.anchor.y)
            let x = drop.wirePoint.x
            drops[i].crossings = zones
                .filter { !joinedZones.contains($0.id) && $0.wireY > top && $0.wireY < bottom && $0.wireStartX <= x && x <= $0.wireEndX }
                .map { CGPoint(x: x, y: $0.wireY) }
                .sorted { $0.y < $1.y }
        }
    }
}
