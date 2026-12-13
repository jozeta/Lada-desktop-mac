import CoreGraphics
import XCTest
@testable import Lada

final class NetworkMapModelTests: XCTestCase {
    // MARK: - Fixtures

    private let defaultNet = NetworkModel(id: "default", ipv4Subnet: "192.168.64.0/24", ipv4Gateway: "192.168.64.1", isBuiltin: true)
    private let backendNet = NetworkModel(id: "backend-net", ipv4Subnet: "192.168.65.0/24", ipv4Gateway: "192.168.65.1", ipv6Subnet: "fd00:1234::/64")
    private let dataNet = NetworkModel(id: "data-net", ipv4Subnet: "192.168.66.0/24", ipv4Gateway: "192.168.66.1")

    private func attach(_ network: String, _ ip: String) -> ContainerNetworkAttachment {
        ContainerNetworkAttachment(network: network, hostname: "h", ipv4Address: ip, ipv4Gateway: "")
    }

    private func container(_ id: String, _ state: ContainerState = .running, _ attachments: [ContainerNetworkAttachment],
                           configured: [String] = []) -> ContainerModel {
        ContainerModel(id: id, imageReference: "alpine:3.22", state: state,
                       configuration: ContainerConfigurationModel(configuredNetworks: configured), networks: attachments)
    }

    private func vm(_ n: Int, _ name: String, _ state: VMState) -> VMSummary {
        let id = UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", n))!
        let config = VMConfig(id: id, name: name, kind: .linux, cpus: 2, memoryMB: 2048, diskGB: 16, shares: [],
                              rosetta: false, clipboard: false, installerPath: nil, displayWidth: 1280, displayHeight: 800)
        return VMSummary(id: id, config: config, bundleURL: URL(fileURLWithPath: "/tmp/\(id).ladavm"), state: state)
    }

    private func sample() -> NetworkMapModel {
        NetworkMapModel.build(
            networks: [backendNet, defaultNet],
            containers: [
                container("nginx-ingress", .running, [attach("default", "192.168.64.2/24"), attach("backend-net", "192.168.65.3/24")]),
                container("postgres-dev", .stopped, [], configured: ["default"]),
                container("api", .running, [attach("backend-net", "192.168.65.4/24")]),
                container("dev-3f9a2c", .running, [attach("default", "192.168.64.10/24")])
            ],
            machines: [MachineModel(id: "dev", status: .running, ipAddress: "192.168.64.10", containerID: "dev-3f9a2c")],
            virtualMachines: [vm(1, "ubuntu-desktop", .running), vm(2, "macos-15", .stopped)],
            vmAddresses: [vm(1, "", .running).id: "192.168.64.23"]
        )
    }

    private func attachments(_ model: NetworkMapModel, _ workload: String) -> [NetworkMapModel.Attachment] {
        model.attachments.filter { $0.workloadID == workload }
    }

    // MARK: - Model

    func testBuildMapsContainersMachinesAndVMsToZones() throws {
        let model = sample()
        XCTAssertEqual(Set(model.zones.map(\.id)), ["net:default", "net:backend-net", NetworkMapModel.vmNATZoneID])
        let backend = try XCTUnwrap(model.zones.first { $0.id == "net:backend-net" })
        XCTAssertEqual(backend.subnet, "192.168.65.0/24")
        XCTAssertEqual(backend.ipv6Subnet, "fd00:1234::/64")
        XCTAssertEqual(backend.gateway, "192.168.65.1")
        XCTAssertEqual(backend.kind, .containerNetwork)
        XCTAssertEqual(backend.hasUplink, true)

        XCTAssertEqual(attachments(model, "container:api"), [.init(workloadID: "container:api", zoneID: "net:backend-net", address: "192.168.65.4")])
        // A stopped container keeps its configured network, without an address (none is reported).
        XCTAssertEqual(attachments(model, "container:postgres-dev"), [.init(workloadID: "container:postgres-dev", zoneID: "net:default", address: nil)])
        // The machine sits in the subnet its address is in.
        XCTAssertEqual(attachments(model, "machine:dev"), [.init(workloadID: "machine:dev", zoneID: "net:default", address: "192.168.64.10")])
        // The machine's own container is the machine, not a second workload.
        XCTAssertNil(model.workloads.first { $0.id == "container:dev-3f9a2c" })

        let machine = model.workloads.first { $0.id == "machine:dev" }
        XCTAssertEqual(machine?.kind, .containerMachine)
        XCTAssertEqual(machine?.destination, .machine("dev"))
        XCTAssertEqual(model.workloads.first { $0.id == "container:api" }?.destination, .container("api"))
        XCTAssertEqual(model.workloads.first { $0.id == "container:postgres-dev" }?.isActive, false)
    }

