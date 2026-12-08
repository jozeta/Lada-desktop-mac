import SwiftUI

/// The Network Map's view state: where the user dragged zones and workloads (remembered on this
/// Mac), zoom, pan and Hide Stopped.
@MainActor
public final class NetworkMapState: ObservableObject {
    @Published var zoneOffsets: [String: CGSize] = [:]
    @Published var chipOffsets: [String: CGSize] = [:]
    @Published var hideInactive = false
    @Published var zoom: CGFloat = 1
    @Published var pan: CGSize = .zero
    var viewport: CGSize = .zero
    /// Bumped by the header's Fit button; the map fits itself when it changes.
    @Published var fitRequest = 0

    static let positionsKey = "lada.networks.mapPositions"
    /// Nil for tests and snapshots: drags then aren't saved, and saved ones aren't read.
    private let defaults: UserDefaults?

    public init(defaults: UserDefaults? = nil) {
        self.defaults = defaults
        if let data = defaults?.data(forKey: Self.positionsKey),
           let saved = try? JSONDecoder().decode(SavedPositions.self, from: data) {
            zoneOffsets = saved.zones.compactMapValues(Self.size)
            chipOffsets = saved.chips.compactMapValues(Self.size)
        }
    }

    private struct SavedPositions: Codable {
        var zones: [String: [Double]]
        var chips: [String: [Double]]
    }

    private static func size(_ pair: [Double]) -> CGSize? {
        guard pair.count == 2, pair.allSatisfy({ $0.isFinite && abs($0) < 100_000 }) else { return nil }
        return CGSize(width: pair[0], height: pair[1])
    }

    func savePositions() {
        guard let defaults else { return }
        let saved = SavedPositions(zones: zoneOffsets.mapValues { [Double($0.width), Double($0.height)] },
                                   chips: chipOffsets.mapValues { [Double($0.width), Double($0.height)] })
        if let data = try? JSONEncoder().encode(saved) { defaults.set(data, forKey: Self.positionsKey) }
    }

    /// Back to the automatic layout.
    func rearrange() {
        zoneOffsets = [:]
        chipOffsets = [:]
        savePositions()
        pan = .zero
        zoom = 1
    }

    /// Zoom and pan so `bounds` fits the view (never larger than 100 %).
    func fit(_ bounds: CGRect) {
        guard viewport.width > 0, viewport.height > 0, bounds.width > 0, bounds.height > 0 else { return }
        zoom = min(1, max(0.3, min(viewport.width / bounds.width, viewport.height / bounds.height)))
        pan = CGSize(width: (viewport.width - bounds.width * zoom) / 2 - bounds.minX * zoom,
                     height: (viewport.height - bounds.height * zoom) / 2 - bounds.minY * zoom)
    }
}

/// Networks as coloured zones with a wire through each; containers, container machines and VMs
/// hang off the wires with the address they have on that network. Hover a workload to see what
/// it touches, hover a wire for the network's details, click a workload to open it, drag zones
/// and workloads to rearrange.
struct NetworkMapView: View {
    @ObservedObject var appState: AppState
    @ObservedObject private var state: NetworkMapState
    @State private var hoveredWorkload: String?
    @State private var hoveredZone: String?
    @State private var dragOrigin: CGSize?
    @State private var panOrigin: CGSize?
    @State private var zoomOrigin: CGFloat?

    init(appState: AppState) {
        self.appState = appState
        self.state = appState.networkMap
    }

    private var fullModel: NetworkMapModel {
        NetworkMapModel.build(networks: appState.networks, containers: appState.containers, machines: appState.machines,
                              virtualMachines: appState.virtualMachines.machines, vmAddresses: appState.vmNetworkAddresses)
    }

