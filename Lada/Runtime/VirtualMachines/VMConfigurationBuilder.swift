import Foundation
@preconcurrency import Virtualization

/// What Apple's Virtualization framework allows on this Mac (from `VZVirtualMachineConfiguration`).
public struct VMResourceLimits: Equatable, Sendable {
    public var minCPUs: Int
    public var maxCPUs: Int
    public var minMemoryBytes: UInt64
    public var maxMemoryBytes: UInt64

    public init(minCPUs: Int, maxCPUs: Int, minMemoryBytes: UInt64, maxMemoryBytes: UInt64) {
        self.minCPUs = minCPUs
        self.maxCPUs = maxCPUs
        self.minMemoryBytes = minMemoryBytes
        self.maxMemoryBytes = maxMemoryBytes
    }

    public static var host: VMResourceLimits {
        VMResourceLimits(
            minCPUs: VZVirtualMachineConfiguration.minimumAllowedCPUCount,
            maxCPUs: VZVirtualMachineConfiguration.maximumAllowedCPUCount,
            minMemoryBytes: VZVirtualMachineConfiguration.minimumAllowedMemorySize,
            maxMemoryBytes: VZVirtualMachineConfiguration.maximumAllowedMemorySize
        )
    }
}

public enum VMConfigurationBuilder {
    public static let macOSMinimumMemoryMB = 2048
    public static let macOSMinimumDiskGB = 32
    public static let linuxMinimumDiskGB = 2

    // MARK: Pure checks

    /// The CPU count and memory a VM gets, capped at the host's maximums. Rejects 0 CPUs, memory
    /// below the framework minimum, and less than 2 GB for macOS.
    public static func resources(for config: VMConfig, limits: VMResourceLimits) throws -> (cpus: Int, memoryBytes: UInt64) {
        guard config.cpus > 0 else {
            throw VMErrors.failure("A virtual machine needs at least 1 CPU.", remedy: "Give it 1 or more CPUs.")
        }
        guard config.memoryMB > 0 else {
            throw VMErrors.failure("A virtual machine needs memory.", remedy: "Give it at least 1 GB.")
        }
        if config.kind == .macOS && config.memoryMB < macOSMinimumMemoryMB {
            throw VMErrors.failure("A macOS virtual machine needs at least 2 GB of memory.", remedy: "Give it 2 GB or more.")
        }
        let memory = UInt64(config.memoryMB) * 1_048_576
        guard memory >= limits.minMemoryBytes else {
            throw VMErrors.failure("\(config.memoryMB) MB is less memory than a virtual machine can run with.")
        }
        let cpus = min(max(config.cpus, limits.minCPUs), limits.maxCPUs)
        return (cpus, min(memory, limits.maxMemoryBytes))
    }

    /// What blocks creating this VM, in plain words, or nil.
    public static func problem(for config: VMConfig, existingNames: [String]) -> String? {
        if let problem = nameProblem(config.name, existingNames: existingNames) { return problem }
        if config.cpus < 1 { return "Give it at least 1 CPU." }
        if config.kind == .macOS && config.memoryMB < macOSMinimumMemoryMB { return "macOS needs at least 2 GB of memory." }
        if config.kind == .macOS && config.diskGB < macOSMinimumDiskGB { return "macOS needs a disk of at least \(macOSMinimumDiskGB) GB." }
        if config.kind == .linux && config.diskGB < linuxMinimumDiskGB { return "Give the disk at least \(linuxMinimumDiskGB) GB." }
        if config.displayWidth < 640 || config.displayHeight < 480 { return "Use a display of at least 640 × 480." }
        // A VM waiting for its image gets the installer attached when the download finishes.
        if config.kind == .linux && config.pendingImageID == nil {
            guard let installer = config.installerPath, !installer.isEmpty else { return "Choose the Linux installer ISO." }
            if !installer.hasPrefix("/") { return "Choose the installer ISO with the file picker." }
        }
        for share in config.shares where !share.path.hasPrefix("/") {
            return "Shared folder “\(share.path)” isn't a full path."
        }
        return nil
    }

