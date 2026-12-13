import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The display window's USB menu: attach a disk image as a USB drive, eject attached drives.
/// Physical USB devices can't be passed through (the Virtualization framework has no API for it).
struct VMUSBMenu: View {
    @ObservedObject var appState: AppState
    let vm: VMSummary

    var body: some View {
        Menu {
            VMUSBMenuItems(appState: appState, vm: vm)
        } label: {
            Label(vm.usbDrives.isEmpty ? "USB" : "USB (\(vm.usbDrives.count))", systemImage: "externaldrive")
        }
        .help("Disk images as USB drives")
        .accessibilityIdentifier(AccessibilityID.vmDisplayUSBMenu)
    }
}

/// The USB menu's entries (also rendered on their own for the snapshot tests).
struct VMUSBMenuItems: View {
    @ObservedObject var appState: AppState
    let vm: VMSummary

    var body: some View {
        let unavailable = VMUSBRules.availabilityProblem(vm)
        Section("Disk Images as USB Drives") {
            Button("Attach Disk Image…") { attach() }
                .disabled(unavailable != nil)
                .accessibilityIdentifier(AccessibilityID.vmDisplayUSBAttach)
            if let unavailable { Text(unavailable) }
        }
        if !vm.usbDrives.isEmpty {
            Section("Attached") {
                ForEach(vm.usbDrives) { drive in
                    Button("Eject “\(drive.title)”") { eject(drive) }
                        .accessibilityIdentifier(AccessibilityID.vmDisplayUSBEject)
                }
            }
        }
        Section {
            Text(VMUSBRules.passthroughNote)
        }
    }

    private func attach() {
        guard let choice = VMUSBImagePicker.choose(vmName: vm.name) else { return }
        let service = appState.virtualMachines
        let id = vm.id
        let name = vm.name
        Task {
            await VMActions.run(appState, "Attach USB drive to VM \(name)") {
                let drive = try await service.attachUSBDrive(id: id, path: choice.url.path, readOnly: choice.readOnly)
                return "Attached “\(drive.title)” to “\(name)” as a USB drive."
            }
        }
    }

    private func eject(_ drive: VMUSBDrive) {
        let service = appState.virtualMachines
        let id = vm.id
        let name = vm.name
        Task {
            await VMActions.run(appState, "Eject USB drive from VM \(name)") {
                try await service.ejectUSBDrive(id: id, driveID: drive.id)
                return "Ejected “\(drive.name)” from “\(name)”."
            }
        }
    }
}

/// An open panel for a disk image, with a Read-only checkbox (on by default).
@MainActor
enum VMUSBImagePicker {
    struct Choice {
        let url: URL
        let readOnly: Bool
    }

    static func choose(vmName: String) -> Choice? {
        let panel = NSOpenPanel()
        panel.title = "Attach a Disk Image to “\(vmName)”"
        panel.message = "The disk image appears in the virtual machine as a USB drive."
        panel.prompt = "Attach"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = VMUSBRules.imageExtensions.compactMap { UTType(filenameExtension: $0) }
        let readOnly = NSButton(checkboxWithTitle: "Read-only (the virtual machine can't change the image)", target: nil, action: nil)
        readOnly.state = .on
        readOnly.setAccessibilityIdentifier(AccessibilityID.vmUSBReadOnlyToggle)
        let accessory = NSView(frame: NSRect(x: 0, y: 0, width: 420, height: 36))
        readOnly.frame = NSRect(x: 16, y: 8, width: 400, height: 20)
        accessory.addSubview(readOnly)
        panel.accessoryView = accessory
        panel.isAccessoryViewDisclosed = true
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        return Choice(url: url, readOnly: readOnly.state == .on)
    }
}
