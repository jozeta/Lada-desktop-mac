import XCTest
@testable import Lada

/// The VM Overview page: tiles, attention items, the VM list and recent activity, from reported
/// state only.
@MainActor
final class VMOverviewModelTests: XCTestCase {
    private let gib: UInt64 = 1_073_741_824

    private func config(_ n: Int, _ name: String, _ kind: VMKind, cpus: Int = 4, memoryMB: Int = 4096,
                        pending: String? = nil) -> VMConfig {
        VMConfig(id: UUID(uuidString: "00000000-0000-0000-0000-00000000000\(n)")!, name: name, kind: kind,
                 cpus: cpus, memoryMB: memoryMB, diskGB: 64, shares: [], rosetta: false, clipboard: false,
                 installerPath: nil, displayWidth: 1920, displayHeight: 1200, pendingImageID: pending)
    }

    private func vm(_ config: VMConfig, _ state: VMState = .stopped, saved: Bool = false, needsInstall: Bool = false,
                    progress: Double? = nil) -> VMSummary {
        VMSummary(id: config.id, config: config, bundleURL: URL(fileURLWithPath: "/tmp/\(config.id).ladavm"), state: state,
                  hasSavedState: saved, needsInstall: needsInstall, progress: progress)
    }

    private func host(cores: Int = 10, memoryGB: UInt64 = 32) -> HostCapabilities {
        HostCapabilities(chip: "Apple M2 Pro", isAppleSilicon: true, macOSMajor: 26, macOSMinor: 1, macOSPatch: 0,
                         processorCount: cores, physicalMemoryBytes: memoryGB * gib, virtualizationSupported: true,
                         hasVirtualizationEntitlement: true, nestedVirtualizationSupported: true, rosetta: .installed,
                         maxVMCPUs: cores, maxVMMemoryBytes: (memoryGB - 4) * gib, runtimeVersion: nil)
    }

    private var linux: VMSummary { vm(config(1, "ubuntu-dev", .linux), .running) }
    private var mac: VMSummary { vm(config(2, "macos-test", .macOS, memoryMB: 8192), saved: true) }
    private var waiting: VMSummary {
        vm(config(3, "fedora-ws", .linux, cpus: 2, memoryMB: 2048, pending: "fedora-43"), .downloading, progress: 0.42)
    }

    private func build(_ machines: [VMSummary], addresses: [UUID: String] = [:], host: HostCapabilities? = nil,
                       bundleBytes: Int64? = nil, libraryBytes: Int64 = 0, missing: [VMImageLibraryEntry] = [],
                       activity: [ActivityEvent] = [], blocked: String? = nil) -> VMOverviewModel {
        VMOverviewModel.build(VMOverviewModel.Inputs(
            machines: machines, addresses: addresses, host: host, bundleBytes: bundleBytes, libraryBytes: libraryBytes,
            imageNames: ["fedora-43": "Fedora Workstation 43"], missingImages: missing, activity: activity,
            startBlockedReason: blocked))
    }

    private func tile(_ model: VMOverviewModel, _ title: String) throws -> VMOverviewModel.Tile {
        try XCTUnwrap(model.tiles.first { $0.title == title }, "\(model.tiles.map(\.title))")
    }

    // MARK: Tiles

    func testTilesInOrder() {
        XCTAssertEqual(build([linux]).tiles.map(\.title), ["Running", "macOS VMs", "Allocated", "VM Disk Use"])
    }

    func testRunningTileCountsActiveOfTotalAndSaved() throws {
        let running = try tile(build([linux, mac, waiting]), "Running")
        XCTAssertEqual(running.value, "1 / 3")
        XCTAssertEqual(running.detail, "1 running, 1 saved")
        XCTAssertEqual(running.tone, .positive)
        XCTAssertEqual(try tile(build([mac]), "Running").tone, .neutral)
    }

