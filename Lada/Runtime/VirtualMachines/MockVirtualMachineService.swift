import Foundation
import Observation
@preconcurrency import Virtualization

/// In-memory virtual machines for tests, snapshots and the Mock Sandbox: the same state machine as
/// the live service, with no disk, no framework and no network.
@MainActor
@Observable
public final class MockVirtualMachineService: VirtualMachineService {
    public private(set) var machines: [VMSummary] = []

    /// The private networks VMs may use (nil: none exist).
    @ObservationIgnored public var networks: (any VMNetworkService)?
    @ObservationIgnored public var onNetworkLost: (@MainActor (UUID, String) -> Void)?

    public init(networks: (any VMNetworkService)? = nil) {
        self.networks = networks
    }

    /// Two sample VMs (mock only) so the section has something to show.
    public static func withSampleMachines(networks: (any VMNetworkService)? = nil) -> MockVirtualMachineService {
        let service = MockVirtualMachineService(networks: networks)
        let linux = VMConfig(id: UUID(uuidString: "7A1F0C55-2B1E-4B7A-9C11-000000000001")!, name: "ubuntu-dev", kind: .linux,
                             cpus: 4, memoryMB: 4096, diskGB: 64,
                             shares: [VMShare(path: "/Users/demo/Projects", readOnly: false)],
                             rosetta: true, clipboard: true, installerPath: nil, displayWidth: 1920, displayHeight: 1200)
        let mac = VMConfig(id: UUID(uuidString: "7A1F0C55-2B1E-4B7A-9C11-000000000002")!, name: "macos-test", kind: .macOS,
                           cpus: 4, memoryMB: 8192, diskGB: 80, shares: [], rosetta: false, clipboard: false,
                           installerPath: nil, displayWidth: 1920, displayHeight: 1200)
        service.machines = [
            VMSummary(id: mac.id, config: mac, bundleURL: service.bundleURL(mac.id), hasSavedState: true),
            VMSummary(id: linux.id, config: linux, bundleURL: service.bundleURL(linux.id), state: .running)
        ]
        return service
    }

    private func bundleURL(_ id: UUID) -> URL {
        VMBundle.url(for: id, in: URL(fileURLWithPath: "/tmp/lada-mock-vms", isDirectory: true))
    }

    /// Test hook: the VM's network device was disconnected, as the framework reports it.
    public func simulateNetworkLoss(id: UUID, message: String) {
        guard let vm = machine(id) else { return }
        let text = Self.networkLostMessage(vm.name, reason: message)
        update(id) { $0.note = text }
        onNetworkLost?(id, text)
    }

    /// Test hook: pretend macOS finished installing.
    public func markInstalled(_ id: UUID) {
        update(id) { $0.needsInstall = false }
    }

    public func refresh() {}

    public func create(_ config: VMConfig) async throws {
        if let problem = VMConfigurationBuilder.problem(for: config, existingNames: machines.map(\.name))
            ?? settingsProblem(config, networks: networks) {
            throw VMErrors.failure(problem)
        }
        var config = config
        config.macAddress = config.macAddress.flatMap { ValidationUtils.normalizedMACAddress($0) }
        machines.append(VMSummary(id: config.id, config: config, bundleURL: bundleURL(config.id),
                                  state: config.pendingImageID == nil ? .stopped : .interruptedDownload,
                                  needsInstall: config.kind == .macOS))
    }

    public func installMacOS(id: UUID, ipsw: URL, progress: @escaping @MainActor (Double) -> Void) async throws {
        try refuseWhileBlocked()
        let vm = try existing(id)
        guard vm.state == .stopped else { throw VMErrors.invalidState(vm.name, "install macOS on", vm.state) }
        installSources[id] = ipsw
        for step in [0.25, 0.5, 0.75, 1.0] { progress(step) }
        update(id) { $0.needsInstall = false }
    }

    public func downloadLatestRestoreImage(for id: UUID) async throws -> URL {
        let vm = try existing(id)
        guard vm.state == .stopped else { throw VMErrors.invalidState(vm.name, "download macOS for", vm.state) }
        update(id) { $0.state = .downloading; $0.progress = 0 }
        defer { update(id) { $0.state = .stopped; $0.progress = nil } }
        if let inFlight = inFlightDownload { return try await inFlight.value }
        downloadsStarted += 1
        let duration = downloadDuration
        let task = Task<URL, Error> {
            try await Task.sleep(for: duration)
            return VMBundle.restoreImagesFolder().appendingPathComponent("UniversalMac_Restore.ipsw")
        }
        inFlightDownload = task
        defer { inFlightDownload = nil }
        return try await task.value
    }