    func testWorkloadOnTwoNetworksHasTwoAttachments() {
        let model = sample()
        XCTAssertEqual(attachments(model, "container:nginx-ingress").map(\.zoneID).sorted(), ["net:backend-net", "net:default"])
        XCTAssertEqual(attachments(model, "container:nginx-ingress").compactMap(\.address).sorted(), ["192.168.64.2", "192.168.65.3"])
    }

    func testVMsAreInTheVMNATZoneWithAnAddressOnlyWhenReported() {
        let model = sample()
        let vms = model.workloads.filter { $0.kind == .virtualMachine }
        XCTAssertEqual(vms.map(\.name).sorted(), ["macos-15", "ubuntu-desktop"])
        let zone = model.zones.first { $0.id == NetworkMapModel.vmNATZoneID }
        XCTAssertEqual(zone?.kind, .vmNAT)
        XCTAssertNil(zone?.subnet, "the VM NAT subnet isn't reported, so none is shown")
        let ubuntu = vm(1, "", .running).id, mac = vm(2, "", .stopped).id
        XCTAssertEqual(attachments(model, "vm:\(ubuntu.uuidString)").first?.address, "192.168.64.23")
        XCTAssertEqual(attachments(model, "vm:\(ubuntu.uuidString)").first?.zoneID, NetworkMapModel.vmNATZoneID)
        XCTAssertNil(attachments(model, "vm:\(mac.uuidString)").first?.address)
        XCTAssertEqual(model.workloads.first { $0.id == "vm:\(ubuntu.uuidString)" }?.destination, .virtualMachine(ubuntu))
        XCTAssertEqual(model.workloads.first { $0.id == "vm:\(mac.uuidString)" }?.isActive, false)
    }

    func testVMsOnAPrivateNetworkGetThatNetworksZone() throws {
        let lab = VMNetwork(id: UUID(), name: "lab", subnet: "192.168.70.0/24", internetAccess: false)
        var onLab = vm(1, "on-lab", .running)
        onLab.config?.network = .privateNetwork(lab.id)
        var isolated = vm(2, "isolated", .stopped)
        isolated.config?.network = .none
        var orphan = vm(3, "orphan", .stopped)
        orphan.config?.network = .privateNetwork(UUID())
        let model = NetworkMapModel.build(networks: [defaultNet], containers: [], machines: [],
                                          virtualMachines: [onLab, isolated, orphan],
                                          vmAddresses: [onLab.id: "192.168.70.3"], vmNetworks: [lab])
        XCTAssertNil(model.zones.first { $0.id == NetworkMapModel.vmNATZoneID }, "no VM on NAT: no VM NAT zone")
        let zone = try XCTUnwrap(model.zones.first { $0.id == NetworkMapModel.vmNetworkZoneID(lab.id) })
        XCTAssertEqual(zone.kind, .vmPrivate)
        XCTAssertEqual(zone.name, "lab")
        XCTAssertEqual(zone.subnet, "192.168.70.0/24")
        XCTAssertFalse(zone.hasUplink, "no internet access")
        XCTAssertNil(zone.gateway, "host-only: vmnet's DHCP offers no router")
        XCTAssertEqual(attachments(model, "vm:\(onLab.id.uuidString)"),
                       [.init(workloadID: "vm:\(onLab.id.uuidString)", zoneID: zone.id, address: "192.168.70.3")])
        XCTAssertEqual(attachments(model, "vm:\(isolated.id.uuidString)").first?.zoneID, NetworkMapModel.unreportedZoneID)
        let orphanZone = try XCTUnwrap(attachments(model, "vm:\(orphan.id.uuidString)").first?.zoneID)
        XCTAssertEqual(model.zones.first { $0.id == orphanZone }?.kind, .unknown)
        XCTAssertEqual(NetworkMapLayout.zoneOrder(model).first, "net:default")
    }

