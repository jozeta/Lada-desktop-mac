import CryptoKit
import Foundation

// MARK: - Configuration

public enum VMKind: String, Codable, CaseIterable, Sendable {
    case linux
    case macOS

    public var displayName: String {
        switch self {
        case .linux: return "Linux"
        case .macOS: return "macOS"
        }
    }
}

/// A Mac folder shared with the guest.
public struct VMShare: Codable, Hashable, Sendable {
    public var path: String
    public var readOnly: Bool

    public init(path: String, readOnly: Bool) {
        self.path = path
        self.readOnly = readOnly
    }
}

/// How a VM reaches the network.
public enum VMNetworkChoice: Codable, Hashable, Sendable {
    /// Apple's shared NAT (macOS gives the address): what every VM had before 1.24.
    case nat
    /// No network device at all.
    case none
    /// A Låda private VM network (vmnet, macOS 26+), by its id in `VMNetworks.json`.
    case privateNetwork(UUID)

    private static let privatePrefix = "private:"

    /// Stored as one string: `nat`, `none` or `private:<UUID>`.
    public init(from decoder: Decoder) throws {
        let text = try decoder.singleValueContainer().decode(String.self)
        switch text {
        case "nat": self = .nat
        case "none": self = .none
        default:
            // An unknown mode is an error, never NAT: a VM meant to be isolated must not get a network.
            guard text.hasPrefix(Self.privatePrefix), let id = UUID(uuidString: String(text.dropFirst(Self.privatePrefix.count))) else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Unknown network mode \(text)"))
            }
            self = .privateNetwork(id)
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .nat: try container.encode("nat")
        case .none: try container.encode("none")
        case .privateNetwork(let id): try container.encode(Self.privatePrefix + id.uuidString)
        }
    }

    public var privateNetworkID: UUID? {
        if case .privateNetwork(let id) = self { return id }
        return nil
    }
}

/// How the disk image's blocks are allocated.
public enum VMDiskAllocation: String, Codable, CaseIterable, Sendable {
    /// Blocks are allocated as the guest writes (the default).
    case sparse
    /// Every block is reserved when the VM is created.
    case full
}

/// The guest's display.
public struct VMDisplay: Equatable, Sendable {
    public static let minimumWidth = 640
    public static let minimumHeight = 480
    /// The largest Apple display (Pro Display XDR).
    public static let maximumWidth = 6016
    public static let maximumHeight = 3384
    /// The density Låda used for every macOS VM before the Retina option existed.
    public static let legacyPixelsPerInch = 80

    public var width: Int
    public var height: Int
    /// macOS guests: Retina (220 ppi) or not (110 ppi); nil for VMs made before the option (80 ppi).
    /// Linux guests ignore it (the guest scales itself).
    public var hiDPI: Bool?

    public init(width: Int, height: Int, hiDPI: Bool?) {
        self.width = width
        self.height = height
        self.hiDPI = hiDPI
    }

    public var pixelsPerInch: Int {
        switch hiDPI {
        case .some(true): return 220
        case .some(false): return 110
        case .none: return Self.legacyPixelsPerInch
        }
    }
}

