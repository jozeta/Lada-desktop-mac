import Foundation
import Observation
@preconcurrency import Virtualization
#if canImport(AccessoryAccess)
import AccessoryAccess
#endif

/// Virtual machines on Apple's Virtualization framework, run in Låda's own process on the main
/// actor. Bundles live in `~/Library/Application Support/Lada/VirtualMachines/`.
@MainActor
@Observable
public final class LiveVirtualMachineService: VirtualMachineService {
    public private(set) var machines: [VMSummary] = []

    @ObservationIgnored public var startBlockedReason: String?
    @ObservationIgnored private let root: URL
    @ObservationIgnored private var instances: [UUID: VZVirtualMachine] = [:]
    @ObservationIgnored private var delegates: [UUID: VMDelegateProxy] = [:]
    @ObservationIgnored public var onNetworkLost: (@MainActor (UUID, String) -> Void)?
    @ObservationIgnored private var hasScanned = false
    @ObservationIgnored private var inFlightDownload: Task<URL, Error>?
    @ObservationIgnored private var downloadWaiters: Set<UUID> = []
    @ObservationIgnored private let networks: any VMNetworkService
    @ObservationIgnored private var serialLogs: [UUID: VMSerialLog] = [:]
    /// Each running VM's hot-plugged USB drives, by `VMUSBDrive.id` (the device's UUID).
    @ObservationIgnored private var usbDevices: [UUID: [UUID: VZUSBMassStorageDevice]] = [:]
    /// Each running VM's passed-through USB devices (`VZUSBPassthroughDevice`), by `USBAccessory.id`.
    @ObservationIgnored private var passthroughDevices: [UUID: [UInt64: any VZUSBDevice]] = [:]
    /// Each running VM's USB controller delegate (hears a passed-through device being unplugged).
    @ObservationIgnored private var usbControllerDelegates: [UUID: NSObject] = [:]
    /// One USB operation at a time per VM (attach, detach, eject, unplug handling, Save State's unplugging).
    @ObservationIgnored private let usbGate = SerialGate<UUID>()
    /// Devices whose leaving is being handled (a second disconnect for one starts nothing).
    @ObservationIgnored private var detachingDevices: Set<VMUSBDeviceKey> = []
    @ObservationIgnored private var pendingLeaves = VMUSBPendingLeaves()
    /// VMs with a snapshot action under way (one at a time per VM).
    @ObservationIgnored private var snapshotBusy: Set<UUID> = []
    /// How files are cloned (tests replace it to act out a volume without APFS clones).
    @ObservationIgnored var cloner: VMFileCloner = .live

    public init(root: URL = VMBundle.defaultRoot(), networks: any VMNetworkService) {
        self.root = root
        self.networks = networks
    }

    // MARK: Inventory

    public func refresh() {
        hasScanned = true
        machines = Self.merge(entries: VMBundleScanner.scan(root: root), previous: machines, liveIDs: Set(instances.keys))
    }

