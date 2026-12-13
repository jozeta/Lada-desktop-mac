import XCTest
@testable import Lada

/// Disk images as USB drives: the configuration gets a USB controller, the attach rules, and the
/// mock's attach/eject.
final class VMUSBTests: XCTestCase {
    private let host = VMHostSupport(nestedVirtualization: false, privateNetworks: false)
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("lada-usb-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func image(_ name: String) throws -> String {
        let url = folder.appendingPathComponent(name)
        try Data(count: 4096).write(to: url)
        return url.path
    }

    private func running(_ config: VMConfig = VMConfigTests.linux()) -> VMSummary {
        VMSummary(id: config.id, config: config, bundleURL: URL(fileURLWithPath: "/tmp/x.ladavm"), state: .running)
    }

    // MARK: Configuration

    func testLinuxAndMacOSPlansGetAUSBController() throws {
        XCTAssertTrue(try VMConfigurationBuilder.plan(for: VMConfigTests.linux(), host: host).usbController)
        XCTAssertTrue(try VMConfigurationBuilder.plan(for: VMConfigTests.macOS(), host: host).usbController)
    }

    func testPlanLeavesTheControllerOutWhenAskedTo() throws {
        XCTAssertFalse(try VMConfigurationBuilder.plan(for: VMConfigTests.linux(), host: host, usbController: false).usbController)
    }

    /// A state saved without the controller can't be restored with one (the framework says
    /// "invalid argument"), and a state saved with one can't be restored without it: try both.
    func testRestoreTriesWithTheControllerThenWithout() {
        XCTAssertEqual(VMUSBRules.restoreAttempts, [true, false])
    }

    // MARK: Attach rules

    func testAttachAcceptsEachDiskImageType() throws {
        let vm = running()
        for name in ["stick.img", "debian.ISO", "tools.dmg", "data.raw"] {
            XCTAssertNil(VMUSBRules.attachProblem(vm, path: try image(name), readOnly: true, machines: [vm]), name)
        }
    }

    func testAttachRefusesOtherFilesAndRelativePaths() throws {
        let vm = running()
        XCTAssertEqual(VMUSBRules.attachProblem(vm, path: try image("notes.txt"), readOnly: true, machines: [vm]),
                       "Choose a disk image (.img, .iso, .dmg or .raw).")
        XCTAssertEqual(VMUSBRules.attachProblem(vm, path: "stick.img", readOnly: true, machines: [vm]),
                       "Choose the disk image with the file picker.")
        XCTAssertEqual(VMUSBRules.attachProblem(vm, path: folder.appendingPathComponent("gone.img").path, readOnly: true, machines: [vm]),
                       "“gone.img” isn't there any more.")
        let directory = folder.appendingPathComponent("folder.img", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        XCTAssertEqual(VMUSBRules.attachProblem(vm, path: directory.path, readOnly: true, machines: [vm]),
                       "“folder.img” isn't there any more.")
    }

    func testAttachRefusesFilesInsideAVirtualMachine() throws {
        let vm = running()
        let bundle = folder.appendingPathComponent("\(UUID().uuidString).ladavm", isDirectory: true)
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        let disk = bundle.appendingPathComponent("Disk.img")
        try Data(count: 16).write(to: disk)
        XCTAssertEqual(VMUSBRules.attachProblem(vm, path: disk.path, readOnly: true, machines: [vm]),
                       "“Disk.img” belongs to a Låda virtual machine; attaching it could damage that VM.")
    }

    func testAttachRefusesAnImageThatIsAlreadyAttached() throws {
        let path = try image("stick.img")
        var first = running()
        first.usbDrives = [VMUSBDrive(id: UUID(), path: path, readOnly: true)]
        let second = running(VMConfigTests.macOS())
        XCTAssertEqual(VMUSBRules.attachProblem(first, path: path, readOnly: true, machines: [first, second]),
                       "“stick.img” is already attached to “ubuntu-dev”.")
        XCTAssertEqual(VMUSBRules.attachProblem(second, path: path, readOnly: true, machines: [first, second]),
                       "“stick.img” is already attached to “ubuntu-dev”.")
    }

    func testAttachNeedsARunningVMWithAController() throws {
        let path = try image("stick.img")
        var vm = running()
        vm.state = .paused
        XCTAssertEqual(VMUSBRules.attachProblem(vm, path: path, readOnly: true, machines: [vm]), "Resume “ubuntu-dev” first.")
        vm.state = .stopped
        XCTAssertEqual(VMUSBRules.attachProblem(vm, path: path, readOnly: true, machines: [vm]),
                       "Start “ubuntu-dev” first: USB drives attach while it runs.")
        vm.state = .running
        vm.usbRestartNeeded = true
        XCTAssertEqual(VMUSBRules.attachProblem(vm, path: path, readOnly: true, machines: [vm]), VMUSBRules.restartNeeded("ubuntu-dev"))
    }

    func testAttachRefusesAnyFileInsideAVirtualMachineEvenReadOnly() throws {
        let vm = running()
        let bundle = folder.appendingPathComponent("Other.LADAVM", isDirectory: true)
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        let disk = bundle.appendingPathComponent("Disk.img")
        try Data(count: 16).write(to: disk)
        let link = folder.appendingPathComponent("innocent.img")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: disk)
        for readOnly in [true, false] {
            XCTAssertEqual(VMUSBRules.attachProblem(vm, path: link.path, readOnly: readOnly, machines: [vm]),
                           "“innocent.img” belongs to a Låda virtual machine; attaching it could damage that VM.")
        }
    }