/// A virtual machine's settings, stored as `config.json` in its bundle.
public struct VMConfig: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var kind: VMKind
    public var cpus: Int
    public var memoryMB: Int
    public var diskGB: Int
    public var shares: [VMShare]
    public var rosetta: Bool
    public var clipboard: Bool
    /// Linux: the installer ISO, attached read-only as a USB drive until it's detached.
    public var installerPath: String?
    public var displayWidth: Int
    public var displayHeight: Int
    /// The catalog image the VM waits for (its installer is still downloading, or the download
    /// stopped). Cleared when the installation or first start begins; the VM never boots while set.
    public var pendingImageID: String?
    /// NAT (default), none, or a Låda private VM network.
    public var network: VMNetworkChoice
    /// A custom MAC address (lowercase, colon-separated); nil = automatic (generated once and kept
    /// in the bundle's `MACAddress` file, which stays the source of truth for both).
    public var macAddress: String?
    /// See `VMDisplay.hiDPI`.
    public var displayHiDPI: Bool?
    /// A speaker (host audio output). On for new VMs; off for VMs made before 1.24 (they had none).
    public var audioOutput: Bool
    /// A microphone (host audio input; macOS asks for permission on first start).
    public var audioInput: Bool
    /// Start this VM when Låda opens.
    public var startAtLaunch: Bool
    /// Linux: boot with the installer attached (when there is one). Off boots from the disk while
    /// keeping `installerPath`.
    public var attachInstaller: Bool
    /// Linux: let the guest run its own VMs (needs `VZGenericPlatformConfiguration.isNestedVirtualizationSupported`).
    public var nestedVirtualization: Bool
    /// Write the guest's serial console to `console.log` in the bundle (size-capped).
    public var serialLog: Bool
    public var diskAllocation: VMDiskAllocation
    /// Linux, managed by Låda: start the VM once its pending installer image is attached (the
    /// wizard's "Start after creating"). Stored so Retry after a relaunch does the same; set back
    /// to true once the image is attached.
    public var startWhenImageReady: Bool
    /// Linux, managed by Låda: a Quick Install seed volume (`VMBundle.quickInstallSeedURL`) is in
    /// the bundle and attached read-only next to the installer until the installation finishes.
    public var quickInstallSeed: Bool
    /// SSH into the guest (stats, Terminal, Files): the user and port, and the key Quick Install
    /// gave it. Changed on its own (`updateGuestAccess`), in any state; nil = not set up.
    public var guestAccess: VMGuestAccess?

    public init(id: UUID, name: String, kind: VMKind, cpus: Int, memoryMB: Int, diskGB: Int, shares: [VMShare],
                rosetta: Bool, clipboard: Bool, installerPath: String?, displayWidth: Int, displayHeight: Int,
                pendingImageID: String? = nil, network: VMNetworkChoice = .nat, macAddress: String? = nil,
                displayHiDPI: Bool? = nil, audioOutput: Bool = true, audioInput: Bool = false, startAtLaunch: Bool = false,
                attachInstaller: Bool = true, nestedVirtualization: Bool = false, serialLog: Bool = false,
                diskAllocation: VMDiskAllocation = .sparse, startWhenImageReady: Bool = true, quickInstallSeed: Bool = false,
                guestAccess: VMGuestAccess? = nil) {
        self.id = id
        self.name = name
        self.kind = kind
        self.cpus = cpus
        self.memoryMB = memoryMB
        self.diskGB = diskGB
        self.shares = shares
        self.rosetta = rosetta
        self.clipboard = clipboard
        self.installerPath = installerPath
        self.displayWidth = displayWidth
        self.displayHeight = displayHeight
        self.pendingImageID = pendingImageID
        self.network = network
        self.macAddress = macAddress
        self.displayHiDPI = displayHiDPI
        self.audioOutput = audioOutput
        self.audioInput = audioInput
        self.startAtLaunch = startAtLaunch
        self.attachInstaller = attachInstaller
        self.nestedVirtualization = nestedVirtualization
        self.serialLog = serialLog
        self.diskAllocation = diskAllocation
        self.startWhenImageReady = startWhenImageReady
        self.quickInstallSeed = quickInstallSeed
        self.guestAccess = guestAccess
    }

    public var display: VMDisplay {
        get { VMDisplay(width: displayWidth, height: displayHeight, hiDPI: displayHiDPI) }
        set {
            displayWidth = newValue.width
            displayHeight = newValue.height
            displayHiDPI = newValue.hiDPI
        }
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, kind, cpus, memoryMB, diskGB, shares, rosetta, clipboard, installerPath, displayWidth, displayHeight
        case pendingImageID
        case network, macAddress, displayHiDPI, audioOutput, audioInput, startAtLaunch, attachInstaller, nestedVirtualization
        case serialLog, diskAllocation, startWhenImageReady, quickInstallSeed, guestAccess
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        kind = try c.decode(VMKind.self, forKey: .kind)
        cpus = try c.decode(Int.self, forKey: .cpus)
        memoryMB = try c.decode(Int.self, forKey: .memoryMB)
        diskGB = try c.decode(Int.self, forKey: .diskGB)
        shares = try c.decode([VMShare].self, forKey: .shares)
        rosetta = try c.decode(Bool.self, forKey: .rosetta)
        clipboard = try c.decode(Bool.self, forKey: .clipboard)
        installerPath = try c.decodeIfPresent(String.self, forKey: .installerPath)
        displayWidth = try c.decode(Int.self, forKey: .displayWidth)
        displayHeight = try c.decode(Int.self, forKey: .displayHeight)
        // Configs written before pending images existed have no such key.
        pendingImageID = try c.decodeIfPresent(String.self, forKey: .pendingImageID)
        // Configs written before 1.24 have none of these: the defaults are what those VMs had.
        network = try c.decodeIfPresent(VMNetworkChoice.self, forKey: .network) ?? .nat
        macAddress = try c.decodeIfPresent(String.self, forKey: .macAddress)
        displayHiDPI = try c.decodeIfPresent(Bool.self, forKey: .displayHiDPI)
        audioOutput = try c.decodeIfPresent(Bool.self, forKey: .audioOutput) ?? false
        audioInput = try c.decodeIfPresent(Bool.self, forKey: .audioInput) ?? false
        startAtLaunch = try c.decodeIfPresent(Bool.self, forKey: .startAtLaunch) ?? false
        attachInstaller = try c.decodeIfPresent(Bool.self, forKey: .attachInstaller) ?? true
        nestedVirtualization = try c.decodeIfPresent(Bool.self, forKey: .nestedVirtualization) ?? false
        serialLog = try c.decodeIfPresent(Bool.self, forKey: .serialLog) ?? false
        diskAllocation = try c.decodeIfPresent(VMDiskAllocation.self, forKey: .diskAllocation) ?? .sparse
        startWhenImageReady = try c.decodeIfPresent(Bool.self, forKey: .startWhenImageReady) ?? true
        quickInstallSeed = try c.decodeIfPresent(Bool.self, forKey: .quickInstallSeed) ?? false
        guestAccess = try c.decodeIfPresent(VMGuestAccess.self, forKey: .guestAccess)
    }
}