    /// A fresh scan, keeping what only this process knows: notes, the state and progress of VMs
    /// with a live instance or an install, start or download under way, and why a VM still
    /// waiting for its image is waiting. For a VM that isn't busy and whose bundle is readable,
    /// Quick Install files left behind by a finish are deleted again (`removeQuickInstallLeftovers`,
    /// judged from the settings on disk), and the warning about them is worked out afresh: shown
    /// while they are still there, gone once they are.
    nonisolated static func merge(entries: [VMBundleEntry], previous: [VMSummary], liveIDs: Set<UUID>) -> [VMSummary] {
        let previous = Dictionary(previous.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return entries.map { entry in
            var summary = VMSummary(entry: entry)
            let busy = liveIDs.contains(entry.id) || previous[entry.id].map { [.installing, .starting, .downloading].contains($0.state) } == true
            if let old = previous[entry.id] {
                // A busy VM keeps its note; otherwise the leftover part is worked out again below.
                summary.note = busy ? old.note : withoutLeftoverNote(old.note)
                if busy {
                    summary.state = old.state
                    summary.progress = old.progress
                    summary.startedAt = old.startedAt
                }
                if liveIDs.contains(entry.id) {
                    // Still plugged in: only this process knows what is attached to a running VM.
                    summary.usbDrives = old.usbDrives
                    summary.passthroughDevices = old.passthroughDevices
                    summary.usbRestartNeeded = old.usbRestartNeeded
                }
                if !busy, case .waitingForImage = old.state, summary.pendingImageID != nil {
                    summary.state = old.state
                }
            }
            if summary.note == nil, !liveIDs.contains(entry.id), let ran = quickInstallRan(summary) {
                summary.note = ran ? VMQuickInstallNote.finishedPending : VMQuickInstallNote.stoppedEarly
            }
            if !busy, mayHaveQuickInstallLeftovers(entry), let leftovers = removeQuickInstallLeftovers(bundle: VMBundle(url: entry.url)) {
                summary.note = joinedNote([summary.note, leftovers])
            }
            if let warning = damagedBundleSeedWarning(entry) {
                summary.damageReason = joinedNote([summary.damageReason, warning])
            }
            return summary
        }
    }

    /// For a stopped Quick Install VM whose installer ran (its status disk exists): whether it
    /// finished (the marker is there); nil when it never ran. Said again after Låda starts, so Start
    /// Installer Again (or the pending finish) is shown.
    nonisolated static func quickInstallRan(_ vm: VMSummary) -> Bool? {
        guard vm.state == .stopped, !vm.hasSavedState, let config = vm.config, config.kind == .linux, config.quickInstallSeed else {
            return nil
        }
        let status = VMBundle(url: vm.bundleURL).quickInstallStatusURL
        guard FileManager.default.fileExists(atPath: status.path) else { return nil }
        return QuickInstallStatusDisk.isFinished(at: status, vmID: vm.id)
    }

    enum QuickInstallStart: Equatable { case none, finishFirst, resetStatusDisk }

    /// A finished Quick Install whose volume or status disk is still there, because deleting it
    /// failed: deleted now (at every scan of a VM that isn't busy, and at a start). Judged from the
    /// settings on disk, never a scan's copy: a VM still waiting for its image, with a seed
    /// attached (`createBundle` writes that before the seed exists) or an installer is left alone.
    /// Returns what couldn't be deleted, in plain words, or nil.
    nonisolated static func removeQuickInstallLeftovers(bundle: VMBundle) -> String? {
        guard let config = try? bundle.readConfig(), config.pendingImageID == nil,
              !config.quickInstallSeed, config.installerPath == nil else { return nil }
        let fm = FileManager.default
        var stuck: [String] = []
        for (url, label) in [(bundle.quickInstallSeedURL, "Quick Install volume"), (bundle.quickInstallStatusURL, "Quick Install status disk")]
        where fm.fileExists(atPath: url.path) {
            if (try? fm.removeItem(at: url)) == nil { stuck.append(label) }
        }
        guard !stuck.isEmpty else { return nil }
        let why = stuck.contains("Quick Install volume") ? ", it holds the password hash" : ""
        return "\(VMQuickInstallNote.leftoverPrefix) \(stuck.joined(separator: " and ")) (\(bundle.url.lastPathComponent)); delete it by hand\(why)."
    }

    /// A scan only looks further at a readable, undamaged bundle whose settings show no installer
    /// or pending image and that still holds a Quick Install file (the settings on disk decide).
    nonisolated static func mayHaveQuickInstallLeftovers(_ entry: VMBundleEntry) -> Bool {
        guard let config = entry.config, entry.damageReason == nil, config.installerPath == nil, config.pendingImageID == nil else {
            return false
        }
        let bundle = VMBundle(url: entry.url)
        return [bundle.quickInstallSeedURL, bundle.quickInstallStatusURL].contains { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// A damaged bundle (a copy made in Finder, unreadable settings) is never touched, but a Quick
    /// Install volume in it still holds the password hash. Said with the damage reason (the panel a
    /// damaged VM shows), from the scan's own entry, so it is worked out afresh every scan.
    nonisolated static func damagedBundleSeedWarning(_ entry: VMBundleEntry) -> String? {
        guard entry.damageReason != nil,
              FileManager.default.fileExists(atPath: VMBundle(url: entry.url).quickInstallSeedURL.path) else { return nil }
        return "It still holds a Quick Install volume, which holds the password hash: delete this virtual machine, or the folder by hand."
    }

    /// A note without its leftover-files part (wherever it is in the note); nil when nothing is left.
    nonisolated static func withoutLeftoverNote(_ note: String?) -> String? {
        guard let note, let range = note.range(of: VMQuickInstallNote.leftoverPrefix) else { return note }
        let rest = note[range.lowerBound...]
        // The warning ends after "delete it by hand…."; otherwise at the next sentence end.
        let searchFrom = rest.range(of: "delete it by hand")?.upperBound ?? rest.startIndex
        let end = sentenceEnd(in: note, from: searchFrom)
        let before = note[..<range.lowerBound].replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression)
        let after = note[end...].replacingOccurrences(of: "^\\s+", with: "", options: .regularExpression)
        return joinedNote([before.isEmpty ? nil : before, after.isEmpty ? nil : after])
    }

    /// Just past the first "." at or after `start` that ends a sentence (followed by a space or the
    /// end), or the end of the text.
    private nonisolated static func sentenceEnd(in text: String, from start: String.Index) -> String.Index {
        var index = start
        while let dot = text[index...].firstIndex(of: ".") {
            let next = text.index(after: dot)
            if next == text.endIndex || text[next].isWhitespace { return next }
            index = next
        }
        return text.endIndex
    }

    /// The note for an install finished after the guest powered off: the guest's stop error first
    /// (if any), then the finish and any Quick Install file that couldn't be deleted. Throws only
    /// when the settings couldn't be written (the installer is then still attached).
    nonisolated static func finishWithNote(_ config: VMConfig, bundle: VMBundle, stopError: String? = nil) throws -> String {
        _ = try finishQuickInstall(config, bundle: bundle)
        return joinedNote([stopError.map(sentence), "Installation finished: the installer and the Quick Install volume are detached.",
                           removeQuickInstallLeftovers(bundle: bundle)]) ?? ""
    }

    /// The text as a sentence: ending in ".", "!" or "?", also inside a closing bracket or quote
    /// ("(VZErrorDomain error 1.)"); otherwise one is added, so notes joined after it read right.
    nonisolated static func sentence(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return trimmed }
        let core = trimmed.reversed().drop { ")]”’\"'".contains($0) }
        if let last = core.first, ".!?…".contains(last) { return trimmed }
        return trimmed + "."
    }

    /// The parts of a start's note that apply, in order, as one line; nil when none.
    nonisolated static func joinedNote(_ parts: [String?]) -> String? {
        let present = parts.compactMap { $0 }
        return present.isEmpty ? nil : present.joined(separator: " ")
    }

    /// Before any cold boot of a Quick Install VM: a finished install is finished (the installer
    /// and seed detached, never booted again); otherwise the installer starts with an empty status
    /// disk. Returns the configuration to boot and a note when the install was finished, naming
    /// any Quick Install file the finish couldn't delete.
    nonisolated static func prepareColdBoot(_ config: VMConfig, bundle: VMBundle) throws -> (VMConfig, String?) {
        switch quickInstallStart(config, restoring: false,
                                 markerFound: QuickInstallStatusDisk.isFinished(at: bundle.quickInstallStatusURL, vmID: config.id)) {
        case .finishFirst:
            let finished = try finishQuickInstall(config, bundle: bundle)
            return (finished, joinedNote(["Installation finished: the installer and the Quick Install volume were detached before starting.",
                                          removeQuickInstallLeftovers(bundle: bundle)]))
        case .resetStatusDisk:
            try QuickInstallStatusDisk.reset(at: bundle.quickInstallStatusURL)
            return (config, nil)
        case .none:
            return (config, nil)
        }
    }

    /// Detaches the installer and deletes the Quick Install volume (it holds the password hash).
    /// The settings are written first: if that fails, the marker and the seed are still there, so
    /// the next start finishes again instead of booting the installer. Once they are written the
    /// install is finished: files that can't be deleted are leftovers (`removeQuickInstallLeftovers`
    /// retries and reports them), not a failed finish.
    nonisolated static func finishQuickInstall(_ config: VMConfig, bundle: VMBundle) throws -> VMConfig {
        var changed = config
        changed.installerPath = nil
        changed.quickInstallSeed = false
        try bundle.writeConfig(changed)
        try? FileManager.default.removeItem(at: bundle.quickInstallSeedURL)
        try? FileManager.default.removeItem(at: bundle.quickInstallStatusURL)
        return changed
    }

    /// What a start does first for a Quick Install VM: a marker already there means the install
    /// finished (detach the installer, never boot it again); a fresh boot of the installer starts
    /// with an empty status disk; a restore leaves the disk as the saved state saw it.
    nonisolated static func quickInstallStart(_ config: VMConfig, restoring: Bool, markerFound: Bool) -> QuickInstallStart {
        // A restore needs the devices the state was saved with, and its disk as the guest left it.
        guard config.kind == .linux, config.quickInstallSeed, !restoring else { return .none }
        return markerFound ? .finishFirst : .resetStatusDisk
    }

    private func ensureScanned() {
        if !hasScanned { refresh() }
    }

    /// The folder the VM was listed from (a new VM's canonical folder before the first scan).
    private func bundle(_ id: UUID) -> VMBundle {
        VMBundle(url: machine(id)?.bundleURL ?? VMBundle.url(for: id, in: root))
    }

    private func existing(_ id: UUID) throws -> VMSummary {
        ensureScanned()
        guard let vm = machine(id) else { throw VMErrors.failure("That virtual machine no longer exists.") }
        return vm
    }

    private func usable(_ id: UUID) throws -> (VMSummary, VMConfig) {
        let vm = try existing(id)
        if let reason = vm.damageReason {
            throw VMErrors.failure("“\(vm.name)” is damaged: \(reason)", remedy: "Delete it and create it again.")
        }
        guard let config = vm.config else { throw VMErrors.failure("“\(vm.name)” has no settings.") }
        return (vm, config)
    }

    private func update(_ id: UUID, _ change: (inout VMSummary) -> Void) {
        guard let index = machines.firstIndex(where: { $0.id == id }) else { return }
        change(&machines[index])
    }

    private func requireEntitlement() throws {
        guard HostCapabilities.hasEntitlement("com.apple.security.virtualization") else { throw VMErrors.missingEntitlement }
    }

    // MARK: Create and install

    public func create(_ config: VMConfig) async throws {
        ensureScanned()
        if let problem = VMConfigurationBuilder.problem(for: config, existingNames: machines.map(\.name))
            ?? settingsProblem(config, networks: networks)
            ?? VMBundle.diskSpaceProblem(sizeGB: config.diskGB, allocation: config.diskAllocation,
                                         availableBytes: config.diskAllocation == .full ? VMBundle.availableBytes(at: root) : nil) {
            throw VMErrors.failure(problem)
        }
        var config = config
        config.macAddress = config.macAddress.flatMap { ValidationUtils.normalizedMACAddress($0) }
        let bundle = bundle(config.id)
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try bundle.create(config)
            try VMBundle.createDisk(at: bundle.diskURL, bytes: UInt64(config.diskGB) * 1_073_741_824, allocation: config.diskAllocation)
            // The MACAddress file is what the Network Map reads; a custom address is there from the start.
            if let mac = config.macAddress { try mac.write(to: bundle.macAddressURL, atomically: true, encoding: .utf8) }
        } catch {
            try? FileManager.default.removeItem(at: bundle.url)
            throw Self.mapped(error)
        }
        refresh()
    }

