import Foundation
import Observation
import Security

/// The system object behind a USB device (an `AAUSBAccessory` on macOS 27), kept opaque so the
/// model compiles on macOS 15. Never compared: two devices are the same by their registry ID.
public final class USBAccessoryHandle: @unchecked Sendable {
    // The wrapped AAUSBAccessory is itself Sendable (NS_SWIFT_SENDABLE); this box only hides its type.
    public let object: AnyObject

    public init(_ object: AnyObject) {
        self.object = object
    }
}

/// A physical USB device the user allowed Låda to use (from the system's Accessory Access menu),
/// with what the device and the IORegistry report about it. Nothing is invented: a value the
/// system doesn't report stays nil.
public struct USBAccessory: Identifiable, Equatable, Sendable {
    /// The device's IORegistry entry ID (`AAUSBAccessory.registryID`).
    public let id: UInt64
    /// The product string the device reports (IORegistry), if any.
    public var name: String?
    public var manufacturer: String?
    /// From the device descriptor.
    public var vendorID: UInt16?
    public var productID: UInt16?
    /// The live system object (nil in tests and the mock).
    public var handle: USBAccessoryHandle?

    public init(id: UInt64, name: String?, manufacturer: String?, vendorID: UInt16?, productID: UInt16?,
                handle: USBAccessoryHandle? = nil) {
        self.id = id
        self.name = name
        self.manufacturer = manufacturer
        self.vendorID = vendorID
        self.productID = productID
        self.handle = handle
    }

    /// "05ac:029c" (vendor:product, as lsusb writes them), or nil when the descriptor gave none.
    public var idText: String? {
        guard let vendorID, let productID else { return nil }
        return String(format: "%04x:%04x", vendorID, productID)
    }

    /// The reported name, else "USB device 05ac:029c", else "USB device".
    public var title: String {
        if let name = name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty { return name }
        return idText.map { "USB device \($0)" } ?? "USB device"
    }

    public static func == (lhs: USBAccessory, rhs: USBAccessory) -> Bool {
        lhs.id == rhs.id && lhs.name == rhs.name && lhs.manufacturer == rhs.manufacturer
            && lhs.vendorID == rhs.vendorID && lhs.productID == rhs.productID
    }
}

/// The vendor and product IDs in a USB standard device descriptor (18 bytes, type 1).
public struct USBDeviceDescriptor: Equatable, Sendable {
    public let vendorID: UInt16
    public let productID: UInt16

    public init?(data: Data) {
        let bytes = [UInt8](data)
        guard bytes.count >= 18, bytes[1] == 1 else { return nil }
        vendorID = UInt16(bytes[8]) | UInt16(bytes[9]) << 8
        productID = UInt16(bytes[10]) | UInt16(bytes[11]) << 8
    }
}

/// Apple's restricted "Claim USB Accessory" entitlement, which the AccessoryAccess framework
/// needs. Låda checks it before using the framework at all.
public enum USBAccessoryEntitlement {
    public static let name = "com.apple.developer.accessory-access.usb"

    /// Whether the running binary is signed with it.
    public static func isPresent() -> Bool {
        guard let task = SecTaskCreateFromSelf(nil) else { return false }
        return granted(SecTaskCopyValueForEntitlement(task, name as CFString, nil))
    }

    /// Only a boolean true counts.
    static func granted(_ value: CFTypeRef?) -> Bool {
        guard let value, CFGetTypeID(value) == CFBooleanGetTypeID() else { return false }
        // swiftlint:disable:next force_cast
        return CFBooleanGetValue((value as! CFBoolean))
    }
}

/// Whether Låda can list USB devices.
public enum USBAccessoryAvailability: Equatable, Sendable {
    /// Before macOS 27 the Virtualization framework has no USB passthrough.
    case unsupportedSystem
    /// Built with an SDK without AccessoryAccess.
    case unsupportedBuild
    /// The binary isn't signed with `USBAccessoryEntitlement.name`.
    case missingEntitlement
    /// Asking the system for the allowed devices.
    case starting
    case ready
    /// The system refused to list them, with its reason.
    case failed(String)