    var body: some View {
        let full = fullModel
        let model = state.hideInactive ? full.withoutInactive() : full
        GeometryReader { geo in
            let layout = NetworkMapLayout.layout(model, width: max(geo.size.width, 640))
                .offset(zones: state.zoneOffsets, chips: state.chipOffsets)
            ZStack(alignment: .topLeading) {
                background
                    .contentShape(Rectangle())
                    .gesture(panGesture)
                drawing(model: model, layout: layout)
                    .allowsHitTesting(false)
                ForEach(layout.zones, id: \.id) { zone in
                    zoneHandles(zone, model: model)
                }
                ForEach(layout.chips, id: \.workloadID) { chip in
                    if let workload = model.workloads.first(where: { $0.id == chip.workloadID }) {
                        chipView(workload, chip: chip, model: model)
                    }
                }
                if let id = hoveredZone, let zone = model.zones.first(where: { $0.id == id }) {
                    zoneCard(zone, model: model)
                        .allowsHitTesting(false)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                        .padding(NordicTheme.Spacing.m)
                }
                if appState.systemStatus.state != .running {
                    notRunningNote
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                        .padding(NordicTheme.Spacing.m)
                }
                legend
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                    .padding(NordicTheme.Spacing.m)
                zoomControls(layout)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .padding(NordicTheme.Spacing.m)
            }
            .clipped()
            .contentShape(Rectangle())
            .gesture(zoomGesture)
            .onHover { inside in if !inside { hoveredWorkload = nil; hoveredZone = nil } }
            .onAppear { state.viewport = geo.size }
            .onChange(of: geo.size) { _, size in state.viewport = size }
            .onChange(of: state.fitRequest) { _, _ in
                withAnimation(NordicTheme.Motion.standard) { state.fit(Self.bounds(layout)) }
            }
        }
        .overlay {
            if full.zones.isEmpty {
                NordicEmptyState(
                    icon: .networks,
                    title: appState.systemStatus.state == .running ? "No Networks Yet" : "Container System Not Running",
                    description: appState.systemStatus.state == .running
                        ? "Networks, and the containers, container machines and virtual machines on them, appear here."
                        : "Start the container system to see its networks and what is attached to them."
                )
            }
        }
        .task { await appState.refreshVMNetworkAddresses() }
        .accessibilityIdentifier(AccessibilityID.networkMap)
    }

    // MARK: - Drawing

    private var background: some View {
        Canvas { context, size in
            let spacing = 22 * state.zoom
            guard spacing > 6 else { return }
            let dot = Path(ellipseIn: CGRect(x: 0, y: 0, width: 1.4, height: 1.4))
            var y = state.pan.height.truncatingRemainder(dividingBy: spacing)
            while y < size.height {
                var x = state.pan.width.truncatingRemainder(dividingBy: spacing)
                while x < size.width {
                    context.fill(dot.offsetBy(dx: x, dy: y), with: .color(NordicTheme.secondaryText.opacity(0.16)))
                    x += spacing
                }
                y += spacing
            }
        }
    }