    func testASharedVMNetworkShowsItsGateway() throws {
        let lab = VMNetwork(id: UUID(), name: "lab", subnet: "192.168.70.0/24", internetAccess: true)
        var onLab = vm(1, "on-lab", .running)
        onLab.config?.network = .privateNetwork(lab.id)
        let model = NetworkMapModel.build(networks: [], containers: [], machines: [], virtualMachines: [onLab],
                                          vmAddresses: [:], vmNetworks: [lab])
        XCTAssertEqual(try XCTUnwrap(model.zones.first { $0.id == NetworkMapModel.vmNetworkZoneID(lab.id) }).gateway, "192.168.70.1")
    }

    func testAnAddressOutsideTheVMNetworksSubnetIsNotShown() {
        let lab = VMNetwork(id: UUID(), name: "lab", subnet: "192.168.70.0/24", internetAccess: true)
        var moved = vm(1, "moved", .running)
        moved.config?.network = .privateNetwork(lab.id)
        // Its old NAT lease hasn't expired yet.
        let model = NetworkMapModel.build(networks: [], containers: [], machines: [], virtualMachines: [moved],
                                          vmAddresses: [moved.id: "192.168.64.23"], vmNetworks: [lab])
        XCTAssertNil(attachments(model, "vm:\(moved.id.uuidString)").first?.address)
    }

    func testNATAndOfflineVMsShowNoLeaseFromAPrivateNetwork() {
        let lab = VMNetwork(id: UUID(), name: "lab", subnet: "192.168.70.0/24", internetAccess: true)
        let movedToNAT = vm(1, "back-on-nat", .running)
        var offline = vm(2, "offline", .running)
        offline.config?.network = .none
        let onNAT = vm(3, "on-nat", .running)
        let model = NetworkMapModel.build(networks: [], containers: [], machines: [], virtualMachines: [movedToNAT, offline, onNAT],
                                          vmAddresses: [movedToNAT.id: "192.168.70.4", offline.id: "192.168.64.9", onNAT.id: "192.168.64.10"],
                                          vmNetworks: [lab])
        XCTAssertNil(attachments(model, "vm:\(movedToNAT.id.uuidString)").first?.address, "an old private-network lease isn't its NAT address")
        XCTAssertNil(attachments(model, "vm:\(offline.id.uuidString)").first?.address, "no network device, no address")
        XCTAssertEqual(attachments(model, "vm:\(onNAT.id.uuidString)").first?.address, "192.168.64.10")
    }

    func testNoVMsMeansNoVMZone() {
        let model = NetworkMapModel.build(networks: [defaultNet], containers: [], machines: [], virtualMachines: [], vmAddresses: [:])
        XCTAssertEqual(model.zones.map(\.id), ["net:default"])
        XCTAssertTrue(model.workloads.isEmpty)
    }

    func testAttachmentToAMissingNetworkGetsAnUnknownZone() {
        let model = NetworkMapModel.build(networks: [defaultNet],
                                          containers: [container("ghost", .running, [attach("gone-net", "10.9.0.2/24")])],
                                          machines: [], virtualMachines: [], vmAddresses: [:])
        let zone = model.zones.first { $0.id == "unknown:gone-net" }
        XCTAssertEqual(zone?.kind, .unknown)
        XCTAssertEqual(zone?.name, "gone-net")
        XCTAssertEqual(zone?.hasUplink, false)
        XCTAssertNil(zone?.subnet)
        XCTAssertEqual(attachments(model, "container:ghost").first?.zoneID, "unknown:gone-net")
        _ = NetworkMapLayout.layout(model, width: 900)
    }

    func testWorkloadsWithoutANetworkGoToTheUnreportedZone() {
        let model = NetworkMapModel.build(networks: [defaultNet],
                                          containers: [container("loner", .stopped, [], configured: [])],
                                          machines: [MachineModel(id: "m", status: .stopped), MachineModel(id: "far", status: .running, ipAddress: "10.1.2.3")],
                                          virtualMachines: [], vmAddresses: [:])
        XCTAssertEqual(Set(model.attachments.map(\.zoneID)), [NetworkMapModel.unreportedZoneID])
        XCTAssertEqual(attachments(model, "machine:far").first?.address, "10.1.2.3")
        XCTAssertEqual(model.zones.first { $0.id == NetworkMapModel.unreportedZoneID }?.kind, .unknown)
    }