    /// What's wrong with a VM name, or nil. Names are compared without case.
    public static func nameProblem(_ rawName: String, existingNames: [String]) -> String? {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty { return "Give the virtual machine a name." }
        if name.count > 64 { return "Use a name of at most 64 characters." }
        if name.contains("/") || name.contains(":") { return "Leave “/” and “:” out of the name." }
        if existingNames.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) {
            return "A virtual machine called \(name) already exists."
        }
        return nil
    }

    /// Folder names for a multiple-directory share: the last path component, made unique.
    public static func shareNames(for shares: [VMShare]) -> [String] {
        // Checked against every name handed out, so a folder already called `data-2` can't
        // collide with the second `data` (the share dictionary needs unique keys).
        var used: Set<String> = []
        return shares.map { share in
            let base = URL(fileURLWithPath: share.path).lastPathComponent
            var name = base
            var suffix = 2
            while used.contains(name) {
                name = "\(base)-\(suffix)"
                suffix += 1
            }
            used.insert(name)
            return name
        }
    }

    // MARK: Virtualization framework configuration

    /// Builds and validates a `VZVirtualMachineConfiguration` for a VM bundle. For macOS, the
    /// platform (hardware model, machine identifier, auxiliary storage) comes from the bundle or
    /// from `macPlatform` during installation.
    static func makeConfiguration(for config: VMConfig, bundle: VMBundle,
                                  macPlatform: VZMacPlatformConfiguration? = nil) throws -> VZVirtualMachineConfiguration {
        let resources = try resources(for: config, limits: .host)
        let vz = VZVirtualMachineConfiguration()
        vz.cpuCount = resources.cpus
        vz.memorySize = resources.memoryBytes

        let disk = try VZDiskImageStorageDeviceAttachment(url: bundle.diskURL, readOnly: false,
                                                          cachingMode: .automatic, synchronizationMode: .full)
        var storage: [VZStorageDeviceConfiguration] = [VZVirtioBlockDeviceConfiguration(attachment: disk)]

        let network = VZVirtioNetworkDeviceConfiguration()
        network.attachment = VZNATNetworkDeviceAttachment()
        network.macAddress = try macAddress(for: bundle)
        vz.networkDevices = [network]
        vz.entropyDevices = [VZVirtioEntropyDeviceConfiguration()]
        vz.memoryBalloonDevices = [VZVirtioTraditionalMemoryBalloonDeviceConfiguration()]

        var fileSystems: [VZDirectorySharingDeviceConfiguration] = []
        // `shareNames` is unique; keeping the first on a clash anyway means a bad name can never trap.
        let shareDirectories = Dictionary(zip(shareNames(for: config.shares), config.shares).map { name, share in
            (name, VZSharedDirectory(url: URL(fileURLWithPath: share.path, isDirectory: true), readOnly: share.readOnly))
        }, uniquingKeysWith: { first, _ in first })

        switch config.kind {
        case .linux:
            let platform = VZGenericPlatformConfiguration()
            platform.machineIdentifier = try genericMachineIdentifier(for: bundle)
            vz.platform = platform
            let boot = VZEFIBootLoader()
            boot.variableStore = try efiVariableStore(for: bundle)
            vz.bootLoader = boot

            if let installer = config.installerPath {
                guard FileManager.default.fileExists(atPath: installer) else {
                    throw VMErrors.failure("The installer \(installer) is no longer there.",
                                           remedy: "Put it back, or detach the installer if Linux is already installed.")
                }
                let iso = try VZDiskImageStorageDeviceAttachment(url: URL(fileURLWithPath: installer), readOnly: true)
                storage.append(VZUSBMassStorageDeviceConfiguration(attachment: iso))
            }

            let graphics = VZVirtioGraphicsDeviceConfiguration()
            graphics.scanouts = [VZVirtioGraphicsScanoutConfiguration(widthInPixels: config.displayWidth, heightInPixels: config.displayHeight)]
            vz.graphicsDevices = [graphics]
            vz.keyboards = [VZUSBKeyboardConfiguration()]
            vz.pointingDevices = [VZUSBScreenCoordinatePointingDeviceConfiguration()]

            if !shareDirectories.isEmpty {
                let device = VZVirtioFileSystemDeviceConfiguration(tag: VMGuestCommands.shareTag)
                device.share = VZMultipleDirectoryShare(directories: shareDirectories)
                fileSystems.append(device)
            }
            if config.rosetta {
                guard VZLinuxRosettaDirectoryShare.availability == .installed else {
                    throw VMErrors.failure("Rosetta isn't installed on this Mac.",
                                           remedy: "Install Rosetta from the This Mac panel, or turn Rosetta off for this VM.")
                }
                let device = VZVirtioFileSystemDeviceConfiguration(tag: VMGuestCommands.rosettaTag)
                device.share = try VZLinuxRosettaDirectoryShare()
                fileSystems.append(device)
            }
            if config.clipboard {
                let console = VZVirtioConsoleDeviceConfiguration()
                let port = VZVirtioConsolePortConfiguration()
                port.name = VZSpiceAgentPortAttachment.spiceAgentPortName
                let spice = VZSpiceAgentPortAttachment()
                spice.sharesClipboard = true
                port.attachment = spice
                console.ports[0] = port
                vz.consoleDevices = [console]
            }

        case .macOS:
            vz.platform = try macPlatform ?? Self.macPlatform(for: bundle)
            vz.bootLoader = VZMacOSBootLoader()
            let graphics = VZMacGraphicsDeviceConfiguration()
            graphics.displays = [VZMacGraphicsDisplayConfiguration(widthInPixels: config.displayWidth,
                                                                   heightInPixels: config.displayHeight, pixelsPerInch: 80)]
            vz.graphicsDevices = [graphics]
            vz.keyboards = [VZMacKeyboardConfiguration()]
            vz.pointingDevices = [VZMacTrackpadConfiguration(), VZUSBScreenCoordinatePointingDeviceConfiguration()]
            if !shareDirectories.isEmpty {
                let device = VZVirtioFileSystemDeviceConfiguration(tag: VZVirtioFileSystemDeviceConfiguration.macOSGuestAutomountTag)
                device.share = VZMultipleDirectoryShare(directories: shareDirectories)
                fileSystems.append(device)
            }
        }

        vz.storageDevices = storage
        vz.directorySharingDevices = fileSystems
        try vz.validate()
        return vz
    }

    /// The saved macOS platform: hardware model, machine identifier and auxiliary storage.
    static func macPlatform(for bundle: VMBundle) throws -> VZMacPlatformConfiguration {
        guard let modelData = try? Data(contentsOf: bundle.hardwareModelURL),
              let model = VZMacHardwareModel(dataRepresentation: modelData) else {
            throw VMErrors.failure("macOS isn't installed in this virtual machine yet.", remedy: "Install macOS first.")
        }
        guard model.isSupported else {
            throw VMErrors.failure("This Mac can't run the macOS version installed in this virtual machine.")
        }
        guard let idData = try? Data(contentsOf: bundle.machineIdentifierURL),
              let identifier = VZMacMachineIdentifier(dataRepresentation: idData) else {
            throw VMErrors.failure("The virtual machine's identity file (MachineIdentifier) is missing or damaged.")
        }
        let platform = VZMacPlatformConfiguration()
        platform.hardwareModel = model
        platform.machineIdentifier = identifier
        platform.auxiliaryStorage = VZMacAuxiliaryStorage(url: bundle.auxiliaryStorageURL)
        return platform
    }

    private static func genericMachineIdentifier(for bundle: VMBundle) throws -> VZGenericMachineIdentifier {
        if let data = try? Data(contentsOf: bundle.machineIdentifierURL),
           let identifier = VZGenericMachineIdentifier(dataRepresentation: data) {
            return identifier
        }
        let identifier = VZGenericMachineIdentifier()
        try identifier.dataRepresentation.write(to: bundle.machineIdentifierURL, options: .atomic)
        return identifier
    }

    private static func efiVariableStore(for bundle: VMBundle) throws -> VZEFIVariableStore {
        if FileManager.default.fileExists(atPath: bundle.efiVariableStoreURL.path) {
            return VZEFIVariableStore(url: bundle.efiVariableStoreURL)
        }
        return try VZEFIVariableStore(creatingVariableStoreAt: bundle.efiVariableStoreURL)
    }

    /// A stable MAC address per bundle, so the guest keeps its NAT address across boots.
    private static func macAddress(for bundle: VMBundle) throws -> VZMACAddress {
        if let text = try? String(contentsOf: bundle.macAddressURL, encoding: .utf8),
           let address = VZMACAddress(string: text.trimmingCharacters(in: .whitespacesAndNewlines)) {
            return address
        }
        let address = VZMACAddress.randomLocallyAdministered()
        try address.string.write(to: bundle.macAddressURL, atomically: true, encoding: .utf8)
        return address
    }
}