    public func installMacOS(id: UUID, ipsw: URL, progress: @escaping @MainActor (Double) -> Void) async throws {
        try refuseWhileBlocked()
        try requireEntitlement()
        let (vm, config) = try usable(id)
        guard config.kind == .macOS else { throw VMErrors.failure("Only macOS virtual machines install from a restore image.") }
        guard vm.state == .stopped else { throw VMErrors.invalidState(vm.name, "install macOS on", vm.state) }
        let bundle = bundle(id)
        update(id) { $0.state = .installing; $0.progress = 0; $0.note = nil; $0.startedAt = Date() }
        var observation: NSKeyValueObservation?
        defer {
            observation?.invalidate()
            instances[id] = nil
            networks.release(vm: id)
            update(id) { $0.state = .stopped; $0.progress = nil }
        }
        do {
            let image = try await VZMacOSRestoreImage.image(from: ipsw)
            guard let requirements = image.mostFeaturefulSupportedConfiguration, requirements.hardwareModel.isSupported else {
                throw VMErrors.failure("This Mac can't run the macOS version in \(ipsw.lastPathComponent).",
                                       remedy: "Use a restore image for this Mac's macOS version or older.")
            }
            if config.cpus < requirements.minimumSupportedCPUCount {
                throw VMErrors.failure("This macOS version needs at least \(requirements.minimumSupportedCPUCount) CPUs; the VM has \(config.cpus).")
            }
            if UInt64(config.memoryMB) * 1_048_576 < requirements.minimumSupportedMemorySize {
                throw VMErrors.failure("This macOS version needs at least \(HostCapabilities.gigabytes(requirements.minimumSupportedMemorySize)) of memory.")
            }
            let platform = VZMacPlatformConfiguration()
            platform.hardwareModel = requirements.hardwareModel
            platform.machineIdentifier = VZMacMachineIdentifier()
            platform.auxiliaryStorage = try VZMacAuxiliaryStorage(creatingStorageAt: bundle.auxiliaryStorageURL,
                                                                  hardwareModel: requirements.hardwareModel,
                                                                  options: [.allowOverwrite])
            let lease = try config.network.privateNetworkID.map { try networks.acquire(networkID: $0, for: id) }
            let vzConfig = try VMConfigurationBuilder.makeConfiguration(for: config, bundle: bundle, macPlatform: platform, network: lease)
            let machine = VZVirtualMachine(configuration: vzConfig)
            instances[id] = machine
            let installer = VZMacOSInstaller(virtualMachine: machine, restoringFromImageAt: ipsw)
            let throttle = LockedProgressThrottle()
            observation = installer.progress.observe(\.fractionCompleted, options: [.new]) { [weak self] p, _ in
                let fraction = p.fractionCompleted
                guard throttle.shouldPublish(fraction) else { return }
                Task { @MainActor in
                    self?.update(id) { $0.progress = fraction }
                    progress(fraction)
                }
            }
            try await installer.install()
            try platform.hardwareModel.dataRepresentation.write(to: bundle.hardwareModelURL, options: .atomic)
            try platform.machineIdentifier.dataRepresentation.write(to: bundle.machineIdentifierURL, options: .atomic)
            update(id) { $0.needsInstall = false }
        } catch {
            try? FileManager.default.removeItem(at: bundle.auxiliaryStorageURL)
            throw Self.mapped(error)
        }
    }

    public func downloadLatestRestoreImage(for id: UUID) async throws -> URL {
        let vm = try existing(id)
        guard vm.state == .stopped else { throw VMErrors.invalidState(vm.name, "download macOS for", vm.state) }
        downloadWaiters.insert(id)
        update(id) { $0.state = .downloading; $0.progress = 0 }
        defer {
            downloadWaiters.remove(id)
            update(id) { $0.state = .stopped; $0.progress = nil }
        }
        // One download at a time: a second caller waits for the one already running, so two
        // downloads never race on the same file.
        if let inFlight = inFlightDownload { return try await inFlight.value }
        let task = Task<URL, Error> { @MainActor [weak self] in
            guard let self else { throw CancellationError() }
            return try await self.fetchLatestRestoreImage()
        }
        inFlightDownload = task
        defer { inFlightDownload = nil }
        return try await task.value
    }

    private func fetchLatestRestoreImage() async throws -> URL {
        let image: VZMacOSRestoreImage
        do {
            image = try await VZMacOSRestoreImage.latestSupported
        } catch {
            throw VMErrors.failure("Couldn't ask Apple for the latest macOS restore image: \(error.localizedDescription)",
                                   remedy: "Check the internet connection, or choose a .ipsw file you already have.")
        }
        let folder = VMBundle.restoreImagesFolder()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let destination = folder.appendingPathComponent(image.url.lastPathComponent)
        if FileManager.default.fileExists(atPath: destination.path) { return destination }
        let throttle = LockedProgressThrottle()
        try await RestoreImageDownloader.download(image.url, to: destination) { [weak self] fraction in
            guard throttle.shouldPublish(fraction) else { return }
            Task { @MainActor in self?.publishDownloadProgress(fraction) }
        }
        return destination
    }

    private func publishDownloadProgress(_ fraction: Double) {
        for id in downloadWaiters { update(id) { $0.progress = fraction } }
    }

    // MARK: Lifecycle

    public func start(id: UUID) async throws {
        try refuseWhileBlocked()
        let (vm, usableConfig) = try usable(id)
        var config = usableConfig
        guard vm.state == .stopped else { throw VMErrors.invalidState(vm.name, "start", vm.state) }
        if let problem = VMSnapshotRules.interruptedRevertProblem(vm) { throw VMErrors.failure(problem) }
        try requireEntitlement()
        if config.pendingImageID != nil { throw VMErrors.waitingForImage(vm.name) }
        if vm.needsInstall { throw VMErrors.failure("macOS isn't installed in “\(vm.name)” yet.", remedy: "Install macOS first.") }
        let bundle = bundle(id)
        var finishedNote: String? = Self.removeQuickInstallLeftovers(bundle: bundle)
        if !FileManager.default.fileExists(atPath: bundle.saveFileURL.path) {
            let (cold, coldNote) = try Self.prepareColdBoot(config, bundle: bundle)
            config = cold
            if let coldNote {
                refresh()
                finishedNote = coldNote
            }
        }
        update(id) { $0.state = .starting; $0.note = nil; $0.startedAt = Date() }
        do {
            var note: String? = finishedNote
            var withoutUSB = false
            if FileManager.default.fileExists(atPath: bundle.saveFileURL.path) {
                do {
                    let (machine, withUSB) = try await restore(id, config: config, bundle: bundle)
                    try await machine.resume()
                    withoutUSB = !withUSB
                    note = Self.joinedNote([withUSB ? "Restored from the saved state." : "Restored from the saved state. " + VMUSBRules.restartNeeded(vm.name),
                                            finishedNote])
                } catch {
                    // A cold boot after all: the status disk decides first, as for any cold boot.
                    let (cold, coldNote) = try Self.prepareColdBoot(config, bundle: bundle)
                    if coldNote != nil { refresh() }
                    note = Self.joinedNote(["The saved state couldn't be restored (\(error.localizedDescription)), so “\(vm.name)” started fresh.",
                                            coldNote, finishedNote])
                    try await makeMachine(id, config: cold, bundle: bundle).start()
                }
                try? FileManager.default.removeItem(at: bundle.saveFileURL)
            } else {
                try await makeMachine(id, config: config, bundle: bundle).start()
            }
            update(id) { $0.state = .running; $0.hasSavedState = false; $0.note = note; $0.usbRestartNeeded = withoutUSB }
        } catch {
            release(id)
            throw Self.mapped(error)
        }
    }

    /// Restores the saved state into a machine with the USB controller, else without it (a state
    /// saved before 1.31): the framework only restores into the configuration it was saved with.
    /// Returns the restored, paused machine and whether it has the controller.
    private func restore(_ id: UUID, config: VMConfig, bundle: VMBundle) async throws -> (VZVirtualMachine, Bool) {
        var failures: [String] = []
        for withUSB in VMUSBRules.restoreAttempts {
            let machine = try makeMachine(id, config: config, bundle: bundle, usbController: withUSB)
            do {
                try await machine.restoreMachineStateFrom(url: bundle.saveFileURL)
                return (machine, withUSB)
            } catch {
                // Either attempt's error may be the real one (it depends on when the state was saved).
                failures.append("\(withUSB ? "with" : "without") a USB port: \(error.localizedDescription)")
            }
        }
        throw VMErrors.failure(failures.joined(separator: "; "))
    }

    private func makeMachine(_ id: UUID, config: VMConfig, bundle: VMBundle, usbController: Bool = true) throws -> VZVirtualMachine {
        // A second attempt (a restore that fell back to a cold boot) gets a fresh log; the network
        // lease is kept (acquire is idempotent per VM), as the first machine may still hold it.
        serialLogs.removeValue(forKey: id)?.close()
        var lease: VMNetworkLease?
        if let networkID = config.network.privateNetworkID {
            lease = try networks.acquire(networkID: networkID, for: id)
        }
        var serial: VMSerialLog?
        let vzConfig: VZVirtualMachineConfiguration
        do {
            if config.serialLog {
                serial = try VMSerialLog(url: bundle.consoleLogURL)
                serialLogs[id] = serial
            }
            vzConfig = try VMConfigurationBuilder.makeConfiguration(for: config, bundle: bundle, network: lease,
                                                                    serialOutput: serial?.guestOutput, usbController: usbController)
        } catch {
            releaseResources(id)
            throw error
        }
        let machine = VZVirtualMachine(configuration: vzConfig)
        let proxy = VMDelegateProxy(onStop: { [weak self] error in
            self?.guestStopped(id, error: error)
        }, onNetworkLost: { [weak self] reason in
            self?.networkLost(id, reason: reason)
        })
        machine.delegate = proxy
        instances[id] = machine
        delegates[id] = proxy
        return machine
    }

