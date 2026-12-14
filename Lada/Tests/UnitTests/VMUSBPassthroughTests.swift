import XCTest
@testable import Lada

/// Physical USB devices passed through to running VMs (macOS 27, AccessoryAccess): the device
/// model, the attach/detach rules, the entitlement-missing state, the menu model, and the mock
/// service and device source. No real device is touched and no VM is booted.
final class VMUSBPassthroughTests: XCTestCase {
    private func vm(_ name: String = "ubuntu-dev", state: VMState = .running) -> VMSummary {
        var config = VMConfigTests.linux()
        config.name = name
        return VMSummary(id: config.id, config: config, bundleURL: URL(fileURLWithPath: "/tmp/\(name).ladavm"), state: state)
    }

    private let keyboard = USBAccessory(id: 0x1000_0A01, name: "Magic Keyboard", manufacturer: "Apple Inc.", vendorID: 0x05AC, productID: 0x029C)
    private let reader = USBAccessory(id: 0x1000_0A02, name: nil, manufacturer: nil, vendorID: 0x0BDA, productID: 0x0153)

    // MARK: Device descriptor

    /// The 18-byte standard device descriptor: idVendor at 8, idProduct at 10, little-endian.
    func testDescriptorGivesVendorAndProductIDs() {
        var bytes = [UInt8](repeating: 0, count: 18)
        bytes[0] = 18
        bytes[1] = 1
        bytes[8] = 0xAC; bytes[9] = 0x05
        bytes[10] = 0x9C; bytes[11] = 0x02
        let ids = USBDeviceDescriptor(data: Data(bytes))
        XCTAssertEqual(ids?.vendorID, 0x05AC)
        XCTAssertEqual(ids?.productID, 0x029C)
    }

    func testShortOrForeignDescriptorsGiveNothing() {
        XCTAssertNil(USBDeviceDescriptor(data: Data()))
        XCTAssertNil(USBDeviceDescriptor(data: Data([18, 1, 0, 2])))
        var configuration = [UInt8](repeating: 0, count: 18)
        configuration[0] = 9
        configuration[1] = 2
        XCTAssertNil(USBDeviceDescriptor(data: Data(configuration)), "only a device descriptor (type 1) counts")
    }

    // MARK: Device text (reported values only)

    func testTitleUsesTheReportedNameElseTheIDs() {
        XCTAssertEqual(keyboard.title, "Magic Keyboard")
        XCTAssertEqual(keyboard.idText, "05ac:029c")
        XCTAssertEqual(reader.title, "USB device 0bda:0153")
        let bare = USBAccessory(id: 7, name: "  ", manufacturer: nil, vendorID: nil, productID: nil)
        XCTAssertEqual(bare.title, "USB device")
        XCTAssertNil(bare.idText)
    }

    func testEqualityIgnoresTheSystemHandle() {
        var withHandle = keyboard
        withHandle.handle = USBAccessoryHandle(NSObject())
        XCTAssertEqual(withHandle, keyboard)
    }

    // MARK: Entitlement and availability

    func testEntitlementCountsOnlyWhenTrue() {
        XCTAssertTrue(USBAccessoryEntitlement.granted(true as CFBoolean))
        XCTAssertFalse(USBAccessoryEntitlement.granted(false as CFBoolean))
        XCTAssertFalse(USBAccessoryEntitlement.granted(nil))
        XCTAssertFalse(USBAccessoryEntitlement.granted("yes" as CFString))
        XCTAssertEqual(USBAccessoryEntitlement.name, "com.apple.developer.accessory-access.usb")
    }

    func testAvailabilityBeforeTheListIsAsked() {
        XCTAssertEqual(USBAccessoryAvailability.initial(macOSMajor: 26, hasEntitlement: true), .unsupportedSystem)
        XCTAssertEqual(USBAccessoryAvailability.initial(macOSMajor: 27, hasEntitlement: false), .missingEntitlement)
        XCTAssertEqual(USBAccessoryAvailability.initial(macOSMajor: 27, hasEntitlement: true), .starting)
        XCTAssertEqual(USBAccessoryAvailability.initial(macOSMajor: 28, hasEntitlement: true), .starting)
    }