    func testInternalNetworkHasNoUplink() {
        let internalNet = NetworkModel(id: "lab", mode: "hostOnly", ipv4Subnet: "192.168.70.0/24", ipv4Gateway: "192.168.70.1")
        let model = NetworkMapModel.build(networks: [internalNet], containers: [], machines: [], virtualMachines: [], vmAddresses: [:])
        XCTAssertEqual(model.zones.first?.hasUplink, false)
        XCTAssertEqual(NetworkMapLayout.layout(model, width: 900).uplinks, [])
    }

    func testWithoutInactiveDropsStoppedWorkloadsButKeepsZones() {
        let model = sample().withoutInactive()
        XCTAssertNil(model.workloads.first { $0.id == "container:postgres-dev" })
        XCTAssertFalse(model.attachments.contains { $0.workloadID == "container:postgres-dev" })
        XCTAssertFalse(model.workloads.contains { !$0.isActive })
        XCTAssertEqual(model.zones.count, 3)
    }

    // MARK: - Layout

    private func chip(_ layout: NetworkMapLayout, _ id: String) -> CGRect? { layout.chips.first { $0.workloadID == id }?.frame }
    private func zone(_ layout: NetworkMapLayout, _ id: String) -> NetworkMapLayout.ZoneBox? { layout.zones.first { $0.id == id } }

    /// No two chips overlap, and no drop line runs through a chip it doesn't belong to.
    private func assertClean(_ layout: NetworkMapLayout, file: StaticString = #filePath, line: UInt = #line) {
        for (i, a) in layout.chips.enumerated() {
            for b in layout.chips.dropFirst(i + 1) {
                XCTAssertFalse(a.frame.intersects(b.frame), "\(a.workloadID) overlaps \(b.workloadID)", file: file, line: line)
            }
        }
        for drop in layout.drops {
            let points = drop.points
            for (p, q) in zip(points, points.dropFirst()) {
                let segment = CGRect(x: min(p.x, q.x), y: min(p.y, q.y), width: max(abs(p.x - q.x), 0.5), height: max(abs(p.y - q.y), 0.5))
                for other in layout.chips where other.workloadID != drop.workloadID {
                    XCTAssertFalse(segment.intersects(other.frame.insetBy(dx: 1, dy: 1)),
                                   "\(drop.workloadID)'s line to \(drop.zoneID) runs through \(other.workloadID)", file: file, line: line)
                }
            }
        }
    }

    func testLayoutPlacesATwoNetworkWorkloadBetweenItsZones() throws {
        let model = sample()
        let layout = NetworkMapLayout.layout(model, width: 900)
        let frame = try XCTUnwrap(chip(layout, "container:nginx-ingress"))
        let a = try XCTUnwrap(zone(layout, "net:default")), b = try XCTUnwrap(zone(layout, "net:backend-net"))
        XCTAssertLessThan(a.frame.minY, b.frame.minY, "default comes first")
        XCTAssertGreaterThanOrEqual(frame.minY, a.frame.maxY)
        XCTAssertLessThanOrEqual(frame.maxY, b.frame.minY)
        let drops = layout.drops.filter { $0.workloadID == "container:nginx-ingress" }
        XCTAssertEqual(drops.count, 2)
        XCTAssertEqual(Set(drops.map(\.wirePoint.y)), [a.wireY, b.wireY])
        XCTAssertEqual(Set(drops.compactMap(\.address)), ["192.168.64.2", "192.168.65.3"])
        assertClean(layout)
    }

    func testSingleNetworkWorkloadsSitInsideTheirZone() throws {
        let layout = NetworkMapLayout.layout(sample(), width: 900)
        for id in ["container:api"] {
            let frame = try XCTUnwrap(chip(layout, id))
            XCTAssertTrue(try XCTUnwrap(zone(layout, "net:backend-net")).frame.contains(frame))
        }
        let vmZone = try XCTUnwrap(zone(layout, NetworkMapModel.vmNATZoneID))
        XCTAssertEqual(layout.zones.last?.id, NetworkMapModel.vmNATZoneID, "VM NAT comes last")
        for chip in layout.chips where chip.workloadID.hasPrefix("vm:") {
            XCTAssertTrue(vmZone.frame.contains(chip.frame))
        }
        assertClean(layout)
    }

