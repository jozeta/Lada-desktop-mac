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

/// When a disk image may be attached as a USB drive, in plain words (physical USB devices:
/// `VMUSBDeviceRules`).
public enum VMUSBRules {
    public static let imageExtensions = ["img", "iso", "dmg", "raw"]
    /// The configurations `start` tries when restoring a saved state: with the USB controller,
    /// then without. The framework restores a state only into the configuration it was saved
    /// with ("invalid argument" otherwise), and states saved before Låda 1.31 have no controller.
    public static let restoreAttempts = [true, false]

    /// Save & Quit unplugs the drives first: a restored state comes back without them.
    public static let ejectedBeforeSaving = "USB drives were ejected before the state was saved."

    /// Why Save State is refused before anything is unplugged, or nil: a paused VM can't give its
    /// passthrough devices back (Låda detaches them only while it runs). Stop and Force Stop still work.
    public static func saveProblem(_ vm: VMSummary) -> String? {
        guard vm.state == .paused, !vm.passthroughDevices.isEmpty else { return nil }
        return "“\(vm.name)” is paused with USB devices attached, so its state can't be saved."
    }

    /// What works instead (Detach is refused while paused; Force Stop always works).
    public static let pausedSaveRemedy = "Resume it, then detach the devices or save it; or Force Stop it."

    /// The Save & Quit (or Restart) question's line about paused VMs that hold devices, or nil.
    public static func pausedQuitWarning(_ machines: [VMSummary], verb: String) -> String? {
        let paused = machines.filter { saveProblem($0) != nil }
        guard !paused.isEmpty else { return nil }
        let one = paused.count == 1
        return "\(listed(paused.map { "“\($0.name)”" })) \(one ? "is" : "are") paused with USB devices attached, "
            + "so Save & \(verb) can't save \(one ? "it" : "them"). "
            + "Cancel, resume \(one ? "it" : "them") and detach the devices first, or choose Stop & \(verb)."
    }

    /// Save State disconnected some devices, then the next one couldn't be detached (`failure` is
    /// that error's text).
    public static func devicesDetachedBeforeFailure(detached: [String], vm: String, failure: String) -> String {
        let one = detached.count == 1
        return "\(LiveVirtualMachineService.sentence(failure)) \(listed(detached.map { "“\($0)”" })) "
            + "\(one ? "was" : "were") already disconnected from “\(vm)”; "
            + "attach \(one ? "it" : "them") again if you keep the VM running."
    }

    /// Save State disconnected the devices, then a drive couldn't be ejected.
    public static func drivesFailedAfterDevices(devices: [String], vm: String, reason: String) -> String {
        let one = devices.count == 1
        return "\(listed(devices.map { "“\($0)”" })) \(one ? "was" : "were") disconnected from “\(vm)”, "
            + "but its USB drives couldn't be ejected: \(LiveVirtualMachineService.sentence(reason)) "
            + "Attach the \(one ? "device" : "devices") again if you keep the VM running."
    }

    /// The note after Save State unplugged drives and/or passthrough devices (a restored state
    /// comes back without either), or nil when nothing was attached.
    public static func savedNote(drives: Bool, devices: Bool) -> String? {
        switch (drives, devices) {
        case (false, false): return nil
        case (true, false): return ejectedBeforeSaving
        case (false, true): return "USB devices were disconnected before the state was saved; attach them again after it starts."
        case (true, true):
            return "USB drives were ejected and USB devices disconnected before the state was saved; attach them again after it starts."
        }
    }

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

    /// Låda's image folders (the VM Library and macOS restore images): attached read-only only,
    /// so a verified download stays as it was downloaded.
    public static var defaultLibraryFolders: [URL] {
        [LiveVMImageService.defaultFolder(), VMBundle.restoreImagesFolder()]
    }