    func testMissingEntitlementIsExplainedInPlainWords() {
        XCTAssertEqual(USBAccessoryRules.explanation(.unsupportedSystem),
                       "Physical USB devices aren't supported by Apple's Virtualization framework before macOS 27.")
        let missing = USBAccessoryRules.explanation(.missingEntitlement)
        XCTAssertTrue(missing?.contains("Claim USB Accessory") == true, missing ?? "")
        XCTAssertTrue(missing?.contains("provisioning profile") == true, missing ?? "")
        XCTAssertEqual(USBAccessoryRules.explanation(.failed("Internal error.")), "Låda couldn't list USB devices: Internal error.")
        XCTAssertEqual(USBAccessoryRules.explanation(.starting), "Looking for USB devices…")
        XCTAssertNil(USBAccessoryRules.explanation(.ready))
    }

    // MARK: Attach rules

    func testAttachNeedsARunningVM() {
        XCTAssertNil(VMUSBDeviceRules.attachProblem(vm(), device: keyboard, machines: [vm()]))
        let stopped = vm(state: .stopped)
        XCTAssertEqual(VMUSBDeviceRules.attachProblem(stopped, device: keyboard, machines: [stopped]),
                       "Start “ubuntu-dev” first: USB devices attach while it runs.")
        let paused = vm(state: .paused)
        XCTAssertEqual(VMUSBDeviceRules.attachProblem(paused, device: keyboard, machines: [paused]), "Resume “ubuntu-dev” first.")
        var old = vm()
        old.usbRestartNeeded = true
        XCTAssertEqual(VMUSBDeviceRules.attachProblem(old, device: keyboard, machines: [old]),
                       "“ubuntu-dev” resumed from a state saved without a USB port. Shut it down and start it again to attach USB devices.")
    }

    func testADeviceBelongsToOneVMAtATime() {
        var other = vm("kali")
        other.passthroughDevices = [keyboard]
        let this = vm()
        XCTAssertEqual(VMUSBDeviceRules.attachProblem(this, device: keyboard, machines: [this, other]),
                       "“Magic Keyboard” is attached to “kali”.")
        XCTAssertEqual(VMUSBDeviceRules.owner(of: keyboard.id, in: [this, other])?.name, "kali")
        XCTAssertNil(VMUSBDeviceRules.owner(of: reader.id, in: [this, other]))
        XCTAssertEqual(VMUSBDeviceRules.attachProblem(other, device: keyboard, machines: [this, other]),
                       "“Magic Keyboard” is already attached to “kali”.")
    }

    func testAttachRefusesADeviceThatIsGone() {
        let this = vm()
        XCTAssertEqual(VMUSBDeviceRules.attachProblem(this, device: keyboard, machines: [this], connected: [reader]),
                       "“Magic Keyboard” isn't connected any more.")
        XCTAssertNil(VMUSBDeviceRules.attachProblem(this, device: keyboard, machines: [this], connected: [keyboard]))
    }

    func testDetachNeedsTheDeviceAndARunningVM() {
        var this = vm()
        XCTAssertEqual(VMUSBDeviceRules.detachProblem(this, deviceID: keyboard.id), "That USB device isn't attached to “ubuntu-dev” any more.")
        this.passthroughDevices = [keyboard]
        XCTAssertNil(VMUSBDeviceRules.detachProblem(this, deviceID: keyboard.id))
        this.state = .paused
        XCTAssertEqual(VMUSBDeviceRules.detachProblem(this, deviceID: keyboard.id), "Resume “ubuntu-dev” first.")
    }

    // MARK: Saving, snapshots and quitting

    func testSavedNoteSaysWhatWasUnplugged() {
        XCTAssertNil(VMUSBRules.savedNote(drives: false, devices: false))
        XCTAssertEqual(VMUSBRules.savedNote(drives: true, devices: false), VMUSBRules.ejectedBeforeSaving)
        XCTAssertEqual(VMUSBRules.savedNote(drives: false, devices: true),
                       "USB devices were disconnected before the state was saved; attach them again after it starts.")
        XCTAssertEqual(VMUSBRules.savedNote(drives: true, devices: true),
                       "USB drives were ejected and USB devices disconnected before the state was saved; attach them again after it starts.")
    }

