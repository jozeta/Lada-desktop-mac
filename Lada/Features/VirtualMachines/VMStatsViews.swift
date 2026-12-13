import AppKit
import SwiftUI

/// Chart cards for VM numbers, in the container Overview's style (same card). Colours: CPU in the
/// accent; memory, and each two-series chart's first/second series, from the chart palette
/// (`NordicTheme.chartSeries1-3`), never a status colour.
enum VMCharts {
    static func cpu(_ samples: [VMHostSample], vCPUs: Int, accent: Color, scope: String) -> NordicPerformanceChartCard {
        let latest = samples.last
        return NordicPerformanceChartCard(
            title: "CPU", iconName: "cpu",
            primaryMetricText: latest.map { NordicPerformanceChartCard.formatPercent($0.cpuPercent) } ?? "–",
            secondaryMetricText: latest.map { String(format: "%.2f", $0.cpuCores) + " of \(vCPUs) vCPU busy · \(scope)" } ?? scope,
            primarySeries: samples.map(\.cpuPercent), fixedMaxY: 100, primaryColor: accent,
            timestamps: samples.map(\.timestamp), valueFormatter: NordicPerformanceChartCard.formatPercent)
    }

    static func memory(_ samples: [VMHostSample], scope: String) -> NordicPerformanceChartCard {
        let latest = samples.last
        return NordicPerformanceChartCard(
            title: "Memory", iconName: "memorychip",
            primaryMetricText: latest.map { NordicFormat.bytes(fromByteCount: Int64(clamping: $0.memoryBytes), countStyle: .memory) } ?? "–",
            secondaryMetricText: latest.map {
                String(format: "%.0f%% of %@ · ", $0.memoryPercent, NordicFormat.bytes(fromByteCount: Int64(clamping: $0.memoryLimitBytes), countStyle: .memory)) + scope
            } ?? scope,
            primarySeries: samples.map(\.memoryPercent), fixedMaxY: 100, primaryColor: NordicTheme.chartSeries3,
            timestamps: samples.map(\.timestamp), valueFormatter: NordicPerformanceChartCard.formatPercent)
    }

    static func disk(read: [Double], write: [Double], timestamps: [Date], totals: (UInt64, UInt64)?, scope: String) -> NordicPerformanceChartCard {
        NordicPerformanceChartCard(
            title: "Disk", iconName: "internaldrive",
            primaryMetricText: read.isEmpty ? "–" : "R \(NordicPerformanceChartCard.formatRate(read.last ?? 0))  W \(NordicPerformanceChartCard.formatRate(write.last ?? 0))",
            secondaryMetricText: totals.map {
                "Total read \(NordicFormat.bytes(fromByteCount: Int64(clamping: $0.0), countStyle: .file)) · written \(NordicFormat.bytes(fromByteCount: Int64(clamping: $0.1), countStyle: .file)) · \(scope)"
            } ?? scope,
            primarySeries: read, secondarySeries: write, primaryLegend: "Read", secondaryLegend: "Write",
            primaryColor: NordicTheme.chartSeries1, secondaryColor: NordicTheme.chartSeries2,
            timestamps: timestamps, valueFormatter: NordicPerformanceChartCard.formatRate)
    }

    static func network(_ samples: [VMGuestSample], scope: String, placeholder: String = "Collecting…") -> NordicPerformanceChartCard {
        let latest = samples.last
        return NordicPerformanceChartCard(
            title: "Network", iconName: "network",
            primaryMetricText: latest.map { "↓ \(NordicPerformanceChartCard.formatRate($0.rxBps))  ↑ \(NordicPerformanceChartCard.formatRate($0.txBps))" } ?? "–",
            secondaryMetricText: latest.map {
                "Total RX \(NordicFormat.bytes(fromByteCount: Int64(clamping: $0.totalRxBytes), countStyle: .file)) · TX \(NordicFormat.bytes(fromByteCount: Int64(clamping: $0.totalTxBytes), countStyle: .file)) · \(scope)"
            } ?? scope,
            primarySeries: samples.map(\.rxBps), secondarySeries: samples.map(\.txBps), primaryLegend: "RX", secondaryLegend: "TX",
            placeholder: placeholder, primaryColor: NordicTheme.chartSeries1, secondaryColor: NordicTheme.chartSeries2,
            timestamps: samples.map(\.timestamp), valueFormatter: NordicPerformanceChartCard.formatRate)
    }