    @ObservationIgnored public var startBlockedReason: String?
    /// Test hook: how long a mock start takes (the VM shows Starting meanwhile).
    @ObservationIgnored public var startDuration: Duration = .zero
    /// Test hooks: how long a mock download takes, and how many really started.
    @ObservationIgnored public var downloadDuration: Duration = .zero
    @ObservationIgnored public private(set) var downloadsStarted = 0
    @ObservationIgnored private var inFlightDownload: Task<URL, Error>?
    /// Test hook: the restore image each VM was installed from.
    @ObservationIgnored public private(set) var installSources: [UUID: URL] = [:]

    public func start(id: UUID) async throws {
        try refuseWhileBlocked()
        let vm = try existing(id)
        guard vm.state == .stopped else { throw VMErrors.invalidState(vm.name, "start", vm.state) }
        if let problem = VMSnapshotRules.interruptedRevertProblem(vm) { throw VMErrors.failure(problem) }
        if vm.pendingImageID != nil { throw VMErrors.waitingForImage(vm.name) }
        if vm.kind == .macOS {
            guard !vm.needsInstall else { throw VMErrors.failure("macOS isn't installed in this virtual machine yet.") }
            if machines.filter({ $0.kind == .macOS && $0.state.isActive }).count >= VMLimits.runningMacOS { throw VMErrors.limitExceeded }
        }
        let restored = vm.hasSavedState
        update(id) { $0.startedAt = Date() }
        if startDuration > .zero {
            update(id) { $0.state = .starting }
            try await Task.sleep(for: startDuration)
        }
        let withoutUSB = restored && restoresWithoutUSBController
        update(id) {
            $0.state = .running
            $0.hasSavedState = false
            $0.usbRestartNeeded = withoutUSB
            $0.note = restored ? "Restored from the saved state." : nil
        }
    }

    /// Test hook: saved states restore as ones saved without a USB controller (before 1.31).
    @ObservationIgnored public var restoresWithoutUSBController = false

    public func attachUSBDrive(id: UUID, path: String, readOnly: Bool) async throws -> VMUSBDrive {
        let vm = try existing(id)
        if let problem = VMUSBRules.attachProblem(vm, path: path, readOnly: readOnly, machines: machines) { throw VMErrors.failure(problem) }
        let drive = VMUSBDrive(id: UUID(), path: URL(fileURLWithPath: path).standardizedFileURL.path, readOnly: readOnly)
        update(id) { $0.usbDrives.append(drive) }
        return drive
    }

    public func ejectUSBDrive(id: UUID, driveID: UUID) async throws {
        let vm = try existing(id)
        if let problem = VMUSBRules.ejectProblem(vm, driveID: driveID) { throw VMErrors.failure(problem) }
        update(id) { $0.usbDrives.removeAll { $0.id == driveID } }
    }

    public func attachUSBDevice(id: UUID, device: USBAccessory) async throws {
        let vm = try existing(id)
        if let problem = VMUSBDeviceRules.attachProblem(vm, device: device, machines: machines) { throw VMErrors.failure(problem) }
        update(id) { $0.passthroughDevices.append(device) }
    }

    public func detachUSBDevice(id: UUID, deviceID: UInt64) async throws {
        let vm = try existing(id)
        if let problem = VMUSBDeviceRules.detachProblem(vm, deviceID: deviceID) { throw VMErrors.failure(problem) }
        update(id) { $0.passthroughDevices.removeAll { $0.id == deviceID } }
    }

    public func usbAccessoryDisconnected(_ deviceID: UInt64) {
        for vm in machines {
            guard let device = vm.passthroughDevices.first(where: { $0.id == deviceID }) else { continue }
            update(vm.id) {
                $0.passthroughDevices.removeAll { $0.id == deviceID }
                $0.note = VMUSBDeviceRules.disconnectedNote(device: device.title, vm: vm.name)
            }
        }
    }

    public func pause(id: UUID) async throws {
        try transition(id, from: [.running], to: .paused, action: "pause")
    }

    public func resume(id: UUID) async throws {
        try refuseWhileBlocked()
        try transition(id, from: [.paused], to: .running, action: "resume")
    }

    public func saveAndStop(id: UUID) async throws {
        if let vm = machine(id), let problem = VMUSBRules.saveProblem(vm) { throw VMErrors.failure(problem, remedy: VMUSBRules.pausedSaveRemedy) }
        let hadDrives = machine(id)?.usbDrives.isEmpty == false
        let hadDevices = machine(id)?.passthroughDevices.isEmpty == false
        try transition(id, from: [.running, .paused], to: .stopped, action: "save")
        update(id) {
            $0.hasSavedState = true
            if let note = VMUSBRules.savedNote(drives: hadDrives, devices: hadDevices) { $0.note = note }
        }
    }

