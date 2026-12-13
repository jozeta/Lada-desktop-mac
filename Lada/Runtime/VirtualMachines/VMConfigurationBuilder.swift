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

/// What this Mac supports for the optional VM devices.
public struct VMHostSupport: Equatable, Sendable {
    /// `VZGenericPlatformConfiguration.isNestedVirtualizationSupported`.
    public var nestedVirtualization: Bool
    /// vmnet's network API (macOS 26).
    public var privateNetworks: Bool

    public init(nestedVirtualization: Bool, privateNetworks: Bool) {
        self.nestedVirtualization = nestedVirtualization
        self.privateNetworks = privateNetworks
    }

    public static var current: VMHostSupport {
        VMHostSupport(nestedVirtualization: VZGenericPlatformConfiguration.isNestedVirtualizationSupported,
                      privateNetworks: LiveVMNetworkService.hostSupportsPrivateNetworks)
    }
}

/// The devices a VM gets, decided from its settings without touching the Virtualization
/// framework (so the mapping is unit-tested); `makeConfiguration` turns it into VZ objects.
public struct VMDevicePlan: Equatable, Sendable {
    public enum Display: Equatable, Sendable {
        case virtio(width: Int, height: Int)
        case mac(width: Int, height: Int, pixelsPerInch: Int)
    }

    public var network: VMNetworkChoice
    /// Normalized; nil = the bundle's automatic MAC.
    public var customMACAddress: String?
    public var display: Display
    public var audioOutput: Bool
    public var audioInput: Bool
    /// Linux: the installer ISO attached as a USB drive; nil when none or not attached.
    public var installerPath: String?
    /// Linux: the Quick Install seed volume is attached (read-only, as a USB drive) next to the installer.
    public var quickInstallSeed: Bool = false
    public var nestedVirtualization: Bool
    public var serialLog: Bool
    /// A USB (XHCI) controller, for disk images attached as USB drives while the VM runs. Left out
    /// only to restore a state saved without one.
    public var usbController: Bool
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

    /// What blocks creating this VM, in plain words, or nil. `requireInstaller` off (changing an
    /// existing VM's settings): a Linux VM whose installer was detached boots from its disk.
    public static func problem(for config: VMConfig, existingNames: [String], requireInstaller: Bool = true) -> String? {
        if let problem = nameProblem(config.name, existingNames: existingNames) { return problem }
        if config.cpus < 1 { return "Give it at least 1 CPU." }
        if config.kind == .macOS && config.memoryMB < macOSMinimumMemoryMB { return "macOS needs at least 2 GB of memory." }
        if config.kind == .macOS && config.diskGB < macOSMinimumDiskGB { return "macOS needs a disk of at least \(macOSMinimumDiskGB) GB." }
        if config.kind == .linux && config.diskGB < linuxMinimumDiskGB { return "Give the disk at least \(linuxMinimumDiskGB) GB." }
        if let problem = displayProblem(width: config.displayWidth, height: config.displayHeight) { return problem }
        if let mac = config.macAddress, let problem = ValidationUtils.macAddressProblem(mac) { return problem }
        if config.kind == .macOS && config.nestedVirtualization { return "Nested virtualization is for Linux virtual machines only." }
        // A VM waiting for its image gets the installer attached when the download finishes.
        if config.kind == .linux && config.pendingImageID == nil && (requireInstaller || config.installerPath != nil) {
            guard let installer = config.installerPath, !installer.isEmpty else { return "Choose the Linux installer ISO." }
            if !installer.hasPrefix("/") { return "Choose the installer ISO with the file picker." }
        }
        for share in config.shares where !share.path.hasPrefix("/") {
            return "Shared folder “\(share.path)” isn't a full path."
        }
        return nil
    }

    /// What's wrong with a display size, or nil.
    public static func displayProblem(width: Int, height: Int) -> String? {
        if width < VMDisplay.minimumWidth || height < VMDisplay.minimumHeight {
            return "Use a display of at least \(VMDisplay.minimumWidth) × \(VMDisplay.minimumHeight)."
        }
        if width > VMDisplay.maximumWidth || height > VMDisplay.maximumHeight {
            return "Use a display of at most \(VMDisplay.maximumWidth) × \(VMDisplay.maximumHeight)."
        }
        return nil
    }