    func testMacOSTileShowsRunningOfApplesLimit() throws {
        let one = try tile(build([linux, mac]), "macOS VMs")
        XCTAssertEqual(one.value, "0 / 2")
        XCTAssertEqual(one.detail, "1 macOS VM · at most 2 run at once")
        XCTAssertEqual(one.tone, .neutral)
        let a = vm(config(4, "mac-a", .macOS), .running)
        let b = vm(config(5, "mac-b", .macOS), .paused)
        let full = try tile(build([a, b]), "macOS VMs")
        XCTAssertEqual(full.value, "2 / 2")
        XCTAssertEqual(full.detail, "2 macOS VMs · at most 2 run at once")
        XCTAssertEqual(full.tone, .warning, "at the limit, a third can't start")
        XCTAssertEqual(VMLimits.runningMacOS, 2)
    }

    func testAllocatedTileSumsRunningVMsAgainstThisMac() throws {
        let other = vm(config(6, "debian", .linux, cpus: 2, memoryMB: 2048), .paused)
        let allocated = try tile(build([linux, other, mac], host: host()), "Allocated")
        XCTAssertEqual(allocated.value, "6 vCPU · 6 GB", "running and paused VMs only; the saved one holds nothing")
        XCTAssertEqual(allocated.detail, "of 10 cores · 32 GB on this Mac")
        XCTAssertEqual(allocated.tone, .accent)
        let unknownHost = try tile(build([linux]), "Allocated")
        XCTAssertEqual(unknownHost.detail, "This Mac not read yet")
        let big = vm(config(7, "big", .linux, cpus: 12, memoryMB: 8192), .running)
        XCTAssertEqual(try tile(build([big], host: host()), "Allocated").tone, .warning, "more vCPUs than cores")
        XCTAssertEqual(try tile(build([mac], host: host()), "Allocated").value, "0 vCPU · 0 GB")
        XCTAssertEqual(try tile(build([mac], host: host()), "Allocated").tone, .neutral)
    }

    func testDiskTileAddsMeasuredBundlesAndTheImageLibrary() throws {
        let bundles: Int64 = 30_000_000_000
        let library: Int64 = 12_000_000_000
        let disk = try tile(build([linux], bundleBytes: bundles, libraryBytes: library), "VM Disk Use")
        XCTAssertEqual(disk.value, NordicFormat.bytes(fromByteCount: bundles + library, countStyle: .file))
        XCTAssertEqual(disk.detail, "VMs \(NordicFormat.bytes(fromByteCount: bundles, countStyle: .file)) · images \(NordicFormat.bytes(fromByteCount: library, countStyle: .file))")
        let unmeasured = try tile(build([linux], libraryBytes: library), "VM Disk Use")
        XCTAssertEqual(unmeasured.value, "—", "the library alone isn't shown as the total")
        XCTAssertEqual(unmeasured.detail, "VMs not measured · images \(NordicFormat.bytes(fromByteCount: library, countStyle: .file))")
        let noVMs = try tile(build([], libraryBytes: library), "VM Disk Use")
        XCTAssertEqual(noVMs.value, NordicFormat.bytes(fromByteCount: library, countStyle: .file))
        XCTAssertEqual(noVMs.detail, "VMs \(NordicFormat.bytes(fromByteCount: 0, countStyle: .file)) · images \(NordicFormat.bytes(fromByteCount: library, countStyle: .file))")
    }

    // MARK: Needs attention

    func testDownloadingAndWaitingVMsNeedAttentionWithShow() {
        let stuck = vm(config(8, "arch", .linux, pending: "fedora-43"), .waitingForImage("Download interrupted"))
        let items = build([linux, waiting, stuck]).attention
        XCTAssertEqual(items.map(\.action), [.show(waiting.id), .show(stuck.id)])
        XCTAssertEqual(items[0].title, "fedora-ws is downloading its image")
        XCTAssertEqual(items[0].detail, "Fedora Workstation 43 · 42%")
        XCTAssertEqual(items[0].progress, 0.42)
        XCTAssertEqual(items[1].title, "arch is waiting for its image")
        XCTAssertEqual(items[1].detail, "Fedora Workstation 43: Download interrupted")
        XCTAssertNil(items[1].progress)
        XCTAssertEqual(items[1].tone, .warning)
    }

    func testUnknownImageNameFallsBackToItsID() {
        let other = vm(config(8, "arch", .linux, pending: "arch-2026"), .waitingForImage("Image not downloaded"))
        XCTAssertEqual(build([other]).attention.first?.detail, "arch-2026: Image not downloaded")
    }