    public func stop(id: UUID) async throws {
        if let vm = machine(id) {
            try VMErrors.refuseShutDownOfPaused(vm.name, isPaused: vm.state == .paused, blockedReason: startBlockedReason)
        }
        try transition(id, from: [.running, .paused], to: .stopped, action: "shut down")
    }

    public func forceStop(id: UUID) async throws {
        try transition(id, from: [.running, .paused, .starting, .stopping, .saving], to: .stopped, action: "force stop")
    }

    public func duplicate(id: UUID, newName: String) async throws -> UUID {
        let vm = try existing(id)
        if let problem = VMSnapshotRules.interruptedRevertProblem(vm) { throw VMErrors.failure(problem) }
        guard vm.state == .stopped, var config = vm.config else { throw VMErrors.invalidState(vm.name, "duplicate", vm.state) }
        config.id = UUID()
        if let problem = VMConfigurationBuilder.nameProblem(newName, existingNames: machines.map(\.name)) {
            throw VMErrors.failure(problem)
        }
        config.name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        config.macAddress = nil
        config.diskAllocation = .sparse
        config.quickInstallSeed = false
        machines.append(VMSummary(id: config.id, config: config, bundleURL: bundleURL(config.id), needsInstall: vm.needsInstall))
        return config.id
    }

    public func delete(id: UUID) async throws {
        let vm = try existing(id)
        guard vm.canDelete else { throw VMErrors.invalidState(vm.name, "delete", vm.state) }
        machines.removeAll { $0.id == id }
    }

    public func detachInstaller(id: UUID) async throws {
        let vm = try existing(id)
        guard vm.state == .stopped else { throw VMErrors.invalidState(vm.name, "detach the installer from", vm.state) }
        if vm.hasSavedState { throw VMErrors.savedStateNeedsInstaller(vm.name) }
        update(id) {
            $0.config?.installerPath = nil
            $0.config?.quickInstallSeed = false
        }
    }

    public func updateConfig(_ config: VMConfig) async throws {
        let vm = try existing(config.id)
        guard vm.canChangeSettings, let current = vm.config else { throw VMErrors.invalidState(vm.name, "change the settings of", vm.state) }
        // The caller's copy may be older than the bundle (Configure… stays open while an image is
        // attached): fields Låda manages come from the current settings, never from that copy.
        var changed = config.keepingManagedFields(of: current)
        changed.name = changed.name.trimmingCharacters(in: .whitespacesAndNewlines)
        changed.macAddress = changed.macAddress.flatMap { ValidationUtils.normalizedMACAddress($0) } ?? changed.macAddress
        if let problem = current.updateProblem(changed, hasSavedState: vm.hasSavedState)
            ?? VMConfigurationBuilder.problem(for: changed, existingNames: machines.filter { $0.id != config.id }.map(\.name),
                                                 requireInstaller: false)
            ?? settingsProblem(changed, networks: networks) {
            throw VMErrors.failure(problem)
        }
        update(config.id) { $0.config = changed }
    }

    public func updateGuestAccess(id: UUID, access: VMGuestAccess?) async throws {
        let vm = try existing(id)
        guard var config = vm.config else { throw VMErrors.failure("“\(vm.name)” has no settings.") }
        if let problem = access?.problem { throw VMErrors.failure(problem) }
        config.guestAccess = access
        update(id) { $0.config = config }
    }

    public func macAddresses() -> [UUID: String] {
        var result: [UUID: String] = [:]
        for vm in machines {
            if let mac = vm.config?.macAddress { result[vm.id] = mac }
        }
        return result
    }

    public func virtualMachine(for id: UUID) -> VZVirtualMachine? { nil }

    public func markWaiting(id: UUID, reason: String) {
        guard machine(id)?.pendingImageID != nil else { return }
        update(id) { $0.state = .waitingForImage(reason); $0.progress = nil }
    }

    public func markDownloading(id: UUID, progress: Double) {
        guard machine(id)?.pendingImageID != nil else { return }
        update(id) { $0.state = .downloading; $0.progress = progress }
    }