    /// The devices for `config` on a Mac with `host` support. Throws, in plain words, for an option
    /// this Mac can't provide (never silently drops it). `usbController` off: to restore a state
    /// saved without one (`VMUSBRules.restoreAttempts`).
    public static func plan(for config: VMConfig, host: VMHostSupport, usbController: Bool = true) throws -> VMDevicePlan {
        if case .privateNetwork = config.network, !host.privateNetworks {
            throw VMErrors.failure("“\(config.name)” uses a private VM network, which needs macOS 26 or later.",
                                   remedy: "Switch it to NAT in its settings.")
        }
        if config.nestedVirtualization {
            guard config.kind == .linux else {
                throw VMErrors.failure("Nested virtualization is for Linux virtual machines only.", remedy: "Turn it off in the VM's settings.")
            }
            guard host.nestedVirtualization else {
                throw VMErrors.failure("This Mac can't run nested virtualization (it needs an M3 chip or later and macOS 15 or later).",
                                       remedy: "Turn it off in the VM's settings.")
            }
        }
        var customMAC: String?
        if let mac = config.macAddress {
            if let problem = ValidationUtils.macAddressProblem(mac) { throw VMErrors.failure(problem) }
            customMAC = ValidationUtils.normalizedMACAddress(mac)
        }
        let display: VMDevicePlan.Display = config.kind == .macOS
            ? .mac(width: config.displayWidth, height: config.displayHeight, pixelsPerInch: config.display.pixelsPerInch)
            : .virtio(width: config.displayWidth, height: config.displayHeight)
        return VMDevicePlan(network: config.network, customMACAddress: customMAC, display: display,
                            audioOutput: config.audioOutput, audioInput: config.audioInput,
                            installerPath: config.kind == .linux && config.attachInstaller ? config.installerPath : nil,
                            quickInstallSeed: config.kind == .linux && config.attachInstaller && config.installerPath != nil
                                && config.quickInstallSeed,
                            nestedVirtualization: config.kind == .linux && config.nestedVirtualization,
                            serialLog: config.serialLog, usbController: usbController)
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
    /// `network` is the private network's lease (required for `.privateNetwork`), `serialOutput`
    /// where the guest's console goes (with `serialLog`), `usbController` whether it gets a USB
    /// controller for hot-plugged drives (see `VMDevicePlan.usbController`).
    static func makeConfiguration(for config: VMConfig, bundle: VMBundle,
                                  macPlatform: VZMacPlatformConfiguration? = nil,
                                  network lease: VMNetworkLease? = nil,
                                  serialOutput: FileHandle? = nil,
                                  usbController: Bool = true) throws -> VZVirtualMachineConfiguration {
        let plan = try plan(for: config, host: .current, usbController: usbController)
        let resources = try resources(for: config, limits: .host)
        let vz = VZVirtualMachineConfiguration()
        vz.cpuCount = resources.cpus
        vz.memorySize = resources.memoryBytes

        let disk = try VZDiskImageStorageDeviceAttachment(url: bundle.diskURL, readOnly: false,
                                                          cachingMode: .automatic, synchronizationMode: .full)
        var storage: [VZStorageDeviceConfiguration] = [VZVirtioBlockDeviceConfiguration(attachment: disk)]

        vz.networkDevices = try networkDevices(plan, bundle: bundle, lease: lease)
        vz.audioDevices = audioDevices(plan)
        if plan.serialLog, let serialOutput {
            let serial = VZVirtioConsoleDeviceSerialPortConfiguration()
            serial.attachment = VZFileHandleSerialPortAttachment(fileHandleForReading: nil, fileHandleForWriting: serialOutput)
            vz.serialPorts = [serial]
        }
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
            if plan.nestedVirtualization { platform.isNestedVirtualizationEnabled = true }
            vz.platform = platform
            let boot = VZEFIBootLoader()
            boot.variableStore = try efiVariableStore(for: bundle)
            vz.bootLoader = boot

            if let installer = plan.installerPath {
                guard FileManager.default.fileExists(atPath: installer) else {
                    throw VMErrors.failure("The installer \(installer) is no longer there.",
                                           remedy: "Put it back, or detach the installer if Linux is already installed.")
                }
                let iso = try VZDiskImageStorageDeviceAttachment(url: URL(fileURLWithPath: installer), readOnly: true)
                storage.append(VZUSBMassStorageDeviceConfiguration(attachment: iso))
            }
            if plan.quickInstallSeed {
                guard FileManager.default.fileExists(atPath: bundle.quickInstallSeedURL.path) else {
                    throw VMErrors.failure("The Quick Install volume of “\(config.name)” is missing.",
                                           remedy: "Finish the installation from its page, or delete the VM and create it again.")
                }
                let seed = try VZDiskImageStorageDeviceAttachment(url: bundle.quickInstallSeedURL, readOnly: true)
                storage.append(VZUSBMassStorageDeviceConfiguration(attachment: seed))
                // Writable, flushed on every write: the installer's last step marks it (`QuickInstallStatusDisk`).
                try QuickInstallStatusDisk.prepare(at: bundle.quickInstallStatusURL)
                let status = try VZDiskImageStorageDeviceAttachment(url: bundle.quickInstallStatusURL, readOnly: false,
                                                                    cachingMode: .uncached, synchronizationMode: .full)
                storage.append(VZUSBMassStorageDeviceConfiguration(attachment: status))
            }

            let graphics = VZVirtioGraphicsDeviceConfiguration()
            if case .virtio(let width, let height) = plan.display {
                graphics.scanouts = [VZVirtioGraphicsScanoutConfiguration(widthInPixels: width, heightInPixels: height)]
            }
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
            if case .mac(let width, let height, let ppi) = plan.display {
                graphics.displays = [VZMacGraphicsDisplayConfiguration(widthInPixels: width, heightInPixels: height, pixelsPerInch: ppi)]
            }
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
        // Hot-plugged drives attach to it (`VZUSBController.attach`); the installer ISO above
        // stays a storage device, so its configuration is unchanged.
        if plan.usbController { vz.usbControllers = [VZXHCIControllerConfiguration()] }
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

    private static func networkDevices(_ plan: VMDevicePlan, bundle: VMBundle, lease: VMNetworkLease?) throws -> [VZNetworkDeviceConfiguration] {
        let device = VZVirtioNetworkDeviceConfiguration()
        switch plan.network {
        case .none:
            return []
        case .nat:
            device.attachment = VZNATNetworkDeviceAttachment()
        case .privateNetwork(let id):
            device.attachment = try vmnetAttachment(id, lease: lease)
        }
        device.macAddress = try macAddress(for: bundle, custom: plan.customMACAddress)
        return [device]
    }

    private static func vmnetAttachment(_ id: UUID, lease: VMNetworkLease?) throws -> VZNetworkDeviceAttachment {
        #if compiler(>=6.2)
        if #available(macOS 26, *), let lease, lease.networkID == id, let pointer = lease.pointer {
            return VZVmnetNetworkDeviceAttachment(network: pointer)
        }
        #endif
        throw VMErrors.failure("The private VM network isn't available.", remedy: "Switch the virtual machine to NAT in its settings.")
    }

    /// A speaker and/or a microphone on one Virtio sound device; none when both are off.
    private static func audioDevices(_ plan: VMDevicePlan) -> [VZAudioDeviceConfiguration] {
        var streams: [VZVirtioSoundDeviceStreamConfiguration] = []
        if plan.audioOutput {
            let output = VZVirtioSoundDeviceOutputStreamConfiguration()
            output.sink = VZHostAudioOutputStreamSink()
            streams.append(output)
        }
        if plan.audioInput {
            let input = VZVirtioSoundDeviceInputStreamConfiguration()
            input.source = VZHostAudioInputStreamSource()
            streams.append(input)
        }
        guard !streams.isEmpty else { return [] }
        let sound = VZVirtioSoundDeviceConfiguration()
        sound.streams = streams
        return [sound]
    }

    /// A stable MAC address per bundle, so the guest keeps its address across boots. The
    /// `MACAddress` file is the source of truth (the Network Map matches DHCP leases with it): a
    /// custom address is written there, an automatic one is generated once.
    static func macAddress(for bundle: VMBundle, custom: String?) throws -> VZMACAddress {
        if let custom {
            guard let address = VZMACAddress(string: custom) else { throw VMErrors.failure("\(custom) isn't a valid MAC address.") }
            if bundle.readMACAddress() != custom {
                try custom.write(to: bundle.macAddressURL, atomically: true, encoding: .utf8)
            }
            return address
        }
        if let text = try? String(contentsOf: bundle.macAddressURL, encoding: .utf8),
           let address = VZMACAddress(string: text.trimmingCharacters(in: .whitespacesAndNewlines)) {
            return address
        }
        let address = VZMACAddress.randomLocallyAdministered()
        try address.string.write(to: bundle.macAddressURL, atomically: true, encoding: .utf8)
        return address
    }
}
