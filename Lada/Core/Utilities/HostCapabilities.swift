import Foundation
import Security
@preconcurrency import Virtualization

/// Whether Rosetta for Linux virtual machines can be used on this Mac.
public enum RosettaStatus: String, Sendable, Equatable {
    case installed
    case notInstalled
    case notSupported
}

/// One line of the "This Mac" panel: a virtualization feature, whether this Mac has it and why not.
public struct HostFeature: Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let isAvailable: Bool
    public let detail: String
}

/// What this Mac reports about virtualization: the chip, macOS, Apple's Virtualization framework
/// limits and features, and the container runtime version. Every value is read from the system
/// (see `probe`); nothing is estimated.
public struct HostCapabilities: Equatable, Sendable {
    public var chip: String
    public var isAppleSilicon: Bool
    public var macOSMajor: Int
    public var macOSMinor: Int
    public var macOSPatch: Int
    public var processorCount: Int
    public var physicalMemoryBytes: UInt64
    /// `VZVirtualMachine.isSupported`.
    public var virtualizationSupported: Bool
    /// The process carries `com.apple.security.virtualization`.
    public var hasVirtualizationEntitlement: Bool
    /// `VZGenericPlatformConfiguration.isNestedVirtualizationSupported`.
    public var nestedVirtualizationSupported: Bool
    /// `VZLinuxRosettaDirectoryShare.availability`.
    public var rosetta: RosettaStatus
    /// `VZVirtualMachineConfiguration.maximumAllowedCPUCount`.
    public var maxVMCPUs: Int
    /// `VZVirtualMachineConfiguration.maximumAllowedMemorySize`.
    public var maxVMMemoryBytes: UInt64
    public var runtimeVersion: String?

    public static let missingEntitlementMessage = "This build isn't signed for virtualization. Run Scripts/sign-debug.sh or use the release app."

    // MARK: Formatting

    public var macOSVersionText: String {
        macOSPatch > 0 ? "macOS \(macOSMajor).\(macOSMinor).\(macOSPatch)" : "macOS \(macOSMajor).\(macOSMinor)"
    }

    public var memoryText: String { Self.gigabytes(physicalMemoryBytes) }

    public var cpuText: String { processorCount == 1 ? "1 core" : "\(processorCount) cores" }

    public var vmLimitsText: String {
        "Up to \(maxVMCPUs) vCPUs and \(Self.gigabytes(maxVMMemoryBytes)) per VM"
    }

    public var runtimeText: String { runtimeVersion.map { "container \($0)" } ?? "Not installed" }

    /// Binary gigabytes: whole numbers without decimals, otherwise one decimal ("1.5 GB").
    public static func gigabytes(_ bytes: UInt64) -> String {
        let gib = Double(bytes) / 1_073_741_824
        if gib.rounded() == gib { return "\(Int(gib)) GB" }
        return String(format: "%.1f GB", gib)
    }

    // MARK: Features

    /// Why virtual machines can't start here, or nil when they can.
    public var vmBlocker: String? {
        if !virtualizationSupported { return "This Mac doesn't support Apple's Virtualization framework." }
        if !hasVirtualizationEntitlement { return Self.missingEntitlementMessage }
        return nil
    }

    public func feature(_ id: String) -> HostFeature? { features.first { $0.id == id } }

    public var features: [HostFeature] {
        let noVZ = "This Mac doesn't support Apple's Virtualization framework."
        var list: [HostFeature] = []
        list.append(HostFeature(
            id: "entitlement", title: hasVirtualizationEntitlement ? "Signed for virtualization" : "Not signed for virtualization", isAvailable: hasVirtualizationEntitlement,
            detail: hasVirtualizationEntitlement ? "Låda may start virtual machines." : Self.missingEntitlementMessage))
        list.append(HostFeature(
            id: "linuxGuests", title: "Linux virtual machines", isAvailable: virtualizationSupported,
            detail: virtualizationSupported ? "ARM64 Linux from an installer ISO, with EFI boot." : noVZ))
        let macOSOK = virtualizationSupported && isAppleSilicon
        list.append(HostFeature(
            id: "macOSGuests", title: "macOS virtual machines", isAvailable: macOSOK,
            detail: !isAppleSilicon ? "macOS virtual machines need a Mac with Apple silicon."
                : (virtualizationSupported ? "At most two can run at the same time (Apple's limit)." : noVZ)))
        list.append(HostFeature(
            id: "nested", title: "Nested virtualization", isAvailable: nestedVirtualizationSupported,
            detail: nestedVirtualizationSupported ? "Linux guests can run their own VMs."
                : "Needs an M3 chip or later and macOS 15 or later."))
        let rosettaDetail: String
        switch rosetta {
        case .installed: rosettaDetail = "Linux guests can run x86-64 programs."
        case .notInstalled: rosettaDetail = "Rosetta isn't installed on this Mac. Install it to run x86-64 programs in Linux guests."
        case .notSupported: rosettaDetail = "Rosetta for Linux needs a Mac with Apple silicon."
        }
        list.append(HostFeature(id: "rosetta", title: "Rosetta for Linux", isAvailable: rosetta == .installed, detail: rosettaDetail))
        list.append(HostFeature(
            id: "saveState", title: "Save and restore state", isAvailable: virtualizationSupported,
            detail: virtualizationSupported ? "Save a running VM to disk and resume it later on this Mac." : noVZ))
        return list
    }
}

// MARK: - Live probe

extension HostCapabilities {
    /// Reads every value from the system. Cheap enough to call when a panel appears.
    public static func probe(runtimeVersion: String?) -> HostCapabilities {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        #if arch(arm64)
        let appleSilicon = true
        #else
        let appleSilicon = false
        #endif
        let rosetta: RosettaStatus
        switch VZLinuxRosettaDirectoryShare.availability {
        case .installed: rosetta = .installed
        case .notInstalled: rosetta = .notInstalled
        default: rosetta = .notSupported
        }
        return HostCapabilities(
            chip: RuntimeDiscoveryService.sysctlString("machdep.cpu.brand_string") ?? (appleSilicon ? "Apple silicon" : "Intel"),
            isAppleSilicon: appleSilicon,
            macOSMajor: os.majorVersion, macOSMinor: os.minorVersion, macOSPatch: os.patchVersion,
            processorCount: ProcessInfo.processInfo.processorCount,
            physicalMemoryBytes: ProcessInfo.processInfo.physicalMemory,
            virtualizationSupported: VZVirtualMachine.isSupported,
            hasVirtualizationEntitlement: hasEntitlement("com.apple.security.virtualization"),
            nestedVirtualizationSupported: VZGenericPlatformConfiguration.isNestedVirtualizationSupported,
            rosetta: rosetta,
            maxVMCPUs: VZVirtualMachineConfiguration.maximumAllowedCPUCount,
            maxVMMemoryBytes: VZVirtualMachineConfiguration.maximumAllowedMemorySize,
            runtimeVersion: runtimeVersion
        )
    }

    /// Whether this process is signed with a boolean entitlement set to true.
    public static func hasEntitlement(_ name: String) -> Bool {
        guard let task = SecTaskCreateFromSelf(nil) else { return false }
        let value = SecTaskCopyValueForEntitlement(task, name as CFString, nil)
        return (value as? Bool) == true
    }
}