extension VMConfig {
    /// These settings with the fields Låda manages itself (the pending image, the installer path,
    /// start when the image is ready, the Quick Install seed, guest access, which has its own
    /// `updateGuestAccess`) taken from `current`.
    public func keepingManagedFields(of current: VMConfig) -> VMConfig {
        var merged = self
        merged.pendingImageID = current.pendingImageID
        merged.installerPath = current.installerPath
        merged.startWhenImageReady = current.startWhenImageReady
        merged.quickInstallSeed = current.quickInstallSeed
        merged.guestAccess = current.guestAccess
        return merged
    }

    /// Why `changed` can't replace this VM's settings (`hasSavedState`: it has a saved state), or nil.
    public func updateProblem(_ changed: VMConfig, hasSavedState: Bool) -> String? {
        if changed.id != id { return "Those settings belong to another virtual machine." }
        if changed.kind != kind { return "A virtual machine can't change between Linux and macOS." }
        if changed.diskGB != diskGB || changed.diskAllocation != diskAllocation {
            return "The disk can't change after the virtual machine is created."
        }
        if hasSavedState {
            var comparable = changed
            comparable.name = name
            comparable.startAtLaunch = startAtLaunch
            if comparable != self {
                return "It has a saved state, which only restores with the same hardware. Start it and shut it down first."
            }
        }
        return nil
    }
}

// MARK: - State shown in the list

public enum VMState: Sendable, Hashable {
    case stopped
    case starting
    case running
    case paused
    case saving
    case stopping
    case downloading
    case installing
    /// Waiting for its installer image: the download isn't running (interrupted, failed or
    /// cancelled). The reason is in plain words.
    case waitingForImage(String)

    /// What a bundle with a pending image shows until Låda knows more (after a relaunch).
    public static let interruptedDownload = VMState.waitingForImage(VMPendingReason.downloadInterrupted)