    func testMissingInstallerImageOffersLocate() {
        let entry = VMImageLibraryEntry(id: UUID(), catalogID: nil, kind: .linux, displayName: "alpine-3.21-aarch64.iso",
                                        version: nil, fileName: nil, customPath: "/Users/demo/ISOs/alpine.iso",
                                        checksum: nil, sizeBytes: nil, addedAt: Date(), isCustom: true)
        let item = build([linux], missing: [entry]).attention.first
        XCTAssertEqual(item?.action, .locate(entry.id))
        XCTAssertEqual(item?.title, "alpine-3.21-aarch64.iso is missing")
    }

    func testDamagedVMNeedsAttention() {
        var broken = vm(config(9, "broken", .linux))
        broken.damageReason = "config.json can't be read."
        let item = build([broken]).attention.first
        XCTAssertEqual(item?.action, .show(broken.id))
        XCTAssertEqual(item?.title, "broken is damaged")
        XCTAssertEqual(item?.detail, "config.json can't be read.")
        XCTAssertEqual(item?.tone, .critical)
    }

    func testNothingNeedsAttentionForHealthyVMs() {
        XCTAssertTrue(build([linux, mac]).attention.isEmpty)
    }

    // MARK: Rows

    func testRowsShowSettingsStateAndAddressOnlyWhileRunning() {
        let rows = build([linux, mac], addresses: [linux.id: "192.168.64.23", mac.id: "192.168.64.40"]).rows
        XCTAssertEqual(rows.map(\.name), ["ubuntu-dev", "macos-test"])
        XCTAssertEqual(rows[0].os, "Linux")
        XCTAssertEqual(rows[0].stateText, "Running")
        XCTAssertEqual(rows[0].tone, .positive)
        XCTAssertEqual(rows[0].cpus, 4)
        XCTAssertEqual(rows[0].memory, "4 GB")
        XCTAssertEqual(rows[0].address, "192.168.64.23")
        XCTAssertEqual(rows[1].os, "macOS")
        XCTAssertEqual(rows[1].stateText, "Saved")
        XCTAssertNil(rows[1].address, "a stale lease isn't shown for a VM that isn't running")
    }

    func testRowActionsFollowTheState() {
        let stopped = vm(config(4, "plain", .linux))
        let paused = vm(config(5, "paused", .linux), .paused)
        let needsInstall = vm(config(6, "fresh-mac", .macOS), needsInstall: true)
        let rows = build([linux, mac, stopped, paused, needsInstall, waiting]).rows
        XCTAssertEqual(rows.map(\.actions), [
            [.save, .stop],
            [.restoreSaved],
            [.start],
            [.resume, .save, .stop],
            [],
            []
        ])
        XCTAssertEqual(rows[4].stateText, "Needs install")
        XCTAssertEqual(rows[5].stateText, "Downloading 42%")
    }

    func testStartBlockedReasonIsCarriedToRows() {
        let rows = build([linux, mac], blocked: "Låda is installing an update").rows
        XCTAssertEqual(rows.map(\.startBlockedReason), ["Låda is installing an update", "Låda is installing an update"])
        XCTAssertTrue(VMOverviewModel.RowAction.restoreSaved.startsTheVM)
        XCTAssertTrue(VMOverviewModel.RowAction.resume.startsTheVM)
        XCTAssertFalse(VMOverviewModel.RowAction.stop.startsTheVM)
    }

    func testStartIsBlockedAtTheMacOSLimitButResumeIsNot() {
        let a = vm(config(4, "mac-a", .macOS), .running)
        let b = vm(config(5, "mac-b", .macOS), .paused)
        let rows = build([a, b, mac, linux]).rows
        let saved = rows[2]
        XCTAssertEqual(saved.blockedReason(for: .restoreSaved), "macOS allows at most two macOS VMs at the same time.")
        XCTAssertNil(rows[1].blockedReason(for: .resume), "a paused VM already counts toward the limit")
        XCTAssertNil(rows[3].blockedReason(for: .start), "Linux VMs aren't limited")
        XCTAssertNil(build([a, mac]).rows[1].blockedReason(for: .restoreSaved), "below the limit")
        let blocked = build([a, b, mac], blocked: "Updating").rows
        XCTAssertEqual(blocked[2].blockedReason(for: .restoreSaved), "Updating", "the update block wins")
        XCTAssertNil(blocked[0].blockedReason(for: .save))
        XCTAssertEqual(build([a, b, mac, linux]).activeCount, 3)
    }