    private func drawing(model: NetworkMapModel, layout: NetworkMapLayout) -> some View {
        let zonesByID = Dictionary(uniqueKeysWithValues: model.zones.map { ($0.id, $0) })
        let colors = zoneColors(layout)
        let focus = hoveredWorkload
        let focusZones = Set(focus.map { id in model.attachments(of: id).map(\.zoneID) } ?? [])
        return Canvas { context, _ in
            context.translateBy(x: state.pan.width, y: state.pan.height)
            context.scaleBy(x: state.zoom, y: state.zoom)
            let uplinkColor = NordicTheme.secondaryText.opacity(0.55)

            // Mac and its uplinks to every gateway that reaches it.
            for uplink in layout.uplinks {
                var path = Path()
                path.addLines(layout.points(for: uplink))
                let lit = focus == nil || focusZones.contains(uplink.zoneID)
                context.stroke(path, with: .color(uplinkColor.opacity(lit ? 1 : 0.35)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
            }
            let mac = Path(roundedRect: layout.macBox, cornerRadius: 9)
            context.fill(mac, with: .color(NordicTheme.secondaryText.opacity(0.12)))
            context.stroke(mac, with: .color(NordicTheme.borderSubtle), lineWidth: 1)
            context.draw(Text("\(Image(systemName: "laptopcomputer"))  Mac · Internet").font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(NordicTheme.primaryText),
                         at: CGPoint(x: layout.macBox.midX, y: layout.macBox.midY))

            for box in layout.zones {
                guard let zone = zonesByID[box.id] else { continue }
                let color = colors[box.id] ?? NordicTheme.secondaryText
                let lit = focus == nil || focusZones.contains(box.id) || hoveredZone == box.id
                let dashed = zone.kind != .containerNetwork
                let shape = Path(roundedRect: box.frame, cornerRadius: 16)
                context.fill(shape, with: .color(color.opacity(lit ? 0.08 : 0.03)))
                context.stroke(shape, with: .color(color.opacity(lit ? 0.55 : 0.2)), style: StrokeStyle(lineWidth: 1, dash: dashed ? [6, 4] : []))

                // Name, subnet(s) or what the zone is.
                let title = Text(zone.name).font(.system(size: 13, weight: .semibold)).foregroundStyle(color)
                    + Text("   " + zoneSubtitle(zone)).font(.system(size: 11, design: .monospaced)).foregroundStyle(NordicTheme.secondaryText)
                context.draw(title, at: CGPoint(x: box.frame.minX + 16, y: box.frame.minY + 17), anchor: .leading)

                // The wire, and the gateway pill at its start.
                var wire = Path()
                wire.move(to: CGPoint(x: box.wireStartX, y: box.wireY))
                wire.addLine(to: CGPoint(x: box.wireEndX, y: box.wireY))
                context.stroke(wire, with: .color(color.opacity(lit ? (hoveredZone == box.id ? 1 : 0.9) : 0.3)),
                               style: StrokeStyle(lineWidth: hoveredZone == box.id ? 5 : 4, lineCap: .round, dash: dashed ? [10, 6] : []))
                let pill = Path(roundedRect: box.pill, cornerRadius: box.pill.height / 2)
                context.fill(pill, with: .color(color.opacity(0.2)))
                context.stroke(pill, with: .color(color.opacity(lit ? 1 : 0.4)), lineWidth: 1)
                context.draw(Text("\(Image(systemName: "arrow.left.arrow.right")) \(pillText(zone))")
                                .font(.system(size: 10.5, weight: .semibold)).foregroundStyle(NordicTheme.primaryText),
                             at: CGPoint(x: box.pill.midX, y: box.pill.midY))
                if model.attachments(in: box.id).isEmpty {
                    context.draw(Text("Nothing attached").font(.system(size: 11)).foregroundStyle(NordicTheme.secondaryText),
                                 at: CGPoint(x: box.wireStartX + 16, y: box.wireY + 18), anchor: .leading)
                }
            }

            // Drop lines, with the address on each.
            let active = Set(model.workloads.filter(\.isActive).map(\.id))
            for drop in layout.drops {
                let isActive = active.contains(drop.workloadID)
                let lit = focus == nil || focus == drop.workloadID
                let color = isActive ? (colors[drop.zoneID] ?? NordicTheme.secondaryText) : NordicTheme.secondaryText
                var path = Path()
                path.addLines(drop.points)
                context.stroke(path, with: .color(color.opacity(lit ? (isActive ? 0.95 : 0.6) : 0.15)),
                               style: StrokeStyle(lineWidth: focus == drop.workloadID ? 2.5 : 2, lineCap: .round, dash: isActive ? [] : [3, 3]))
                context.fill(Path(ellipseIn: CGRect(x: drop.wirePoint.x - 3.5, y: drop.wirePoint.y - 3.5, width: 7, height: 7)),
                             with: .color(color.opacity(lit ? 1 : 0.2)))
                if let address = drop.address {
                    let label = Text(address).font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(NordicTheme.secondaryText.opacity(lit ? 1 : 0.3))
                    context.draw(label, at: labelPoint(drop), anchor: .leading)
                }
            }
        }
    }

    /// Next to the line, close to the wire it joins; for chips in later rows, in the gap above the chip.
    private func labelPoint(_ drop: NetworkMapLayout.Drop) -> CGPoint {
        switch drop.style {
        case .straight:
            let below = drop.anchor.y > drop.wirePoint.y
            return CGPoint(x: drop.wirePoint.x + 6, y: drop.wirePoint.y + (below ? 13 : -13))
        case .elbow:
            return CGPoint(x: drop.anchor.x + 6, y: drop.anchor.y - NetworkMapLayout.chipSize.height / 2 - 9)
        }
    }

    private func zoneSubtitle(_ zone: NetworkMapModel.Zone) -> String {
        switch zone.kind {
        case .vmNAT: return "Apple NAT · address set by macOS"
        case .unknown: return zone.id == NetworkMapModel.unreportedZoneID ? "no network matches these workloads" : "network not found"
        case .containerNetwork:
            var parts = [zone.subnet ?? "subnet not reported"]
            if let v6 = zone.ipv6Subnet { parts.append(v6) }
            if !zone.hasUplink { parts.append("internal") }
            return parts.joined(separator: "  ·  ")
        }
    }

    /// "gw .1 · NAT": the gateway's part after the subnet's shared octets, and the mode.
    private func pillText(_ zone: NetworkMapModel.Zone) -> String {
        let mode = Self.modeName(zone.mode)
        guard let gateway = zone.gateway else { return mode.isEmpty ? "gateway" : mode }
        return mode.isEmpty ? "gw \(Self.shortGateway(gateway, subnet: zone.subnet))" : "gw \(Self.shortGateway(gateway, subnet: zone.subnet)) · \(mode)"
    }

    static func modeName(_ mode: String?) -> String {
        guard let mode, !mode.isEmpty else { return "" }
        switch mode.lowercased() {
        case "nat": return "NAT"
        case "hostonly", "host-only": return "Host-only"
        default: return String(mode.prefix(10))
        }
    }

    static func shortGateway(_ gateway: String, subnet: String?) -> String {
        guard let base = subnet?.split(separator: "/").first else { return gateway }
        let g = gateway.split(separator: "."), b = base.split(separator: ".")
        guard g.count == 4, b.count == 4 else { return gateway }
        let shared = zip(g, b).prefix { $0 == $1 }.count
        guard shared > 0, shared < 4 else { return gateway }
        return "." + g.dropFirst(shared).joined(separator: ".")
    }

    /// A colour per network in map order; VM NAT is purple, missing networks grey.
    private func zoneColors(_ layout: NetworkMapLayout) -> [String: Color] {
        var result: [String: Color] = [:]
        var k = 0
        for box in layout.zones {
            if box.id == NetworkMapModel.vmNATZoneID {
                result[box.id] = Self.vmColor
            } else if box.id.hasPrefix("net:") {
                result[box.id] = Self.palette[k % Self.palette.count]
                k += 1
            } else {
                result[box.id] = NordicTheme.secondaryText
            }
        }
        return result
    }

    static let palette: [Color] = [
        Color(red: 0.29, green: 0.50, blue: 0.76),   // fjord blue
        Color(red: 0.23, green: 0.63, blue: 0.48),   // pine green
        Color(red: 0.82, green: 0.58, blue: 0.27),   // amber
        Color(red: 0.31, green: 0.64, blue: 0.68),   // teal
        Color(red: 0.80, green: 0.45, blue: 0.40),   // aurora red
        Color(red: 0.50, green: 0.58, blue: 0.80)    // dusk
    ]
    static let vmColor = Color(red: 0.61, green: 0.49, blue: 0.78)

    static func color(for kind: NetworkMapModel.WorkloadKind) -> Color {
        switch kind {
        case .container: return NodeGraphView.color(for: .container)
        case .containerMachine: return NordicTheme.statusGreen
        case .virtualMachine: return vmColor
        }
    }

    static func icon(for kind: NetworkMapModel.WorkloadKind) -> LadaIconKind {
        switch kind {
        case .container: return .containers
        case .containerMachine: return .machines
        case .virtualMachine: return .virtualMachines
        }
    }

    // MARK: - Interactive layers

    private func screen(_ p: CGPoint) -> CGPoint {
        CGPoint(x: p.x * state.zoom + state.pan.width, y: p.y * state.zoom + state.pan.height)
    }

    private func screen(_ r: CGRect) -> CGRect {
        CGRect(origin: screen(r.origin), size: CGSize(width: r.width * state.zoom, height: r.height * state.zoom))
    }

    /// Drag a zone by its title strip; hover its wire or pill for its details.
    @ViewBuilder
    private func zoneHandles(_ zone: NetworkMapLayout.ZoneBox, model: NetworkMapModel) -> some View {
        let strip = screen(CGRect(x: zone.frame.minX, y: zone.frame.minY, width: zone.frame.width, height: zone.pill.minY - zone.frame.minY))
        Color.clear
            .contentShape(Rectangle())
            .frame(width: strip.width, height: strip.height)
            .onHover { inside in hoveredZone = inside ? zone.id : (hoveredZone == zone.id ? nil : hoveredZone) }
            .gesture(
                DragGesture(minimumDistance: 3)
                    .onChanged { value in
                        if dragOrigin == nil { dragOrigin = state.zoneOffsets[zone.id] ?? .zero }
                        guard let origin = dragOrigin else { return }
                        state.zoneOffsets[zone.id] = CGSize(width: origin.width + value.translation.width / state.zoom,
                                                            height: origin.height + value.translation.height / state.zoom)
                    }
                    .onEnded { _ in dragOrigin = nil; state.savePositions() }
            )
            .help("Drag to move this network")
            .position(x: strip.midX, y: strip.midY)
        let wire = screen(CGRect(x: zone.pill.minX, y: zone.wireY - 8, width: zone.wireEndX - zone.pill.minX, height: 16))
        Color.clear
            .contentShape(Rectangle())
            .frame(width: wire.width, height: wire.height)
            .onHover { inside in hoveredZone = inside ? zone.id : (hoveredZone == zone.id ? nil : hoveredZone) }
            .accessibilityElement()
            .accessibilityLabel(model.zones.first { $0.id == zone.id }.map { "Network \($0.name)" } ?? "Network")
            .position(x: wire.midX, y: wire.midY)
    }

    private func chipView(_ workload: NetworkMapModel.Workload, chip: NetworkMapLayout.ChipBox, model: NetworkMapModel) -> some View {
        let links = model.attachments(of: workload.id)
        let dimmed = hoveredWorkload != nil && hoveredWorkload != workload.id
        let frame = screen(chip.frame)
        return MapChip(workload: workload, networkCount: links.count, isHovered: hoveredWorkload == workload.id, isDimmed: dimmed)
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .onHover { inside in hoveredWorkload = inside ? workload.id : (hoveredWorkload == workload.id ? nil : hoveredWorkload) }
            .gesture(
                DragGesture(minimumDistance: 3)
                    .onChanged { value in
                        if dragOrigin == nil { dragOrigin = state.chipOffsets[workload.id] ?? .zero }
                        guard let origin = dragOrigin else { return }
                        state.chipOffsets[workload.id] = CGSize(width: origin.width + value.translation.width / state.zoom,
                                                                height: origin.height + value.translation.height / state.zoom)
                    }
                    .onEnded { _ in dragOrigin = nil; state.savePositions() }
            )
            .simultaneousGesture(TapGesture().onEnded { if let destination = workload.destination { appState.open(destination) } })
            .help(chipHelp(workload, links: links))
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(workload.kind.rawValue) \(workload.name), \(workload.state)")
            .accessibilityAddTraits(.isButton)
            .accessibilityIdentifier("\(AccessibilityID.networkMapChipPrefix)\(workload.id)")
            .scaleEffect(state.zoom)
            .position(x: frame.midX, y: frame.midY)
    }

    private func chipHelp(_ workload: NetworkMapModel.Workload, links: [NetworkMapModel.Attachment]) -> String {
        let addresses = links.compactMap(\.address)
        let detail = addresses.isEmpty ? "no address reported" : addresses.joined(separator: ", ")
        return "\(workload.name) · \(workload.state) · \(detail). Click to open."
    }

    private func zoneCard(_ zone: NetworkMapModel.Zone, model: NetworkMapModel) -> some View {
        let count = Set(model.attachments(in: zone.id).map(\.workloadID)).count
        var rows: [(String, String)] = []
        switch zone.kind {
        case .containerNetwork:
            rows.append(("IPv4 subnet", zone.subnet ?? "—"))
            if let v6 = zone.ipv6Subnet { rows.append(("IPv6 subnet", v6)) }
            rows.append(("Gateway", zone.gateway ?? "—"))
            rows.append(("Mode", Self.modeName(zone.mode).isEmpty ? "—" : Self.modeName(zone.mode)))
            rows.append(("Reaches the Mac", zone.hasUplink ? "Yes" : "No (internal)"))
        case .vmNAT:
            rows.append(("Network", "Apple NAT (Virtualization)"))
            rows.append(("Addresses", "Set by macOS, read from its DHCP leases"))
        case .unknown:
            rows.append(("Status", zone.id == NetworkMapModel.unreportedZoneID ? "No network reported" : "Not in the runtime's network list"))
        }
        rows.append(("Attached", "\(count) workload\(count == 1 ? "" : "s")"))
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                LadaIcon(.networks, size: 14).foregroundStyle(NordicTheme.secondaryText)
                Text(zone.name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
            }
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 4) {
                ForEach(rows, id: \.0) { row in
                    GridRow {
                        Text(row.0).foregroundStyle(NordicTheme.secondaryText)
                        Text(row.1).foregroundStyle(NordicTheme.primaryText).lineLimit(2)
                    }
                }
            }
            .font(.system(size: 11))
            if zone.kind == .containerNetwork, !zone.hasUplink {
                Text(NetworkModel.internalOutboundNote).font(.system(size: 10.5)).foregroundStyle(NordicTheme.statusAmber)
            }
        }
        .padding(12)
        .frame(width: 270, alignment: .leading)
        .nordicSurface()
        .accessibilityIdentifier(AccessibilityID.networkMapZoneCard)
    }

