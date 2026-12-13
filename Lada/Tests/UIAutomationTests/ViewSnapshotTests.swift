import XCTest
import SwiftUI
import AppKit
@testable import Lada

/// Opt-in visual snapshots for reviewing the UI without launching the app (skipped unless
/// `LADA_SNAPSHOT_DIR` is set):
///
///     LADA_SNAPSHOT_DIR=/tmp/lada-shots swift test --filter ViewSnapshotTests
///
/// Views are hosted in an off-screen window (so AppKit-backed controls such as Form, List and
/// TextEditor render too) against the mock runtime, in light and dark appearance.
@MainActor
final class ViewSnapshotTests: XCTestCase {
    private func outputDirectory() throws -> URL {
        guard let dir = ProcessInfo.processInfo.environment["LADA_SNAPSHOT_DIR"], !dir.isEmpty else {
            throw XCTSkip("Set LADA_SNAPSHOT_DIR to write PNG snapshots.")
        }
        let url = URL(fileURLWithPath: dir, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Persisted UI choices the snapshots depend on, set explicitly so a value left in the
    /// defaults by an earlier run (or another test) never changes the PNGs.
    static func useSnapshotDefaults(_ preferences: AppPreferences) {
        preferences.sidebarLibraryCollapsed = false
        preferences.networksShowMap = false
        preferences.defaultLandingSectionRaw = NavigationSection.overview.rawValue
        preferences.appearanceModeRaw = AppAppearanceMode.system.rawValue
        preferences.uiDensityModeRaw = UIDensityMode.comfortable.rawValue
        preferences.accentThemeChoiceRaw = AccentThemeChoice.nordicFjord.rawValue
        preferences.enableExperimentalPathMasking = false
    }

    /// Runs without `LADA_SNAPSHOT_DIR`: the defaults above win over whatever is stored.
    func testSnapshotStateIgnoresStoredUIChoices() async {
        let keys = ["lada.sidebar.libraryCollapsed", "lada.uiDensityMode", "lada.accentThemeChoice"]
        let saved = keys.map { UserDefaults.standard.object(forKey: $0) }
        defer {
            for (key, value) in zip(keys, saved) {
                if let value { UserDefaults.standard.set(value, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
            }
        }
        UserDefaults.standard.set(true, forKey: "lada.sidebar.libraryCollapsed")
        UserDefaults.standard.set(UIDensityMode.compact.rawValue, forKey: "lada.uiDensityMode")
        UserDefaults.standard.set(AccentThemeChoice.lingonberry.rawValue, forKey: "lada.accentThemeChoice")
        let preferences = AppPreferences()
        Self.useSnapshotDefaults(preferences)
        XCTAssertFalse(preferences.sidebarLibraryCollapsed)
        XCTAssertEqual(preferences.uiDensityModeRaw, UIDensityMode.comfortable.rawValue)
        XCTAssertEqual(AccentThemeChoice.current, .nordicFjord)
    }

    private func makeAppState() async -> AppState {
        let preferences = AppPreferences()
        preferences.hasCompletedFirstLaunchSetup = true
        Self.useSnapshotDefaults(preferences)
        let state = AppState(preferences: preferences, injectedService: MockContainerRuntimeService())
        // The mock's Mac, signed: snapshots never show the machine they were taken on, and the
        // This Mac card agrees with the host details Settings shows from the mock runtime.
        let host = state.hostEnvironment
        state.hostCapabilitiesProbe = { runtime in
            HostCapabilities(
                chip: host.cpuBrandString, isAppleSilicon: host.isAppleSilicon,
                macOSMajor: host.macOSMajorVersion, macOSMinor: host.macOSMinorVersion, macOSPatch: host.macOSPatchVersion,
                processorCount: host.processorCount, physicalMemoryBytes: host.physicalMemoryBytes,
                virtualizationSupported: true, hasVirtualizationEntitlement: true,
                nestedVirtualizationSupported: host.supportsNestedVirtualizationChip, rosetta: .installed,
                maxVMCPUs: host.processorCount, maxVMMemoryBytes: max(host.physicalMemoryBytes, 8 * 1_073_741_824) - 4 * 1_073_741_824,
                runtimeVersion: runtime)
        }
        state.refreshHostCapabilities()
        // The mock's VM bundles aren't on disk: a fixed sample stands in for their measured size.
        state.vmBundleDiskProbe = { bundles in bundles.isEmpty ? nil : 23_600_000_000 }
        if state.hostCapabilities?.processorCount != host.processorCount || state.hostCapabilities?.physicalMemoryBytes != host.physicalMemoryBytes {
            XCTFail("snapshots must use the mock's Mac, not probe the real one")
        }
        await state.refreshAll(isUserInitiated: false)
        for _ in 0..<12 {
            try? await Task.sleep(for: .milliseconds(40))
            await state.sampleAllRunningContainersTelemetry()
        }
        return state
    }

    private func snapshot<V: View>(_ view: V, name: String, size: CGSize = CGSize(width: 1100, height: 760), settle: TimeInterval = 0.4) throws {
        let dir = try outputDirectory()
        for (suffix, appearance) in [("light", NSAppearance.Name.aqua), ("dark", NSAppearance.Name.darkAqua)] {
            let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: appearance)
            let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
            host.frame = CGRect(origin: .zero, size: size)
            window.contentView = host
            window.orderBack(nil)
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(settle))
            host.layoutSubtreeIfNeeded()
            guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { continue }
            host.cacheDisplay(in: host.bounds, to: rep)
            let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
            try png.write(to: dir.appendingPathComponent("\(name)-\(suffix).png"))
            window.orderOut(nil)
        }
    }

    /// The whole window, title bar and toolbar included (SwiftUI's `.toolbar` bridged into it).
    private func windowSnapshot<V: View>(_ view: V, title: String, name: String, size: CGSize) throws {
        let dir = try outputDirectory()
        for (suffix, appearance) in [("light", NSAppearance.Name.aqua), ("dark", NSAppearance.Name.darkAqua)] {
            let controller = NSHostingController(rootView: view)
            controller.sceneBridgingOptions = [.toolbars]
            let window = NSWindow(contentViewController: controller)
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            window.toolbarStyle = .unifiedCompact
            window.title = title
            window.appearance = NSAppearance(named: appearance)
            window.setContentSize(size)
            window.orderBack(nil)
            RunLoop.main.run(until: Date().addingTimeInterval(0.8))
            let frameView = try XCTUnwrap(window.contentView?.superview)
            let rep = try XCTUnwrap(frameView.bitmapImageRepForCachingDisplay(in: frameView.bounds))
            frameView.cacheDisplay(in: frameView.bounds, to: rep)
            try XCTUnwrap(rep.representation(using: .png, properties: [:]))
                .write(to: dir.appendingPathComponent("\(name)-\(suffix).png"))
            window.orderOut(nil)
        }
    }

    /// Activity with saved history, a failure and a verified log; Settings → General with the
    /// Activity Log retention (tall, so the section shows).
    func testActivitySnapshots() async throws {
        _ = try outputDirectory()
        let state = await makeAppState()
        state.recordActivity(category: "Images", title: "Delete 1 image", detail: "Deleted 'alpine:3.20'.",
                             redactedCommand: "container image delete alpine:3.20", durationMs: 412)
        state.recordActivity(category: "Registries", title: "Login Registry ghcr.io", detail: "Authenticated as 'demo'.",
                             redactedCommand: "container registry login --username demo --password-stdin ghcr.io", durationMs: 1_204)
        state.recordActivity(category: "Volumes", title: "Delete Volume data", detail: "Volume 'data' is in use by 'web'.",
                             redactedCommand: "container volume delete data", outcome: .failure, durationMs: 88)
        state.selectedSection = .activity
        // Loaded before the snapshot: the snapshot's run loop can't finish the page's own load.
        let model = ActivityLogModel(log: state.activityLog)
        await model.reload()
        await model.verify()
        try snapshot(ActivityView(appState: state, model: model).nordicPageBackground(), name: "activity",
                     size: CGSize(width: 1170, height: 760))
        try snapshot(SettingsView(appState: state, initialTab: "general"), name: "settings-general-activity",
                     size: CGSize(width: 1100, height: 1300))
    }

    /// Settings → System & Runtime: Default DNS for Containers with saved values (container
    /// 1.7.1), and greyed out on 1.7.0.
    func testContainerDNSSnapshots() async throws {
        _ = try outputDirectory()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lada-snap-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("config.toml")
        try "[container.dns]\nnameservers = [\"1.1.1.1\", \"2606:4700:4700::1111\"]\nsearchDomains = [\"corp.example.com\"]\noptions = [\"ndots:2\", \"timeout:1\"]\n"
            .write(to: url, atomically: true, encoding: .utf8)
        let state = await makeAppState()
        state.containerConfigURL = url
        try snapshot(ContainerDNSDefaultsCard(appState: state).padding(20).frame(width: 760).nordicPageBackground(),
                     name: "settings-runtime-container-dns", size: CGSize(width: 760, height: 560))
        try snapshot(SettingsView(appState: state, initialTab: "runtime"), name: "settings-runtime-tall",
                     size: CGSize(width: 1100, height: 1900))

        let old = MockContainerRuntimeService()
        let base = old.simulatedInstallation
        old.simulatedInstallation = RuntimeInstallation(
            isInstalled: true, executablePath: base.executablePath, installRootPath: base.installRootPath,
            appRootPath: base.appRootPath, cliVersion: SemanticVersion(major: 1, minor: 7, patch: 0),
            rawVersionString: "1.7.0", buildType: base.buildType, commitHash: base.commitHash,
            helperPluginsPresent: true, defaultKernelInstalled: true, kernelBinaryPath: base.kernelBinaryPath)
        let oldState = AppState(preferences: AppPreferences(), injectedService: old)
        await oldState.refreshAll(isUserInitiated: false)
        oldState.containerConfigURL = dir.appendingPathComponent("none.toml")
        try snapshot(ContainerDNSDefaultsCard(appState: oldState).padding(20).frame(width: 760).nordicPageBackground(),
                     name: "settings-runtime-container-dns-unsupported", size: CGSize(width: 760, height: 520))
    }

    func testSettingsSnapshots() async throws {
        _ = try outputDirectory()
        let state = await makeAppState()
        await seedVMImageLibrary(state)
        await seedVMNetworks(state)
        for tab in ["general", "runtime", "resources", "vmImages", "appearance", "notifications", "diagnostics", "advanced", "about"] {
            try snapshot(SettingsView(appState: state, initialTab: tab), name: "settings-\(tab == "vmImages" ? "vm-images" : tab)")
        }
    }

    /// Two private VM networks (mock only), the shared one used by the stopped Linux VM.
    @discardableResult
    private func seedVMNetworks(_ state: AppState) async -> VMNetwork? {
        let lab = try? state.vmNetworks.add(name: "lab", subnet: "192.168.70.0/24", internetAccess: true, containerSubnets: [])
        _ = try? state.vmNetworks.add(name: "isolated", subnet: "10.20.0.0/24", internetAccess: false, containerSubnets: [])
        let vms = state.virtualMachines
        if let lab, let linux = vms.machines.first(where: { $0.kind == .linux }), var config = linux.config {
            if linux.state.isActive { try? await vms.forceStop(id: linux.id) }
            config.network = .privateNetwork(lab.id)
            try? await vms.updateConfig(config)
        }
        return lab
    }

    /// Configure… for the running Linux VM (read-only), then stopped on the lab network (editable),
    /// and the macOS VM with its saved state (only the name and Start when Låda opens).
    func testVMConfigureSnapshots() async throws {
        _ = try outputDirectory()
        let state = await makeAppState()
        let vms = state.virtualMachines
        let size = CGSize(width: 680, height: 760)
        let running = try XCTUnwrap(vms.machines.first { $0.kind == .linux })
        try snapshot(VMConfigureSheet(appState: state, vm: running, config: try XCTUnwrap(running.config), onClose: {}),
                     name: "sheet-vm-configure-running", size: size)
        await seedVMNetworks(state)
        let stopped = try XCTUnwrap(vms.machine(running.id))
        try snapshot(VMConfigureSheet(appState: state, vm: stopped, config: try XCTUnwrap(stopped.config), onClose: {}),
                     name: "sheet-vm-configure", size: size)
        let mac = try XCTUnwrap(vms.machines.first { $0.kind == .macOS })
        try snapshot(VMConfigureSheet(appState: state, vm: mac, config: try XCTUnwrap(mac.config), onClose: {}),
                     name: "sheet-vm-configure-saved-state", size: size)
        try snapshot(VMNetworkEditorSheet(appState: state) { _ in }, name: "sheet-new-vm-network", size: CGSize(width: 520, height: 520))
        try snapshot(VMNetworksCard(appState: state).padding(20).nordicPageBackground(), name: "settings-vm-networks",
                     size: CGSize(width: 820, height: 260))
        state.selectedSection = .virtualMachines
        state.selectedVirtualMachineID = running.id
        try snapshot(MainWindowView(appState: state), name: "main-vm-configure-button", size: CGSize(width: 1400, height: 900))
    }

    /// A library in its everyday state (mock only): two downloaded images and a custom ISO.
    private func seedVMImageLibrary(_ state: AppState) async {
        _ = try? await state.vmImages.download(catalogID: "ubuntu-24.04-server")
        _ = try? await state.vmImages.download(catalogID: "macos-15.6.1-24G90")
        _ = try? await state.vmImages.addCustom(url: URL(fileURLWithPath: "/Users/demo/ISOs/alpine-3.21-aarch64.iso"))
    }

    /// Varied, realistic-looking samples (snapshot only) so curves, axis labels and the
    /// peak/average footer are visible; the mock's counters grow linearly and plot flat.
    private func injectVariedTelemetry(into state: AppState) {
        let now = Date()
        func sample(_ i: Int) -> ContainerPerformanceSample {
            let t = Double(i)
            return ContainerPerformanceSample(
                timestamp: now.addingTimeInterval(-Double(149 - i) * 2),
                cpuPercent: 18 + 12 * sin(t / 9) + (i % 37 == 0 ? 35 : 0),
                memoryUsageBytes: UInt64(160_000_000 + 20_000_000 * sin(t / 25)),
                memoryLimitBytes: 1_073_741_824,
                memoryPercent: 15 + 2 * sin(t / 25),
                networkRxRateBps: max(0, 60_000 + 50_000 * sin(t / 7)),
                networkTxRateBps: max(0, 25_000 + 20_000 * cos(t / 11)),
                diskReadRateBps: i % 29 < 3 ? 2_400_000 : 40_000,
                diskWriteRateBps: max(0, 300_000 + 250_000 * sin(t / 13)),
                numProcesses: 4,
                cpuCoresUsed: (18 + 12 * sin(t / 9)) / 50,
                allocatedCPUs: 2
            )
        }
        let series = (0..<150).map(sample)
        for c in state.containers where c.state == .running {
            state.containerTelemetryHistory[c.id] = series
        }
        state.systemTelemetryHistory = series
    }

    func testMainWindowSnapshots() async throws {
        _ = try outputDirectory()
        let state = await makeAppState()
        injectVariedTelemetry(into: state)
        await seedVMImageLibrary(state)
        for section in NavigationSection.allCases {
            state.selectedSection = section
            let slug = section.rawValue.lowercased().replacingOccurrences(of: " ", with: "-")
            try snapshot(MainWindowView(appState: state), name: "main-\(slug)", size: CGSize(width: 1400, height: 900))
        }
        // Container inspector for the running mock container.
        state.selectedSection = .containers
        state.selectedContainerID = state.containers.first { $0.state == .running }?.id
        try snapshot(MainWindowView(appState: state), name: "main-container-detail", size: CGSize(width: 1400, height: 900))
        // Virtual Machines with the mock's running Linux VM selected (guest mount commands).
        state.selectedSection = .virtualMachines
        state.selectedVirtualMachineID = state.virtualMachines.machines.first { $0.kind == .linux }?.id
        try snapshot(MainWindowView(appState: state), name: "main-vm-linux-detail", size: CGSize(width: 1400, height: 900))
        try createVMSheetSnapshots(state)
        try networkMapSnapshot(state, name: "main-networks-map")
        // The sidebar with the Library group folded, the open page inside it.
        let collapsed = state.preferences.sidebarLibraryCollapsed
        defer { state.preferences.sidebarLibraryCollapsed = collapsed }
        state.selectedSection = .vmLibrary
        state.preferences.sidebarLibraryCollapsed = false
        try snapshot(MainWindowView(appState: state), name: "main-sidebar-library-expanded", size: CGSize(width: 1400, height: 900))
        state.preferences.sidebarLibraryCollapsed = true
        try snapshot(MainWindowView(appState: state), name: "main-sidebar-library-collapsed", size: CGSize(width: 1400, height: 900))
        // The update prompt with the mock updater's sample release, downloaded and verified.
        await state.updates.check(userInitiated: true)
        try snapshot(UpdatePromptView(updates: state.updates), name: "sheet-update-ready", size: CGSize(width: 520, height: 520))
    }

    /// The Networks page as a map (the mock's networks, containers, machine and VMs).
    private func networkMapSnapshot(_ state: AppState, name: String) throws {
        let showMap = state.preferences.networksShowMap
        defer { state.preferences.networksShowMap = showMap }
        state.selectedSection = .networks
        state.preferences.networksShowMap = true
        try snapshot(MainWindowView(appState: state), name: name, size: CGSize(width: 1400, height: 900), settle: 1.0)
    }

    /// The map with three networks where no order puts every shared pair side by side: one line
    /// crosses a wire it isn't on and hops over it (snapshot data only).
    func testNetworkMapCrossingSnapshot() async throws {
        _ = try outputDirectory()
        let state = await makeAppState()
        func attach(_ net: String, _ ip: String) -> ContainerNetworkAttachment {
            ContainerNetworkAttachment(network: net, hostname: "h", ipv4Address: ip, ipv4Gateway: "")
        }
        func box(_ id: String, _ nets: [ContainerNetworkAttachment]) -> ContainerModel {
            ContainerModel(id: id, imageReference: "alpine:3.22", state: .running,
                           configuration: ContainerConfigurationModel(configuredNetworks: nets.map(\.network)), networks: nets)
        }
        state.networks = [
            NetworkModel(id: "default", ipv4Subnet: "192.168.64.0/24", ipv4Gateway: "192.168.64.1", isBuiltin: true),
            NetworkModel(id: "backend-net", ipv4Subnet: "192.168.65.0/24", ipv4Gateway: "192.168.65.1"),
            NetworkModel(id: "data-net", mode: "hostOnly", ipv4Subnet: "192.168.66.0/24", ipv4Gateway: "192.168.66.1")
        ]
        state.containers = [
            box("web", [attach("default", "192.168.64.2/24"), attach("data-net", "192.168.66.2/24")]),
            box("api", [attach("default", "192.168.64.3/24"), attach("backend-net", "192.168.65.3/24")]),
            box("db", [attach("backend-net", "192.168.65.4/24"), attach("data-net", "192.168.66.4/24")]),
            box("worker", [attach("backend-net", "192.168.65.5/24")])
        ]
        try networkMapSnapshot(state, name: "main-networks-map-crossing")
    }

    /// Containers with two folders (one holding a container and a whole stack, one collapsed), an
    /// empty folder and loose rows, then filtered to stopped containers (snapshot data only).
    func testContainerFolderSnapshots() async throws {
        _ = try outputDirectory()
        let state = await makeAppState()
        func box(_ id: String, _ image: String, _ running: Bool, stack: String? = nil, service: String? = nil) -> ContainerModel {
            var labels: [String: String] = [:]
            if let stack { labels["com.lada.compose.project"] = stack }
            if let service { labels["com.lada.compose.service"] = service }
            return ContainerModel(id: id, imageReference: image, state: running ? .running : .stopped,
                                  configuration: ContainerConfigurationModel(labels: labels))
        }
        state.containers = [
            box("api-gateway", "docker.io/library/nginx:1.27-alpine", true),
            box("shop-web", "docker.io/library/nginx:1.27-alpine", true, stack: "shop", service: "web"),
            box("shop-db", "docker.io/library/postgres:17-alpine", false, stack: "shop", service: "db"),
            box("redis-cache", "docker.io/library/redis:7-alpine", true),
            box("scratchpad", "docker.io/library/alpine:3.22", false),
            box("metrics", "docker.io/prom/prometheus:latest", true)
        ]
        let folders = state.containerFolders
        let web = try XCTUnwrap(folders.addFolder(named: "Web Shop"))
        let infra = try XCTUnwrap(folders.addFolder(named: "Infrastructure"))
        _ = try XCTUnwrap(folders.addFolder(named: "Experiments"))
        folders.move("api-gateway", to: web.id)
        folders.move(ContainerFolderLayout.itemID(stack: "shop"), to: web.id)
        folders.move("redis-cache", to: infra.id)
        folders.move("metrics", to: infra.id)
        folders.setCollapsed(infra.id, true)
        state.selectedSection = .containers
        state.selectedContainerID = "api-gateway"
        try snapshot(MainWindowView(appState: state), name: "main-containers-folders", size: CGSize(width: 1400, height: 900))
        // With a filter on, only folders with matching rows show (no empty Experiments).
        try snapshot(ContainersView(appState: state, stateFilter: .stopped).nordicPageBackground(),
                     name: "containers-folders-filtered", size: CGSize(width: 1100, height: 760))
    }

    /// VM Overview with a VM downloading its image (42 %) and some VM activity, then with no VMs.
    /// Virtual Machines with two folders (one collapsed), a VM outside them, a drop onto a folder
    /// in progress and a folder being renamed; VM Overview grouped by folder.
    func testVMFolderSnapshots() async throws {
        _ = try outputDirectory()
        let state = await makeAppState()
        let vms = state.virtualMachines
        let linux = try XCTUnwrap(vms.machines.first { $0.kind == .linux })
        let mac = try XCTUnwrap(vms.machines.first { $0.kind == .macOS })
        if linux.state.isActive { try await vms.forceStop(id: linux.id) }
        let ci = try await vms.duplicate(id: linux.id, newName: "ubuntu-ci")
        let scratch = try await vms.duplicate(id: linux.id, newName: "scratch")
        try await vms.start(id: linux.id)
        let folders = state.vmFolders
        let lab = try XCTUnwrap(folders.addFolder(named: "Linux Lab"))
        let release = try XCTUnwrap(folders.addFolder(named: "macOS Testing"))
        folders.move(linux.id, to: lab.id)
        folders.move(ci, to: lab.id)
        folders.move(mac.id, to: release.id)
        folders.setCollapsed(release.id, true)
        _ = scratch
        state.selectedVirtualMachineID = linux.id
        state.selectedSection = .virtualMachines
        try snapshot(MainWindowView(appState: state), name: "main-vms-folders", size: CGSize(width: 1400, height: 900))
        try snapshot(VirtualMachinesView(appState: state, dropTarget: .folder(release.id)).nordicPageBackground(),
                     name: "vms-folders-drop", size: CGSize(width: 1100, height: 760))
        try snapshot(VirtualMachinesView(appState: state, renamingFolderID: lab.id).nordicPageBackground(),
                     name: "vms-folders-rename", size: CGSize(width: 1100, height: 760))
        state.selectedSection = .vmOverview
        try snapshot(MainWindowView(appState: state), name: "main-vm-overview-folders", size: CGSize(width: 1400, height: 1000))
    }

    func testVMOverviewSnapshots() async throws {
        _ = try outputDirectory()
        let state = await makeAppState()
        await seedVMImageLibrary(state)
        await addDownloadingVM(state)
        state.selectedSection = .vmOverview
        try snapshot(MainWindowView(appState: state), name: "main-vm-overview-attention", size: CGSize(width: 1400, height: 900))
        finishDownloadingVM(state)
        for vm in state.virtualMachines.machines {
            if vm.state.isActive { try? await state.virtualMachines.forceStop(id: vm.id) }
            try? await state.virtualMachines.delete(id: vm.id)
        }
        await state.refreshVMDiskUsage()
        state.activityEvents.removeAll()
        try snapshot(MainWindowView(appState: state), name: "main-vm-overview-empty", size: CGSize(width: 1400, height: 900))
    }

    /// A third VM created from the mock's Fedora image, its download at 42 % (the download keeps
    /// running until `finishDownloadingVM`), and a pause and resume of the Linux VM so Activity has
    /// VM entries (snapshot data only).
    private func addDownloadingVM(_ state: AppState) async {
        let vms = state.virtualMachines
        guard let images = state.vmImages as? MockVMImageService else { return XCTFail("snapshots use the mock image service") }
        images.downloadDuration = .seconds(600)
        let config = VMConfig(id: UUID(uuidString: "7A1F0C55-2B1E-4B7A-9C11-000000000003")!, name: "fedora-ws", kind: .linux,
                              cpus: 2, memoryMB: 4096, diskGB: 48, shares: [], rosetta: true, clipboard: true,
                              installerPath: nil, displayWidth: 1920, displayHeight: 1200)
        Task { try? await state.vmCreation.create(config, image: .catalog(Self.downloadingImage)) }
        for _ in 0..<100 where vms.machine(config.id)?.state != .downloading {
            try? await Task.sleep(for: .milliseconds(10))
        }
        images.reportProgress(catalogID: Self.downloadingImage, 0.42)
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(vms.machine(config.id)?.progress, 0.42)
        if let linux = vms.machines.first(where: { $0.kind == .linux && $0.state == .running }) {
            await VMActions.run(state, "Pause VM \(linux.name)") {
                try await vms.pause(id: linux.id)
                return "Paused “\(linux.name)”."
            }
            await VMActions.run(state, "Resume VM \(linux.name)") {
                try await vms.resume(id: linux.id)
                return "Resumed “\(linux.name)”."
            }
        }
        await state.refreshVMDiskUsage()
    }

    private static let downloadingImage = "fedora-workstation-43"

    private func finishDownloadingVM(_ state: AppState) {
        state.vmImages.cancelDownload(catalogID: Self.downloadingImage)
    }

    /// The New Virtual Machine wizard, one PNG per step (a Linux VM from the mock's Ubuntu image),
    /// plus the System step for macOS with Apple's restore images.
    private func createVMSheetSnapshots(_ state: AppState) throws {
        var model = VMWizardModel()
        model.name = "ubuntu-desktop"
        model.image = .catalog("ubuntu-26.04-desktop")
        if let lab = try? state.vmNetworks.add(name: "lab", subnet: "192.168.70.0/24", internetAccess: true, containerSubnets: []) {
            model.options.networkMode = .privateNetwork
            model.options.privateNetworkID = lab.id
        }
        model.options.serialLog = true
        let size = CGSize(width: 780, height: 640)
        for step in VMWizardModel.Step.allCases {
            model.goTo(step)
            try snapshot(CreateVMSheet(appState: state, model: model, onCancel: {}, onCreate: { _, _, _, _ in }),
                         name: "sheet-create-vm-\(step.title.lowercased())", size: size)
        }
        var mac = VMWizardModel()
        mac.kind = .macOS
        mac.name = "sequoia-test"
        mac.image = .catalog("macos-15.6.1-24G90")
        try snapshot(CreateVMSheet(appState: state, model: mac, onCancel: {}, onCreate: { _, _, _, _ in }),
                     name: "sheet-create-vm-system-macos", size: size)
        for step in VMWizardModel.Step.allCases where step != .system { mac.goTo(step) }
        mac.goTo(.options)
        mac.options.hiDPI = true
        mac.options.choosePreset("2560 × 1600")
        try snapshot(CreateVMSheet(appState: state, model: mac, onCancel: {}, onCreate: { _, _, _, _ in }),
                     name: "sheet-create-vm-options-macos", size: CGSize(width: 780, height: 900))
    }

    /// A forked snapshot tree on the mock Linux VM (mock only): Clean install → Dev tools →
    /// Before kernel update, a fork from Clean install (Docker setup → Docker + k3s) and one from
    /// Dev tools (Pentest tools, where the VM is now). Returns the VM and the snapshot to select.
    private func seedSnapshotTree(_ state: AppState) async throws -> (VMSummary, VMSnapshot) {
        let vms = try XCTUnwrap(state.virtualMachines as? MockVirtualMachineService)
        let linux = try XCTUnwrap(vms.machines.first { $0.kind == .linux })
        let clean = try await vms.takeSnapshot(id: linux.id, name: "Clean install", note: "Ubuntu 26.04 right after setup.")
        let dev = try await vms.takeSnapshot(id: linux.id, name: "Dev tools", note: "")
        try await vms.stop(id: linux.id)
        _ = try await vms.takeSnapshot(id: linux.id, name: "Before kernel update", note: "")
        try await vms.revert(id: linux.id, to: clean.id, current: .discard)
        _ = try await vms.takeSnapshot(id: linux.id, name: "Docker setup", note: "")
        let k3s = try await vms.takeSnapshot(id: linux.id, name: "Docker + k3s", note: "Single-node cluster with the lab manifests applied.")
        try await vms.revert(id: linux.id, to: dev.id, current: .discard)
        _ = try await vms.takeSnapshot(id: linux.id, name: "Pentest tools", note: "")
        try await vms.start(id: linux.id)
        // Snapshot only: the mock's snapshots aren't on disk to measure.
        for (index, snapshot) in (vms.machine(linux.id)?.snapshots.snapshots ?? []).enumerated() {
            vms.mockSnapshotSizes[snapshot.id] = VMStorageSize(allocatedBytes: 21_400_000_000, privateBytes: Int64(index + 1) * 610_000_000)
        }
        return (try XCTUnwrap(vms.machine(linux.id)), k3s)
    }

    /// VM page with the Snapshots section, the Snapshot Manager (a forked tree), Take Snapshot and
    /// Clone to New VM.
    func testVMSnapshotSnapshots() async throws {
        _ = try outputDirectory()
        let state = await makeAppState()
        let (vm, selected) = try await seedSnapshotTree(state)
        state.selectedSection = .virtualMachines
        state.selectedVirtualMachineID = vm.id
        try snapshot(MainWindowView(appState: state), name: "main-vm-snapshots", size: CGSize(width: 1400, height: 900))
        try snapshot(VMSnapshotManagerSheet(appState: state, id: vm.id, initialSelection: .snapshot(selected.id), onClose: {}),
                     name: "sheet-vm-snapshot-manager", size: CGSize(width: 980, height: 680), settle: 0.8)
        try snapshot(VMTakeSnapshotSheet(appState: state, vm: vm, onClose: {}),
                     name: "sheet-vm-take-snapshot", size: CGSize(width: 520, height: 420))
        try snapshot(VMCloneSnapshotSheet(appState: state, vmID: vm.id, snapshot: selected,
                                          size: VMStorageSize(allocatedBytes: 21_400_000_000, privateBytes: 3_050_000_000), onClose: { _ in }),
                     name: "sheet-vm-clone-snapshot", size: CGSize(width: 560, height: 460))
    }

    /// The VM display window's compact toolbar (the real window chrome, `.unifiedCompact`) and the
    /// USB menu's entries (an open menu can't be drawn off screen, so they render as a panel).
    /// The VM Library page whole (every distribution and the greyed Windows card), the Image
    /// Library's Security category and every stack template (the security ones last).
    func testSecurityAndDistributionSnapshots() async throws {
        _ = try outputDirectory()
        let state = await makeAppState()
        await seedVMImageLibrary(state)
        try snapshot(VMLibraryView(appState: state, title: "VM Library", layout: .cards).nordicPageBackground(),
                     name: "r7-vm-library", size: CGSize(width: 1180, height: 1700), settle: 0.8)
        try snapshot(ImageLibraryView(appState: state, category: .security).nordicPageBackground(),
                     name: "r7-image-library-security", size: CGSize(width: 1180, height: 820), settle: 0.8)
        try snapshot(StacksView(appState: state).nordicPageBackground(),
                     name: "r7-stack-templates", size: CGSize(width: 1180, height: 1950), settle: 0.8)
    }

    /// Quick Install: the wizard's System step with it on and greyed out, and Settings → Quick
    /// Install with the editor and the generated file.
    func testQuickInstallSnapshots() async throws {
        _ = try outputDirectory()
        let state = await makeAppState()
        await seedVMImageLibrary(state)
        let size = CGSize(width: 780, height: 1400)
        var on = VMWizardModel()
        on.name = "web-server"
        on.image = .catalog("ubuntu-26.04-server")
        on.quickInstall = QuickInstallDraft(enabled: true, username: "zeta", password: "correct horse", confirm: "correct horse")
        try snapshot(CreateVMSheet(appState: state, model: on, onCancel: {}, onCreate: { _, _, _, _ in }),
                     name: "r8-wizard-quick-install-on", size: size)
        var greyed = VMWizardModel()
        greyed.name = "debian-box"
        greyed.image = .catalog("debian-13-netinst")
        try snapshot(CreateVMSheet(appState: state, model: greyed, onCancel: {}, onCreate: { _, _, _, _ in }),
                     name: "r8-wizard-quick-install-greyed", size: size)
        // The fields sit below the image list in the scrolling step; shown on their own as well.
        let store = state.quickInstallProfiles
        let fields = VStack(alignment: .leading, spacing: 24) {
            VMQuickInstallFields(draft: .constant(on.quickInstall), support: QuickInstallSupport.support(forCatalogID: "ubuntu-26.04-server"),
                                 profiles: store.profiles(of: .autoinstall), defaultProfileID: store.defaultProfile(for: .autoinstall).id)
            Divider()
            VMQuickInstallFields(draft: .constant(QuickInstallDraft()), support: QuickInstallSupport.support(forCatalogID: "debian-13-netinst"),
                                 profiles: [], defaultProfileID: nil)
            VMQuickInstallFields(draft: .constant(QuickInstallDraft()), support: QuickInstallSupport.support(forCatalogID: "opensuse-leap-16.1"),
                                 profiles: [], defaultProfileID: nil)
        }
        .padding(20)
        .frame(width: 600, alignment: .topLeading)
        .nordicPageBackground()
        try snapshot(fields, name: "r8-wizard-quick-install-fields", size: CGSize(width: 600, height: 520))
        try snapshot(SettingsView(appState: state, initialTab: "quickInstall"), name: "r8-settings-quick-install",
                     size: CGSize(width: 1000, height: 900))
        var custom = QuickInstallProfile.builtIn(.kickstart)
        custom.id = UUID()
        custom.name = "Lab servers"
        custom.isBuiltIn = false
        custom.extraPackages = ["vim-enhanced", "tmux"]
        custom.extraConfig = "%post\necho lab > /etc/motd\n%end\n"
        try state.quickInstallProfiles.save(custom)
        try snapshot(QuickInstallSettingsView(appState: state, selectedID: custom.id, showPreview: true).padding(20).nordicPageBackground(),
                     name: "r8-settings-quick-install-preview", size: CGSize(width: 900, height: 1250), settle: 0.6)
    }

    /// R9: VM Overview with live charts, the VM page's tabs, and the SSH states. The numbers are the
    /// Sandbox's (mock processes and a mock guest), fed through the real sampling code.
    func testVMStatsSnapshots() async throws {
        _ = try outputDirectory()
        let state = await makeAppState()
        let service = try XCTUnwrap(state.virtualMachines as? MockVirtualMachineService)
        let id = MockVirtualMachineService.sampleLinuxAddress.id
        if service.machine(id)?.state.isActive == true { try await service.forceStop(id: id) }
        try await service.updateGuestAccess(id: id, access: VMGuestAccess(user: "zeta", port: 22, authorizedKey: QuickInstallSample.publicKey))
        let other = try await service.duplicate(id: id, newName: "build-runner")
        try await service.start(id: id)
        await state.refreshVMNetworkAddresses()
        let reader = try XCTUnwrap(state.vmProcessReader as? MockVMProcessReader)
        let telemetry = state.vmTelemetry
        telemetry.startsSampling = false
        let t0 = Date().addingTimeInterval(-300)
        var cpu: [Int32: Double] = [101: 0, 202: 0], read: [Int32: UInt64] = [101: 0, 202: 0], written: [Int32: UInt64] = [101: 0, 202: 0]
        for tick in 0..<150 {
            // The second VM starts a reading later, so each process is matched to its VM.
            if tick == 1 { try await service.start(id: other) }
            let wave = sin(Double(tick) / 9)
            cpu[101, default: 0] += 2 * (0.55 + 0.35 * wave)
            cpu[202, default: 0] += 2 * (0.25 + 0.2 * cos(Double(tick) / 5))
            read[101, default: 0] += UInt64(2_000_000 * (1.2 + wave))
            written[101, default: 0] += UInt64(900_000 * (1.1 - wave))
            read[202, default: 0] += 300_000
            written[202, default: 0] += UInt64(tick % 20 < 4 ? 6_000_000 : 150_000)
            func usage(_ pid: Int32, _ memory: UInt64) -> VMProcessUsage {
                VMProcessUsage(cpuNanoseconds: UInt64((cpu[pid] ?? 0) * 1e9), physFootprint: memory,
                               diskReadBytes: read[pid] ?? 0, diskWrittenBytes: written[pid] ?? 0)
            }
            let processes = tick < 1 ? [VMHostProcess(pid: 101, responsiblePID: 1, startTime: t0)]
                : [VMHostProcess(pid: 101, responsiblePID: 1, startTime: t0), VMHostProcess(pid: 202, responsiblePID: 1, startTime: t0.addingTimeInterval(1))]
            reader.set(processes, usages: [101: usage(101, 2_900_000_000 + UInt64(tick) * 4_000_000), 202: usage(202, 1_300_000_000)])
            await telemetry.tick(now: t0.addingTimeInterval(Double(tick) * 2))
        }
        state.selectedSection = .vmOverview
        try snapshot(MainWindowView(appState: state), name: "r9-vm-overview", size: CGSize(width: 1400, height: 1100))

        state.selectedSection = .virtualMachines
        state.selectedVirtualMachineID = id
        if case .success(let endpoint) = telemetry.endpoint(for: id) {
            let files = state.vmWorkspaces.workspace(for: id).files
            files.currentPath = "/home/zeta"
            files.entries = (try? await ContainerFileOperations(transport: VMSSHFileTransport(shell: state.vmGuestShell, endpoint: endpoint))
                .listDirectory("/home/zeta")) ?? []
        }
        for tab in VMWorkspace.Tab.allCases {
            state.vmWorkspaces.select(tab, for: id)
            try snapshot(MainWindowView(appState: state), name: "r9-vm-tab-\(tab.rawValue.lowercased())", size: CGSize(width: 1400, height: 1000),
                         settle: tab == .files ? 2.5 : 0.4)
        }

        // SSH states as the Overview tab and the Terminal tab show them.
        let vm = try XCTUnwrap(service.machine(id))
        let states: [VMGuestState] = [
            .noUser, .waitingForAddress,
            .failed(VMSSHFailure.classify(exitStatus: 255, stderr: "zeta@192.168.64.23: Permission denied (publickey).")),
            .failed(VMSSHFailure.classify(exitStatus: 255, stderr: "ssh: connect to host 192.168.64.23 port 22: Connection refused")),
            .failed(VMSSHFailure.classify(exitStatus: 255, stderr: "Host key verification failed.")),
            .noProcStats
        ]
        let panels = VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(states.enumerated()), id: \.offset) { _, guestState in
                VMGuestStatePanel(appState: state, telemetry: telemetry, vm: vm, state: guestState, onConfigure: {})
            }
        }
        .padding(20)
        .frame(width: 760, alignment: .topLeading)
        .nordicPageBackground()
        try snapshot(panels, name: "r9-ssh-states", size: CGSize(width: 760, height: 900))
        try await service.updateGuestAccess(id: other, access: nil)
        state.selectedVirtualMachineID = other
        state.vmWorkspaces.select(.terminal, for: other)
        try snapshot(MainWindowView(appState: state), name: "r9-vm-terminal-no-user", size: CGSize(width: 1400, height: 800))
        state.vmWorkspaces.select(.overview, for: other)
        try snapshot(MainWindowView(appState: state), name: "r9-vm-overview-tab-no-user", size: CGSize(width: 1400, height: 1000))

        let config = try XCTUnwrap(service.machine(id)?.config)
        try snapshot(VMConfigureSheet(appState: state, vm: try XCTUnwrap(service.machine(id)), config: config, onClose: {}),
                     name: "r9-configure-guest-access", size: CGSize(width: 680, height: 1500))
    }