    /// Before the list is asked for.
    public static func initial(macOSMajor: Int, hasEntitlement: Bool) -> USBAccessoryAvailability {
        if macOSMajor < 27 { return .unsupportedSystem }
        return hasEntitlement ? .starting : .missingEntitlement
    }
}

/// The plain words around USB devices.
public enum USBAccessoryRules {
    public static let shareHint = "Allow more devices for Låda from the Accessory Access menu in the menu bar."
    public static let firstShareHint = "Allow a device for Låda from the Accessory Access menu in the menu bar."

    /// Why no device list is shown, or nil when it is.
    public static func explanation(_ availability: USBAccessoryAvailability) -> String? {
        switch availability {
        case .unsupportedSystem:
            return "Physical USB devices aren't supported by Apple's Virtualization framework before macOS 27."
        case .missingEntitlement:
            return "Physical USB devices need Apple's “Claim USB Accessory” capability, and this build isn't signed with it. "
                + "Enable it for Låda's App ID in the Apple Developer account, then sign Låda with a provisioning profile that includes it (see the README)."
        case .starting:
            return "Looking for USB devices…"
        case .unsupportedBuild:
            return "This build of Låda has no USB device support."
        case .ready:
            return nil
        case .failed(let reason):
            return "Låda couldn't list USB devices: \(LiveVirtualMachineService.sentence(reason))"
        }
    }
}

/// When a physical USB device may be attached to (or detached from) a VM, in plain words.
public enum VMUSBDeviceRules {
    /// Why no device can be attached to the VM right now, or nil.
    public static func availabilityProblem(_ vm: VMSummary) -> String? {
        switch vm.state {
        case .running: break
        case .paused: return "Resume “\(vm.name)” first."
        default: return "Start “\(vm.name)” first: USB devices attach while it runs."
        }
        if vm.usbRestartNeeded { return restartNeeded(vm.name) }
        return nil
    }

    /// The VM resumed from a state saved without a USB controller.
    public static func restartNeeded(_ name: String) -> String {
        "“\(name)” resumed from a state saved without a USB port. Shut it down and start it again to attach USB devices."
    }

    /// The VM the device is attached to, if any.
    public static func owner(of deviceID: UInt64, in machines: [VMSummary]) -> VMSummary? {
        machines.first { $0.passthroughDevices.contains { $0.id == deviceID } }
    }

    /// Why `device` can't be attached to `vm`, or nil. A device goes to one VM at a time.
    /// `connected`: the devices the system lists now (nil: not checked).
    public static func attachProblem(_ vm: VMSummary, device: USBAccessory, machines: [VMSummary],
                                     connected: [USBAccessory]? = nil) -> String? {
        if let owner = owner(of: device.id, in: machines) {
            return owner.id == vm.id
                ? "“\(device.title)” is already attached to “\(vm.name)”."
                : "“\(device.title)” is attached to “\(owner.name)”."
        }
        if let problem = availabilityProblem(vm) { return problem }
        if let connected, !connected.contains(where: { $0.id == device.id }) {
            return "“\(device.title)” isn't connected any more."
        }
        return nil
    }

    /// Why the device can't be detached, or nil (the framework detaches only while the VM runs).
    public static func detachProblem(_ vm: VMSummary, deviceID: UInt64) -> String? {
        guard vm.passthroughDevices.contains(where: { $0.id == deviceID }) else {
            return "That USB device isn't attached to “\(vm.name)” any more."
        }
        if vm.state == .paused { return "Resume “\(vm.name)” first." }
        return nil
    }

    /// The VM's note after the device was unplugged from the Mac (or taken back by the system).
    public static func disconnectedNote(device: String, vm: String) -> String {
        "“\(device)” was disconnected from the Mac, so “\(vm)” no longer has it."
    }

    /// What to do when the VM may still hold a device (detaching it failed).
    public static func stillHeldRemedy(vm: String) -> String {
        "Shut “\(vm)” down to give the device back to the Mac."
    }