    public func pause(id: UUID) async throws {
        let (vm, machine) = try running(id, action: "pause")
        guard machine.canPause else { throw VMErrors.invalidState(vm.name, "pause", vm.state) }
        // Through the USB gate: a device detach under way finishes first, as a paused VM couldn't
        // finish it (and everything queued behind it would wait until a resume).
        try await usbGate.run(id) { [self] in
            // Checked again at its turn: meanwhile it may have been paused (a second click), or
            // Save State, a snapshot or Shut Down may have started.
            let (now, current) = try running(id, action: "pause")
            if now.state == .paused { return }
            guard current === machine, now.state == .running, machine.canPause else {
                throw VMErrors.invalidState(now.name, "pause", now.state)
            }
            do {
                try await machine.pause()
            } catch {
                // Still running: devices taken back while it was pausing are given back now.
                handleLeavesAfterResume(id)
                throw error
            }
            update(id) { $0.state = .paused }
        }
    }

    public func resume(id: UUID) async throws {
        try refuseWhileBlocked()
        let (vm, machine) = try running(id, action: "resume")
        guard machine.canResume else { throw VMErrors.invalidState(vm.name, "resume", vm.state) }
        try await machine.resume()
        update(id) { $0.state = .running }
        handleLeavesAfterResume(id)
    }

    /// Devices taken back while the VM was paused are given back once it runs again (every resume
    /// of a live machine, also Shut Down's). Also one allowed for Låda again meanwhile: taking it
    /// back may have ended the VM's capture, so it is detached and can be attached again.
    private func handleLeavesAfterResume(_ id: UUID) {
        for deviceID in pendingLeaves.take(vm: id) {
            // Nothing else hands this leave back (see `deferred`).
            scheduleDeviceLeft(id, deviceID: deviceID, deferred: true)
        }
    }

    public func saveAndStop(id: UUID) async throws {
        let (vm, machine) = try running(id, action: "save")
        guard vm.state == .running || vm.state == .paused else { throw VMErrors.invalidState(vm.name, "save", vm.state) }
        if let problem = VMUSBRules.saveProblem(vm) { throw VMErrors.failure(problem, remedy: VMUSBRules.pausedSaveRemedy) }
        let wasRunning = vm.state == .running
        let saveURL = bundle(id).saveFileURL
        // A restored state comes back without hot-plugged drives and devices, so they are unplugged
        // first, with the VM marked busy so no other action starts meanwhile. Devices go first: if
        // one can't be detached, no drive has been ejected yet (a drive that then fails to eject
        // leaves the devices detached).
        let hadDrives = !vm.usbDrives.isEmpty
        let hadDevices = !vm.passthroughDevices.isEmpty
        update(id) { $0.state = .saving }
        if hadDevices || hadDrives {
            do {
                try await unplugForSave(id, machine: machine, vmName: vm.name)
            } catch {
                if Self.mayRestoreState(started: machine, current: instances[id], machineState: machine.state) {
                    update(id) { $0.state = machine.state == .running ? .running : .paused }
                }
                throw error
            }
            // Force-stopped meanwhile: release() has set its state; there is nothing to save.
            guard VMUSBGuard.mayWrite(startedWith: machine, current: instances[id]) else {
                throw VMErrors.failure("“\(vm.name)” stopped before its state could be saved.")
            }
        }
        do {
            if machine.canPause { try await machine.pause() }
            try await machine.saveMachineStateTo(url: saveURL)
        } catch {
            try? FileManager.default.removeItem(at: saveURL)
            if wasRunning, machine.canResume { try? await machine.resume() }
            if Self.mayRestoreState(started: machine, current: instances[id], machineState: machine.state) {
                update(id) { $0.state = machine.state == .running ? .running : .paused }
                // Defensive: Save State detaches every device before it pauses.
                if machine.state == .running { handleLeavesAfterResume(id) }
            }
            throw VMErrors.failure("Couldn't save the state of “\(vm.name)”: \(error.localizedDescription)",
                                   remedy: "Shut it down instead. Some guests (and older macOS versions) can't be saved.")
        }
        do {
            try await machine.stop()
        } catch {
            // Saved but still alive: show its real state so Force Stop stays reachable (not after a
            // Force Stop already released it).
            if Self.mayRestoreState(started: machine, current: instances[id], machineState: machine.state) {
                update(id) { $0.state = machine.state == .running ? .running : .paused; $0.hasSavedState = true }
            }
            throw Self.mapped(error)
        }
        release(id)
        update(id) {
            $0.hasSavedState = true
            if let note = VMUSBRules.savedNote(drives: hadDrives, devices: hadDevices) { $0.note = note }
        }
    }

    public func stop(id: UUID) async throws {
        let (vm, machine) = try running(id, action: "shut down")
        try VMErrors.refuseShutDownOfPaused(vm.name, isPaused: machine.state == .paused, blockedReason: startBlockedReason)
        if machine.state == .paused {
            try await machine.resume()
            handleLeavesAfterResume(id)
        }
        guard machine.canRequestStop else {
            throw VMErrors.failure("“\(vm.name)” can't be asked to shut down right now.", remedy: "Use Force Stop.")
        }
        try machine.requestStop()
        update(id) { $0.state = .stopping }
    }

    public func forceStop(id: UUID) async throws {
        let (vm, machine) = try running(id, action: "force stop", allowWhileSaving: true)
        guard machine.canStop else { throw VMErrors.invalidState(vm.name, "force stop", vm.state) }
        try await machine.stop()
        release(id)
    }

    /// The VM's live instance. While its state is being saved (Save & Quit, a snapshot) only Force
    /// Stop may act on it.
    private func running(_ id: UUID, action: String, allowWhileSaving: Bool = false) throws -> (VMSummary, VZVirtualMachine) {
        let vm = try existing(id)
        guard let machine = instances[id], vm.state != .installing, allowWhileSaving || vm.state != .saving else {
            throw VMErrors.invalidState(vm.name, action, vm.state)
        }
        return (vm, machine)
    }

    private func guestStopped(_ id: UUID, error: Error?) {
        release(id)
        let errorNote = error.map { "Stopped with an error: \($0.localizedDescription)" }
        if let errorNote { update(id) { $0.note = errorNote } }
        guard let config = machine(id)?.config, config.kind == .linux, config.quickInstallSeed else { return }
        let finished = QuickInstallStatusDisk.isFinished(at: bundle(id).quickInstallStatusURL, vmID: id)
        if Self.finishesQuickInstall(config, markerFound: finished) {
            do {
                let note = try Self.finishWithNote(config, bundle: bundle(id), stopError: errorNote)
                refresh()
                update(id) { $0.note = note }
            } catch {
                update(id) { $0.note = Self.joinedNote([errorNote.map(Self.sentence), "Couldn't detach the installer: \(error.localizedDescription)"]) }
            }
        } else {
            update(id) { $0.note = Self.joinedNote([errorNote.map(Self.sentence), VMQuickInstallNote.stoppedEarly]) }
        }
    }

    /// A Quick Install is finished only when its installer wrote the completion marker
    /// (`QuickInstallStatusDisk`) as its last step: a guest power-off alone can also be a failed
    /// or cancelled installer, and detaching the installer then would leave an empty disk.
    nonisolated static func finishesQuickInstall(_ config: VMConfig, markerFound: Bool) -> Bool {
        config.kind == .linux && config.quickInstallSeed && markerFound
    }

    /// Detaches the installer and deletes the Quick Install volume (it holds the password hash).
    private func finishInstallation(_ id: UUID, config: VMConfig) throws {
        _ = try Self.finishQuickInstall(config, bundle: bundle(id))
        refresh()
    }

    /// The network device was disconnected; the guest keeps running without it.
    private func networkLost(_ id: UUID, reason: String) {
        guard let vm = machine(id) else { return }
        let text = Self.networkLostMessage(vm.name, reason: reason)
        update(id) { $0.note = text }
        onNetworkLost?(id, text)
    }

    /// The VM's private-network lease and serial log (both kept only while it runs).
    private func releaseResources(_ id: UUID) {
        usbDevices[id] = nil
        passthroughDevices[id] = nil
        usbControllerDelegates[id] = nil
        pendingLeaves.forget(vm: id)
        networks.release(vm: id)
        serialLogs.removeValue(forKey: id)?.close()
    }