    func testSaveAsksBeforeDisconnectingDevices() {
        var this = vm()
        XCTAssertNil(VMUSBRules.saveConfirmation(this))
        this.passthroughDevices = [keyboard]
        XCTAssertEqual(VMUSBRules.saveConfirmation(this),
                       "Disconnect “Magic Keyboard” from “ubuntu-dev”? The guest loses it until you attach it again: finish what it is doing first.")
        this.usbDrives = [VMUSBDrive(id: UUID(), path: "/a/stick.img", readOnly: false)]
        XCTAssertEqual(VMUSBRules.saveConfirmation(this),
                       "Eject “stick.img” from “ubuntu-dev”? Unwritten data in the guest may be lost: eject it in the guest first. "
                       + "Disconnect “Magic Keyboard” from “ubuntu-dev”? The guest loses it until you attach it again: finish what it is doing first.")
    }

    func testQuitWarningListsDevices() {
        var this = vm()
        XCTAssertNil(VMUSBRules.quitWarning([this]))
        this.passthroughDevices = [keyboard, reader]
        XCTAssertEqual(VMUSBRules.quitWarning([this]),
                       "Saving disconnects USB devices (“Magic Keyboard” and “USB device 0bda:0153” from “ubuntu-dev”); attach them again after it starts.")
    }

    func testSnapshotsRefuseAttachedDevices() {
        var this = vm()
        this.passthroughDevices = [keyboard]
        XCTAssertEqual(VMSnapshotRules.takeProblem(this),
                       "Detach the USB devices from “ubuntu-dev” first: a snapshot can't keep them attached.")
    }

    // MARK: Menu model

    func testMenuExplainsAMissingEntitlementInsteadOfListingDevices() {
        let menu = VMUSBDeviceMenu.make(vm: vm(), machines: [vm()], availability: .missingEntitlement, accessories: [keyboard])
        XCTAssertEqual(menu.rows, [])
        XCTAssertEqual(menu.message, USBAccessoryRules.explanation(.missingEntitlement))
        XCTAssertNil(menu.hint)
    }

    func testMenuWithNoSharedDevicesSaysHowToShareOne() {
        let menu = VMUSBDeviceMenu.make(vm: vm(), machines: [vm()], availability: .ready, accessories: [])
        XCTAssertEqual(menu.rows, [])
        XCTAssertEqual(menu.message, "No USB devices are allowed for Låda yet.")
        XCTAssertEqual(menu.hint, "Allow a device for Låda from the Accessory Access menu in the menu bar.")
    }

    func testMenuOffersAttachDetachAndShowsTheOwner() {
        var this = vm()
        this.passthroughDevices = [reader]
        let mouse = USBAccessory(id: 0x1000_0A03, name: "Mouse", manufacturer: nil, vendorID: 0x046D, productID: 0xC077)
        var other = vm("kali")
        other.passthroughDevices = [mouse]
        let menu = VMUSBDeviceMenu.make(vm: this, machines: [this, other], availability: .ready, accessories: [keyboard, reader, mouse])
        XCTAssertEqual(menu.rows.map(\.action), [.detach, .attach, .inUse(by: "kali")])
        XCTAssertEqual(menu.rows.map(\.id), [reader.id, keyboard.id, mouse.id])
        XCTAssertEqual(menu.rows.map(\.enabled), [true, true, false])
        XCTAssertEqual(menu.rows.map(\.label), ["Detach “USB device 0bda:0153”", "Attach “Magic Keyboard” (05ac:029c)", "“Mouse” (in use by “kali”)"])
        XCTAssertNil(menu.message)
        XCTAssertEqual(menu.hint, USBAccessoryRules.shareHint)
    }

    func testMenuOfAStoppedVMListsDevicesDisabled() {
        let stopped = vm(state: .stopped)
        let menu = VMUSBDeviceMenu.make(vm: stopped, machines: [stopped], availability: .ready, accessories: [keyboard])
        XCTAssertEqual(menu.rows.map(\.enabled), [false])
        XCTAssertEqual(menu.message, "Start “ubuntu-dev” first: USB devices attach while it runs.")
    }

    // MARK: Mock service