    public var displayName: String {
        switch self {
        case .stopped: return "Stopped"
        case .starting: return "Starting"
        case .running: return "Running"
        case .paused: return "Paused"
        case .saving: return "Saving"
        case .stopping: return "Stopping"
        case .downloading: return "Downloading"
        case .installing: return "Installing"
        case .waitingForImage: return "Waiting for image"
        }
    }

    /// The VM holds a running (or paused) instance in Låda's process.
    public var isActive: Bool {
        switch self {
        case .running, .paused, .starting, .saving, .stopping, .installing: return true
        case .stopped, .downloading, .waitingForImage: return false
        }
    }
}

/// What a stopped Quick Install says.
public enum VMQuickInstallNote {
    /// The guest stopped without the installer's completion marker: installer and seed stay attached.
    public static let stoppedEarly = "The installer stopped before finishing. Start the installer again, or click Finish Installation if Linux is installed."
    /// The installer wrote its marker but Låda didn't see the guest stop (it quit, or detaching failed).
    public static let finishedPending = "The installer finished. Starting the VM detaches the installer and the Quick Install volume first, or click Finish Installation."
    /// How a note about Quick Install files that couldn't be deleted starts; every scan drops it
    /// and says it again only while the files are still there.
    public static let leftoverPrefix = "Låda couldn't delete the"
}

/// Why a VM is waiting for its image, when the download didn't say more.
public enum VMPendingReason {
    /// Låda quit (or the VM list was read) while the download wasn't running.
    public static let downloadInterrupted = "Download interrupted"
    /// The download was cancelled.
    public static let imageNotDownloaded = "Image not downloaded"
}

public struct VMSummary: Identifiable, Equatable, Sendable {
    public let id: UUID
    /// Nil when `config.json` is missing or unreadable (the bundle is damaged).
    public var config: VMConfig?
    public var bundleURL: URL
    public var state: VMState
    public var hasSavedState: Bool
    /// macOS only: no completed installation yet.
    public var needsInstall: Bool
    /// Why the bundle can't be used, in plain words; nil for a usable VM.
    public var damageReason: String?
    /// The most recent thing worth telling the user (a restore that fell back to a cold boot).
    public var note: String?
    /// 0...1 while downloading or installing.
    public var progress: Double?
    /// The VM's snapshots (empty when it has none, or when the list can't be read).
    public var snapshots: VMSnapshotTree
    /// Why the snapshot list can't be read, in plain words; snapshot actions are refused meanwhile.
    public var snapshotsDamageReason: String?
    /// A revert to this snapshot stopped half-way (Låda quit): the files may be mixed. Starting and
    /// new snapshots are refused until it is reverted again.
    public var interruptedRevertID: UUID?
    /// Disk images attached as USB drives while it runs (`VMUSBDrive`); empty when stopped.
    public var usbDrives: [VMUSBDrive] = []
    /// Physical USB devices passed through to it while it runs (`USBAccessory`, macOS 27); empty
    /// when stopped. A device is attached to one VM at a time.
    public var passthroughDevices: [USBAccessory] = []
    /// Running, but resumed from a state saved without a USB controller: no drives until a cold boot.
    public var usbRestartNeeded = false
    /// When Låda last started (or began installing) this VM: when its Virtualization process
    /// appeared, so VM stats can tell the processes of VMs started earlier apart.
    public var startedAt: Date?

    /// The VM's name, or its bundle folder's name when the settings can't be used.
    public var name: String { config?.name ?? bundleURL.deletingPathExtension().lastPathComponent }
    public var kind: VMKind? { config?.kind }
    public var isDamaged: Bool { damageReason != nil }
    /// The catalog image this VM waits for, if any.
    public var pendingImageID: String? { config?.pendingImageID }

    /// Stopped, or waiting for an image whose download isn't running: its settings may change.
    public var canChangeSettings: Bool {
        switch state {
        case .stopped, .waitingForImage: return true
        default: return false
        }
    }