    private var notRunningNote: some View {
        Label("The container system isn't running, so its networks and containers can't be listed.", systemImage: "exclamationmark.triangle")
            .font(.system(size: 11.5))
            .foregroundStyle(NordicTheme.statusAmber)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .nordicSurface(cornerRadius: 10)
    }

    private var legend: some View {
        Text("zone = network · thick line = its wire · drop line = attachment and address · \(Image(systemName: "arrow.left.arrow.right")) pill = gateway to the Mac · grey, dashed = stopped · purple, dashed = Låda VM NAT")
            .font(.system(size: 10.5))
            .foregroundStyle(NordicTheme.secondaryText)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: 900, alignment: .leading)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .nordicSurface(cornerRadius: 8)
            .padding(.trailing, 200)
    }

    private func zoomControls(_ layout: NetworkMapLayout) -> some View {
        HStack(spacing: 2) {
            Button { zoom(by: 1 / 1.2) } label: { Image(systemName: "minus") }.help("Zoom out")
            Text("\(Int((state.zoom * 100).rounded()))%")
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(NordicTheme.secondaryText)
                .frame(width: 42)
            Button { zoom(by: 1.2) } label: { Image(systemName: "plus") }.help("Zoom in")
            Divider().frame(height: 14).padding(.horizontal, 4)
            Button { withAnimation(NordicTheme.Motion.standard) { state.fit(Self.bounds(layout)) } } label: {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
            }
            .help("Fit the whole map in view")
        }
        .buttonStyle(.borderless)
        .controlSize(.small)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .nordicSurface()
    }

    // MARK: - Gestures

    private var panGesture: some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                if panOrigin == nil { panOrigin = state.pan }
                state.pan = CGSize(width: panOrigin!.width + value.translation.width, height: panOrigin!.height + value.translation.height)
            }
            .onEnded { _ in panOrigin = nil }
    }

    private var zoomGesture: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                if zoomOrigin == nil { zoomOrigin = state.zoom }
                setZoom(zoomOrigin! * value.magnification, around: value.startLocation)
            }
            .onEnded { _ in zoomOrigin = nil }
    }

    private func zoom(by factor: CGFloat) {
        withAnimation(NordicTheme.Motion.quick) { setZoom(state.zoom * factor) }
    }

    private func setZoom(_ newZoom: CGFloat, around anchor: CGPoint? = nil) {
        let clamped = min(2.5, max(0.3, newZoom))
        let center = anchor ?? CGPoint(x: state.viewport.width / 2, y: state.viewport.height / 2)
        let world = CGPoint(x: (center.x - state.pan.width) / state.zoom, y: (center.y - state.pan.height) / state.zoom)
        state.zoom = clamped
        state.pan = CGSize(width: center.x - world.x * clamped, height: center.y - world.y * clamped)
    }

    /// Everything drawn, for Fit.
    static func bounds(_ layout: NetworkMapLayout) -> CGRect {
        (layout.zones.map(\.frame) + layout.chips.map(\.frame) + [layout.macBox])
            .reduce(CGRect.null) { $0.union($1) }
            .insetBy(dx: -NetworkMapLayout.margin, dy: -NetworkMapLayout.margin)
    }
}