    func testThreeNetworksGiveOneDropLinePerWire() throws {
        let model = NetworkMapModel.build(
            networks: [defaultNet, backendNet, dataNet],
            containers: [container("hub", .running, [attach("default", "192.168.64.2/24"), attach("backend-net", "192.168.65.2/24"), attach("data-net", "192.168.66.2/24")]),
                         container("a", .running, [attach("default", "192.168.64.3/24")]),
                         container("b", .running, [attach("backend-net", "192.168.65.3/24")]),
                         container("c", .running, [attach("data-net", "192.168.66.3/24")])],
            machines: [], virtualMachines: [], vmAddresses: [:])
        let layout = NetworkMapLayout.layout(model, width: 900)
        let drops = layout.drops.filter { $0.workloadID == "container:hub" }
        XCTAssertEqual(drops.count, 3)
        XCTAssertEqual(Set(drops.map(\.zoneID)), ["net:default", "net:backend-net", "net:data-net"])
        for drop in drops {
            XCTAssertEqual(drop.wirePoint.y, try XCTUnwrap(zone(layout, drop.zoneID)).wireY)
        }
        assertClean(layout)
    }

    func testNonAdjacentNetworksStayClean() {
        // A triangle: no order puts every pair next to each other.
        let model = NetworkMapModel.build(
            networks: [defaultNet, backendNet, dataNet],
            containers: [container("x", .running, [attach("default", "192.168.64.2/24"), attach("data-net", "192.168.66.2/24")]),
                         container("y", .running, [attach("default", "192.168.64.3/24"), attach("backend-net", "192.168.65.3/24")]),
                         container("z", .running, [attach("backend-net", "192.168.65.4/24"), attach("data-net", "192.168.66.4/24")]),
                         container("w", .running, [attach("backend-net", "192.168.65.5/24")])],
            machines: [], virtualMachines: [], vmAddresses: [:])
        let layout = NetworkMapLayout.layout(model, width: 700)
        XCTAssertEqual(layout.drops.count, 7)
        assertClean(layout)
    }

    func testZoneOrderKeepsSharedNetworksAdjacent() {
        // default–data share a workload, backend shares none: data comes right after default.
        let model = NetworkMapModel.build(
            networks: [backendNet, dataNet, defaultNet],
            containers: [container("x", .running, [attach("default", "192.168.64.2/24"), attach("data-net", "192.168.66.2/24")])],
            machines: [], virtualMachines: [], vmAddresses: [:])
        XCTAssertEqual(NetworkMapLayout.zoneOrder(model), ["net:default", "net:data-net", "net:backend-net"])
    }

    func testManyWorkloadsWrapAndTheZoneGrows() throws {
        func model(_ n: Int) -> NetworkMapModel {
            NetworkMapModel.build(networks: [defaultNet],
                                  containers: (0..<n).map { container(String(format: "c%02d", $0), .running, [attach("default", "192.168.64.\($0 + 2)/24")]) },
                                  machines: [], virtualMachines: [], vmAddresses: [:])
        }
        let small = NetworkMapLayout.layout(model(1), width: 1000)
        let big = NetworkMapLayout.layout(model(32), width: 1000)
        let zoneBig = try XCTUnwrap(big.zones.first)
        XCTAssertGreaterThan(zoneBig.frame.height, try XCTUnwrap(small.zones.first).frame.height * 3)
        XCTAssertLessThanOrEqual(zoneBig.frame.maxX, 1000, "chips wrap instead of widening the map")
        for chip in big.chips { XCTAssertTrue(zoneBig.frame.contains(chip.frame), "\(chip.workloadID) outside its zone") }
        XCTAssertEqual(big.drops.count, 32)
        XCTAssertGreaterThanOrEqual(big.size.height, zoneBig.frame.maxY)
        assertClean(big)
    }

    func testLayoutIsDeterministic() {
        let a = NetworkMapLayout.layout(sample(), width: 900)
        let b = NetworkMapLayout.layout(sample(), width: 900)
        XCTAssertEqual(a, b)
        // Input order doesn't matter either.
        let shuffled = NetworkMapModel.build(
            networks: [defaultNet, backendNet],
            containers: [
                container("dev-3f9a2c", .running, [attach("default", "192.168.64.10/24")]),
                container("api", .running, [attach("backend-net", "192.168.65.4/24")]),
                container("postgres-dev", .stopped, [], configured: ["default"]),
                container("nginx-ingress", .running, [attach("backend-net", "192.168.65.3/24"), attach("default", "192.168.64.2/24")])
            ],
            machines: [MachineModel(id: "dev", status: .running, ipAddress: "192.168.64.10", containerID: "dev-3f9a2c")],
            virtualMachines: [vm(2, "macos-15", .stopped), vm(1, "ubuntu-desktop", .running)],
            vmAddresses: [vm(1, "", .running).id: "192.168.64.23"])
        XCTAssertEqual(NetworkMapLayout.layout(shuffled, width: 900), a)
    }

