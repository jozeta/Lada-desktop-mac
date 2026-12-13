import Foundation
@preconcurrency import Virtualization

/// Linux and macOS virtual machines on Apple's Virtualization framework.
///
/// This is the one part of Låda that doesn't go through the `container` CLI: VMs run in-process
/// (`VZVirtualMachine` on the main actor) and stop when Låda quits. Implementations are
/// `@Observable`, so views reading `machines` update when it changes.
@MainActor
public protocol VirtualMachineService: AnyObject {
    var machines: [VMSummary] { get }
    /// While set, starting, resuming and installing macOS are refused with this text (Låda is
    /// installing an update and would end the VM when it restarts).
    var startBlockedReason: String? { get set }
    /// Re-reads the bundles on disk (keeps the state of VMs that are running).
    func refresh()
    func create(_ config: VMConfig) async throws
    func installMacOS(id: UUID, ipsw: URL, progress: @escaping @MainActor (Double) -> Void) async throws
    /// Downloads the newest macOS this Mac supports. The VM shows `.downloading` with progress
    /// meanwhile; concurrent callers share one download.
    func downloadLatestRestoreImage(for id: UUID) async throws -> URL
    func start(id: UUID) async throws
    func pause(id: UUID) async throws
    func resume(id: UUID) async throws
    func saveAndStop(id: UUID) async throws
    /// Asks the guest to shut down.
    func stop(id: UUID) async throws
    func forceStop(id: UUID) async throws
    func duplicate(id: UUID, newName: String) async throws -> UUID
    /// Moves the VM to the Trash. Throws `VMDeletedWithLeftover` (an `ActivityWarning`) when it is
    /// gone but its Quick Install volume is still in the Trash.
    func delete(id: UUID) async throws
    /// Detaches the installer and, after a Quick Install, deletes its seed volume ("Finish installation").
    func detachInstaller(id: UUID) async throws
    /// A VM waiting for its image: the download isn't running, for this reason. Kept across
    /// `refresh()`. Ignored for VMs without a pending image.
    func markWaiting(id: UUID, reason: String)
    /// A VM waiting for its image: the download is running. Kept across `refresh()`. Ignored for
    /// VMs without a pending image.
    func markDownloading(id: UUID, progress: Double)
    /// The image arrived: forgets the pending image (and attaches `installerPath`, when given) so
    /// the VM can be installed or started. The VM is stopped afterwards.
    func clearPendingImage(id: UUID, installerPath: String?) async throws
    /// A waiting VM's image is no longer offered: it waits for `catalogID` instead. Ignored for
    /// VMs without a pending image.
    func replacePendingImage(id: UUID, with catalogID: String) async throws
    /// Saves changed settings of a stopped VM (`config.id` names it). Refused while it runs, for a
    /// change of kind or disk, for anything but its name and Start at launch while it has a saved
    /// state (restoring needs the same hardware), and for settings `problem`/`settingsProblem` reject.
    func updateConfig(_ config: VMConfig) async throws
    /// Saves how Låda reaches the guest over SSH (any state, also while it runs).
    func updateGuestAccess(id: UUID, access: VMGuestAccess?) async throws
    /// Every VM's MAC address (custom, or the automatic one in its bundle once it has one).
    func macAddresses() -> [UUID: String]
    func virtualMachine(for id: UUID) -> VZVirtualMachine?
    /// The IPv4 address macOS's NAT gave each running VM, as reported in its DHCP leases (matched
    /// by the VM's MAC address). VMs with no lease are left out; never fails.
    func networkAddresses() async -> [UUID: String]
    // MARK: USB drives (VMUSB.swift; `VMSummary.usbDrives` lists each VM's)

    /// Attaches a disk image to a running VM as a USB drive, hot-plugged. Refused per
    /// `VMUSBRules.attachProblem`.
    func attachUSBDrive(id: UUID, path: String, readOnly: Bool) async throws -> VMUSBDrive
    /// Unplugs an attached drive (the guest should eject it first, as with a real USB stick).
    func ejectUSBDrive(id: UUID, driveID: UUID) async throws
    // MARK: USB devices (USBAccessories/; `VMSummary.passthroughDevices` lists each VM's)

    /// Passes a physical USB device the user allowed for Låda through to a running VM (macOS 27,
    /// hot-plugged). Refused per `VMUSBDeviceRules.attachProblem`: one VM per device.
    func attachUSBDevice(id: UUID, device: USBAccessory) async throws
    /// Gives the device back to the Mac.
    func detachUSBDevice(id: UUID, deviceID: UInt64) async throws
    /// The device left the Mac (unplugged, or taken back by the system): every VM that had it
    /// loses it, with a note saying so. Never fails.
    func usbAccessoryDisconnected(_ deviceID: UInt64)
    // MARK: Snapshots (VMSnapshot.swift; `VMSummary.snapshots` holds each VM's tree)