/// Hide Stopped, Fit and Re-arrange, in the Networks header while the map shows.
struct NetworkMapControls: View {
    @ObservedObject var state: NetworkMapState

    var body: some View {
        HStack(spacing: 8) {
            Toggle(isOn: $state.hideInactive) {
                Label("Hide Stopped", systemImage: state.hideInactive ? "eye.slash" : "eye")
            }
            .toggleStyle(.button)
            .controlSize(.small)
            .help(state.hideInactive ? "Show stopped containers, machines and VMs again" : "Hide stopped containers, machines and VMs")
            .accessibilityIdentifier(AccessibilityID.networkMapHideStopped)
            Button {
                state.fitRequest += 1
            } label: {
                Label("Fit", systemImage: "arrow.up.left.and.arrow.down.right")
            }
            .controlSize(.small)
            .help("Fit the whole map in view")
            .accessibilityIdentifier(AccessibilityID.networkMapFit)
            Button {
                withAnimation(NordicTheme.Motion.standard) { state.rearrange() }
            } label: {
                Label("Re-arrange", systemImage: "wand.and.rays")
            }
            .controlSize(.small)
            .help("Put every network and workload back in its automatic place")
            .accessibilityIdentifier(AccessibilityID.networkMapRearrange)
        }
    }
}