    func testEmptyZoneStillHasRoom() throws {
        let layout = NetworkMapLayout.layout(NetworkMapModel.build(networks: [defaultNet], containers: [], machines: [], virtualMachines: [], vmAddresses: [:]), width: 800)
        let zone = try XCTUnwrap(layout.zones.first)
        XCTAssertGreaterThan(zone.frame.height, 40)
        XCTAssertTrue(layout.chips.isEmpty)
        XCTAssertEqual(layout.uplinks.map(\.zoneID), ["net:default"])
    }

    func testOffsetsMoveZonesTheirChipsAndLines() throws {
        let base = NetworkMapLayout.layout(sample(), width: 900)
        let moved = base.offset(zones: ["net:backend-net": CGSize(width: 30, height: 40)], chips: ["container:nginx-ingress": CGSize(width: -20, height: 0)])
        let z0 = try XCTUnwrap(zone(base, "net:backend-net")), z1 = try XCTUnwrap(zone(moved, "net:backend-net"))
        XCTAssertEqual(z1.frame, z0.frame.offsetBy(dx: 30, dy: 40))
        XCTAssertEqual(z1.wireY, z0.wireY + 40)
        XCTAssertEqual(chip(moved, "container:api"), chip(base, "container:api")?.offsetBy(dx: 30, dy: 40))
        XCTAssertEqual(chip(moved, "container:nginx-ingress"), chip(base, "container:nginx-ingress")?.offsetBy(dx: -20, dy: 0))
        let drop = try XCTUnwrap(moved.drops.first { $0.workloadID == "container:nginx-ingress" && $0.zoneID == "net:backend-net" })
        XCTAssertEqual(drop.wirePoint.y, z1.wireY)
        XCTAssertEqual(moved.drops.first { $0.workloadID == "container:api" }?.wirePoint.y, z1.wireY)
        XCTAssertEqual(base.offset(zones: [:], chips: [:]), base)
    }

    @MainActor
    func testDestinationForVirtualMachineOpensItsPage() {
        let id = UUID()
        let preferences = AppPreferences()
        preferences.hasCompletedFirstLaunchSetup = true
        let state = AppState(preferences: preferences, injectedService: MockContainerRuntimeService())
        state.open(.virtualMachine(id))
        XCTAssertEqual(state.selectedSection, .virtualMachines)
        XCTAssertEqual(state.selectedVirtualMachineID, id)
    }

    func testStoppedVMShowsNoAddressEvenWhenOneIsKnown() {
        let off = vm(3, "old", .stopped)
        let model = NetworkMapModel.build(networks: [], containers: [], machines: [], virtualMachines: [off],
                                          vmAddresses: [off.id: "192.168.64.40"])
        XCTAssertNil(model.attachments.first?.address)
    }

    func testDropLineCrossingAWireItDoesNotJoinIsMarked() throws {
        // x is on default and data-net only; with backend-net in between, its line crosses backend-net's wire.
        let model = NetworkMapModel.build(
            networks: [defaultNet, backendNet, dataNet],
            containers: [container("x", .running, [attach("default", "192.168.64.2/24"), attach("data-net", "192.168.66.2/24")]),
                         container("y", .running, [attach("default", "192.168.64.3/24"), attach("backend-net", "192.168.65.3/24")]),
                         container("z", .running, [attach("backend-net", "192.168.65.4/24"), attach("data-net", "192.168.66.4/24")])],
            machines: [], virtualMachines: [], vmAddresses: [:])
        let layout = NetworkMapLayout.layout(model, width: 900)
        let order = layout.zones.map(\.id)
        // Whichever workload spans a zone it isn't on gets a crossing at that zone's wire.
        var marked = 0
        for drop in layout.drops {
            let joined = Set(model.attachments(of: drop.workloadID).map(\.zoneID))
            let lo = min(drop.wirePoint.y, drop.anchor.y), hi = max(drop.wirePoint.y, drop.anchor.y)
            for zone in layout.zones where !joined.contains(zone.id) && zone.wireY > lo && zone.wireY < hi {
                XCTAssertTrue(drop.crossings.contains { abs($0.y - zone.wireY) < 0.5 && abs($0.x - drop.anchor.x) < 0.5 },
                              "\(drop.workloadID) → \(drop.zoneID) crosses \(zone.id) unmarked (order \(order))")
                marked += 1
            }
            for c in drop.crossings {
                let zone = try XCTUnwrap(layout.zones.first { abs($0.wireY - c.y) < 0.5 })
                XCTAssertFalse(joined.contains(zone.id), "a wire the workload joins is never a crossing")
            }
        }
        XCTAssertGreaterThan(marked, 0, "the triangle always has one line crossing a middle wire")
        // Offsets move crossings with the zone and chip.
        let moved = layout.offset(zones: Dictionary(uniqueKeysWithValues: order.map { ($0, CGSize(width: 0, height: 10)) }), chips: [:])
        XCTAssertEqual(moved.drops.flatMap(\.crossings).count, layout.drops.flatMap(\.crossings).count)
    }