    /// Stopped, or waiting for an image (deleting it leaves the download running).
    public var canDelete: Bool {
        switch state {
        case .stopped, .waitingForImage: return true
        case .downloading: return pendingImageID != nil
        default: return false
        }
    }

    public init(id: UUID, config: VMConfig?, bundleURL: URL, state: VMState = .stopped, hasSavedState: Bool = false,
                needsInstall: Bool = false, damageReason: String? = nil, note: String? = nil, progress: Double? = nil,
                snapshots: VMSnapshotTree = VMSnapshotTree(), snapshotsDamageReason: String? = nil) {
        self.id = id
        self.config = config
        self.bundleURL = bundleURL
        self.state = state
        self.hasSavedState = hasSavedState
        self.needsInstall = needsInstall
        self.damageReason = damageReason
        self.note = note
        self.progress = progress
        self.snapshots = snapshots
        self.snapshotsDamageReason = snapshotsDamageReason
    }

    init(entry: VMBundleEntry) {
        let pending = entry.config?.pendingImageID != nil && entry.damageReason == nil
        self.init(id: entry.id, config: entry.config, bundleURL: entry.url, state: pending ? .interruptedDownload : .stopped,
                  hasSavedState: entry.hasSavedState, needsInstall: entry.needsInstall, damageReason: entry.damageReason,
                  snapshots: entry.snapshots, snapshotsDamageReason: entry.snapshotsDamageReason)
        interruptedRevertID = entry.interruptedRevertID
    }
}

// MARK: - Bundle on disk

/// `~/Library/Application Support/Lada/VirtualMachines/<UUID>.ladavm/`: the settings, the disk
/// image and the platform files a VM needs.
public struct VMBundle: Sendable {
    public static let fileExtension = "ladavm"
    public let url: URL

    public init(url: URL) { self.url = url }

    public var configURL: URL { url.appendingPathComponent("config.json") }
    public var diskURL: URL { url.appendingPathComponent("Disk.img") }
    public var efiVariableStoreURL: URL { url.appendingPathComponent("NVRAM") }
    public var auxiliaryStorageURL: URL { url.appendingPathComponent("AuxiliaryStorage") }
    public var hardwareModelURL: URL { url.appendingPathComponent("HardwareModel") }
    public var machineIdentifierURL: URL { url.appendingPathComponent("MachineIdentifier") }
    public var macAddressURL: URL { url.appendingPathComponent("MACAddress") }
    public var saveFileURL: URL { url.appendingPathComponent("SaveFile.vzvmsave") }
    /// Quick Install's config volume (mode 0600; holds the new user's password hash). Deleted when
    /// the installation finishes and before the bundle goes to the Trash (if that fails, once more
    /// in the Trash, with a `VMDeletedWithLeftover` warning when it is still there).
    public var quickInstallSeedURL: URL { url.appendingPathComponent("QuickInstallSeed.iso") }
    /// The writable disk the installer marks when it finished (`QuickInstallStatusDisk`).
    public var quickInstallStatusURL: URL { url.appendingPathComponent("QuickInstallStatus.img") }

    /// Removes `.quick-install-*` staging folders an older Låda left in the bundle when it stopped
    /// while writing a seed (they hold the password hash). Seeds are staged outside the bundle now,
    /// so any such folder is a leftover.
    func removeQuickInstallStagingFolders() {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(atPath: url.path) else { return }
        for name in items where name.hasPrefix(".quick-install-") {
            try? fm.removeItem(at: url.appendingPathComponent(name))
        }
    }
    /// The guest's serial console output, when `serialLog` is on (size-capped).
    public var consoleLogURL: URL { url.appendingPathComponent("console.log") }
    /// One folder per snapshot (`<UUID>/`) and the tree, `snapshots.json`.
    public var snapshotsFolderURL: URL { url.appendingPathComponent("Snapshots", isDirectory: true) }
    public var snapshotsIndexURL: URL { snapshotsFolderURL.appendingPathComponent("snapshots.json") }