    func testVMDisplayToolbarSnapshots() async throws {
        let dir = try outputDirectory()
        let state = await makeAppState()
        let service = try XCTUnwrap(state.virtualMachines as? MockVirtualMachineService)
        let id = MockVirtualMachineService.sampleLinuxAddress.id
        let images = FileManager.default.temporaryDirectory.appendingPathComponent("lada-usb-shots-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: images, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: images) }
        for (name, readOnly) in [("debian-12-netinst.iso", true), ("transfer-stick.img", false)] {
            let url = images.appendingPathComponent(name)
            try Data(count: 4096).write(to: url)
            _ = try await service.attachUSBDrive(id: id, path: url.path, readOnly: readOnly)
        }
        let vm = try XCTUnwrap(service.machine(id))
        try windowSnapshot(VMDisplayWindow(appState: state, id: id), title: vm.name, name: "vm-display-toolbar", size: CGSize(width: 900, height: 420))
        try snapshot(usbMenuPanel(state, vm), name: "vm-usb-menu-items", size: CGSize(width: 560, height: 300))
    }

    /// The USB menu with passed-through devices (a test-only source; the mock runtime lists none),
    /// and with the capability missing.
    func testVMUSBDeviceMenuSnapshots() async throws {
        _ = try outputDirectory()
        let keyboard = USBAccessory(id: 1, name: "Magic Keyboard", manufacturer: "Apple Inc.", vendorID: 0x05AC, productID: 0x029C)
        let reader = USBAccessory(id: 2, name: nil, manufacturer: nil, vendorID: 0x0BDA, productID: 0x0153)
        let vms = MockVirtualMachineService.withSampleMachines()
        let source = MockUSBAccessorySource(availability: .ready, accessories: [keyboard, reader])
        let preferences = AppPreferences()
        Self.useSnapshotDefaults(preferences)
        let state = AppState(preferences: preferences, injectedService: MockContainerRuntimeService(),
                             virtualMachineService: vms, usbAccessorySource: source)
        let id = MockVirtualMachineService.sampleLinuxAddress.id
        try await vms.attachUSBDevice(id: id, device: keyboard)
        try snapshot(usbMenuPanel(state, try XCTUnwrap(vms.machine(id))), name: "vm-usb-device-menu", size: CGSize(width: 560, height: 300))
        source.availability = .missingEntitlement
        try snapshot(usbMenuPanel(state, try XCTUnwrap(vms.machine(id))), name: "vm-usb-device-menu-no-capability", size: CGSize(width: 560, height: 300))
    }

    private func usbMenuPanel(_ state: AppState, _ vm: VMSummary) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            VMUSBMenuItems(appState: state, vm: vm)
        }
        .buttonStyle(.borderless)
        .padding(14)
        .frame(width: 560, height: 300, alignment: .topLeading)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    /// The README screenshots (Mock Sandbox data), written as `readme-<name>-<appearance>.png`.
    func testReadmeScreenshots() async throws {
        _ = try outputDirectory()
        let state = await makeAppState()
        injectVariedTelemetry(into: state)
        let size = CGSize(width: 1400, height: 900)
        let running = state.containers.first { $0.state == .running }
        if let running {
            // Snapshot only: the mock has no rootfs image on disk to measure.
            state.containerDisks[running.id] = ContainerDiskSnapshot.make(allocatedBytes: 226_000_000, logicalSizeBytes: 549_755_813_888, hostAvailableBytes: 229_000_000_000)
        }

        state.selectedSection = .overview
        try snapshot(MainWindowView(appState: state), name: "readme-overview", size: size)

        state.selectedSection = .containers
        state.selectedContainerID = running?.id
        try snapshot(MainWindowView(appState: state), name: "readme-containers-overview", size: size)

        if let running {
            let workspace = state.workspaces.workspace(for: running.id)
            workspace.tab = .files
            workspace.files.entries = (try? await ContainerFileOperations(runtime: state.runtimeService, containerID: running.id).listDirectory("/")) ?? []
            // Longer settle so the mock directory listing has loaded.
            try snapshot(MainWindowView(appState: state), name: "readme-container-files", size: size, settle: 2.5)
            state.workspaces.workspace(for: running.id).tab = .overview
        }

        state.selectedSection = .stacks
        state.stacks.useTemplate(ComposeStackTemplate.allTemplates[0])
        try snapshot(MainWindowView(appState: state), name: "readme-compose-stacks", size: size)

        state.selectedSection = .imageLibrary
        try snapshot(MainWindowView(appState: state), name: "readme-image-library", size: size)

        state.selectedSection = .dockerfileEditor
        try snapshot(MainWindowView(appState: state), name: "readme-dockerfile-editor", size: size)

        state.selectedSection = .machines
        state.selectedMachineID = state.machines.first?.id
        try snapshot(MainWindowView(appState: state), name: "readme-machines", size: size)

        state.selectedSection = .nodeGraph
        try snapshot(MainWindowView(appState: state), name: "readme-node-graph", size: size, settle: 1.5)

        try networkMapSnapshot(state, name: "readme-network-map")

        state.selectedSection = .virtualMachines
        state.selectedVirtualMachineID = state.virtualMachines.machines.first { $0.kind == .linux }?.id
        try snapshot(MainWindowView(appState: state), name: "readme-virtual-machines", size: size)

        await seedVMImageLibrary(state)
        var wizard = VMWizardModel()
        wizard.name = "ubuntu-desktop"
        wizard.image = .catalog("ubuntu-26.04-desktop")
        try snapshot(CreateVMSheet(appState: state, model: wizard, onCancel: {}, onCreate: { _, _, _, _ in }),
                     name: "readme-vm-wizard", size: CGSize(width: 780, height: 640))
        state.selectedSection = .vmLibrary
        try snapshot(MainWindowView(appState: state), name: "readme-vm-library", size: size)
        await addDownloadingVM(state)
        state.selectedSection = .vmOverview
        try snapshot(MainWindowView(appState: state), name: "readme-vm-overview", size: size)
        finishDownloadingVM(state)
        let (snapshotVM, selected) = try await seedSnapshotTree(state)
        try snapshot(VMSnapshotManagerSheet(appState: state, id: snapshotVM.id, initialSelection: .snapshot(selected.id), onClose: {}),
                     name: "readme-vm-snapshots", size: CGSize(width: 980, height: 680), settle: 0.8)
        XCTAssertEqual(state.hostCapabilities?.processorCount, state.hostEnvironment.processorCount, "snapshots must not probe the real Mac")
        XCTAssertEqual(state.hostCapabilities?.physicalMemoryBytes, state.hostEnvironment.physicalMemoryBytes, "snapshots must not probe the real Mac")
    }
}