    @MainActor
    func testMockAttachesAndDetachesADevice() async throws {
        let service = MockVirtualMachineService.withSampleMachines()
        let id = MockVirtualMachineService.sampleLinuxAddress.id
        try await service.attachUSBDevice(id: id, device: keyboard)
        XCTAssertEqual(service.machine(id)?.passthroughDevices, [keyboard])
        do {
            try await service.attachUSBDevice(id: id, device: keyboard)
            XCTFail("attached twice")
        } catch {}
        try await service.detachUSBDevice(id: id, deviceID: keyboard.id)
        XCTAssertEqual(service.machine(id)?.passthroughDevices, [])
        do {
            try await service.detachUSBDevice(id: id, deviceID: keyboard.id)
            XCTFail("detached a device that isn't attached")
        } catch {}
    }

    @MainActor
    func testMockRefusesADeviceAnotherVMHas() async throws {
        let service = MockVirtualMachineService.withSampleMachines()
        let linux = MockVirtualMachineService.sampleLinuxAddress.id
        let mac = try XCTUnwrap(service.machines.first { $0.kind == .macOS }?.id)
        try await service.attachUSBDevice(id: linux, device: keyboard)
        try await service.start(id: mac)
        do {
            try await service.attachUSBDevice(id: mac, device: keyboard)
            XCTFail("one device went to two VMs")
        } catch {
            XCTAssertEqual((error as? LadaError)?.explanation, "“Magic Keyboard” is attached to “ubuntu-dev”.")
        }
    }

    @MainActor
    func testMockRefusesAStoppedVM() async throws {
        let service = MockVirtualMachineService.withSampleMachines()
        let mac = try XCTUnwrap(service.machines.first { $0.kind == .macOS }?.id)
        do {
            try await service.attachUSBDevice(id: mac, device: keyboard)
            XCTFail("attached to a stopped VM")
        } catch {}
        XCTAssertEqual(service.machine(mac)?.passthroughDevices, [])
    }

    @MainActor
    func testMockSavingDisconnectsDevicesAndSaysSo() async throws {
        let service = MockVirtualMachineService.withSampleMachines()
        let id = MockVirtualMachineService.sampleLinuxAddress.id
        try await service.attachUSBDevice(id: id, device: keyboard)
        try await service.saveAndStop(id: id)
        XCTAssertEqual(service.machine(id)?.passthroughDevices, [])
        XCTAssertEqual(service.machine(id)?.note, VMUSBRules.savedNote(drives: false, devices: true))
        try await service.start(id: id)
        XCTAssertEqual(service.machine(id)?.passthroughDevices, [], "a restored state comes back without devices")
    }

    @MainActor
    func testMockStoppingDropsDevices() async throws {
        let service = MockVirtualMachineService.withSampleMachines()
        let id = MockVirtualMachineService.sampleLinuxAddress.id
        try await service.attachUSBDevice(id: id, device: keyboard)
        try await service.forceStop(id: id)
        XCTAssertEqual(service.machine(id)?.passthroughDevices, [])
    }

    @MainActor
    func testUnpluggedDeviceLeavesTheVMWithANote() async throws {
        let service = MockVirtualMachineService.withSampleMachines()
        let id = MockVirtualMachineService.sampleLinuxAddress.id
        try await service.attachUSBDevice(id: id, device: keyboard)
        service.usbAccessoryDisconnected(keyboard.id)
        XCTAssertEqual(service.machine(id)?.passthroughDevices, [])
        XCTAssertEqual(service.machine(id)?.note, "“Magic Keyboard” was disconnected from the Mac, so “ubuntu-dev” no longer has it.")
        service.usbAccessoryDisconnected(reader.id)
        XCTAssertEqual(service.machine(id)?.note, "“Magic Keyboard” was disconnected from the Mac, so “ubuntu-dev” no longer has it.",
                       "a device no VM has changes nothing")
    }

    // MARK: Mock device source and AppState wiring

    @MainActor
    func testMockSourceReportsConnectsAndDisconnects() {
        let source = MockUSBAccessorySource(availability: .ready)
        var gone: [UInt64] = []
        source.onDisconnect = { gone.append($0) }
        source.start()
        source.start()
        XCTAssertEqual(source.startCount, 2)
        source.connect(keyboard)
        source.connect(keyboard)
        source.connect(reader)
        XCTAssertEqual(source.accessories, [keyboard, reader], "a device is listed once")
        source.disconnect(keyboard.id)
        XCTAssertEqual(source.accessories, [reader])
        XCTAssertEqual(gone, [keyboard.id])
    }