    /// The MAC address in the bundle's `MACAddress` file (normalized), if any.
    public func readMACAddress() -> String? {
        (try? String(contentsOf: macAddressURL, encoding: .utf8)).flatMap { ValidationUtils.normalizedMACAddress($0) }
    }

    public static func defaultRoot() -> URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return support.appendingPathComponent("Lada/VirtualMachines", isDirectory: true)
    }

    public static func restoreImagesFolder() -> URL {
        defaultRoot().deletingLastPathComponent().appendingPathComponent("RestoreImages", isDirectory: true)
    }

    public static func url(for id: UUID, in root: URL) -> URL {
        root.appendingPathComponent("\(id.uuidString).\(fileExtension)", isDirectory: true)
    }

    /// Creates the folder and writes the settings (no disk yet).
    public func create(_ config: VMConfig) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try writeConfig(config)
    }

    public func readConfig() throws -> VMConfig {
        try JSONDecoder().decode(VMConfig.self, from: Data(contentsOf: configURL))
    }

    public func writeConfig(_ config: VMConfig) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(config).write(to: configURL, options: .atomic)
    }

    /// A sparse raw disk image: the full size is logical, blocks are allocated as the guest writes.
    public static func createSparseDisk(at url: URL, sizeGB: Int) throws {
        try createDisk(at: url, bytes: UInt64(sizeGB) * 1_073_741_824, allocation: .sparse)
    }

    /// A raw disk image of `bytes`: sparse, or with every block reserved up front (`full`).
    public static func createDisk(at url: URL, bytes: UInt64, allocation: VMDiskAllocation) throws {
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
            throw VMErrors.failure("Couldn't create the disk image at \(url.path).")
        }
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        if allocation == .full {
            var store = fstore_t(fst_flags: UInt32(F_ALLOCATEALL), fst_posmode: F_PEOFPOSMODE, fst_offset: 0,
                                 fst_length: off_t(bytes), fst_bytesalloc: 0)
            if fcntl(handle.fileDescriptor, F_PREALLOCATE, &store) == -1 {
                let reason = String(cString: strerror(errno))
                throw VMErrors.failure("Couldn't reserve the full-size disk image (\(reason)).",
                                       remedy: "Free up space, or use a sparse disk.")
            }
        }
        try handle.truncate(atOffset: bytes)
    }

    /// Why a disk of this size can't be created with `availableBytes` free, or nil. Only full-size
    /// disks need the space now; unknown free space refuses a full-size disk.
    public static func diskSpaceProblem(sizeGB: Int, allocation: VMDiskAllocation, availableBytes: Int64?) -> String? {
        guard allocation == .full else { return nil }
        let needed = Int64(sizeGB) * 1_073_741_824
        guard let availableBytes else {
            return "Låda couldn't read how much space is free, so it can't reserve a full-size disk. Use a sparse disk."
        }
        guard needed <= availableBytes else {
            return "A full-size \(sizeGB) GB disk needs \(sizeGB) GB free; only \(HostCapabilities.gigabytes(UInt64(max(availableBytes, 0)))) is free. "
                + "Use a smaller or sparse disk, or free up space."
        }
        return nil
    }

    /// The space free for important data on the volume holding `url` (or its nearest existing
    /// folder), or nil when it can't be read.
    public static func availableBytes(at url: URL) -> Int64? {
        var probe = url
        while !FileManager.default.fileExists(atPath: probe.path), probe.pathComponents.count > 1 {
            probe = probe.deletingLastPathComponent()
        }
        return (try? probe.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage
    }
}

/// One bundle found on disk.
public struct VMBundleEntry: Equatable, Sendable {
    public let id: UUID
    public let url: URL
    public let config: VMConfig?
    public let damageReason: String?
    public let hasSavedState: Bool
    public let needsInstall: Bool
    public let folderName: String
    public var snapshots = VMSnapshotTree()
    public var snapshotsDamageReason: String?
    public var interruptedRevertID: UUID?

    public var displayName: String { config?.name ?? folderName }
}

