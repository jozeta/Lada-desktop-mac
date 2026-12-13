import SwiftUI

/// VM Overview: the virtual machines at a glance, in the container Overview's layout: tiles, live
/// charts (`VMTelemetry`: the VM processes on this Mac, and guest network over SSH), the VMs with
/// their live numbers, and activity. Shows only measured or reported values.
struct VMOverviewView: View {
    @ObservedObject var appState: AppState
    @ObservedObject var telemetry: VMTelemetry
    @Environment(\.openWindow) private var openWindow
    @State private var locateProblem: String?
    @State private var configureID: UUID?
    /// The VM whose Duplicate prompt is open (from a row's menu).
    @State private var duplicateID: UUID?

    private var service: any VirtualMachineService { appState.virtualMachines }
    private var accent: Color { NordicTheme.accent(for: appState.preferences.accentThemeChoice) }

    private var model: VMOverviewModel {
        let images = appState.vmImages
        return VMOverviewModel.build(VMOverviewModel.Inputs(
            machines: service.machines,
            addresses: appState.vmNetworkAddresses,
            host: appState.hostCapabilities,
            bundleBytes: appState.vmBundleDiskBytes,
            libraryBytes: appState.vmImageLibraryStats.usedBytes,
            imageNames: Dictionary(images.catalog.map { ($0.id, $0.displayName) }, uniquingKeysWith: { first, _ in first }),
            missingImages: images.library.filter { appState.vmImageLibraryStats.missingIDs.contains($0.id) },
            activity: appState.activityEvents,
            startBlockedReason: service.startBlockedReason))
    }