/// One workload hanging off a wire.
private struct MapChip: View {
    let workload: NetworkMapModel.Workload
    let networkCount: Int
    let isHovered: Bool
    let isDimmed: Bool

    private var kindLine: String {
        var line = workload.kind.rawValue
        if !workload.isActive { line += " · \(workload.state)" }
        if networkCount > 1 { line += " · \(networkCount) networks" }
        return line
    }

    var body: some View {
        let color = workload.isActive ? NetworkMapView.color(for: workload.kind) : NordicTheme.secondaryText
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        HStack(spacing: 8) {
            ZStack {
                Circle().fill(color.opacity(0.2))
                LadaIcon(NetworkMapView.icon(for: workload.kind), size: 12).foregroundStyle(color)
            }
            .frame(width: 22, height: 22)
            VStack(alignment: .leading, spacing: 1) {
                Text(workload.name)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(workload.isActive ? NordicTheme.primaryText : NordicTheme.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(kindLine)
                    .font(.system(size: 10.5))
                    .foregroundStyle(NordicTheme.secondaryText)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 9)
        .frame(width: NetworkMapLayout.chipSize.width, height: NetworkMapLayout.chipSize.height)
        .background(shape.fill(Color(nsColor: .windowBackgroundColor).opacity(0.85)))
        .overlay(shape.strokeBorder(isHovered ? color : (networkCount > 1 ? NordicTheme.primaryText.opacity(0.35) : NordicTheme.borderSubtle),
                                    style: StrokeStyle(lineWidth: isHovered ? 1.6 : 1, dash: workload.isActive ? [] : [4, 3])))
        .opacity((isDimmed ? 0.3 : 1) * (workload.isActive ? 1 : 0.6))
    }
}