    @MainActor
    func testAppStateDetachesAnUnpluggedDevice() async throws {
        let vms = MockVirtualMachineService.withSampleMachines()
        let source = MockUSBAccessorySource(availability: .ready, accessories: [keyboard])
        let state = AppState(preferences: AppPreferences(), injectedService: MockContainerRuntimeService(),
                             virtualMachineService: vms, usbAccessorySource: source)
        let id = MockVirtualMachineService.sampleLinuxAddress.id
        try await vms.attachUSBDevice(id: id, device: keyboard)
        source.disconnect(keyboard.id)
        XCTAssertEqual(state.virtualMachines.machine(id)?.passthroughDevices, [])
    }

    @MainActor
    func testMockRuntimeUsesAMockSourceWithNoInventedDevices() {
        let state = AppState(preferences: AppPreferences(), injectedService: MockContainerRuntimeService())
        XCTAssertTrue(state.usbAccessories is MockUSBAccessorySource)
        XCTAssertEqual(state.usbAccessories.accessories, [])
    }

    // MARK: Fix round 1

    /// A refresh (scan) of a VM that still runs keeps its attached drives and devices; a stopped
    /// VM has none.
    func testScanKeepsUSBOfARunningVMOnly() {
        let config = VMConfigTests.linux()
        let entry = VMBundleEntry(id: config.id, url: URL(fileURLWithPath: "/tmp/lada-none-\(UUID().uuidString).ladavm"), config: config,
                                  damageReason: nil, hasSavedState: false, needsInstall: false, folderName: "x")
        var old = VMSummary(id: config.id, config: config, bundleURL: entry.url, state: .running)
        old.passthroughDevices = [keyboard]
        old.usbDrives = [VMUSBDrive(id: UUID(), path: "/a/stick.img", readOnly: true)]
        old.usbRestartNeeded = true
        let live = LiveVirtualMachineService.merge(entries: [entry], previous: [old], liveIDs: [config.id]).first
        XCTAssertEqual(live?.passthroughDevices, [keyboard])
        XCTAssertEqual(live?.usbDrives, old.usbDrives)
        XCTAssertEqual(live?.usbRestartNeeded, true)
        let stopped = LiveVirtualMachineService.merge(entries: [entry], previous: [old], liveIDs: []).first
        XCTAssertEqual(stopped?.passthroughDevices, [])
        XCTAssertEqual(stopped?.usbDrives, [])
        XCTAssertEqual(stopped?.usbRestartNeeded, false)
    }

    func testNoUSBPortTalksAboutDevices() {
        var old = vm()
        old.usbRestartNeeded = true
        XCTAssertEqual(VMUSBDeviceRules.restartNeeded("ubuntu-dev"),
                       "“ubuntu-dev” resumed from a state saved without a USB port. Shut it down and start it again to attach USB devices.")
        XCTAssertEqual(VMUSBDeviceRules.availabilityProblem(old), VMUSBDeviceRules.restartNeeded("ubuntu-dev"))
    }

    /// Registration with the system: asked once; asked again after it failed.
    func testRegistrationIsRetriedAfterAFailure() {
        var list = USBAccessoryList(availability: .starting)
        XCTAssertTrue(list.beginRegistration())
        XCTAssertFalse(list.beginRegistration(), "already registering")
        list.finishRegistration(devices: [], error: "Internal error.")
        XCTAssertEqual(list.availability, .failed("Internal error."))
        XCTAssertTrue(list.beginRegistration(), "a failure is retried at the next start")
        XCTAssertEqual(list.availability, .starting)
        list.finishRegistration(devices: [keyboard], error: nil)
        XCTAssertEqual(list.availability, .ready)
        XCTAssertEqual(list.accessories, [keyboard])
        XCTAssertFalse(list.beginRegistration(), "registered: never again")
    }

    func testRegistrationNeverStartsWithoutTheEntitlementOrSystem() {
        var missing = USBAccessoryList(availability: .missingEntitlement)
        XCTAssertFalse(missing.beginRegistration())
        var old = USBAccessoryList(availability: .unsupportedSystem)
        XCTAssertFalse(old.beginRegistration())
    }