    /// Drops the instance and marks the VM stopped.
    private func release(_ id: UUID) {
        instances[id]?.delegate = nil
        instances[id] = nil
        delegates[id] = nil
        releaseResources(id)
        let hasSave = FileManager.default.fileExists(atPath: bundle(id).saveFileURL.path)
        // A note promising to give a device back on resume is moot once the VM is stopped.
        if let vm = machine(id), let note = vm.note,
           vm.passthroughDevices.contains(where: { VMUSBDeviceRules.releasedOnResumeNote(device: $0.title, vm: vm.name) == note }) {
            update(id) { $0.note = nil }
        }
        update(id) {
            $0.state = .stopped
            $0.progress = nil
            $0.hasSavedState = hasSave
            $0.usbDrives = []
            $0.passthroughDevices = []
            $0.usbRestartNeeded = false
        }
    }

    // MARK: USB drives and devices
    //
    // Every attach, detach, eject, unplug handling and Save State's unplugging runs through
    // `usbGate`, one at a time per VM. After every await an operation checks `VMUSBGuard.mayWrite`
    // (still the same running instance, the device still listed) and otherwise stops without
    // writing any state or note: `release()` owns a stopped VM's state.

    public func attachUSBDrive(id: UUID, path: String, readOnly: Bool) async throws -> VMUSBDrive {
        _ = try running(id, action: "attach a USB drive to")
        return try await usbGate.run(id) { [self] in
            let (vm, machine) = try running(id, action: "attach a USB drive to")
            if let problem = VMUSBRules.attachProblem(vm, path: path, readOnly: readOnly, machines: machines) {
                throw VMErrors.failure(problem)
            }
            guard let controller = machine.usbControllers.first else { throw VMErrors.failure(VMUSBRules.restartNeeded(vm.name)) }
            let url = URL(fileURLWithPath: path).standardizedFileURL
            // Listed before the await, so a second attach of the same image meanwhile is refused.
            let reservation = VMUSBDrive(id: UUID(), path: url.path, readOnly: readOnly)
            update(id) { $0.usbDrives.append(reservation) }
            let device: VZUSBMassStorageDevice
            do {
                let attachment = try VZDiskImageStorageDeviceAttachment(url: url, readOnly: readOnly)
                device = VZUSBMassStorageDevice(configuration: VZUSBMassStorageDeviceConfiguration(attachment: attachment))
                try await controller.attach(device: device)
            } catch {
                if VMUSBGuard.mayWrite(startedWith: machine, current: instances[id]) {
                    update(id) { $0.usbDrives.removeAll { $0.id == reservation.id } }
                }
                throw VMErrors.failure("Couldn't attach “\(url.lastPathComponent)” to “\(vm.name)”: \(error.localizedDescription)",
                                       remedy: VMUSBRules.attachFailureRemedy(path: url.path, readOnly: readOnly))
            }
            guard VMUSBGuard.mayWrite(startedWith: machine, current: instances[id]) else {
                throw VMErrors.failure("“\(vm.name)” stopped while “\(url.lastPathComponent)” was being attached.")
            }
            let drive = VMUSBDrive(id: device.uuid, path: url.path, readOnly: readOnly)
            usbDevices[id, default: [:]][drive.id] = device
            update(id) {
                if let index = $0.usbDrives.firstIndex(where: { $0.id == reservation.id }) { $0.usbDrives[index] = drive }
            }
            return drive
        }
    }

    public func ejectUSBDrive(id: UUID, driveID: UUID) async throws {
        _ = try running(id, action: "eject a USB drive from")
        try await usbGate.run(id) { [self] in
            let (vm, machine) = try running(id, action: "eject a USB drive from")
            if let problem = VMUSBRules.ejectProblem(vm, driveID: driveID) { throw VMErrors.failure(problem) }
            try await detach(id, driveID: driveID, machine: machine)
        }
    }

    /// Inside the gate.
    private func detach(_ id: UUID, driveID: UUID, machine: VZVirtualMachine) async throws {
        if let device = usbDevices[id]?[driveID], let controller = device.usbController {
            try await controller.detach(device: device)
        }
        guard VMUSBGuard.mayWrite(startedWith: machine, current: instances[id]) else { return }
        usbDevices[id]?[driveID] = nil
        update(id) { $0.usbDrives.removeAll { $0.id == driveID } }
    }

    /// Save State: every drive (inside the gate).
    private func ejectAllUSBDrives(_ id: UUID, machine: VZVirtualMachine) async throws {
        for drive in self.machine(id)?.usbDrives ?? [] {
            guard VMUSBGuard.mayWrite(startedWith: machine, current: instances[id]) else { return }
            try await detach(id, driveID: drive.id, machine: machine)
        }
    }

    // MARK: USB devices (passthrough, macOS 27)

    public func attachUSBDevice(id: UUID, device: USBAccessory) async throws {
        _ = try running(id, action: "attach a USB device to")
        try await usbGate.run(id) { [self] in
            try await attachDeviceInGate(id, device: device)
        }
    }

