import Foundation
import IOKit
import Observation
#if canImport(AccessoryAccess)
import AccessoryAccess
#endif

/// The USB devices the user allowed Låda to use, from Apple's AccessoryAccess framework (macOS 27).
///
/// The user allows a device from the system's Accessory Access menu in the menu bar; Låda only
/// sees allowed devices and never captures one without that. Nothing here runs unless the binary
/// is signed with `USBAccessoryEntitlement.name` (checked first, so an unsigned build never calls
/// the framework). Names come from the IORegistry, IDs from the device descriptor.
@MainActor
@Observable
public final class LiveUSBAccessorySource: USBAccessorySource {
    private var list: USBAccessoryList
    public var availability: USBAccessoryAvailability { list.availability }
    public var accessories: [USBAccessory] { list.accessories }
    @ObservationIgnored public var onDisconnect: (@MainActor (UInt64) -> Void)?
    /// The registered listener (an `AAUSBAccessoryListener`), kept alive while Låda runs.
    @ObservationIgnored private var listener: AnyObject?

    public init(macOSMajor: Int = ProcessInfo.processInfo.operatingSystemVersion.majorVersion,
                hasEntitlement: @autoclosure () -> Bool = USBAccessoryEntitlement.isPresent()) {
        list = USBAccessoryList(availability: macOSMajor < 27
                                ? .unsupportedSystem
                                : .initial(macOSMajor: macOSMajor, hasEntitlement: hasEntitlement()))
    }

    /// Registers once; after a failed registration the next call tries again.
    public func start() {
        #if canImport(AccessoryAccess)
        guard #available(macOS 27, *), list.beginRegistration() else { return }
        register()
        #else
        // Built with an SDK without AccessoryAccess: never "Looking for USB devices…" forever.
        list.markBuildUnsupported()
        #endif
    }

    // MARK: Device list (main actor)

    private func connected(_ device: USBAccessory) {
        list.connect(device)
    }

    private func disconnected(_ id: UInt64) {
        list.disconnect(id)
        onDisconnect?(id)
    }

    /// The device's product and vendor strings from the IORegistry (what macOS read from it).
    nonisolated static func registryStrings(registryID: UInt64) -> (name: String?, manufacturer: String?) {
        guard let matching = IORegistryEntryIDMatching(registryID) else { return (nil, nil) }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, matching)
        guard service != IO_OBJECT_NULL else { return (nil, nil) }
        defer { IOObjectRelease(service) }
        func string(_ keys: [String]) -> String? {
            for key in keys {
                if let value = IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String {
                    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty { return trimmed }
                }
            }
            return nil
        }
        // kUSBHostDevicePropertyProductString / kUSBProductString (USBSpec.h), and the vendor ones.
        return (string(["kUSBProductString", "USB Product Name"]), string(["kUSBVendorString", "USB Vendor Name"]))
    }
}

#if canImport(AccessoryAccess)
@available(macOS 27, *)
extension LiveUSBAccessorySource {
    fileprivate func register() {
        let proxy = USBAccessoryListenerProxy(
            onConnect: { [weak self] device in DispatchQueue.main.async { MainActor.assumeIsolated { self?.connected(device) } } },
            onDisconnect: { [weak self] id in DispatchQueue.main.async { MainActor.assumeIsolated { self?.disconnected(id) } } })
        listener = proxy
        // An empty criteria list: every device the user allowed for Låda.
        AAUSBAccessoryManager.shared.registerListener(proxy, matchingCriteria: []) { [weak self] devices, error in
            let described = devices.map(Self.describe)
            let reason = error?.localizedDescription
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    // Failed: the listener isn't registered; the next start() registers a new one.
                    if reason != nil { self.listener = nil }
                    self.list.finishRegistration(devices: described, error: reason)
                }
            }
        }
    }

    nonisolated static func describe(_ accessory: AAUSBAccessory) -> USBAccessory {
        let ids = USBDeviceDescriptor(data: accessory.deviceDescriptorData)
        let strings = registryStrings(registryID: accessory.registryID)
        return USBAccessory(id: accessory.registryID, name: strings.name, manufacturer: strings.manufacturer,
                            vendorID: ids?.vendorID, productID: ids?.productID, handle: USBAccessoryHandle(accessory))
    }
}

/// Receives AccessoryAccess's connect and disconnect calls (on its own queue) and passes on
/// Sendable values only.
@available(macOS 27, *)
private final class USBAccessoryListenerProxy: NSObject, AAUSBAccessoryListener {
    private let onConnect: @Sendable (USBAccessory) -> Void
    private let onDisconnectID: @Sendable (UInt64) -> Void

    init(onConnect: @escaping @Sendable (USBAccessory) -> Void, onDisconnect: @escaping @Sendable (UInt64) -> Void) {
        self.onConnect = onConnect
        self.onDisconnectID = onDisconnect
    }

    func usbAccessoryDidConnect(_ usbAccessory: AAUSBAccessory) {
        onConnect(LiveUSBAccessorySource.describe(usbAccessory))
    }

    func usbAccessoryDidDisconnect(_ usbAccessory: AAUSBAccessory) {
        onDisconnectID(usbAccessory.registryID)
    }
}
#endif