    func testDamagedRowHasNoActions() {
        var broken = vm(config(9, "broken", .linux))
        broken.damageReason = "x"
        let row = build([broken]).rows.first
        XCTAssertEqual(row?.stateText, "Damaged")
        XCTAssertEqual(row?.tone, .critical)
        XCTAssertEqual(row?.actions, [])
    }

    // MARK: Activity and empty

    func testRecentActivityIsVirtualMachineEventsOnlyNewestFirst() {
        let events = (0..<9).map { i in
            ActivityEvent(timestamp: Date(timeIntervalSince1970: Double(1000 - i)), category: i == 1 ? "Containers" : "Virtual Machines",
                          title: "Event \(i)", detail: "")
        } + [ActivityEvent(category: "Virtual machines", title: "Wrong case", detail: "")]
        let activity = build([linux], activity: events).activity
        XCTAssertEqual(activity.map(\.title), ["Event 0", "Event 2", "Event 3", "Event 4", "Event 5", "Event 6"])
    }

    func testMissingImagesNeedAttentionEvenWithoutVMs() {
        let entry = VMImageLibraryEntry(id: UUID(), catalogID: nil, kind: .linux, displayName: "alpine.iso", version: nil,
                                        fileName: nil, customPath: "/x/alpine.iso", checksum: nil, sizeBytes: nil,
                                        addedAt: Date(), isCustom: true)
        let model = build([], missing: [entry])
        XCTAssertTrue(model.isEmpty)
        XCTAssertEqual(model.attention.map(\.action), [.locate(entry.id)])
    }

    func testLibraryStatsAreCachedInAppState() async throws {
        let state = AppState(preferences: AppPreferences(), injectedService: MockContainerRuntimeService())
        let images = try XCTUnwrap(state.vmImages as? MockVMImageService)
        _ = try await images.download(catalogID: "ubuntu-24.04-server")
        let custom = try await images.addCustom(url: URL(fileURLWithPath: "/Users/demo/ISOs/alpine.iso"))
        images.missingEntryIDs = [custom.id]
        await state.refreshVMImageLibraryStats()
        XCTAssertEqual(state.vmImageLibraryStats.usedBytes, images.usedBytes())
        XCTAssertEqual(state.vmImageLibraryStats.missingIDs, [custom.id])
        // A library change is picked up without a refresh call.
        try images.delete(libraryID: custom.id)
        for _ in 0..<100 where !state.vmImageLibraryStats.missingIDs.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(state.vmImageLibraryStats.missingIDs.isEmpty)
    }

    func testEmptyWhenNoVMs() {
        let model = build([])
        XCTAssertTrue(model.isEmpty)
        XCTAssertFalse(build([linux]).isEmpty)
        XCTAssertEqual(model.tiles.count, 4, "tiles still show (all zero)")
    }

    // MARK: AppState

    func testDiskMeasurementAndNewVMWizardThroughAppState() async {
        let state = AppState(preferences: AppPreferences(), injectedService: MockContainerRuntimeService())
        state.vmBundleDiskProbe = { bundles in Int64(bundles.count) * 100 }
        await state.refreshVMDiskUsage()
        XCTAssertEqual(state.vmBundleDiskBytes, Int64(state.virtualMachines.machines.count) * 100)
        state.vmBundleDiskProbe = { _ in nil }
        await state.refreshVMDiskUsage()
        XCTAssertNil(state.vmBundleDiskBytes, "bundles that aren't on disk aren't shown as 0")

        state.selectedSection = .vmOverview
        state.presentNewVMWizard()
        XCTAssertEqual(state.selectedSection, .virtualMachines)
        XCTAssertEqual(state.pendingNewVM, PendingNewVM(kind: .linux, image: nil))
    }