    private func attachDeviceInGate(_ id: UUID, device: USBAccessory) async throws {
        let (vm, instance) = try running(id, action: "attach a USB device to")
        if let problem = VMUSBDeviceRules.attachProblem(vm, device: device, machines: machines) { throw VMErrors.failure(problem) }
        guard let controller = instance.usbControllers.first else {
            throw VMErrors.failure(VMUSBDeviceRules.availabilityProblem(vm) ?? VMUSBDeviceRules.restartNeeded(vm.name))
        }
        #if canImport(AccessoryAccess)
        guard #available(macOS 27, *) else {
            throw VMErrors.failure(USBAccessoryRules.explanation(.unsupportedSystem) ?? "")
        }
        guard let accessory = device.handle?.object as? AAUSBAccessory else {
            throw VMErrors.failure("“\(device.title)” isn't connected any more.", remedy: VMUSBDeviceRules.attachFailureRemedy)
        }
        // Listed before the await, so attaching it to another VM meanwhile is refused.
        update(id) { $0.passthroughDevices.append(device) }
        let passthrough: VZUSBPassthroughDevice
        do {
            passthrough = try VZUSBPassthroughDevice(configuration: VZUSBPassthroughDeviceConfiguration(device: accessory))
            if controller.delegate == nil {
                let proxy = VMUSBControllerDelegateProxy { [weak self] uuid in self?.passthroughDeviceUnplugged(id, deviceUUID: uuid) }
                usbControllerDelegates[id] = proxy
                controller.delegate = proxy
            }
            try await controller.attach(device: passthrough)
        } catch {
            if VMUSBGuard.mayWrite(startedWith: instance, current: instances[id]) {
                update(id) { $0.passthroughDevices.removeAll { $0.id == device.id } }
            }
            throw VMErrors.failure("Couldn't attach “\(device.title)” to “\(vm.name)”: \(Self.sentence(Self.usbDeviceErrorText(error)))",
                                   remedy: VMUSBDeviceRules.attachFailureRemedy)
        }
        // Stopped meanwhile: the VM let go of it, and release() owns its state. (The device can't
        // leave the list meanwhile: its leaving is handled through the same gate, after this.)
        guard VMUSBGuard.mayWrite(startedWith: instance, current: instances[id]) else {
            throw VMErrors.failure("“\(vm.name)” stopped while “\(device.title)” was being attached.",
                                   remedy: VMUSBDeviceRules.attachFailureRemedy)
        }
        passthroughDevices[id, default: [:]][device.id] = passthrough
        #else
        throw VMErrors.failure(USBAccessoryRules.explanation(.unsupportedBuild) ?? "")
        #endif
    }

    public func detachUSBDevice(id: UUID, deviceID: UInt64) async throws {
        _ = try running(id, action: "detach a USB device from")
        try await usbGate.run(id) { [self] in
            let (vm, machine) = try running(id, action: "detach a USB device from")
            if let problem = VMUSBDeviceRules.detachProblem(vm, deviceID: deviceID) { throw VMErrors.failure(problem) }
            try await detachDevice(id, deviceID: deviceID, machine: machine)
        }
    }

    public func usbAccessoryDisconnected(_ deviceID: UInt64) {
        for vm in machines where vm.passthroughDevices.contains(where: { $0.id == deviceID }) {
            // A detach for it already under way (or queued) isn't started twice.
            scheduleDeviceLeft(vm.id, deviceID: deviceID)
        }
    }

    /// Handles the device's leaving through the gate, once per VM and device at a time.
    /// `deferred`: a leave put off while the VM was paused, handed back after the resume. The task
    /// that put it off may still hold the key in `detachingDevices` (its defer hasn't run yet), so
    /// a deferred leave runs regardless; it claims the key only when it is free, and releases only
    /// a key it claimed. Another leave for the device that starts meanwhile is still deduped.
    private func scheduleDeviceLeft(_ vmID: UUID, deviceID: UInt64, deferred: Bool = false) {
        let key = VMUSBDeviceKey(vm: vmID, device: deviceID)
        let claimed = !detachingDevices.contains(key)
        guard claimed || deferred else { return }
        if claimed { detachingDevices.insert(key) }
        Task { [self] in
            defer { if claimed { detachingDevices.remove(key) } }
            try? await usbGate.run(vmID) { [self] in
                await deviceLeft(vmID, deviceID: deviceID)
            }
        }
    }

    /// Inside the gate: the device left Låda's list (unplugged, or taken back in Accessory Access).
    /// Unplugged: the framework has detached it already. Taken back: the VM may still hold it, so
    /// it is detached here; if that fails it stays listed, with a note.
    private func deviceLeft(_ id: UUID, deviceID: UInt64) async {
        guard let machine = instances[id], let vm = self.machine(id),
              let device = vm.passthroughDevices.first(where: { $0.id == deviceID }) else { return }
        func listed() -> Bool { self.machine(id)?.passthroughDevices.contains { $0.id == deviceID } == true }
        if let attached = passthroughDevices[id]?[deviceID], let controller = attached.usbController {
            // A paused (or pausing, or resuming) VM can't detach:
            // it gives the device back once it runs again, so nothing
            // (a later Save or Stop) waits on a detach that can't finish.
            if [.paused, .pausing, .resuming].contains(machine.state) {
                pendingLeaves.defer(VMUSBDeviceKey(vm: id, device: deviceID))
                update(id) { $0.note = VMUSBDeviceRules.releasedOnResumeNote(device: device.title, vm: vm.name) }
                return
            }
            do {
                try await controller.detach(device: attached)
            } catch {
                guard VMUSBGuard.mayWrite(startedWith: machine, current: instances[id], deviceListed: listed()) else { return }
                update(id) { $0.note = VMUSBDeviceRules.stillHeldNote(device: device.title, vm: vm.name, reason: error.localizedDescription) }
                return
            }
        }
        guard VMUSBGuard.mayWrite(startedWith: machine, current: instances[id], deviceListed: listed()) else { return }
        passthroughDevices[id]?[deviceID] = nil
        update(id) {
            $0.passthroughDevices.removeAll { $0.id == deviceID }
            $0.note = VMUSBDeviceRules.disconnectedNote(device: device.title, vm: vm.name)
        }
    }

    /// Inside the gate.
    private func detachDevice(_ id: UUID, deviceID: UInt64, machine: VZVirtualMachine) async throws {
        if let device = passthroughDevices[id]?[deviceID], let controller = device.usbController {
            do {
                try await controller.detach(device: device)
            } catch {
                let name = self.machine(id)?.passthroughDevices.first { $0.id == deviceID }?.title ?? "the USB device"
                throw VMErrors.failure("Couldn't detach “\(name)”: \(Self.sentence(error.localizedDescription))",
                                       remedy: VMUSBDeviceRules.stillHeldRemedy(vm: self.machine(id)?.name ?? "the virtual machine"))
            }
        }
        guard VMUSBGuard.mayWrite(startedWith: machine, current: instances[id]) else { return }
        passthroughDevices[id]?[deviceID] = nil
        update(id) { $0.passthroughDevices.removeAll { $0.id == deviceID } }
    }

    /// Save State of a running VM: every passed-through device (inside the gate). A paused VM
    /// holding devices is refused earlier (`VMUSBRules.saveProblem`). Returns the devices'
    /// titles.
    private func detachAllUSBDevices(_ id: UUID, machine: VZVirtualMachine) async throws -> [String] {
        var detached: [String] = []
        let vmName = self.machine(id)?.name ?? "the virtual machine"
        for device in self.machine(id)?.passthroughDevices ?? [] {
            guard VMUSBGuard.mayWrite(startedWith: machine, current: instances[id]) else { break }
            do {
                try await detachDevice(id, deviceID: device.id, machine: machine)
            } catch {
                // The ones already gone are named, so they can be attached again.
                guard !detached.isEmpty else { throw error }
                let failure = (error as? LadaError)?.explanation ?? error.localizedDescription
                throw VMErrors.failure(VMUSBRules.devicesDetachedBeforeFailure(detached: detached, vm: vmName, failure: failure),
                                       remedy: VMUSBDeviceRules.stillHeldRemedy(vm: vmName))
            }
            detached.append(device.title)
        }
        return detached
    }

    /// Save State's unplug phase, through the gate: devices first (if one can't be detached, no
    /// drive has been ejected yet), then drives; a drive that then fails says which devices left.
    private func unplugForSave(_ id: UUID, machine: VZVirtualMachine, vmName: String) async throws {
        try await usbGate.run(id) { [self] in
            let devices = try await detachAllUSBDevices(id, machine: machine)
            do {
                try await ejectAllUSBDrives(id, machine: machine)
            } catch {
                guard !devices.isEmpty else { throw error }
                let reason = (error as? LadaError)?.explanation ?? error.localizedDescription
                throw VMErrors.failure(VMUSBRules.drivesFailedAfterDevices(devices: devices, vm: vmName, reason: reason))
            }
        }
    }

    /// The framework detached a device whose IOService ended (unplugged from the Mac).
    private func passthroughDeviceUnplugged(_ id: UUID, deviceUUID: UUID) {
        guard let deviceID = passthroughDevices[id]?.first(where: { $0.value.uuid == deviceUUID })?.key else { return }
        usbAccessoryDisconnected(deviceID)
    }

    /// Whether a failed save may set the VM's state back: only for the same instance, and only to
    /// a state the machine is really in (never `.paused` for a stopped machine).
    nonisolated static func mayRestoreState(started: AnyObject, current: AnyObject?, machineState: VZVirtualMachine.State) -> Bool {
        VMUSBGuard.mayWrite(startedWith: started, current: current) && (machineState == .running || machineState == .paused)
    }

    /// AccessoryAccess errors in plain words; others as the framework said them.
    nonisolated static func usbDeviceErrorText(_ error: Error) -> String {
        let nsError = error as NSError
        #if canImport(AccessoryAccess)
        if #available(macOS 27, *), nsError.domain == AAErrorDomain {
            switch nsError.code {
            case AAError.Code.accessoryNotAccessible.rawValue: return "the device is in use by another app or process"
            case AAError.Code.invalidAccessoryState.rawValue: return "the device isn't ready to be captured"
            default: break
            }
        }
        #endif
        return nsError.localizedDescription
    }

    // MARK: Library

    public func duplicate(id: UUID, newName: String) async throws -> UUID {
        let (vm, config) = try usable(id)
        if let problem = VMSnapshotRules.interruptedRevertProblem(vm) { throw VMErrors.failure(problem) }
        guard vm.state == .stopped else { throw VMErrors.invalidState(vm.name, "duplicate", vm.state) }
        if let problem = VMConfigurationBuilder.nameProblem(newName, existingNames: machines.map(\.name)) {
            throw VMErrors.failure(problem)
        }
        var copy = config
        copy.id = UUID()
        copy.name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        // Two VMs can't share a MAC address: the copy gets an automatic one.
        copy.macAddress = nil
        // The copy's disk is an APFS clone sharing its blocks, so it isn't preallocated.
        copy.diskAllocation = .sparse
        // A Quick Install seed names the original (hostname, instance id): the copy has none.
        copy.quickInstallSeed = false
        let source = bundle(id)
        let target = bundle(copy.id)
        do {
            // An APFS clone: instant, and blocks are shared until either VM writes them.
            try FileManager.default.copyItem(at: source.url, to: target.url)
            // The saved state is tied to the original's identity; the copy gets its own network
            // address and machine identity, and none of the original's snapshots (they hold its
            // saved states).
            for url in [target.saveFileURL, target.macAddressURL, target.machineIdentifierURL, target.snapshotsFolderURL] {
                try? FileManager.default.removeItem(at: url)
            }
            // Must go: it names the original and holds its password hash (a failure stops the copy).
            if FileManager.default.fileExists(atPath: target.quickInstallSeedURL.path) {
                try FileManager.default.removeItem(at: target.quickInstallSeedURL)
            }
            try? FileManager.default.removeItem(at: target.quickInstallStatusURL)
            if copy.kind == .macOS, !vm.needsInstall {
                try VZMacMachineIdentifier().dataRepresentation.write(to: target.machineIdentifierURL, options: .atomic)
            }
            try target.writeConfig(copy)
        } catch {
            try? FileManager.default.removeItem(at: target.url)
            throw Self.mapped(error)
        }
        refresh()
        return copy.id
    }

    public func delete(id: UUID) async throws {
        let vm = try existing(id)
        guard vm.canDelete else { throw VMErrors.invalidState(vm.name, "delete", vm.state) }
        // To the Trash, so a mistaken delete can be undone in Finder.
        let leftover: Bool
        do {
            leftover = try Self.trashBundle(VMBundle(url: vm.bundleURL)) { url in
                var trashed: NSURL?
                try FileManager.default.trashItem(at: url, resultingItemURL: &trashed)
                return trashed as URL?
            }
        } catch let failed as VMTrashFailed {
            // The volume is gone, so the VM is a plain installer VM now (the scan treats a missing
            // volume the same way when this write fails too).
            if failed.seedDeleted {
                let bundle = VMBundle(url: vm.bundleURL)
                if var config = try? bundle.readConfig(), config.quickInstallSeed {
                    config.quickInstallSeed = false
                    try? bundle.writeConfig(config)
                }
            }
            refresh()
            throw VMErrors.failure(failed.message(vmName: vm.name))
        }
        refresh()
        if leftover { throw VMDeletedWithLeftover(vmName: vm.name) }
    }

    /// Deletes the Quick Install volume where it is (it holds the password hash; the Trash is
    /// privacy-protected, so a delete there can fail), then moves the folder to the Trash with
    /// `trash` (which returns where it went). A volume that can't be deleted doesn't stop the
    /// delete: it is tried once more in the Trash. Returns true when it is still there.
    nonisolated static func trashBundle(_ bundle: VMBundle, trash: (URL) throws -> URL?) throws -> Bool {
        let fm = FileManager.default
        let seedName = bundle.quickInstallSeedURL.lastPathComponent
        var stuck = false
        let hadSeed = fm.fileExists(atPath: bundle.quickInstallSeedURL.path)
        if hadSeed {
            stuck = (try? fm.removeItem(at: bundle.quickInstallSeedURL)) == nil
        }
        let trashed: URL?
        do {
            trashed = try trash(bundle.url)
        } catch {
            // The volume went but the folder stays: say so, the VM now installs without it.
            throw VMTrashFailed(seedDeleted: hadSeed && !stuck, reason: error.localizedDescription)
        }
        guard stuck else { return false }
        // Only a delete that worked counts: a failed stat can't tell "gone" from "can't look".
        if let trashed, (try? fm.removeItem(at: trashed.appendingPathComponent(seedName))) != nil { return false }
        return true
    }

    public func detachInstaller(id: UUID) async throws {
        let (vm, config) = try usable(id)
        guard vm.state == .stopped else { throw VMErrors.invalidState(vm.name, "detach the installer from", vm.state) }
        if vm.hasSavedState { throw VMErrors.savedStateNeedsInstaller(vm.name) }
        try finishInstallation(id, config: config)
    }

    public func updateConfig(_ config: VMConfig) async throws {
        let (vm, current) = try usable(config.id)
        guard vm.canChangeSettings else { throw VMErrors.invalidState(vm.name, "change the settings of", vm.state) }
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
        let bundle = bundle(config.id)
        try bundle.writeConfig(changed)
        if let mac = changed.macAddress, bundle.readMACAddress() != mac {
            try mac.write(to: bundle.macAddressURL, atomically: true, encoding: .utf8)
        }
        refresh()
    }

    public func updateGuestAccess(id: UUID, access: VMGuestAccess?) async throws {
        var (_, config) = try usable(id)
        if let problem = access?.problem { throw VMErrors.failure(problem) }
        config.guestAccess = access
        try bundle(id).writeConfig(config)
        update(id) { $0.config = config }
    }

    public func macAddresses() -> [UUID: String] {
        ensureScanned()
        var result: [UUID: String] = [:]
        for vm in machines {
            if let mac = vm.config?.macAddress.flatMap({ ValidationUtils.normalizedMACAddress($0) }) ?? VMBundle(url: vm.bundleURL).readMACAddress() {
                result[vm.id] = mac
            }
        }
        return result
    }

    public func virtualMachine(for id: UUID) -> VZVirtualMachine? { instances[id] }

    // MARK: Pending images

    public func markWaiting(id: UUID, reason: String) {
        ensureScanned()
        guard machine(id)?.pendingImageID != nil else { return }
        update(id) { $0.state = .waitingForImage(reason); $0.progress = nil }
    }

    public func markDownloading(id: UUID, progress: Double) {
        ensureScanned()
        guard machine(id)?.pendingImageID != nil else { return }
        update(id) { $0.state = .downloading; $0.progress = progress }
    }

    public func clearPendingImage(id: UUID, installerPath: String?) async throws {
        let (vm, config) = try usable(id)
        guard config.pendingImageID != nil || !config.startWhenImageReady else { return }
        guard vm.canDelete else { throw VMErrors.invalidState(vm.name, "attach the image to", vm.state) }
        var changed = config
        changed.pendingImageID = nil
        changed.startWhenImageReady = true
        if let installerPath { changed.installerPath = installerPath }
        try bundle(id).writeConfig(changed)
        update(id) { $0.state = .stopped; $0.progress = nil }
        refresh()
    }

    public func replacePendingImage(id: UUID, with catalogID: String) async throws {
        let (_, config) = try usable(id)
        guard config.pendingImageID != nil, config.pendingImageID != catalogID else { return }
        var changed = config
        changed.pendingImageID = catalogID
        try bundle(id).writeConfig(changed)
        update(id) { $0.config = changed }
    }

    // MARK: Snapshots

    private func snapshotStore(_ id: UUID) -> VMSnapshotStore {
        var store = VMSnapshotStore(bundle: bundle(id))
        store.cloner = cloner
        return store
    }

    /// Runs one snapshot action for the VM at a time, then re-reads the bundles.
    private func withSnapshotLock<T>(_ id: UUID, name: String, _ body: () async throws -> T) async throws -> T {
        guard snapshotBusy.insert(id).inserted else {
            throw VMErrors.failure("Another snapshot action on “\(name)” is still running.", remedy: "Wait for it to finish.")
        }
        defer {
            snapshotBusy.remove(id)
            refresh()
        }
        do {
            return try await body()
        } catch let paused as VMSnapshotTakenButPaused {
            throw paused
        } catch {
            throw Self.mapped(error)
        }
    }

    public func takeSnapshot(id: UUID, name: String, note: String) async throws -> VMSnapshot {
        let vm = try existing(id)
        if let problem = VMSnapshotRules.takeProblem(vm) { throw VMErrors.failure(problem) }
        return try await withSnapshotLock(id, name: vm.name) {
            let store = snapshotStore(id)
            guard vm.state != .stopped else { return try store.capture(name: name, note: note, date: Date()) }
            return try await takeLiveSnapshot(vm, store: store, name: name, note: note)
        }
    }

    /// Pause → save the memory state into the snapshot → clone the files → resume (if it ran). A
    /// VM that stays paused afterwards gets a note and `VMSnapshotTakenButPaused` is thrown.
    private func takeLiveSnapshot(_ vm: VMSummary, store: VMSnapshotStore, name: String, note: String) async throws -> VMSnapshot {
        guard let machine = instances[vm.id] else { throw VMErrors.invalidState(vm.name, "take a snapshot of", vm.state) }
        update(vm.id) { $0.state = .saving }
        defer {
            if instances[vm.id] === machine {
                update(vm.id) { $0.state = machine.state == .running ? .running : .paused }
                // Defensive: a VM holding devices isn't snapshotted, but any leave put off meanwhile goes now.
                if machine.state == .running { handleLeavesAfterResume(vm.id) }
            }
        }
        let (snapshot, stillPaused) = try await VMLiveSnapshot.take(machine: machine, vmName: vm.name, store: store, name: name, note: note)
        if let stillPaused {
            let outcome = VMSnapshotTakenButPaused(snapshot: snapshot, vmName: vm.name, reason: stillPaused)
            update(vm.id) { $0.note = outcome.message }
            throw outcome
        }
        return snapshot
    }

    public func revert(id: UUID, to snapshotID: UUID, current: VMCurrentStateChoice) async throws {
        let vm = try existing(id)
        var keeping = false
        if case .snapshotFirst = current { keeping = true }
        if let problem = VMSnapshotRules.revertProblem(vm, keepingCurrent: keeping) { throw VMErrors.failure(problem) }
        try await withSnapshotLock(id, name: vm.name) {
            let store = snapshotStore(id)
            guard try store.readTree().snapshot(snapshotID) != nil else { throw VMErrors.failure("That snapshot no longer exists.") }
            if case .snapshotFirst(let name, let note) = current {
                _ = try store.capture(name: name, note: note, date: Date())
            }
            try store.revert(to: snapshotID)
        }
    }

    public func deleteSnapshot(id: UUID, snapshotID: UUID) async throws {
        let vm = try existing(id)
        if let reason = VMSnapshotRules.deleteProblem(vm, snapshotID: snapshotID) { throw VMErrors.failure(reason) }
        try await withSnapshotLock(id, name: vm.name) { try snapshotStore(id).delete(snapshotID) }
    }

    public func keepCurrentFiles(id: UUID) async throws {
        let vm = try existing(id)
        guard vm.interruptedRevertID != nil else { return }
        guard vm.state == .stopped else { throw VMErrors.invalidState(vm.name, "keep the files of", vm.state) }
        try await withSnapshotLock(id, name: vm.name) { try snapshotStore(id).clearInterruptedRevert() }
    }

    public func updateSnapshot(id: UUID, snapshotID: UUID, name: String, note: String) async throws {
        let vm = try existing(id)
        if let reason = vm.snapshotsDamageReason { throw VMErrors.failure(reason) }
        try await withSnapshotLock(id, name: vm.name) { try snapshotStore(id).update(snapshotID, name: name, note: note) }
    }

    public func cloneSnapshot(id: UUID, snapshotID: UUID, newName: String, allowFullCopy: Bool) async throws -> VMCloneResult {
        let vm = try existing(id)
        if let problem = VMSnapshotRules.cloneProblem(vm)
            ?? VMConfigurationBuilder.nameProblem(newName, existingNames: machines.map(\.name)) {
            throw VMErrors.failure(problem)
        }
        return try await withSnapshotLock(id, name: vm.name) {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            return try snapshotStore(id).cloneToNewVM(snapshotID, name: newName, root: root, allowFullCopy: allowFullCopy,
                                                      newMacMachineIdentifier: { VZMacMachineIdentifier().dataRepresentation })
        }
    }

    public func snapshotSizes(id: UUID) async -> [UUID: VMStorageSize] {
        guard let vm = machine(id) else { return [:] }
        let store = VMSnapshotStore(bundle: VMBundle(url: vm.bundleURL))
        let targets = vm.snapshots.snapshots.map { ($0.id, store.folder(for: $0.id)) }
        return await Task.detached(priority: .utility) {
            var sizes: [UUID: VMStorageSize] = [:]
            for (snapshotID, folder) in targets { sizes[snapshotID] = VMStorageMeasure.measure(folder) }
            return sizes
        }.value
    }

    public func storageSize(id: UUID) async -> VMStorageSize? {
        guard let url = machine(id)?.bundleURL else { return nil }
        return await Task.detached(priority: .utility) { VMStorageMeasure.measure(url) }.value
    }

    // MARK: Errors

    static func mapped(_ error: Error) -> Error {
        if error is LadaError { return error }
        let nsError = error as NSError
        if nsError.domain == VZErrorDomain, nsError.code == VZError.Code.virtualMachineLimitExceeded.rawValue {
            return VMErrors.limitExceeded
        }
        let text = "\(nsError.localizedDescription) \(nsError.localizedFailureReason ?? "")"
        if text.contains("com.apple.security.virtualization") { return VMErrors.missingEntitlement }
        return VMErrors.failure(nsError.localizedDescription)
    }
}