    var body: some View {
        let model = model
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(alignment: .top, spacing: 12) {
                    NordicSectionHeader(
                        "Virtual Machines",
                        subtitle: "Linux and macOS on Apple's Virtualization framework. They run while Låda is open.",
                        trailingText: appState.hostCapabilities.map { "\($0.chip) · \($0.cpuText) · \($0.memoryText)" },
                        info: "What the virtual machines are doing and what they hold of this Mac: the tiles count settings and disk use, the charts measure the VMs' processes on this Mac and, over SSH, the guests' network."
                    )
                    newVMButton
                }

                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 4), spacing: 12) {
                    ForEach(model.tiles, id: \.title) { tile in
                        NordicMetricTile(title: tile.title, primaryValue: tile.value, secondaryValue: tile.detail,
                                         icon: tile.icon, tone: tile.tone)
                    }
                }

                if model.activeCount > 0 { performanceSection(model) }

                if !model.attention.isEmpty || locateProblem != nil {
                    attentionPanel(model.attention)
                }
                if model.isEmpty {
                    NordicEmptyState(
                        icon: .virtualMachines,
                        title: "No Virtual Machines Yet",
                        description: "Run a full Linux or macOS system in a window. Pick an installer image and Låda downloads it, creates the VM and starts it.",
                        primaryActionTitle: "New Virtual Machine…",
                        onPrimaryAction: { appState.presentNewVMWizard() }
                    )
                    .frame(height: 260)
                    .overviewPanel()
                } else {
                    machinesPanel(model.rows, running: model.activeCount)
                }
                activityPanel(model.activity)
            }
            .padding(20)
        }
        .background(Color.clear)
        .accessibilityIdentifier(AccessibilityID.vmOverviewPage)
        .vmConfigureSheet(appState: appState, id: $configureID)
        .vmDuplicatePrompt(appState: appState, id: $duplicateID)
        .onAppear { telemetry.attach() }
        .onDisappear { telemetry.detach() }
        .task {
            service.refresh()
            appState.refreshHostCapabilities()
            await appState.refreshVMDiskUsage()
            await appState.refreshVMImageLibraryStats()
        }
    }

    private var newVMButton: some View {
        Button {
            appState.presentNewVMWizard()
        } label: {
            Label("New VM", systemImage: "plus")
        }
        .buttonStyle(.borderedProminent)
        .tint(accent)
        .controlSize(.small)
        .help("Open the New Virtual Machine wizard")
        .accessibilityIdentifier(AccessibilityID.vmOverviewNewVM)
    }

    // MARK: Live charts

    private func performanceSection(_ model: VMOverviewModel) -> some View {
        let running = service.machines.filter { $0.state.isActive }
        let samples = telemetry.total
        let vCPUs = running.reduce(0) { $0 + ($1.config?.cpus ?? 0) }
        let guests = VMCharts.summed(running.compactMap { telemetry.guest[$0.id] })
        let reachable = running.filter { telemetry.guest[$0.id] != nil }.count
        let scope = "\(telemetry.processCount) VM process\(telemetry.processCount == 1 ? "" : "es")"
        var notes: [String] = []
        if !telemetry.ownershipKnown { notes.append("macOS doesn't say which VM processes are Låda's, so there are no numbers from this Mac.") }
        if !telemetry.unmatched.isEmpty {
            notes.append("\(telemetry.unmatched.count) VM\(telemetry.unmatched.count == 1 ? "" : "s") started together with another: counted in these totals, but not shown on their own.")
        }
        return VStack(alignment: .leading, spacing: 10) {
            NordicSectionHeader(
                "Live VM Performance",
                subtitle: "All running VMs together, every 2 seconds for 5 minutes. CPU, memory and disk are their processes on this Mac; network is measured in the guests over SSH.",
                trailingText: "\(running.count) running · \(vCPUs) vCPU",
                info: "macOS runs each VM in a com.apple.Virtualization.VirtualMachine process; Låda reads its CPU time, memory footprint and disk I/O (libproc). Network needs SSH into a Linux guest (Quick Install sets it up), because the Mac only sees the VM's traffic mixed with its own."
            )
            if !notes.isEmpty {
                Text(notes.joined(separator: " "))
                    .font(.system(size: 11.5))
                    .foregroundStyle(NordicTheme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 4), spacing: 12) {
                VMCharts.cpu(samples, vCPUs: vCPUs, accent: accent, scope: scope)
                VMCharts.memory(samples, scope: scope)
                VMCharts.network(guests, scope: "\(reachable) of \(running.count) guests over SSH",
                                 placeholder: reachable == 0 ? "Needs SSH into a Linux guest (see the VM's Overview)" : "Collecting…")
                VMCharts.disk(read: samples.map(\.readBps), write: samples.map(\.writeBps), timestamps: samples.map(\.timestamp),
                              totals: samples.last.map { ($0.totalReadBytes, $0.totalWrittenBytes) }, scope: scope)
            }
        }
        .accessibilityIdentifier(AccessibilityID.vmOverviewCharts)
    }

    // MARK: Needs attention

    private func attentionPanel(_ items: [VMOverviewModel.AttentionItem]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            NordicSectionHeader(
                "Needs Attention",
                trailingText: "\(items.count) item\(items.count == 1 ? "" : "s")",
                info: "VMs waiting for or downloading their installer image, damaged VM bundles, and library images whose file is gone."
            )
            ForEach(items) { item in
                HStack(spacing: 10) {
                    Circle().fill(item.tone.color).frame(width: 8, height: 8)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.title).font(.system(size: 12, weight: .semibold)).foregroundStyle(NordicTheme.primaryText)
                        Text(item.detail).font(.system(size: 11)).foregroundStyle(NordicTheme.secondaryText).lineLimit(2)
                        if let progress = item.progress {
                            ProgressView(value: progress).tint(accent).frame(maxWidth: 260)
                        }
                    }
                    Spacer()
                    attentionButton(item.action)
                }
                .padding(.vertical, 4)
                Divider().overlay(NordicTheme.borderSubtle)
            }
            if let locateProblem {
                Text(locateProblem).font(.system(size: 11)).foregroundStyle(NordicTheme.statusRed)
            }
        }
        .overviewPanel()
        .accessibilityIdentifier(AccessibilityID.vmOverviewAttention)
    }

    @ViewBuilder
    private func attentionButton(_ action: VMOverviewModel.AttentionAction) -> some View {
        switch action {
        case .show(let id):
            Button("Show") { appState.open(.virtualMachine(id)) }
                .controlSize(.small)
                .accessibilityIdentifier(AccessibilityID.vmOverviewAttentionAction)
        case .locate(let id):
            Button("Locate…") {
                guard let url = VMImageLocator.pickReplacement(for: id, in: appState.vmImages) else { return }
                Task { locateProblem = await VMImageLocator.replace(id, with: url, in: appState.vmImages) }
            }
            .controlSize(.small)
            .accessibilityIdentifier(AccessibilityID.vmOverviewAttentionAction)
        }
    }

    // MARK: Machines

    private func machinesPanel(_ rows: [VMOverviewModel.Row], running: Int) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            NordicSectionHeader(
                "All Virtual Machines",
                subtitle: "Settings as stored in each VM; the address is the one macOS's NAT gave a running VM.",
                trailingText: "\(running) running",
                info: "Every VM in Låda's library. Open shows it on the Virtual Machines page; the buttons start, resume, save or shut it down."
            )
            let grouped = appState.vmFolders.layout.grouped(rows)
            ForEach(grouped.folders.filter { !$0.items.isEmpty }, id: \.folder.id) { entry in
                folderLabel(entry.folder.name, icon: "folder")
                ForEach(entry.items) { row in
                    machineRow(row)
                    Divider().overlay(NordicTheme.borderSubtle)
                }
            }
            if !grouped.folders.filter({ !$0.items.isEmpty }).isEmpty && !grouped.loose.isEmpty {
                folderLabel("Not in a Folder", icon: "tray")
            }
            ForEach(grouped.loose) { row in
                machineRow(row)
                Divider().overlay(NordicTheme.borderSubtle)
            }
        }
        .overviewPanel()
        .accessibilityIdentifier(AccessibilityID.vmOverviewList)
    }

    /// A folder's name above its VMs (folders are made on the Virtual Machines page).
    private func folderLabel(_ name: String, icon: String) -> some View {
        Label(name.uppercased(), systemImage: icon)
            .font(NordicTheme.sectionHeaderFont)
            .tracking(0.6)
            .foregroundStyle(NordicTheme.secondaryText)
            .padding(.top, 6)
    }

    private func machineRow(_ row: VMOverviewModel.Row) -> some View {
        HStack(spacing: 10) {
            Circle().fill(row.tone.color).frame(width: 8, height: 8)
            LadaIcon(.virtualMachines, size: 15).foregroundStyle(accent)
            VStack(alignment: .leading, spacing: 2) {
                Text(row.name).font(.system(size: 12, weight: .semibold)).foregroundStyle(NordicTheme.primaryText).lineLimit(1)
                Text(row.os).font(NordicTheme.monoFontSmall).foregroundStyle(NordicTheme.secondaryText)
            }
            .frame(minWidth: 140, alignment: .leading)
            Spacer(minLength: 8)
            NordicStatusBadge(label: row.stateText, tone: row.tone)
            let live = telemetry.host[row.id]?.last
            column(live.map { NordicPerformanceChartCard.formatPercent($0.cpuPercent) + " of " } .map { $0 + (row.cpus.map { "\($0) vCPU" } ?? "") }
                   ?? row.cpus.map { "\($0) vCPU" } ?? "–", width: 96)
                .help(live == nil ? "vCPUs set" : "CPU use of its process on this Mac, of the vCPUs set")
            column(live.map { NordicFormat.bytes(fromByteCount: Int64(clamping: $0.memoryBytes), countStyle: .memory) + " / " }
                .map { $0 + (row.memory ?? "") } ?? row.memory ?? "–", width: 112)
                .help(live == nil ? "Memory set" : "Memory its process holds on this Mac / memory set")
            column(row.address ?? "–", width: 110)
            HStack(spacing: 6) {
                ForEach(row.actions, id: \.self) { action in actionButton(action, row) }
            }
            .frame(minWidth: 150, alignment: .trailing)
            Button("Configure…") { configureID = row.id }
                .controlSize(.small)
                .disabled(VMSettingsFormModel.configureBlockedReason(for: service.machine(row.id)) != nil)
                .help(VMSettingsFormModel.configureBlockedReason(for: service.machine(row.id))
                      ?? "Change \(row.name)'s CPUs, memory, network and options")
                .accessibilityIdentifier(AccessibilityID.vmOverviewConfigure)
            Button("Open") { appState.open(.virtualMachine(row.id)) }
                .controlSize(.small)
                .help("Show \(row.name) on the Virtual Machines page")
                .accessibilityIdentifier(AccessibilityID.vmOverviewOpen)
        }
        .padding(.vertical, 6)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        .contextMenu {
            Button("Configure…") { configureID = row.id }
                .disabled(VMSettingsFormModel.configureBlockedReason(for: service.machine(row.id)) != nil)
                .accessibilityIdentifier(AccessibilityID.vmOverviewMenuConfigure)
            Button("Duplicate…") { duplicateID = row.id }
                .disabled(VMDuplicate.blockedReason(for: service.machine(row.id)) != nil)
                .help(VMDuplicate.blockedReason(for: service.machine(row.id)) ?? "Copy \(row.name) under a new name")
                .accessibilityIdentifier(AccessibilityID.vmOverviewDuplicate)
            Divider()
            Button("Open") { appState.open(.virtualMachine(row.id)) }
                .accessibilityIdentifier(AccessibilityID.vmOverviewMenuOpen)
        }
    }

    private func column(_ text: String, width: CGFloat) -> some View {
        Text(text)
            .font(NordicTheme.monoFontSmall)
            .foregroundStyle(NordicTheme.secondaryText)
            .lineLimit(1)
            .frame(width: width, alignment: .trailing)
    }

    private func actionButton(_ action: VMOverviewModel.RowAction, _ row: VMOverviewModel.Row) -> some View {
        let blocked = row.blockedReason(for: action)
        let (title, symbol): (String, String) = switch action {
        case .start: ("Start", "play.fill")
        case .restoreSaved, .resume: ("Resume", "play.fill")
        case .save: ("Save", "square.and.arrow.down")
        case .stop: ("Stop", "stop.fill")
        }
        return Button {
            perform(action, row)
        } label: {
            Label(title, systemImage: symbol)
        }
        .controlSize(.small)
        .disabled(blocked != nil)
        .help(blocked ?? help(action))
        .accessibilityIdentifier(AccessibilityID.vmOverviewRowAction)
    }

    private func help(_ action: VMOverviewModel.RowAction) -> String {
        switch action {
        case .start: return "Start the VM and open its display"
        case .restoreSaved: return "Start the VM from its saved state"
        case .resume: return "Resume the paused VM"
        case .save: return "Save the VM's state and stop it; Resume continues where it was"
        case .stop: return "Ask the guest to shut down"
        }
    }

    private func perform(_ action: VMOverviewModel.RowAction, _ row: VMOverviewModel.Row) {
        let id = row.id
        let name = row.name
        Task {
            switch action {
            case .start, .restoreSaved:
                await VMActions.run(appState, "Start VM \(name)") {
                    try await service.start(id: id)
                    return action == .restoreSaved ? "Resumed “\(name)”." : "Started “\(name)”."
                }
                if service.virtualMachine(for: id) != nil { openWindow(id: VMDisplayWindow.windowID, value: id) }
            case .resume:
                await VMActions.run(appState, "Resume VM \(name)") {
                    try await service.resume(id: id)
                    return "Resumed “\(name)”."
                }
            case .save:
                guard let vm = service.machine(id), VMActions.confirmSave(vm) else { return }
                await VMActions.run(appState, "Save VM \(name)") {
                    try await service.saveAndStop(id: id)
                    return "Saved the state of “\(name)”; Start resumes it."
                }
            case .stop:
                await VMActions.run(appState, "Shut down VM \(name)") {
                    try await service.stop(id: id)
                    return "Asked “\(name)” to shut down."
                }
            }
        }
    }

    // MARK: Activity

    private func activityPanel(_ events: [ActivityEvent]) -> some View {
        let failed = events.filter { $0.outcome == .failure }.count
        return VStack(alignment: .leading, spacing: 10) {
            NordicSectionHeader(
                "Recent VM Activity",
                trailingText: failed == 0 ? "0 failures" : "\(failed) failed",
                info: "The latest virtual machine operations from Activity, and anything that failed."
            )
            if events.isEmpty {
                Text("No virtual machine operations recorded in this session yet.")
                    .font(.system(size: 12))
                    .foregroundStyle(NordicTheme.secondaryText)
                    .padding(.vertical, 24)
                    .frame(maxWidth: .infinity, alignment: .center)
            } else {
                ForEach(events) { event in
                    OverviewActivityRow(event: event)
                    Divider().overlay(NordicTheme.borderSubtle)
                }
            }
        }
        .overviewPanel()
        .accessibilityIdentifier(AccessibilityID.vmOverviewActivity)
    }
}