    @MainActor
    func testSavingPositionsDropsIDsNoLongerOnTheMap() throws {
        let suite = "lada-map-test-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let state = NetworkMapState(defaults: defaults)
        state.zonePins = ["net:default": CGPoint(x: 5, y: 5), "net:gone": CGPoint(x: 1, y: 1)]
        state.chipPins = ["container:web": .init(zoneID: "net:default", x: 2, y: 2), "container:deleted": .init(zoneID: nil, x: 3, y: 3)]
        state.savePositions(keeping: ["net:default", "container:web"])
        let reloaded = NetworkMapState(defaults: defaults)
        XCTAssertEqual(reloaded.zonePins, ["net:default": CGPoint(x: 5, y: 5)])
        XCTAssertEqual(reloaded.chipPins, ["container:web": .init(zoneID: "net:default", x: 2, y: 2)])
        XCTAssertEqual(state.zonePins.count, 1)
        reloaded.rearrange()
        XCTAssertTrue(reloaded.zonePins.isEmpty && reloaded.chipPins.isEmpty)
        XCTAssertTrue(NetworkMapState(defaults: defaults).chipPins.isEmpty, "Re-arrange clears the saved pins")
    }

    @MainActor
    func testOpeningANetworkFromTheMapShowsItInTheList() {
        let state = AppState(preferences: AppPreferences(), injectedService: MockContainerRuntimeService())
        let saved = state.preferences.networksShowMap
        defer { state.preferences.networksShowMap = saved }
        state.preferences.networksShowMap = true
        state.open(.network("backend-net"))
        XCTAssertEqual(state.selectedSection, .networks)
        XCTAssertEqual(state.selectedNetworkID, "backend-net")
        XCTAssertFalse(state.preferences.networksShowMap, "List mode, where the selection shows")
    }

    @MainActor
    func testPositionsArePrunedOnlyAfterACompleteInventory() {
        let model = sample()
        XCTAssertEqual(NetworkMapState.prunableIDs(model, running: true, inventoryComplete: true)?.contains("container:api"), true)
        XCTAssertNil(NetworkMapState.prunableIDs(model, running: true, inventoryComplete: false), "a list call failed")
        XCTAssertNil(NetworkMapState.prunableIDs(model, running: false, inventoryComplete: true))
        let noNetworks = NetworkMapModel.build(networks: [], containers: [], machines: [], virtualMachines: [], vmAddresses: [:])
        XCTAssertNil(NetworkMapState.prunableIDs(noNetworks, running: true, inventoryComplete: true), "an empty network list")
    }