/// A `ProgressThrottle` that progress callbacks on any thread can share.
final class LockedProgressThrottle: @unchecked Sendable {
    private let lock = NSLock()
    private var throttle = ProgressThrottle()

    func shouldPublish(_ value: Double) -> Bool {
        lock.withLock { throttle.shouldPublish(value) }
    }
}

/// Forwards guest stop events to the service (the framework calls back on the VM's queue, which
/// is the main queue for VMs created on the main actor).
@MainActor
private final class VMDelegateProxy: NSObject, VZVirtualMachineDelegate {
    private let onStop: @MainActor (Error?) -> Void
    private let onNetworkLost: @MainActor (String) -> Void

    init(onStop: @escaping @MainActor (Error?) -> Void, onNetworkLost: @escaping @MainActor (String) -> Void) {
        self.onStop = onStop
        self.onNetworkLost = onNetworkLost
    }

    nonisolated func guestDidStop(_ virtualMachine: VZVirtualMachine) {
        MainActor.assumeIsolated { onStop(nil) }
    }

    nonisolated func virtualMachine(_ virtualMachine: VZVirtualMachine, didStopWithError error: Error) {
        let message = error.localizedDescription
        MainActor.assumeIsolated { onStop(VMErrors.failure(message)) }
    }

    nonisolated func virtualMachine(_ virtualMachine: VZVirtualMachine, networkDevice: VZNetworkDevice,
                                    attachmentWasDisconnectedWithError error: Error) {
        let message = error.localizedDescription
        MainActor.assumeIsolated { onNetworkLost(message) }
    }
}