    /// A VM's lease shows up a few seconds after it starts: Låda reads the leases again with
    /// growing waits until the address is there, for the map and VM Overview alike.
    func testAddressIsReadAgainAfterAVMStartsUntilItShows() async throws {
        let state = AppState(preferences: AppPreferences(), injectedService: MockContainerRuntimeService())
        let vms = state.virtualMachines
        let linux = try XCTUnwrap(vms.machines.first { $0.kind == .linux })
        for _ in 0..<50 where !state.vmAddressWatchers.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        try await vms.stop(id: linux.id)
        for _ in 0..<50 where state.vmNetworkAddresses[linux.id] != nil { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertNil(state.vmNetworkAddresses[linux.id], "a stopped VM loses its address at once")

        var reads = 0
        var waits: [Duration] = []
        state.vmAddressReader = {
            reads += 1
            return reads >= 3 ? [linux.id: "192.168.64.23"] : [:]
        }
        state.vmAddressSleep = { delay in waits.append(delay) }
        try await vms.start(id: linux.id)
        for _ in 0..<200 where state.vmNetworkAddresses[linux.id] == nil || state.vmAddressWatchers[linux.id] != nil {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(state.vmNetworkAddresses[linux.id], "192.168.64.23")
        XCTAssertEqual(reads, 3, "read at start, then after 2 s and 5 s; found, so no more")
        XCTAssertEqual(waits, [.seconds(2), .seconds(5)])
        XCTAssertNil(state.vmAddressWatchers[linux.id])
    }

    func testAddressWatchStopsWhenTheVMStops() async throws {
        let state = AppState(preferences: AppPreferences(), injectedService: MockContainerRuntimeService())
        let vms = state.virtualMachines
        let linux = try XCTUnwrap(vms.machines.first { $0.kind == .linux })
        try await vms.stop(id: linux.id)
        for _ in 0..<50 where !state.vmAddressWatchers.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        var reads = 0
        state.vmAddressReader = { reads += 1; return [:] }
        state.vmAddressSleep = { _ in try? await vms.forceStop(id: linux.id) }
        try await vms.start(id: linux.id)
        for _ in 0..<200 where reads == 0 || state.vmAddressWatchers[linux.id] != nil {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertNil(state.vmAddressWatchers[linux.id])
        XCTAssertGreaterThan(reads, 0, "the start was noticed")
        XCTAssertLessThanOrEqual(reads, 3, "no further reads once the VM is stopped")
    }

    /// Shutting down a paused VM resumes it first, so it is refused while an update blocks
    /// resuming; Save and Force Stop still work.
    func testPausedVMIsNotResumedByShutDownWhileStartsAreBlocked() async throws {
        let vms = MockVirtualMachineService.withSampleMachines()
        let linux = try XCTUnwrap(vms.machines.first { $0.kind == .linux })
        try await vms.pause(id: linux.id)
        vms.startBlockedReason = "Låda is installing an update."
        do {
            try await vms.stop(id: linux.id)
            XCTFail("a paused VM must not resume while starts are blocked")
        } catch {
            XCTAssertTrue(VMImageErrors.message(for: error).contains("paused"), "\(error)")
        }
        XCTAssertEqual(vms.machine(linux.id)?.state, .paused)
        try await vms.forceStop(id: linux.id)
        XCTAssertEqual(vms.machine(linux.id)?.state, .stopped)

        XCTAssertNoThrow(try VMErrors.refuseShutDownOfPaused("x", isPaused: false, blockedReason: "blocked"))
        XCTAssertNoThrow(try VMErrors.refuseShutDownOfPaused("x", isPaused: true, blockedReason: nil))
    }

    func testStopAllForcesOffAPausedVMWhileStartsAreBlocked() async throws {
        let vms = MockVirtualMachineService.withSampleMachines()
        let linux = try XCTUnwrap(vms.machines.first { $0.kind == .linux })
        try await vms.pause(id: linux.id)
        vms.startBlockedReason = "Låda is installing an update."
        await AppDelegate.stopAll(vms, grace: .seconds(5))
        XCTAssertEqual(vms.machine(linux.id)?.state, .stopped)
    }
}
