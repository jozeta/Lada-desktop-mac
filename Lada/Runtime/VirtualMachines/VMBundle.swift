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

    public init(id: UUID, name: String, kind: VMKind, cpus: Int, memoryMB: Int, diskGB: Int, shares: [VMShare],
                rosetta: Bool, clipboard: Bool, installerPath: String?, displayWidth: Int, displayHeight: Int,
                pendingImageID: String? = nil) {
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
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, kind, cpus, memoryMB, diskGB, shares, rosetta, clipboard, installerPath, displayWidth, displayHeight
        case pendingImageID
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

    /// The VM's name, or its bundle folder's name when the settings can't be used.
    public var name: String { config?.name ?? bundleURL.deletingPathExtension().lastPathComponent }
    public var kind: VMKind? { config?.kind }
    public var isDamaged: Bool { damageReason != nil }
    /// The catalog image this VM waits for, if any.
    public var pendingImageID: String? { config?.pendingImageID }

    /// Stopped, or waiting for an image (deleting it leaves the download running).
    public var canDelete: Bool {
        switch state {
        case .stopped, .waitingForImage: return true
        case .downloading: return pendingImageID != nil
        default: return false
        }
    }

    public init(id: UUID, config: VMConfig?, bundleURL: URL, state: VMState = .stopped, hasSavedState: Bool = false,
                needsInstall: Bool = false, damageReason: String? = nil, note: String? = nil, progress: Double? = nil) {
        self.id = id
        self.config = config
        self.bundleURL = bundleURL
        self.state = state
        self.hasSavedState = hasSavedState
        self.needsInstall = needsInstall
        self.damageReason = damageReason
        self.note = note
        self.progress = progress
    }

    init(entry: VMBundleEntry) {
        let pending = entry.config?.pendingImageID != nil && entry.damageReason == nil
        self.init(id: entry.id, config: entry.config, bundleURL: entry.url, state: pending ? .interruptedDownload : .stopped,
                  hasSavedState: entry.hasSavedState, needsInstall: entry.needsInstall, damageReason: entry.damageReason)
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
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
            throw VMErrors.failure("Couldn't create the disk image at \(url.path).")
        }
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.truncate(atOffset: UInt64(sizeGB) * 1_073_741_824)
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
            entries.append(VMBundleEntry(id: id, url: url, config: config, damageReason: reason,
                                         hasSavedState: fm.fileExists(atPath: bundle.saveFileURL.path),
                                         needsInstall: needsInstall, folderName: folderName))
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