    /// The initial list arriving after a device already disconnected doesn't bring it back.
    func testInitialListSkipsDevicesThatLeftMeanwhile() {
        var list = USBAccessoryList(availability: .starting)
        XCTAssertTrue(list.beginRegistration())
        list.connect(reader)
        XCTAssertTrue(list.disconnect(keyboard.id) == false, "not listed yet: nothing to report")
        list.finishRegistration(devices: [keyboard, reader], error: nil)
        XCTAssertEqual(list.accessories, [reader])
        list.connect(keyboard)
        XCTAssertEqual(list.accessories, [reader, keyboard], "a device that comes back is listed again")
        XCTAssertTrue(list.disconnect(reader.id))
        XCTAssertEqual(list.accessories, [keyboard])
    }

    // MARK: Fix round 2

    /// Saving a paused VM that holds USB devices is refused before anything is unplugged.
    func testSavingAPausedVMWithDevicesIsRefused() {
        var this = vm(state: .paused)
        XCTAssertNil(VMUSBRules.saveProblem(this))
        this.passthroughDevices = [keyboard]
        XCTAssertEqual(VMUSBRules.saveProblem(this), "“ubuntu-dev” is paused with USB devices attached, so its state can't be saved.")
        XCTAssertEqual(VMUSBRules.pausedSaveRemedy, "Resume it, then detach the devices or save it; or Force Stop it.")
        this.state = .running
        XCTAssertNil(VMUSBRules.saveProblem(this))
    }

    @MainActor
    func testMockRefusesSavingAPausedVMWithDevices() async throws {
        let service = MockVirtualMachineService.withSampleMachines()
        let id = MockVirtualMachineService.sampleLinuxAddress.id
        try await service.attachUSBDevice(id: id, device: keyboard)
        let drive = try await service.attachUSBDrive(id: id, path: try diskImage(), readOnly: true)
        try await service.pause(id: id)
        do {
            try await service.saveAndStop(id: id)
            XCTFail("saved a paused VM holding a USB device")
        } catch {
            XCTAssertEqual((error as? LadaError)?.explanation, VMUSBRules.saveProblem(try XCTUnwrap(service.machine(id))))
            XCTAssertEqual((error as? LadaError)?.suggestedRemediation, VMUSBRules.pausedSaveRemedy)
        }
        XCTAssertEqual(service.machine(id)?.state, .paused)
        XCTAssertEqual(service.machine(id)?.passthroughDevices, [keyboard], "nothing unplugged")
        XCTAssertEqual(service.machine(id)?.usbDrives, [drive], "nothing ejected")
        try await service.forceStop(id: id)
        XCTAssertEqual(service.machine(id)?.state, .stopped, "Force Stop still works")
    }

    private func diskImage() throws -> String {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("lada-usbdev-\(UUID().uuidString).img")
        try Data(count: 4096).write(to: url)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url.path
    }

    /// A retry after a failed registration lists only what the new answer and later connects say.
    func testRetriedRegistrationDropsStaleDevices() {
        var list = USBAccessoryList(availability: .starting)
        XCTAssertTrue(list.beginRegistration())
        list.connect(keyboard)
        list.finishRegistration(devices: [], error: "Internal error.")
        XCTAssertEqual(list.accessories, [], "a failed registration lists nothing")
        XCTAssertTrue(list.beginRegistration())
        let mouse = USBAccessory(id: 0x1000_0A03, name: "Mouse", manufacturer: nil, vendorID: 0x046D, productID: 0xC077)
        list.connect(mouse)
        list.finishRegistration(devices: [reader], error: nil)
        XCTAssertEqual(list.accessories, [reader, mouse], "the keyboard from the failed attempt is gone")
    }

    func testStillHeldNoteSaysTheVMMayStillHaveTheDevice() {
        XCTAssertEqual(VMUSBDeviceRules.stillHeldNote(device: "Magic Keyboard", vm: "ubuntu-dev", reason: "Device not found"),
                       "“Magic Keyboard” was taken back by the Mac, but “ubuntu-dev” may still hold it: detaching it failed (Device not found.). "
                       + "Shut “ubuntu-dev” down to release it.")
    }