    /// Takes a snapshot under the current state. Stopped VMs: APFS clones of the bundle's files (and
    /// of a saved state, when there is one). Running or paused VMs: paused, their memory state saved
    /// into the snapshot, the files cloned, then resumed if they were running. Refused per
    /// `VMSnapshotRules.takeProblem`.
    func takeSnapshot(id: UUID, name: String, note: String) async throws -> VMSnapshot
    /// Puts a stopped VM back to a snapshot. `current` says what happens to the current state:
    /// kept as a snapshot first, or discarded (the caller asks the user; never implicit).
    func revert(id: UUID, to snapshotID: UUID, current: VMCurrentStateChoice) async throws
    /// After an interrupted revert (`VMSummary.interruptedRevertID`): keeps the files as they are
    /// and lets the VM start again. Only after the user confirmed `VMSnapshotRules.keepCurrentFilesWarning`.
    func keepCurrentFiles(id: UUID) async throws
    /// Deletes one snapshot's files; its children move to its parent. Allowed in any VM state,
    /// except for the snapshot an interrupted revert was restoring (`VMSnapshotRules.deleteProblem`).
    func deleteSnapshot(id: UUID, snapshotID: UUID) async throws
    func updateSnapshot(id: UUID, snapshotID: UUID, name: String, note: String) async throws
    /// A new, stopped VM from a snapshot: disk and boot storage are APFS clones (shared blocks), with a
    /// new id, MAC address and machine identity, and no saved state. On a volume without clones it
    /// is refused (`VMErrors.isCloneUnsupported`) unless `allowFullCopy`.
    func cloneSnapshot(id: UUID, snapshotID: UUID, newName: String, allowFullCopy: Bool) async throws -> VMCloneResult
    /// Each snapshot's measured size (missing: not measurable).
    func snapshotSizes(id: UUID) async -> [UUID: VMStorageSize]
    /// The whole bundle's measured size (for a clone: `privateBytes` is what it uses on its own).
    func storageSize(id: UUID) async -> VMStorageSize?
    /// Called when a running VM's network device is disconnected (the VM keeps running): the VM
    /// and the message in plain words. The framework's only signal for it.
    var onNetworkLost: (@MainActor (UUID, String) -> Void)? { get set }
}

extension VirtualMachineService {
    public func machine(_ id: UUID) -> VMSummary? { machines.first { $0.id == id } }

    /// Other VMs' names → MAC addresses, for `ValidationUtils.macAddressProblem(_:usedBy:)`.
    public func macAddressesInUse(excluding id: UUID?) -> [String: String] {
        let addresses = macAddresses()
        var result: [String: String] = [:]
        for vm in machines where vm.id != id {
            if let mac = addresses[vm.id] { result[vm.name] = mac }
        }
        return result
    }

    /// What blocks these settings beyond `VMConfigurationBuilder.problem`: a MAC address another VM
    /// uses, a private network that doesn't exist (or can't be used on this Mac). Nil when fine.
    public func settingsProblem(_ config: VMConfig, networks: (any VMNetworkService)?) -> String? {
        if let mac = config.macAddress,
           let problem = ValidationUtils.macAddressProblem(mac, usedBy: macAddressesInUse(excluding: config.id)) {
            return problem
        }
        if let networkID = config.network.privateNetworkID {
            guard let networks, networks.supportsPrivateNetworks else { return "Private VM networks need macOS 26 or later." }
            guard networks.network(networkID) != nil else { return "Its private VM network no longer exists; choose another." }
        }
        return nil
    }

    public var activeMachines: [VMSummary] { machines.filter { $0.state.isActive } }

    /// "“lab-vm” lost its network: Internal Network Error."
    public static func networkLostMessage(_ name: String, reason: String) -> String {
        let trimmed = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        return "“\(name)” lost its network: \(trimmed.hasSuffix(".") ? trimmed : trimmed + ".")"
    }
}

/// Lets through only progress worth redrawing: a step of at least 0.5 %, any change after 0.25 s,
/// and completion. A 15 GB download reports ~10^5 chunks; this keeps it to a few hundred updates.
public struct ProgressThrottle: Sendable {
    public var minimumStep = 0.005
    public var minimumInterval: TimeInterval = 0.25
    private var lastValue: Double?
    private var lastTime: Date?

    public init() {}

    public mutating func shouldPublish(_ value: Double, at time: Date = Date()) -> Bool {
        let publish: Bool
        if let lastValue, let lastTime {
            publish = value != lastValue
                && (value >= 1 || abs(value - lastValue) >= minimumStep || time.timeIntervalSince(lastTime) >= minimumInterval)
        } else {
            publish = true
        }
        if publish {
            lastValue = value
            lastTime = time
        }
        return publish
    }
}