    /// Dragged zones and chips keep their place on the map when the automatic layout moves around
    /// them: a workload that sorts first, a new network, Hide Stopped.
    func testPinnedPositionsStayPutWhenTheAutoLayoutChanges() throws {
        let before = NetworkMapLayout.layout(sample(), width: 900)
        let api = try XCTUnwrap(chip(before, "container:api"))
        let backend = try XCTUnwrap(zone(before, "net:backend-net"))
        let hub = try XCTUnwrap(chip(before, "container:nginx-ingress"))
        let zonePin = CGPoint(x: backend.frame.minX + 40, y: backend.frame.minY + 300)
        let apiPin = before.chipPin(for: "container:api", at: CGPoint(x: api.minX + 30, y: api.minY + 20))
        XCTAssertEqual(apiPin.zoneID, "net:backend-net", "a chip inside a zone is pinned inside it")
        let hubPin = before.chipPin(for: "container:nginx-ingress", at: CGPoint(x: hub.minX + 15, y: hub.minY - 25))
        XCTAssertNil(hubPin.zoneID, "a chip between zones is pinned on the map")
        let zones = ["net:backend-net": zonePin], chips = ["container:api": apiPin, "container:nginx-ingress": hubPin]

        let pinned = before.pinned(zones: zones, chips: chips)
        XCTAssertEqual(zone(pinned, "net:backend-net")?.frame.origin, zonePin)
        let apiPlace = CGPoint(x: zonePin.x + api.minX - backend.frame.minX + 30, y: zonePin.y + api.minY - backend.frame.minY + 20)
        XCTAssertEqual(chip(pinned, "container:api")?.origin.x ?? 0, apiPlace.x, accuracy: 0.001)
        XCTAssertEqual(chip(pinned, "container:api")?.origin.y ?? 0, apiPlace.y, accuracy: 0.001)
        XCTAssertEqual(chip(pinned, "container:nginx-ingress")?.origin, CGPoint(x: hub.minX + 15, y: hub.minY - 25))

        // The inputs change: a network that sorts first and workloads that sort before api.
        let alpha = NetworkModel(id: "aaa-net", ipv4Subnet: "192.168.70.0/24", ipv4Gateway: "192.168.70.1")
        let changed = NetworkMapModel.build(
            networks: [alpha, backendNet, defaultNet],
            containers: [
                container("nginx-ingress", .running, [attach("default", "192.168.64.2/24"), attach("backend-net", "192.168.65.3/24")]),
                container("aardvark", .running, [attach("backend-net", "192.168.65.8/24")]),
                container("abacus", .running, [attach("backend-net", "192.168.65.9/24")]),
                container("api", .running, [attach("backend-net", "192.168.65.4/24")]),
                container("solo", .running, [attach("aaa-net", "192.168.70.2/24")])
            ],
            machines: [], virtualMachines: [], vmAddresses: [:])
        for model in [changed, changed.withoutInactive()] {
            let after = NetworkMapLayout.layout(model, width: 1300).pinned(zones: zones, chips: chips)
            XCTAssertEqual(zone(after, "net:backend-net")?.frame.origin, zonePin)
            XCTAssertEqual(chip(after, "container:api")?.origin.x ?? 0, apiPlace.x, accuracy: 0.001)
            XCTAssertEqual(chip(after, "container:api")?.origin.y ?? 0, apiPlace.y, accuracy: 0.001)
            XCTAssertEqual(chip(after, "container:nginx-ingress")?.origin, CGPoint(x: hub.minX + 15, y: hub.minY - 25))
        }

        // A pin made inside another zone than the chip's zone now is ignored.
        let stale = before.pinned(zones: [:], chips: ["container:api": .init(zoneID: "net:default", x: 1, y: 1)])
        XCTAssertEqual(chip(stale, "container:api"), api)
    }

    @MainActor
    func testSwitchingListAndMapPublishes() {
        let preferences = AppPreferences()
        let saved = preferences.networksShowMap
        defer { preferences.networksShowMap = saved }
        var published = 0
        let token = preferences.objectWillChange.sink { published += 1 }
        preferences.networksShowMap.toggle()
        XCTAssertGreaterThan(published, 0)
        token.cancel()
    }

    func testAChipGestureIsEitherAClickOrADrag() {
        XCTAssertTrue(NetworkMapGesture.isClick(CGSize(width: 1, height: 2)))
        XCTAssertFalse(NetworkMapGesture.isClick(CGSize(width: 6, height: 0)))
        XCTAssertFalse(NetworkMapGesture.isClick(CGSize(width: 0, height: -4)))
        // One drag in screen points moves the chip by translation / zoom map units, once.
        XCTAssertEqual(NetworkMapGesture.offset(from: CGSize(width: 10, height: 0), translation: CGSize(width: 40, height: 20), zoom: 2),
                       CGSize(width: 30, height: 10))
        XCTAssertEqual(NetworkMapGesture.position(from: CGPoint(x: 10, y: 0), translation: CGSize(width: 40, height: 20), zoom: 2),
                       CGPoint(x: 30, y: 10))
        // Dragged away and back to within the slop: still a drag, nothing opens.
        XCTAssertTrue(NetworkMapGesture.endsAsClick(CGSize(width: 1, height: 1), everMoved: false))
        XCTAssertFalse(NetworkMapGesture.endsAsClick(CGSize(width: 1, height: 1), everMoved: true))
    }
}