public enum VMBundleScanner {
    /// Every `.ladavm` folder under `root`. The folder name (`<UUID>.ladavm`) is the VM's
    /// identity, so ids are unique and every action targets the folder it was listed from. A
    /// bundle with unreadable settings, no disk, a folder name that isn't a UUID or settings that
    /// name another VM (a copy made in Finder) is returned with a `damageReason` and no usable
    /// config: never skipped, never fatal, and Delete still works.
    public static func scan(root: URL) -> [VMBundleEntry] {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else {
            return []
        }
        var entries: [VMBundleEntry] = []
        var seen: Set<UUID> = []
        for url in items.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) where url.pathExtension == VMBundle.fileExtension {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else { continue }
            let bundle = VMBundle(url: url)
            let folderName = url.deletingPathExtension().lastPathComponent
            var folderID = UUID(uuidString: folderName)
            if let id = folderID, seen.contains(id) { folderID = nil }   // same UUID in another case
            let id = folderID ?? stableID(for: folderName)
            seen.insert(id)

            var config = try? bundle.readConfig()
            // Set before the seed is written: a VM whose seed never got there boots its installer
            // without one (the user installs by hand) instead of refusing to start.
            if config?.quickInstallSeed == true, !fm.fileExists(atPath: bundle.quickInstallSeedURL.path) {
                config?.quickInstallSeed = false
            }
            bundle.removeQuickInstallStagingFolders()
            var reason: String?
            if config == nil {
                reason = fm.fileExists(atPath: bundle.configURL.path)
                    ? "Its settings file (config.json) can't be read."
                    : "Its settings file (config.json) is missing."
            } else if folderID == nil || config?.id != folderID {
                reason = "Its folder name doesn't match the virtual machine it holds (a copy made in Finder?). Use Duplicate in Låda to copy a virtual machine."
                config = nil
            } else if !fm.fileExists(atPath: bundle.diskURL.path) {
                reason = "Its disk image (Disk.img) is missing."
            }
            let needsInstall = config?.kind == .macOS && !fm.fileExists(atPath: bundle.hardwareModelURL.path)
            var entry = VMBundleEntry(id: id, url: url, config: config, damageReason: reason,
                                      hasSavedState: fm.fileExists(atPath: bundle.saveFileURL.path),
                                      needsInstall: needsInstall, folderName: folderName)
            let store = VMSnapshotStore(bundle: bundle)
            do {
                entry.snapshots = try store.readTree()
            } catch {
                entry.snapshotsDamageReason = (error as? LadaError)?.explanation ?? VMSnapshotStore.damagedIndexReason
            }
            entry.interruptedRevertID = store.interruptedRevert()
            // A revert in this process runs on the main actor, like the scan, so a staging folder
            // seen here is one a stopped Låda left behind.
            store.removeStaleStagingFolders()
            entries.append(entry)
        }
        return entries.sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
    }

    /// A UUID derived from a folder name, so a bundle without a UUID name keeps the same id
    /// across scans (selection survives a refresh).
    static func stableID(for folderName: String) -> UUID {
        var bytes = Array(SHA256.hash(data: Data(folderName.utf8)).prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50   // version 5 style
        bytes[8] = (bytes[8] & 0x3F) | 0x80   // RFC 4122 variant
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }
}

// MARK: - Errors

/// What macOS allows virtual machines on one Mac.
public enum VMLimits {
    /// macOS runs at most two macOS guests at once (shared with other apps such as UTM).
    public static let runningMacOS = 2
}

public enum VMErrors {
    public static let missingEntitlement = LadaError(
        id: UUID(uuidString: "6C0E1D6A-0000-4000-8000-000000000001")!,
        category: .permissionError,
        explanation: HostCapabilities.missingEntitlementMessage,
        suggestedRemediation: "Sign the debug build with Scripts/sign-debug.sh, or use the release app.",
        isRetryable: false, documentationURL: nil, timestamp: Date(timeIntervalSince1970: 0))

