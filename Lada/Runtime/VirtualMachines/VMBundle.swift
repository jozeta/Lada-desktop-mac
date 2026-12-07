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

    public init(id: UUID, name: String, kind: VMKind, cpus: Int, memoryMB: Int, diskGB: Int, shares: [VMShare],
                rosetta: Bool, clipboard: Bool, installerPath: String?, displayWidth: Int, displayHeight: Int) {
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
    }
}

// MARK: - State shown in the list

public enum VMState: String, Sendable, Equatable {
    case stopped
    case starting
    case running
    case paused
    case saving
    case stopping
    case downloading
    case installing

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
        }
    }

    /// The VM holds a running (or paused) instance in Låda's process.
    public var isActive: Bool {
        switch self {
        case .running, .paused, .starting, .saving, .stopping, .installing: return true
        case .stopped, .downloading: return false
        }
    }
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

    public var name: String { config?.name ?? id.uuidString }
    public var kind: VMKind? { config?.kind }
    public var isDamaged: Bool { damageReason != nil }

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
        self.init(id: entry.id, config: entry.config, bundleURL: entry.url, hasSavedState: entry.hasSavedState,
                  needsInstall: entry.needsInstall, damageReason: entry.damageReason)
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

    public var displayName: String { config?.name ?? id.uuidString }
}

public enum VMBundleScanner {
    /// Every `<UUID>.ladavm` folder under `root`. A bundle with unreadable settings or no disk is
    /// returned with a `damageReason` (never skipped and never fatal), so the user can delete it.
    public static func scan(root: URL) -> [VMBundleEntry] {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else {
            return []
        }
        var entries: [VMBundleEntry] = []
        for url in items where url.pathExtension == VMBundle.fileExtension {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else { continue }
            let bundle = VMBundle(url: url)
            let nameID = UUID(uuidString: url.deletingPathExtension().lastPathComponent)
            let config = try? bundle.readConfig()
            guard let id = config?.id ?? nameID else { continue }
            var reason: String?
            if config == nil {
                reason = fm.fileExists(atPath: bundle.configURL.path)
                    ? "Its settings file (config.json) can't be read."
                    : "Its settings file (config.json) is missing."
            } else if !fm.fileExists(atPath: bundle.diskURL.path) {
                reason = "Its disk image (Disk.img) is missing."
            }
            let needsInstall = config?.kind == .macOS && !fm.fileExists(atPath: bundle.hardwareModelURL.path)
            entries.append(VMBundleEntry(id: id, url: url, config: config, damageReason: reason,
                                         hasSavedState: fm.fileExists(atPath: bundle.saveFileURL.path),
                                         needsInstall: needsInstall))
        }
        return entries.sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
    }
}

// MARK: - Errors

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

    public static func failure(_ explanation: String, remedy: String = "Check the virtual machine's settings and try again.") -> LadaError {
        LadaError(category: .invalidConfiguration, explanation: explanation, suggestedRemediation: remedy, documentationURL: nil)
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