    func testAnInstallerISOAttachesOnlyReadOnly() throws {
        let iso = try image("debian.iso")
        var other = running(VMConfigTests.linux(name: "installer-vm"))
        other.config?.installerPath = iso
        let vm = running(VMConfigTests.macOS())
        let link = folder.appendingPathComponent("alias.iso")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: URL(fileURLWithPath: iso))
        XCTAssertNil(VMUSBRules.attachProblem(vm, path: link.path, readOnly: true, machines: [vm, other]))
        let reason = "“alias.iso” is the installer of “installer-vm”; attach it read-only."
        XCTAssertEqual(VMUSBRules.attachProblem(vm, path: link.path, readOnly: false, machines: [vm, other]), reason)
        XCTAssertEqual(VMUSBRules.readOnlyReason(path: link.path, machines: [vm, other]), reason)
    }

    func testVMLibraryImagesAttachOnlyReadOnly() throws {
        let library = folder.appendingPathComponent("VMImages", isDirectory: true)
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        let file = library.appendingPathComponent("ubuntu.iso")
        try Data(count: 16).write(to: file)
        let vm = running()
        XCTAssertNil(VMUSBRules.attachProblem(vm, path: file.path, readOnly: true, machines: [vm], libraryFolders: [library]))
        XCTAssertEqual(VMUSBRules.attachProblem(vm, path: file.path, readOnly: false, machines: [vm], libraryFolders: [library]),
                       "“ubuntu.iso” is in Låda's VM Library; attach it read-only so it stays as downloaded.")
        let elsewhere = try image("mine.img")
        XCTAssertNil(VMUSBRules.attachProblem(vm, path: elsewhere, readOnly: false, machines: [vm], libraryFolders: [library]))
    }

    func testAHardLinkCountsAsTheSameImage() throws {
        let path = try image("stick.img")
        let hardLink = folder.appendingPathComponent("STICK-copy.img")
        try FileManager.default.linkItem(atPath: path, toPath: hardLink.path)
        var first = running()
        first.usbDrives = [VMUSBDrive(id: UUID(), path: path, readOnly: true)]
        XCTAssertEqual(VMUSBRules.attachProblem(first, path: hardLink.path, readOnly: true, machines: [first]),
                       "“STICK-copy.img” is already attached to “ubuntu-dev”.")
    }

    func testEjectNeedsARunningVM() {
        var vm = running()
        let drive = VMUSBDrive(id: UUID(), path: "/a/stick.img", readOnly: false)
        vm.usbDrives = [drive]
        XCTAssertNil(VMUSBRules.ejectProblem(vm, driveID: drive.id))
        vm.state = .paused
        XCTAssertEqual(VMUSBRules.ejectProblem(vm, driveID: drive.id), "Resume “ubuntu-dev” first.")
    }

    // MARK: Unplugging writable drives

    func testSavingAsksOnlyForWritableDrives() {
        var vm = running()
        XCTAssertNil(VMUSBRules.saveConfirmation(vm))
        vm.usbDrives = [VMUSBDrive(id: UUID(), path: "/a/debian.iso", readOnly: true)]
        XCTAssertNil(VMUSBRules.saveConfirmation(vm), "read-only drives eject silently")
        vm.usbDrives.append(VMUSBDrive(id: UUID(), path: "/a/stick.img", readOnly: false))
        XCTAssertEqual(VMUSBRules.saveConfirmation(vm),
                       "Eject “stick.img” from “ubuntu-dev”? Unwritten data in the guest may be lost: eject it in the guest first.")
        vm.usbDrives.append(VMUSBDrive(id: UUID(), path: "/a/data.raw", readOnly: false))
        XCTAssertEqual(VMUSBRules.saveConfirmation(vm),
                       "Eject “stick.img” and “data.raw” from “ubuntu-dev”? Unwritten data in the guest may be lost: eject them in the guest first.")
    }

    func testQuitDialogNamesWritableDrives() {
        var linux = running()
        linux.usbDrives = [VMUSBDrive(id: UUID(), path: "/a/stick.img", readOnly: false),
                           VMUSBDrive(id: UUID(), path: "/a/debian.iso", readOnly: true)]
        var mac = running(VMConfigTests.macOS())
        XCTAssertNil(VMUSBRules.quitWarning([mac]))
        mac.usbDrives = [VMUSBDrive(id: UUID(), path: "/a/data.raw", readOnly: false)]
        XCTAssertEqual(VMUSBRules.quitWarning([linux, mac]),
                       "Saving ejects writable USB drives (“stick.img” from “ubuntu-dev”, “data.raw” from “sequoia”). "
                       + "Unwritten data in the guest may be lost: eject them in the guest first.")
    }

    func testSnapshotsWaitUntilTheDrivesAreEjected() throws {
        var vm = running()
        XCTAssertNil(VMSnapshotRules.takeProblem(vm))
        vm.usbDrives = [VMUSBDrive(id: UUID(), path: try image("stick.img"), readOnly: false)]
        XCTAssertEqual(VMSnapshotRules.takeProblem(vm),
                       "Eject the USB drives from “ubuntu-dev” first: a snapshot can't keep them attached.")
    }

    func testDriveTextSaysReadOnly() {
        XCTAssertEqual(VMUSBDrive(id: UUID(), path: "/a/stick.img", readOnly: true).title, "stick.img (read-only)")
        XCTAssertEqual(VMUSBDrive(id: UUID(), path: "/a/stick.img", readOnly: false).title, "stick.img")
    }

    /// macOS 27 adds physical USB passthrough, but only for apps signed with Apple's restricted
    /// USB accessory entitlement (an ad-hoc build carrying it is killed; without it devices can't be listed).
    func testPassthroughNoteFollowsTheMacOSVersion() {
        XCTAssertEqual(VMUSBRules.passthroughNote(macOSMajor: 26),
                       "Physical USB devices aren't supported by Apple's Virtualization framework before macOS 27.")
        XCTAssertEqual(VMUSBRules.passthroughNote(macOSMajor: 27),
                       "Physical USB devices need Apple's USB accessory entitlement in a signed release: not available in this build.")
        XCTAssertEqual(VMUSBRules.passthroughNote(macOSMajor: 28), VMUSBRules.passthroughNote(macOSMajor: 27))
    }

    // MARK: Mock service

    @MainActor
    func testMockAttachesAndEjects() async throws {
        let service = MockVirtualMachineService.withSampleMachines()
        let id = MockVirtualMachineService.sampleLinuxAddress.id
        let path = try image("stick.img")
        let drive = try await service.attachUSBDrive(id: id, path: path, readOnly: true)
        XCTAssertEqual(service.machine(id)?.usbDrives, [drive])
        XCTAssertTrue(drive.readOnly)
        do {
            _ = try await service.attachUSBDrive(id: id, path: path, readOnly: false)
            XCTFail("attached twice")
        } catch {}
        try await service.ejectUSBDrive(id: id, driveID: drive.id)
        XCTAssertEqual(service.machine(id)?.usbDrives, [])
        do {
            try await service.ejectUSBDrive(id: id, driveID: drive.id)
            XCTFail("ejected a drive that isn't attached")
        } catch {}
    }

    @MainActor
    func testMockStoppingDropsTheDrives() async throws {
        let service = MockVirtualMachineService.withSampleMachines()
        let id = MockVirtualMachineService.sampleLinuxAddress.id
        _ = try await service.attachUSBDrive(id: id, path: try image("stick.img"), readOnly: false)
        try await service.saveAndStop(id: id)
        XCTAssertEqual(service.machine(id)?.usbDrives, [])
        XCTAssertEqual(service.machine(id)?.note, "USB drives were ejected before the state was saved.")
    }

    @MainActor
    func testMockResumeFromAnOldSaveNeedsARestartForUSB() async throws {
        let service = MockVirtualMachineService.withSampleMachines()
        let mac = try XCTUnwrap(service.machines.first { $0.kind == .macOS })
        service.restoresWithoutUSBController = true
        try await service.start(id: mac.id)
        XCTAssertEqual(service.machine(mac.id)?.usbRestartNeeded, true)
        try await service.forceStop(id: mac.id)
        XCTAssertEqual(service.machine(mac.id)?.usbRestartNeeded, false)
        try await service.start(id: mac.id)
        XCTAssertEqual(service.machine(mac.id)?.usbRestartNeeded, false, "a cold boot gets the controller")
    }
}