    /// Why `path` can't be attached to `vm`, or nil. `machines`: every VM (an image is attached
    /// to one VM at a time; installers attach read-only only). Reads the file system: the image
    /// must be a file, symbolic links are resolved, and hard links count as the same file.
    public static func attachProblem(_ vm: VMSummary, path: String, readOnly: Bool, machines: [VMSummary],
                                     libraryFolders: [URL] = defaultLibraryFolders) -> String? {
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
            for drive in other.usbDrives where sameFile(drive.path, resolved) {
                return "“\(name)” is already attached to “\(other.name)”."
            }
        }
        if !readOnly, let reason = readOnlyReason(path: path, machines: machines, libraryFolders: libraryFolders) {
            return reason
        }
        return nil
    }

    /// Why `path` may only be attached read-only (a VM's installer, an image in Låda's library), or nil.
    public static func readOnlyReason(path: String, machines: [VMSummary],
                                      libraryFolders: [URL] = defaultLibraryFolders) -> String? {
        let url = URL(fileURLWithPath: path).standardizedFileURL
        let name = url.lastPathComponent
        let resolved = url.resolvingSymlinksInPath()
        for other in machines {
            if let installer = other.config?.installerPath, installer.hasPrefix("/"), sameFile(installer, resolved) {
                return "“\(name)” is the installer of “\(other.name)”; attach it read-only."
            }
        }
        // Case-insensitive, as on the Mac's own volume (refusing a few more paths is harmless).
        let resolvedPath = resolved.path.lowercased()
        for folder in libraryFolders {
            let root = folder.standardizedFileURL.resolvingSymlinksInPath().path.lowercased()
            if resolvedPath.hasPrefix(root.hasSuffix("/") ? root : root + "/") {
                return "“\(name)” is in Låda's VM Library; attach it read-only so it stays as downloaded."
            }
        }
        return nil
    }

    /// The same file: equal resolved paths, or the same file system object (hard links, another
    /// letter case on a case-insensitive volume).
    static func sameFile(_ path: String, _ resolved: URL) -> Bool {
        let other = URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath()
        if other == resolved { return true }
        guard let first = try? other.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier,
              let second = try? resolved.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier else {
            return false
        }
        return first.isEqual(second)
    }

    /// Why the drive can't be ejected, or nil (the framework detaches drives only while the VM runs).
    public static func ejectProblem(_ vm: VMSummary, driveID: UUID) -> String? {
        guard vm.usbDrives.contains(where: { $0.id == driveID }) else {
            return "That USB drive isn't attached to “\(vm.name)” any more."
        }
        if vm.state == .paused { return "Resume “\(vm.name)” first." }
        return nil
    }

    /// What to try after the framework refused an image.
    public static func attachFailureRemedy(path: String, readOnly: Bool) -> String {
        if URL(fileURLWithPath: path).pathExtension.lowercased() == "dmg" {
            return "Only raw disk images attach; a compressed .dmg can't. Convert it with Disk Utility (read/write image) and try again."
        }
        return readOnly
            ? "Check that the file is a raw disk image Låda may read."
            : "Check that the file is a raw disk image Låda may write to, or attach it read-only."
    }

    // MARK: Unplugging writable drives

    public static func writableDrives(_ vm: VMSummary) -> [VMUSBDrive] { vm.usbDrives.filter { !$0.readOnly } }

    /// The question before Save State and Stop unplugs writable drives or passthrough devices, or
    /// nil when there are none (read-only drives are ejected without asking).
    public static func saveConfirmation(_ vm: VMSummary) -> String? {
        var parts: [String] = []
        let writable = writableDrives(vm)
        if !writable.isEmpty {
            let names = listed(writable.map { "“\($0.name)”" })
            parts.append("Eject \(names) from “\(vm.name)”? Unwritten data in the guest may be lost: eject \(writable.count == 1 ? "it" : "them") in the guest first.")
        }
        let devices = vm.passthroughDevices
        if !devices.isEmpty {
            let names = listed(devices.map { "“\($0.title)”" })
            parts.append("Disconnect \(names) from “\(vm.name)”? The guest loses \(devices.count == 1 ? "it" : "them") until you attach "
                + "\(devices.count == 1 ? "it" : "them") again: finish what \(devices.count == 1 ? "it is" : "they are") doing first.")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    /// The lines the Save & Quit (or restart) question adds when saving would unplug writable
    /// drives or passthrough devices.
    public static func quitWarning(_ machines: [VMSummary]) -> String? {
        var parts: [String] = []
        let pairs = machines.flatMap { vm in writableDrives(vm).map { "“\($0.name)” from “\(vm.name)”" } }
        if !pairs.isEmpty {
            parts.append("Saving ejects writable USB drives (\(pairs.joined(separator: ", "))). "
                + "Unwritten data in the guest may be lost: eject \(pairs.count == 1 ? "it" : "them") in the guest first.")
        }
        // Paused VMs holding devices can't be saved at all (`pausedQuitWarning` names them).
        let devices = machines.filter { !$0.passthroughDevices.isEmpty && saveProblem($0) == nil }
            .map { vm in "\(listed(vm.passthroughDevices.map { "“\($0.title)”" })) from “\(vm.name)”" }
        if !devices.isEmpty {
            parts.append("Saving disconnects USB devices (\(devices.joined(separator: ", "))); attach them again after it starts.")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    private static func listed(_ items: [String]) -> String {
        guard items.count > 1 else { return items.first ?? "" }
        return items.dropLast().joined(separator: ", ") + " and " + items[items.count - 1]
    }
}