    // MARK: Fix round 3

    /// USB operations on one VM run one at a time, in order; another VM's don't wait.
    @MainActor
    func testGateRunsOneVMsOperationsInOrder() async throws {
        let gate = SerialGate<UUID>()
        let first = UUID()
        let second = UUID()
        let recorder = GateRecorder()
        let a = Task { @MainActor in
            try await gate.run(first) {
                recorder.log.append("a start")
                try await Task.sleep(for: .milliseconds(60))
                recorder.log.append("a end")
            }
        }
        // b starts only once a holds the gate (no fixed sleep: a busy machine can schedule late).
        while !recorder.log.contains("a start") { await Task.yield() }
        let b = Task { @MainActor in
            try await gate.run(first) {
                recorder.log.append("b start")
                recorder.log.append("b end")
            }
        }
        let c = Task { @MainActor in
            try await gate.run(second) { recorder.log.append("c") }
        }
        try await a.value
        try await b.value
        try await c.value
        let log = recorder.log
        XCTAssertEqual(log.filter { $0 != "c" }, ["a start", "a end", "b start", "b end"])
        XCTAssertLessThan(try XCTUnwrap(log.firstIndex(of: "c")), try XCTUnwrap(log.firstIndex(of: "a end")),
                          "another VM's operation doesn't wait")
        XCTAssertFalse(gate.isBusy(first))
    }

    @MainActor
    func testGatePassesOnResultsAndErrorsAndKeepsGoingAfterAFailure() async throws {
        let gate = SerialGate<UUID>()
        let id = UUID()
        do {
            try await gate.run(id) { throw VMErrors.failure("boom") }
            XCTFail("the error was lost")
        } catch {
            XCTAssertEqual((error as? LadaError)?.explanation, "boom")
        }
        let value = try await gate.run(id) { 42 }
        XCTAssertEqual(value, 42)
    }

    /// After every await: write only while the VM is still the same running instance (and, for a
    /// device, it is still listed).
    func testWritesOnlyWhileTheSameInstanceRuns() {
        let started = NSObject()
        XCTAssertTrue(VMUSBGuard.mayWrite(startedWith: started, current: started))
        XCTAssertFalse(VMUSBGuard.mayWrite(startedWith: started, current: nil), "stopped and released")
        XCTAssertFalse(VMUSBGuard.mayWrite(startedWith: started, current: NSObject()), "started again: another instance")
        XCTAssertFalse(VMUSBGuard.mayWrite(startedWith: started, current: started, deviceListed: false), "already forgotten")
    }

    /// A failed save sets the state back only for the same instance, and never `.paused` for a
    /// machine that has stopped.
    @MainActor
    func testFailedSaveRestoresStateOnlyForTheSameLiveInstance() {
        let started = NSObject()
        XCTAssertTrue(LiveVirtualMachineService.mayRestoreState(started: started, current: started, machineState: .running))
        XCTAssertTrue(LiveVirtualMachineService.mayRestoreState(started: started, current: started, machineState: .paused))
        XCTAssertFalse(LiveVirtualMachineService.mayRestoreState(started: started, current: started, machineState: .stopped))
        XCTAssertFalse(LiveVirtualMachineService.mayRestoreState(started: started, current: started, machineState: .error))
        XCTAssertFalse(LiveVirtualMachineService.mayRestoreState(started: started, current: nil, machineState: .running))
    }

    func testQuitWarningLeavesPausedVMsToTheirOwnLine() {
        var paused = vm(state: .paused)
        paused.passthroughDevices = [keyboard]
        XCTAssertNil(VMUSBRules.quitWarning([paused]))
    }

    func testQuitAlertNamesPausedVMsHoldingDevices() {
        var paused = vm(state: .paused)
        let running = vm("kali")
        XCTAssertNil(VMUSBRules.pausedQuitWarning([paused, running], verb: "Quit"))
        paused.passthroughDevices = [keyboard]
        XCTAssertEqual(VMUSBRules.pausedQuitWarning([paused, running], verb: "Quit"),
                       "“ubuntu-dev” is paused with USB devices attached, so Save & Quit can't save it. "
                       + "Cancel, resume it and detach the devices first, or choose Stop & Quit.")
        var other = vm("win", state: .paused)
        other.passthroughDevices = [reader]
        XCTAssertEqual(VMUSBRules.pausedQuitWarning([paused, other], verb: "Restart"),
                       "“ubuntu-dev” and “win” are paused with USB devices attached, so Save & Restart can't save them. "
                       + "Cancel, resume them and detach the devices first, or choose Stop & Restart.")
    }

