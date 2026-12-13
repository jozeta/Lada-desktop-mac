import Foundation

/// A disk image attached to a running VM as a USB drive (`VZUSBMassStorageDevice` on the VM's
/// `VZXHCIControllerConfiguration` controller, hot-plugged). Gone when the VM stops.
public struct VMUSBDrive: Identifiable, Equatable, Sendable {
    /// The device's UUID (`VZUSBDevice.uuid`).
    public let id: UUID
    public var path: String
    public var readOnly: Bool

    public init(id: UUID, path: String, readOnly: Bool) {
        self.id = id
        self.path = path
        self.readOnly = readOnly
    }

    public var name: String { URL(fileURLWithPath: path).lastPathComponent }
    public var title: String { readOnly ? "\(name) (read-only)" : name }
}

/// When a disk image may be attached as a USB drive, in plain words.
public enum VMUSBRules {
    public static let imageExtensions = ["img", "iso", "dmg", "raw"]
    public static let passthroughNote = "Apple's Virtualization framework can't pass through physical USB devices."

    /// The configurations `start` tries when restoring a saved state: with the USB controller,
    /// then without. The framework restores a state only into the configuration it was saved
    /// with ("invalid argument" otherwise), and states saved before Låda 1.31 have no controller.
    public static let restoreAttempts = [true, false]

    /// Save & Quit unplugs the drives first: a restored state comes back without them.
    public static let ejectedBeforeSaving = "USB drives were ejected before the state was saved."

    /// The VM resumed from a state saved without a USB controller.
    public static func restartNeeded(_ name: String) -> String {
        "“\(name)” resumed from a state saved without a USB port. Shut it down and start it again to attach USB drives."
    }

    /// Why no drive can be attached to the VM right now (independent of the file), or nil.
    public static func availabilityProblem(_ vm: VMSummary) -> String? {
        switch vm.state {
        case .running: break
        case .paused: return "Resume “\(vm.name)” first."
        default: return "Start “\(vm.name)” first: USB drives attach while it runs."
        }
        if vm.usbRestartNeeded { return restartNeeded(vm.name) }
        return nil
    }

    /// Why `path` can't be attached to `vm`, or nil. `machines`: every VM (an image is attached
    /// to one VM at a time). Reads the file system to check that the image is a file.
    public static func attachProblem(_ vm: VMSummary, path: String, machines: [VMSummary]) -> String? {
        if let problem = availabilityProblem(vm) { return problem }
        guard path.hasPrefix("/") else { return "Choose the disk image with the file picker." }
        let url = URL(fileURLWithPath: path).standardizedFileURL
        let name = url.lastPathComponent
        guard imageExtensions.contains(url.pathExtension.lowercased()) else {
            return "Choose a disk image (.img, .iso, .dmg or .raw)."
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), !isDirectory.boolValue else {
            return "“\(name)” isn't there any more."
        }
        let resolved = url.resolvingSymlinksInPath()
        if resolved.pathComponents.contains(where: { $0.lowercased().hasSuffix(".\(VMBundle.fileExtension)") }) {
            return "“\(name)” belongs to a Låda virtual machine; attaching it could damage that VM."
        }
        for other in machines {
            for drive in other.usbDrives where URL(fileURLWithPath: drive.path).standardizedFileURL.resolvingSymlinksInPath() == resolved {
                return "“\(name)” is already attached to “\(other.name)”."
            }
        }
        return nil
    }

    /// Why the drive can't be ejected, or nil.
    public static func ejectProblem(_ vm: VMSummary, driveID: UUID) -> String? {
        guard vm.usbDrives.contains(where: { $0.id == driveID }) else {
            return "That USB drive isn't attached to “\(vm.name)” any more."
        }
        return nil
    }
}