    /// Guest samples of several VMs added up per reading time. A VM counts from its first reading
    /// to its last; between its readings its latest one stands in for up to 1.5 × that VM's usual
    /// spacing (the median of its own intervals), at most 3 sampling intervals, so the total
    /// doesn't dip, but numbers older than that aren't shown as current. `interval` is the
    /// sampling interval (`VMTelemetry.interval`).
    static func summed(_ histories: [[VMGuestSample]],
                       interval: TimeInterval = TimeInterval(VMTelemetry.interval.components.seconds)) -> [VMGuestSample] {
        let histories = histories.filter { !$0.isEmpty }
        let tolerances = histories.map { history -> TimeInterval in
            let gaps = zip(history, history.dropFirst()).map { $1.timestamp.timeIntervalSince($0.timestamp) }.sorted()
            guard !gaps.isEmpty else { return interval * 1.5 }
            let middle = gaps.count / 2
            let median = gaps.count % 2 == 1 ? gaps[middle] : (gaps[middle - 1] + gaps[middle]) / 2
            return min(median * 1.5, interval * 3)
        }
        let times = Set(histories.flatMap { $0.map(\.timestamp) }).sorted()
        return times.compactMap { time in
            let group = zip(histories, tolerances).compactMap { history, tolerance -> VMGuestSample? in
                guard let first = history.first, let last = history.last, first.timestamp <= time, time <= last.timestamp else { return nil }
                guard let latest = history.last(where: { $0.timestamp <= time }),
                      time.timeIntervalSince(latest.timestamp) <= tolerance else { return nil }
                return latest
            }
            guard !group.isEmpty else { return nil }
            return VMGuestSample(timestamp: time, cpuPercent: 0, cpuCount: group.reduce(0) { $0 + $1.cpuCount },
                                 memoryUsedBytes: group.map(\.memoryUsedBytes).saturatingSum,
                                 memoryTotalBytes: group.map(\.memoryTotalBytes).saturatingSum,
                                 rxBps: group.reduce(0) { $0 + $1.rxBps }, txBps: group.reduce(0) { $0 + $1.txBps },
                                 readBps: group.reduce(0) { $0 + $1.readBps }, writeBps: group.reduce(0) { $0 + $1.writeBps },
                                 totalRxBytes: group.map(\.totalRxBytes).saturatingSum, totalTxBytes: group.map(\.totalTxBytes).saturatingSum)
        }
    }

    static let grid = [GridItem(.adaptive(minimum: 230), spacing: 12)]
}

/// The VM page's Overview tab: the VM's process on this Mac, then the guest's own numbers.
struct VMOverviewTab: View {
    @ObservedObject var appState: AppState
    @ObservedObject var telemetry: VMTelemetry
    let vm: VMSummary
    let config: VMConfig
    var onConfigure: () -> Void