    /// The device left Låda's list while its VM was paused: a paused VM can't detach, so it is
    /// given back when the VM resumes.
    public static func releasedOnResumeNote(device: String, vm: String) -> String {
        "“\(device)” was taken back by the Mac. “\(vm)” is paused, so it gives the device back when it resumes."
    }

    /// The device left Låda's list, but detaching it from the VM failed: the VM may still hold it.
    public static func stillHeldNote(device: String, vm: String, reason: String) -> String {
        "“\(device)” was taken back by the Mac, but “\(vm)” may still hold it: detaching it failed (\(LiveVirtualMachineService.sentence(reason))). "
            + "Shut “\(vm)” down to release it."
    }

    public static let attachFailureRemedy = "Check that the device is still allowed for Låda in the Accessory Access menu "
        + "and that no other app is using it, then try again."
}

/// The USB menu's "USB Devices" section for one VM.
public struct VMUSBDeviceMenu: Equatable, Sendable {
    public enum Action: Equatable, Sendable {
        case attach
        case detach
        case inUse(by: String)
    }

    public struct Row: Equatable, Identifiable, Sendable {
        public let id: UInt64
        public let device: USBAccessory
        public let action: Action
        public let enabled: Bool

        public var label: String {
            switch action {
            case .attach: return "Attach “\(device.title)”" + (device.name == nil ? "" : device.idText.map { " (\($0))" } ?? "")
            case .detach: return "Detach “\(device.title)”"
            case .inUse(let owner): return "“\(device.title)” (in use by “\(owner)”)"
            }
        }
    }

    public var rows: [Row]
    /// Why devices aren't listed or can't be attached now; nil when they can.
    public var message: String?
    /// How to allow more devices (shown while the list can be read).
    public var hint: String?

    /// Devices attached to this VM first, then the others in the system's order.
    public static func make(vm: VMSummary, machines: [VMSummary], availability: USBAccessoryAvailability,
                            accessories: [USBAccessory]) -> VMUSBDeviceMenu {
        guard availability == .ready else {
            return VMUSBDeviceMenu(rows: [], message: USBAccessoryRules.explanation(availability), hint: nil)
        }
        let attached = vm.passthroughDevices.map { device in
            Row(id: device.id, device: device, action: .detach, enabled: VMUSBDeviceRules.detachProblem(vm, deviceID: device.id) == nil)
        }
        let others = accessories.filter { device in !vm.passthroughDevices.contains { $0.id == device.id } }.map { device in
            if let owner = VMUSBDeviceRules.owner(of: device.id, in: machines), owner.id != vm.id {
                return Row(id: device.id, device: device, action: .inUse(by: owner.name), enabled: false)
            }
            let problem = VMUSBDeviceRules.attachProblem(vm, device: device, machines: machines, connected: accessories)
            return Row(id: device.id, device: device, action: .attach, enabled: problem == nil)
        }
        let rows = attached + others
        let message = rows.isEmpty ? "No USB devices are allowed for Låda yet." : VMUSBDeviceRules.availabilityProblem(vm)
        return VMUSBDeviceMenu(rows: rows, message: message,
                               hint: rows.isEmpty ? USBAccessoryRules.firstShareHint : USBAccessoryRules.shareHint)
    }
}

/// The allowed devices as the system reports them, and the registration that asks for them:
/// registered once, asked again after a failure, and a device that disconnected while the first
/// list was on its way isn't brought back by it.
public struct USBAccessoryList: Equatable, Sendable {
    public private(set) var availability: USBAccessoryAvailability
    public private(set) var accessories: [USBAccessory] = []
    private var registering = false
    /// Devices that disconnected since the registration began (until its list arrives).
    private var goneSinceRegistration: Set<UInt64> = []
    /// Devices that connected since the registration began (until its list arrives).
    private var connectedSinceRegistration: [USBAccessory] = []

    public init(availability: USBAccessoryAvailability) {
        self.availability = availability
    }