    public static let limitExceeded = LadaError(
        id: UUID(uuidString: "6C0E1D6A-0000-4000-8000-000000000002")!,
        category: .unsupportedOperation,
        explanation: "macOS lets at most two macOS virtual machines run at the same time. That limit is shared with other apps such as UTM and VirtualBuddy.",
        suggestedRemediation: "Stop or save another macOS virtual machine, then start this one.",
        isRetryable: true, documentationURL: nil, timestamp: Date(timeIntervalSince1970: 0))

    /// Shutting down a paused VM resumes it first (a paused guest can't hear the request), and no
    /// VM may resume while starts are blocked (an update installs): refused, with what still works.
    public static func refuseShutDownOfPaused(_ name: String, isPaused: Bool, blockedReason: String?) throws {
        guard isPaused, let blockedReason else { return }
        throw failure("“\(name)” is paused, and shutting it down would resume it. \(blockedReason)",
                      remedy: "Save its state and stop it, or force-stop it.")
    }

    public static func failure(_ explanation: String, remedy: String = "Check the virtual machine's settings and try again.") -> LadaError {
        LadaError(category: .invalidConfiguration, explanation: explanation, suggestedRemediation: remedy, documentationURL: nil)
    }

    public static func savedStateNeedsInstaller(_ name: String) -> LadaError {
        LadaError(category: .unsupportedOperation,
                  explanation: "“\(name)” has a saved state that was taken with the installer attached; detaching it now would throw that state away.",
                  suggestedRemediation: "Start the virtual machine, shut it down, then detach the installer.", documentationURL: nil)
    }

    public static func waitingForImage(_ name: String) -> LadaError {
        LadaError(category: .unsupportedOperation,
                  explanation: "“\(name)” is waiting for its installer image.",
                  suggestedRemediation: "Wait for the download to finish, or use Retry.", documentationURL: nil)
    }

    static let cloneUnsupportedID = UUID(uuidString: "6C0E1D6A-0000-4000-8000-000000000003")!

    /// The volume can't make APFS clones (clonefile(2) answered ENOTSUP or EXDEV). Snapshots need
    /// clones; a clone to a new VM may instead be made as a full copy when the user chooses one.
    public static func cloneUnsupported(_ reason: String, fullCopyOffered: Bool = false) -> LadaError {
        LadaError(id: cloneUnsupportedID, category: .unsupportedOperation, explanation: reason,
                  suggestedRemediation: fullCopyOffered
                    ? "Make a full copy instead: it uses as much space as the snapshot's disk holds, up to the disk's full size."
                    : "Snapshots need the virtual machines folder on an APFS volume.",
                  isRetryable: false, documentationURL: nil)
    }

    public static func isCloneUnsupported(_ error: Error) -> Bool {
        (error as? LadaError)?.id == cloneUnsupportedID
    }

    public static func invalidState(_ name: String, _ action: String, _ state: VMState) -> LadaError {
        LadaError(category: .unsupportedOperation,
                  explanation: "Can't \(action) “\(name)” while it's \(state.displayName.lowercased()).",
                  suggestedRemediation: "Wait for the current operation to finish.", documentationURL: nil)
    }
}

// MARK: - Guest instructions

public enum VMGuestCommands {
    public static let shareTag = "lada"
    public static let rosettaTag = "rosetta"

    /// Commands to run inside a Linux guest to mount the shared folders and register Rosetta.
    public static func linux(for config: VMConfig) -> [String] {
        var lines: [String] = []
        if !config.shares.isEmpty {
            lines.append("sudo mkdir -p /mnt/lada")
            lines.append("sudo mount -t virtiofs \(shareTag) /mnt/lada")
        }
        if config.rosetta {
            lines.append("sudo mkdir -p /media/rosetta")
            lines.append("sudo mount -t virtiofs \(rosettaTag) /media/rosetta")
            lines.append(#"sudo /usr/sbin/update-binfmts --install rosetta /media/rosetta/rosetta --magic "\x7fELF\x02\x01\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x02\x00\x3e\x00" --mask "\xff\xff\xff\xff\xff\xfe\xfe\x00\xff\xff\xff\xff\xff\xff\xff\xff\xfe\xff\xff\xff" --credentials yes --preserve no --fix-binary yes"#)
        }
        return lines
    }
}