    private var accent: Color { NordicTheme.accent(for: appState.preferences.accentThemeChoice) }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if !vm.state.isActive {
                NordicEmptyState(icon: .virtualMachines, title: "\(vm.name) Isn't Running",
                                 description: "Start it to see its CPU, memory and disk use on this Mac and, over SSH, inside the guest.")
                    .frame(height: 200)
                    .nordicSurface()
            } else {
                macSide
                guestSide
            }
        }
        .accessibilityIdentifier(AccessibilityID.vmStatsOverview)
    }

    private var macSide: some View {
        let samples = telemetry.host[vm.id] ?? []
        let scope = "on this Mac"
        return VStack(alignment: .leading, spacing: 10) {
            NordicSectionHeader(
                "On This Mac",
                subtitle: "The VM's process (com.apple.Virtualization.VirtualMachine), every 2 seconds for 5 minutes.",
                info: "macOS runs each VM in a process of its own. CPU counts its vCPUs and device emulation; memory is what the process holds of this Mac's memory (guest RAM it touched included); disk is its reads and writes, mostly the VM's disk image."
            )
            if telemetry.unmatched.contains(vm.id) {
                Label("This VM started together with another one, so Låda can't tell their processes apart. Their numbers are in the total on VM Overview.",
                      systemImage: "info.circle")
                    .font(.system(size: 12))
                    .foregroundStyle(NordicTheme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            LazyVGrid(columns: VMCharts.grid, spacing: 12) {
                VMCharts.cpu(samples, vCPUs: config.cpus, accent: accent, scope: scope)
                VMCharts.memory(samples, scope: scope)
            }
            VMCharts.disk(read: samples.map(\.readBps), write: samples.map(\.writeBps), timestamps: samples.map(\.timestamp),
                          totals: samples.last.map { ($0.totalReadBytes, $0.totalWrittenBytes) }, scope: scope)
        }
    }

    @ViewBuilder
    private var guestSide: some View {
        let state = telemetry.guestState(for: vm.id)
        let samples = telemetry.guest[vm.id] ?? []
        VStack(alignment: .leading, spacing: 10) {
            NordicSectionHeader(
                "In the Guest",
                subtitle: state == .connected ? "Linux's own numbers from /proc, read over SSH with Låda's key." : nil,
                trailingText: state.isConnected ? (vm.config?.guestAccess).map { "\($0.user)@\(appState.vmNetworkAddresses[vm.id] ?? "")" } : nil,
                info: "Låda logs in with its own SSH key (made once, in Application Support/Lada/SSH) and reads /proc/stat, /proc/meminfo, /proc/net/dev and /proc/diskstats. Nothing is installed in the guest."
            )
            if state == .connected {
                let guestCPU = NordicPerformanceChartCard(
                    title: "Guest CPU", iconName: "cpu",
                    primaryMetricText: samples.last.map { NordicPerformanceChartCard.formatPercent($0.cpuPercent) } ?? "–",
                    secondaryMetricText: samples.last.map { "\($0.cpuCount) CPUs in the guest" } ?? "in the guest",
                    primarySeries: samples.map(\.cpuPercent), fixedMaxY: 100, primaryColor: accent,
                    timestamps: samples.map(\.timestamp), valueFormatter: NordicPerformanceChartCard.formatPercent)
                let guestMemory = NordicPerformanceChartCard(
                    title: "Guest Memory", iconName: "memorychip",
                    primaryMetricText: samples.last.map { NordicFormat.bytes(fromByteCount: Int64(clamping: $0.memoryUsedBytes), countStyle: .memory) } ?? "–",
                    secondaryMetricText: samples.last.map {
                        String(format: "%.0f%% of %@ in use (total − available)", $0.memoryPercent, NordicFormat.bytes(fromByteCount: Int64(clamping: $0.memoryTotalBytes), countStyle: .memory))
                    } ?? "in the guest",
                    primarySeries: samples.map(\.memoryPercent), fixedMaxY: 100, primaryColor: NordicTheme.chartSeries3,
                    timestamps: samples.map(\.timestamp), valueFormatter: NordicPerformanceChartCard.formatPercent)
                LazyVGrid(columns: VMCharts.grid, spacing: 12) {
                    guestCPU
                    guestMemory
                    VMCharts.network(samples, scope: "all interfaces but lo")
                    VMCharts.disk(read: samples.map(\.readBps), write: samples.map(\.writeBps), timestamps: samples.map(\.timestamp),
                                  totals: nil, scope: "whole disks, from /proc/diskstats")
                }
            } else {
                VMGuestStatePanel(appState: appState, telemetry: telemetry, vm: vm, state: state, onConfigure: onConfigure)
            }
        }
    }
}

/// Why SSH isn't available (or not yet), with what to do.
struct VMGuestStatePanel: View {
    @ObservedObject var appState: AppState
    @ObservedObject var telemetry: VMTelemetry
    let vm: VMSummary
    let state: VMGuestState
    var onConfigure: () -> Void
    @State private var actionProblem: String?
    @State private var copied = false

    private var icon: String {
        switch state {
        case .connecting: return "arrow.triangle.2.circlepath"
        case .connected, .noProcStats: return "checkmark.circle"
        case .failed, .keyProblem, .setupProblem: return "exclamationmark.triangle"
        default: return "info.circle"
        }
    }

    private var tone: Color {
        switch state {
        case .failed, .keyProblem, .setupProblem: return NordicTheme.statusAmber
        case .connected, .noProcStats: return NordicTheme.statusGreen
        default: return NordicTheme.secondaryText
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                if state == .connecting {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: icon).foregroundStyle(tone).font(.system(size: 16))
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(state.title).font(.system(size: 13, weight: .semibold))
                    Text(state.detail).font(.system(size: 12)).foregroundStyle(NordicTheme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                    if let actionProblem {
                        Text(actionProblem).font(.system(size: 11)).foregroundStyle(NordicTheme.statusRed)
                    }
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: 8) {
                if case .failed(let failure) = state, failure.kind == .hostKeyChanged {
                    Button("Forget Host Key") {
                        do { try telemetry.forgetHostKey(vm.id) } catch { actionProblem = error.localizedDescription }
                    }
                    .accessibilityIdentifier(AccessibilityID.vmGuestForgetHostKey)
                }
                if showsSetup {
                    Button("Configure Guest Access…", action: onConfigure)
                        .accessibilityIdentifier(AccessibilityID.vmGuestConfigure)
                    Button(copied ? "Copied" : "Copy Låda's Public Key") { copyKey() }
                        .help("Copies the line to add to the guest user's ~/.ssh/authorized_keys")
                        .accessibilityIdentifier(AccessibilityID.vmGuestCopyKey)
                }
                if case .failed = state {
                    Button("Try Again") { telemetry.retryNow(vm.id) }
                        .accessibilityIdentifier(AccessibilityID.vmGuestRetry)
                }
            }
            .controlSize(.small)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .nordicSurface()
        .accessibilityIdentifier(AccessibilityID.vmGuestState)
    }

    private var showsSetup: Bool {
        switch state {
        case .noUser, .setupProblem: return true
        case .failed(let failure): return failure.kind == .keyRefused || failure.kind == .refused
        default: return false
        }
    }

    private func copyKey() {
        do {
            let line = try appState.quickInstallPublicKey()
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(line, forType: .string)
            copied = true
        } catch {
            actionProblem = error.localizedDescription
        }
    }
}

/// Terminal tab: the PTY terminal running `ssh -t` with Låda's key.
struct VMTerminalTab: View {
    @ObservedObject var appState: AppState
    @ObservedObject var telemetry: VMTelemetry
    @ObservedObject var workspace: VMWorkspace
    let vm: VMSummary
    var onConfigure: () -> Void

    var body: some View {
        Group {
            switch telemetry.endpoint(for: vm.id) {
            case .success(let endpoint):
                VStack(spacing: 0) {
                    if case .failed = telemetry.guestState(for: vm.id) {
                        VMGuestStatePanel(appState: appState, telemetry: telemetry, vm: vm, state: telemetry.guestState(for: vm.id),
                                          onConfigure: onConfigure)
                            .padding([.horizontal, .bottom], 16)
                    }
                    InteractiveTerminalView(
                        target: .ssh(name: vm.name, user: endpoint.user,
                                     executablePath: appState.vmGuestShell is MockVMGuestShell ? nil : VMSSHCommand.sshPath,
                                     arguments: (try? VMSSHCommand.terminal(endpoint)) ?? []),
                        executablePath: nil, session: workspace.terminal)
                }
            case .failure(let error):
                ScrollView {
                    VMGuestStatePanel(appState: appState, telemetry: telemetry, vm: vm, state: error.state, onConfigure: onConfigure)
                        .padding(16)
                }
            }
        }
        .accessibilityIdentifier(AccessibilityID.vmTerminalTab)
    }
}

/// Files tab: the container file browser over `ssh` and `scp`.
struct VMFilesTab: View {
    @ObservedObject var appState: AppState
    @ObservedObject var telemetry: VMTelemetry
    @ObservedObject var workspace: VMWorkspace
    let vm: VMSummary
    var onConfigure: () -> Void

    var body: some View {
        Group {
            let state = telemetry.guestState(for: vm.id)
            switch telemetry.endpoint(for: vm.id) {
            case .success(let endpoint) where !Self.blocks(state):
                ContainerFileBrowserView(appState: appState,
                                         target: FileBrowserTarget(execID: vm.id.uuidString, name: vm.name, isRunning: true, ssh: endpoint),
                                         state: workspace.files)
            case .success:
                ScrollView {
                    VMGuestStatePanel(appState: appState, telemetry: telemetry, vm: vm, state: state, onConfigure: onConfigure).padding(16)
                }
            case .failure(let error):
                ScrollView {
                    VMGuestStatePanel(appState: appState, telemetry: telemetry, vm: vm, state: error.state, onConfigure: onConfigure).padding(16)
                }
            }
        }
        .accessibilityIdentifier(AccessibilityID.vmFilesTab)
    }

    /// Browsing waits for the first connection, and stops on a failed one.
    static func blocks(_ state: VMGuestState) -> Bool {
        switch state {
        case .connecting, .failed: return true
        default: return false
        }
    }
}

/// Logs tab: the guest's serial console (`console.log` in the bundle, when it's turned on).
struct VMLogsTab: View {
    @ObservedObject var workspace: VMWorkspace
    @ObservedObject var logs: ContainerLogsState
    let vm: VMSummary
    let config: VMConfig
    var onConfigure: () -> Void

    init(workspace: VMWorkspace, vm: VMSummary, config: VMConfig, onConfigure: @escaping () -> Void) {
        self.workspace = workspace
        self.logs = workspace.logs
        self.vm = vm
        self.config = config
        self.onConfigure = onConfigure
    }

    /// The last 512 KB (the log itself is capped; this keeps the viewer quick).
    static let tailBytes = 512 * 1024

    private var url: URL { VMBundle(url: vm.bundleURL).consoleLogURL }

    var body: some View {
        Group {
            if !config.serialLog && !FileManager.default.fileExists(atPath: url.path) {
                NordicEmptyState(icon: .activity, title: "Serial Console Log Is Off",
                                 description: "Turn on “Serial console log” in Configure → Options to keep what the guest writes to its serial console (boot messages, kernel errors) in the VM's bundle.",
                                 primaryActionTitle: "Configure…", onPrimaryAction: onConfigure)
                    .padding(16)
            } else {
                NordicLogViewer(rawLogText: logs.text.isEmpty ? "No serial console output yet." : logs.text,
                                searchText: $logs.searchText, isPaused: $logs.isPaused, autoScroll: $logs.autoScroll,
                                onRefresh: { reload() })
            }
        }
        .accessibilityIdentifier(AccessibilityID.vmLogsTab)
        .task(id: vm.state) {
            reload()
            while vm.state == .running && !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                if !logs.isPaused { reload() }
            }
        }
    }

    private func reload() {
        let text = Self.tail(of: url, bytes: Self.tailBytes)
        if text != logs.text { logs.text = text }
    }

    static func tail(of url: URL, bytes: Int) -> String {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return "" }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        try? handle.seek(toOffset: size > UInt64(bytes) ? size - UInt64(bytes) : 0)
        let data = (try? handle.readToEnd()) ?? Data()
        var text = String(decoding: data, as: UTF8.self)
        if size > UInt64(bytes), let firstLine = text.firstIndex(of: "\n") { text = String(text[text.index(after: firstLine)...]) }
        return text
    }
}