    public func clearPendingImage(id: UUID, installerPath: String?) async throws {
        let vm = try existing(id)
        guard vm.pendingImageID != nil || vm.config?.startWhenImageReady == false else { return }
        guard vm.canDelete else { throw VMErrors.invalidState(vm.name, "attach the image to", vm.state) }
        update(id) {
            $0.config?.pendingImageID = nil
            $0.config?.startWhenImageReady = true
            if let installerPath { $0.config?.installerPath = installerPath }
            $0.state = .stopped
            $0.progress = nil
        }
    }

    public func replacePendingImage(id: UUID, with catalogID: String) async throws {
        guard try existing(id).pendingImageID != nil else { return }
        update(id) { $0.config?.pendingImageID = catalogID }
    }

    // MARK: Snapshots

    /// Test hooks: the settings each mock snapshot holds, and the sizes `snapshotSizes` reports
    /// (none unless a test sets them: the mock measures nothing).
    @ObservationIgnored private var snapshotConfigs: [UUID: VMConfig] = [:]
    @ObservationIgnored public var mockSnapshotSizes: [UUID: VMStorageSize] = [:]
    @ObservationIgnored public var mockStorageSizes: [UUID: VMStorageSize] = [:]

    private func snapshotted(_ id: UUID, snapshotID: UUID) throws -> (VMSummary, VMSnapshot) {
        let vm = try existing(id)
        if let reason = vm.snapshotsDamageReason { throw VMErrors.failure(reason) }
        guard let snapshot = vm.snapshots.snapshot(snapshotID) else { throw VMErrors.failure("That snapshot no longer exists.") }
        return (vm, snapshot)
    }

    @discardableResult
    private func capture(_ vm: VMSummary, name: String, note: String) throws -> VMSnapshot {
        if let problem = VMSnapshotRules.nameProblem(name) ?? VMSnapshotRules.noteProblem(note) { throw VMErrors.failure(problem) }
        var tree = vm.snapshots
        let snapshot = tree.adding(name: name.trimmingCharacters(in: .whitespacesAndNewlines), note: note, date: Date(),
                                   hasState: vm.state != .stopped || vm.hasSavedState, id: UUID())
        snapshotConfigs[snapshot.id] = vm.config
        update(vm.id) { $0.snapshots = tree }
        return snapshot
    }

    /// Test hook: the volume can't make APFS clones (clones then need `allowFullCopy`).
    @ObservationIgnored public var cloneUnsupportedReason: String?
    /// Test hook: a running VM can't be resumed after its snapshot, for this reason.
    @ObservationIgnored public var snapshotResumeFailure: String?

    public func takeSnapshot(id: UUID, name: String, note: String) async throws -> VMSnapshot {
        let vm = try existing(id)
        if let problem = VMSnapshotRules.takeProblem(vm) { throw VMErrors.failure(problem) }
        let snapshot = try capture(vm, name: name, note: note)
        if vm.state == .running, let reason = snapshotResumeFailure {
            let outcome = VMSnapshotTakenButPaused(snapshot: snapshot, vmName: vm.name, reason: reason)
            update(id) { $0.state = .paused; $0.note = outcome.message }
            throw outcome
        }
        return snapshot
    }

    public func revert(id: UUID, to snapshotID: UUID, current: VMCurrentStateChoice) async throws {
        let (vm, snapshot) = try snapshotted(id, snapshotID: snapshotID)
        var keeping = false
        if case .snapshotFirst = current { keeping = true }
        if let problem = VMSnapshotRules.revertProblem(vm, keepingCurrent: keeping) { throw VMErrors.failure(problem) }
        if case .snapshotFirst(let name, let note) = current { try capture(vm, name: name, note: note) }
        update(id) {
            $0.snapshots.currentParentID = snapshotID
            $0.hasSavedState = snapshot.hasState
            $0.interruptedRevertID = nil
            if var config = self.snapshotConfigs[snapshotID], let currentConfig = $0.config {
                config.name = currentConfig.name
                config.startAtLaunch = currentConfig.startAtLaunch
                $0.config = config
            }
        }
    }

    /// Test hook: a snapshot of this running VM is being taken (its state is `.saving`) until
    /// `finishSnapshotInProgress`.
    public func simulateSnapshotInProgress(id: UUID) {
        guard let vm = machine(id) else { return }
        stateBeforeSnapshot[id] = vm.state
        update(id) { $0.state = .saving }
    }

    public func finishSnapshotInProgress(id: UUID) {
        guard machine(id)?.state == .saving else { return }
        let state = stateBeforeSnapshot.removeValue(forKey: id) ?? .running
        update(id) { $0.state = state }
    }

    @ObservationIgnored private var stateBeforeSnapshot: [UUID: VMState] = [:]