/// Hears the framework detach a passed-through USB device whose IOService ended (unplugged from
/// the Mac) and passes its UUID to the service on the main actor (the header doesn't promise a queue).
@available(macOS 27, *)
@MainActor
private final class VMUSBControllerDelegateProxy: NSObject, VZUSBController.Delegate {
    private let onUnplugged: @MainActor (UUID) -> Void

    init(onUnplugged: @escaping @MainActor (UUID) -> Void) {
        self.onUnplugged = onUnplugged
    }

    nonisolated func usbController(_ usbController: VZUSBController, usbPassthroughDeviceDidDisconnect device: VZUSBPassthroughDevice) {
        let uuid = device.uuid
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.onUnplugged(uuid) }
        }
    }
}

/// Downloads a restore image with progress, moving it into place only when complete.
private final class RestoreImageDownloader: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let destination: URL
    private let onProgress: @Sendable (Double) -> Void
    private var continuation: CheckedContinuation<Void, Error>?
    private var moveError: Error?
    private let lock = NSLock()

    private init(destination: URL, onProgress: @escaping @Sendable (Double) -> Void) {
        self.destination = destination
        self.onProgress = onProgress
    }

    static func download(_ source: URL, to destination: URL, onProgress: @escaping @Sendable (Double) -> Void) async throws {
        let downloader = RestoreImageDownloader(destination: destination, onProgress: onProgress)
        let session = URLSession(configuration: .default, delegate: downloader, delegateQueue: nil)
        let task = session.downloadTask(with: source)
        defer { session.finishTasksAndInvalidate() }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                downloader.lock.withLock { downloader.continuation = continuation }
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        onProgress(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite))
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        if let http = downloadTask.response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            lock.withLock { moveError = VMErrors.failure("Apple's server answered \(http.statusCode) for the restore image.") }
            return
        }
        do {
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.moveItem(at: location, to: destination)
        } catch {
            lock.withLock { moveError = error }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let continuation = lock.withLock { () -> CheckedContinuation<Void, Error>? in
            defer { self.continuation = nil }
            return self.continuation
        }
        if let error = error ?? lock.withLock({ moveError }) {
            continuation?.resume(throwing: error)
        } else {
            continuation?.resume()
        }
    }
}

extension LiveVirtualMachineService {
    public func networkAddresses() async -> [UUID: String] {
        let targets = machines.filter { $0.state.isActive }.map { ($0.id, VMBundle(url: $0.bundleURL).macAddressURL) }
        guard !targets.isEmpty else { return [:] }
        return await Task.detached(priority: .utility) {
            DHCPLeasesParser.addresses(forMACFiles: targets, leases: DHCPLeasesParser.read())
        }.value
    }

    fileprivate func refuseWhileBlocked() throws {
        if let startBlockedReason { throw VMErrors.failure(startBlockedReason) }
    }
}

/// The VM's folder couldn't be moved to the Trash (the VM stays). `seedDeleted`: its Quick
/// Install volume was deleted before the move, so its installer will start without the answers.
public struct VMTrashFailed: Error, Equatable {
    public let seedDeleted: Bool
    public let reason: String

    public func message(vmName: String) -> String {
        let base = "Couldn't move “\(vmName)” to the Trash: \(LiveVirtualMachineService.sentence(reason))"
        guard seedDeleted else { return base }
        return base + " Its Quick Install volume was already deleted, so if you keep it, its installer starts without the answers "
            + "and you install by hand."
    }
}

/// A VM that was moved to the Trash, but whose Quick Install volume couldn't be deleted: shown as a
/// warning (the delete itself worked).
public struct VMDeletedWithLeftover: ActivityWarning, LocalizedError, Equatable {
    public let vmName: String

    public var warningMessage: String {
        "“\(vmName)” is in the Trash, but its Quick Install volume couldn't be deleted. It holds the password hash of the user Quick Install created."
    }
    public var warningRemedy: String { "Empty the Trash to remove it." }
    public var errorDescription: String? { warningMessage }
}