    func testDriveFailureAfterDevicesSaysWhichDevicesLeft() {
        XCTAssertEqual(VMUSBRules.drivesFailedAfterDevices(devices: ["Magic Keyboard"], vm: "ubuntu-dev", reason: "Busy"),
                       "“Magic Keyboard” was disconnected from “ubuntu-dev”, but its USB drives couldn't be ejected: Busy. "
                       + "Attach the device again if you keep the VM running.")
        XCTAssertEqual(VMUSBRules.drivesFailedAfterDevices(devices: ["A", "B"], vm: "v", reason: "Busy."),
                       "“A” and “B” were disconnected from “v”, but its USB drives couldn't be ejected: Busy. "
                       + "Attach the devices again if you keep the VM running.")
    }

    /// Save State stopped partway through the devices: the error names the ones already gone.
    func testAFailedDetachNamesTheDevicesAlreadyDisconnected() {
        XCTAssertEqual(VMUSBRules.devicesDetachedBeforeFailure(detached: ["Magic Keyboard"], vm: "ubuntu-dev",
                                                               failure: "Couldn't detach “Reader”: Busy."),
                       "Couldn't detach “Reader”: Busy. “Magic Keyboard” was already disconnected from “ubuntu-dev”; "
                       + "attach it again if you keep the VM running.")
        XCTAssertEqual(VMUSBRules.devicesDetachedBeforeFailure(detached: ["A", "B"], vm: "v", failure: "Couldn't detach “C”: Busy"),
                       "Couldn't detach “C”: Busy. “A” and “B” were already disconnected from “v”; "
                       + "attach them again if you keep the VM running.")
    }

    /// A device taken back while its VM is paused is given back when the VM resumes (a paused VM
    /// can't detach), so nothing waits on a detach that can't finish.
    func testADeviceLeavingAPausedVMWaitsForTheResume() {
        let vm = UUID(), other = UUID()
        var pending = VMUSBPendingLeaves()
        XCTAssertTrue(pending.defer(VMUSBDeviceKey(vm: vm, device: 1)))
        XCTAssertFalse(pending.defer(VMUSBDeviceKey(vm: vm, device: 1)), "once")
        pending.defer(VMUSBDeviceKey(vm: vm, device: 2))
        pending.defer(VMUSBDeviceKey(vm: other, device: 3))
        XCTAssertEqual(pending.take(vm: vm).sorted(), [1, 2])
        XCTAssertEqual(pending.take(vm: vm), [], "taken once")
        pending.forget(vm: other)
        XCTAssertEqual(pending.take(vm: other), [], "a VM that stopped forgets them")
        XCTAssertEqual(VMUSBDeviceRules.releasedOnResumeNote(device: "Reader", vm: "ubuntu-dev"),
                       "“Reader” was taken back by the Mac. “ubuntu-dev” is paused, so it gives the device back when it resumes.")
    }

    func testStillHeldRemedySaysHowToGiveItBack() {
        XCTAssertEqual(VMUSBDeviceRules.stillHeldRemedy(vm: "ubuntu-dev"), "Shut “ubuntu-dev” down to give the device back to the Mac.")
    }

    /// A build made with an SDK without AccessoryAccess says so, and never hides a missing entitlement.
    func testBuildWithoutUSBSupport() {
        var list = USBAccessoryList(availability: .starting)
        list.markBuildUnsupported()
        XCTAssertEqual(list.availability, .unsupportedBuild)
        XCTAssertFalse(list.beginRegistration())
        XCTAssertEqual(USBAccessoryRules.explanation(.unsupportedBuild), "This build of Låda has no USB device support.")
        var missing = USBAccessoryList(availability: .missingEntitlement)
        missing.markBuildUnsupported()
        XCTAssertEqual(missing.availability, .missingEntitlement)
    }
}

@MainActor
private final class GateRecorder {
    var log: [String] = []
}