    /// True when the caller should register now: the list isn't asked for yet, or the last
    /// attempt failed. Never without macOS 27 and the entitlement.
    public mutating func beginRegistration() -> Bool {
        guard !registering else { return false }
        switch availability {
        case .starting, .failed:
            registering = true
            goneSinceRegistration = []
            connectedSinceRegistration = []
            accessories = []
            availability = .starting
            return true
        case .ready, .missingEntitlement, .unsupportedSystem, .unsupportedBuild:
            return false
        }
    }

    /// The build has no AccessoryAccess: said instead of "Looking…" (a missing entitlement or an
    /// older macOS keeps its own explanation).
    public mutating func markBuildUnsupported() {
        switch availability {
        case .starting, .failed:
            availability = .unsupportedBuild
            accessories = []
        case .ready, .missingEntitlement, .unsupportedSystem, .unsupportedBuild:
            return
        }
    }

    /// The registration's answer: the devices already connected, or why it failed. The list is
    /// rebuilt from it (without devices that left meanwhile) plus devices that connected meanwhile;
    /// a failure lists nothing.
    public mutating func finishRegistration(devices: [USBAccessory], error: String?) {
        registering = false
        let gone = goneSinceRegistration
        let arrived = connectedSinceRegistration
        goneSinceRegistration = []
        connectedSinceRegistration = []
        accessories = []
        if let error {
            availability = .failed(error)
            return
        }
        for device in devices where !gone.contains(device.id) { connect(device) }
        for device in arrived { connect(device) }
        availability = .ready
    }

    public mutating func connect(_ device: USBAccessory) {
        goneSinceRegistration.remove(device.id)
        if registering {
            connectedSinceRegistration.removeAll { $0.id == device.id }
            connectedSinceRegistration.append(device)
        }
        if let index = accessories.firstIndex(where: { $0.id == device.id }) {
            accessories[index] = device
        } else {
            accessories.append(device)
        }
    }

    /// Returns whether the device was listed.
    @discardableResult
    public mutating func disconnect(_ id: UInt64) -> Bool {
        if registering {
            goneSinceRegistration.insert(id)
            connectedSinceRegistration.removeAll { $0.id == id }
        }
        let listed = accessories.contains { $0.id == id }
        accessories.removeAll { $0.id == id }
        return listed
    }
}

/// The USB devices the user allowed Låda to use, and their comings and goings. Live:
/// `LiveUSBAccessorySource` (AccessoryAccess, macOS 27); tests and the mock runtime:
/// `MockUSBAccessorySource`. Implementations are `@Observable`.
@MainActor
public protocol USBAccessorySource: AnyObject {
    var availability: USBAccessoryAvailability { get }
    /// Allowed devices that are connected now, in the order the system reported them.
    var accessories: [USBAccessory] { get }
    /// Called with a device's ID when it disconnects (VMs that have it lose it).
    var onDisconnect: (@MainActor (UInt64) -> Void)? { get set }
    /// Starts listening (idempotent). Does nothing without macOS 27 and the entitlement.
    func start()
}

/// USB devices in memory, for tests and the mock runtime (which lists none unless a test adds them).
@MainActor
@Observable
public final class MockUSBAccessorySource: USBAccessorySource {
    public var availability: USBAccessoryAvailability
    public private(set) var accessories: [USBAccessory]
    @ObservationIgnored public var onDisconnect: (@MainActor (UInt64) -> Void)?
    @ObservationIgnored public private(set) var startCount = 0

    public init(availability: USBAccessoryAvailability = .ready, accessories: [USBAccessory] = []) {
        self.availability = availability
        self.accessories = accessories
    }

    public func start() { startCount += 1 }

    public func connect(_ device: USBAccessory) {
        guard !accessories.contains(where: { $0.id == device.id }) else { return }
        accessories.append(device)
    }

    public func disconnect(_ id: UInt64) {
        accessories.removeAll { $0.id == id }
        onDisconnect?(id)
    }
}