    /// Test hook: a revert to `snapshotID` stopped half-way (the bundle's marker, as a scan reports it).
    public func simulateInterruptedRevert(id: UUID, snapshotID: UUID) {
        update(id) { $0.interruptedRevertID = snapshotID }
    }

    public func keepCurrentFiles(id: UUID) async throws {
        let vm = try existing(id)
        guard vm.interruptedRevertID != nil else { return }
        guard vm.state == .stopped else { throw VMErrors.invalidState(vm.name, "keep the files of", vm.state) }
        update(id) { $0.interruptedRevertID = nil }
    }

    public func deleteSnapshot(id: UUID, snapshotID: UUID) async throws {
        let (vm, _) = try snapshotted(id, snapshotID: snapshotID)
        if let reason = VMSnapshotRules.deleteProblem(vm, snapshotID: snapshotID) { throw VMErrors.failure(reason) }
        update(id) { $0.snapshots.remove(snapshotID) }
        snapshotConfigs[snapshotID] = nil
    }

    public func updateSnapshot(id: UUID, snapshotID: UUID, name: String, note: String) async throws {
        _ = try snapshotted(id, snapshotID: snapshotID)
        if let problem = VMSnapshotRules.nameProblem(name) ?? VMSnapshotRules.noteProblem(note) { throw VMErrors.failure(problem) }
        update(id) {
            guard let index = $0.snapshots.snapshots.firstIndex(where: { $0.id == snapshotID }) else { return }
            $0.snapshots.snapshots[index].name = name.trimmingCharacters(in: .whitespacesAndNewlines)
            $0.snapshots.snapshots[index].note = note
        }
    }

    public func cloneSnapshot(id: UUID, snapshotID: UUID, newName: String, allowFullCopy: Bool) async throws -> VMCloneResult {
        let (vm, _) = try snapshotted(id, snapshotID: snapshotID)
        if let problem = VMSnapshotRules.cloneProblem(vm)
            ?? VMConfigurationBuilder.nameProblem(newName, existingNames: machines.map(\.name)) {
            throw VMErrors.failure(problem)
        }
        if let reason = cloneUnsupportedReason, !allowFullCopy { throw VMErrors.cloneUnsupported(reason, fullCopyOffered: true) }
        guard var config = snapshotConfigs[snapshotID] ?? vm.config else { throw VMErrors.failure("“\(vm.name)” has no settings.") }
        config.id = UUID()
        config.name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        config.macAddress = nil
        config.diskAllocation = .sparse
        config.startAtLaunch = false
        config.pendingImageID = nil
        machines.append(VMSummary(id: config.id, config: config, bundleURL: bundleURL(config.id), needsInstall: vm.needsInstall))
        return VMCloneResult(id: config.id, usedFullCopy: cloneUnsupportedReason != nil)
    }

    public func snapshotSizes(id: UUID) async -> [UUID: VMStorageSize] {
        let ids = Set(machine(id)?.snapshots.snapshots.map(\.id) ?? [])
        return mockSnapshotSizes.filter { ids.contains($0.key) }
    }

    public func storageSize(id: UUID) async -> VMStorageSize? { mockStorageSizes[id] }

    // MARK: Helpers

    private func existing(_ id: UUID) throws -> VMSummary {
        guard let vm = machine(id) else { throw VMErrors.failure("That virtual machine no longer exists.") }
        return vm
    }

    private func transition(_ id: UUID, from: Set<VMState>, to: VMState, action: String) throws {
        let vm = try existing(id)
        guard from.contains(vm.state) else { throw VMErrors.invalidState(vm.name, action, vm.state) }
        update(id) {
            $0.state = to
            if to == .stopped {
                $0.usbDrives = []
                $0.passthroughDevices = []
                $0.usbRestartNeeded = false
            }
        }
    }

    private func update(_ id: UUID, _ change: (inout VMSummary) -> Void) {
        guard let index = machines.firstIndex(where: { $0.id == id }) else { return }
        change(&machines[index])
    }
}

extension MockVirtualMachineService {
    /// The address the sample Linux VM gets while it runs (mock only).
    public static let sampleLinuxAddress = (id: UUID(uuidString: "7A1F0C55-2B1E-4B7A-9C11-000000000001")!, ip: "192.168.64.23")

    public func networkAddresses() async -> [UUID: String] {
        guard machine(Self.sampleLinuxAddress.id)?.state.isActive == true else { return [:] }
        return [Self.sampleLinuxAddress.id: Self.sampleLinuxAddress.ip]
    }

    fileprivate func refuseWhileBlocked() throws {
        if let startBlockedReason { throw VMErrors.failure(startBlockedReason) }
    }
}
