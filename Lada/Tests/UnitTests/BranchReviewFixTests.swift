import XCTest
@testable import Lada

// MARK: - I1: quitting while a snapshot of a running VM is being taken

@MainActor
private final class StoppingSnapshotMachine: VMSnapshotMachine {
    var isRunning = true
    var isStopped = false
    var canPause = true
    var canResume: Bool { !isStopped }
    var saveError: Error?

    func pause() async throws { isRunning = false }
    func resume() async throws { isRunning = true }

    /// Quit force-stopped the VM while its memory was being saved.
    func saveMachineStateTo(url: URL) async throws {
        isStopped = true
        if let saveError { throw saveError }
        try Data("memory".utf8).write(to: url)
    }
}

@MainActor
final class QuitDuringSnapshotTests: XCTestCase {
    func testQuitWaitsForASnapshotThenSavesAndEjectsDrives() async throws {
        let service = MockVirtualMachineService.withSampleMachines(networks: MockVMNetworkService())
        let vm = try XCTUnwrap(service.machines.first { $0.state == .running })
        let image = FileManager.default.temporaryDirectory.appendingPathComponent("lada-usb-\(UUID().uuidString).img")
        try Data(count: 1024).write(to: image)
        defer { try? FileManager.default.removeItem(at: image) }
        _ = try await service.attachUSBDrive(id: vm.id, path: image.path, readOnly: true)

        service.simulateSnapshotInProgress(id: vm.id)
        Task {
            try? await Task.sleep(for: .milliseconds(300))
            service.finishSnapshotInProgress(id: vm.id)
        }
        let quit = await AppDelegate.saveAll(service)

        XCTAssertTrue(quit)
        let after = try XCTUnwrap(service.machine(vm.id))
        XCTAssertEqual(after.state, .stopped)
        XCTAssertTrue(after.hasSavedState, "the VM was force-stopped instead of saved")
        XCTAssertEqual(after.note, VMUSBRules.ejectedBeforeSaving)
    }

    func testAVMStoppedDuringItsSnapshotIsNotCalledPaused() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lada-vm-stop-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let config = VMConfigTests.linux()
        let bundle = VMBundle(url: VMBundle.url(for: config.id, in: root))
        try bundle.create(config)
        try Data("disk".utf8).write(to: bundle.diskURL)
        let store = VMSnapshotStore(bundle: bundle)

        let machine = StoppingSnapshotMachine()
        let (_, stillPaused) = try await VMLiveSnapshot.take(machine: machine, vmName: "vm", store: store, name: "one", note: "")
        XCTAssertNil(stillPaused)

        let failing = StoppingSnapshotMachine()
        failing.saveError = VMErrors.failure("stopped")
        do {
            _ = try await VMLiveSnapshot.take(machine: failing, vmName: "vm", store: store, name: "two", note: "")
            XCTFail("the save failed")
        } catch {
            XCTAssertFalse(error.localizedDescription.contains("still paused"), error.localizedDescription)
            XCTAssertTrue(error.localizedDescription.contains("stopped"), error.localizedDescription)
        }
    }
}

// MARK: - I2, N2: duplicating

@MainActor
final class DuplicateAfterInterruptedRevertTests: XCTestCase {
    func testAHalfRevertedVMCantBeDuplicated() async throws {
        let mock = MockVirtualMachineService.withSampleMachines(networks: MockVMNetworkService())
        let vm = try XCTUnwrap(mock.machines.first { $0.state == .stopped })
        mock.simulateInterruptedRevert(id: vm.id, snapshotID: UUID())
        let marked = try XCTUnwrap(mock.machine(vm.id))
        XCTAssertEqual(VMDuplicate.blockedReason(for: marked), VMSnapshotRules.interruptedRevertProblem(marked))
        do {
            _ = try await mock.duplicate(id: vm.id, newName: "copy")
            XCTFail("the mock duplicated a half-reverted VM")
        } catch {}

        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lada-vm-dup-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let live = LiveVirtualMachineService(root: root, networks: MockVMNetworkService())
        let config = VMConfigTests.linux()
        try await live.create(config)
        let store = VMSnapshotStore(bundle: VMBundle(url: VMBundle.url(for: config.id, in: root)))
        try FileManager.default.createDirectory(at: store.interruptedRevertURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try UUID().uuidString.write(to: store.interruptedRevertURL, atomically: true, encoding: .utf8)
        live.refresh()
        do {
            _ = try await live.duplicate(id: config.id, newName: "copy")
            XCTFail("a half-reverted VM was duplicated")
        } catch {
            XCTAssertEqual((error as? LadaError)?.explanation,
                           live.machine(config.id).flatMap(VMSnapshotRules.interruptedRevertProblem))
        }
        XCTAssertEqual(live.machines.count, 1)
    }

    func testSuggestedNamesIgnoreCaseLikeTheNameCheck() {
        XCTAssertEqual(VMDuplicate.suggestedName(for: "web", existingNames: ["web", "WEB copy"]), "web copy 2")
    }
}

// MARK: - I3: comments in config.toml

final class ContainerDNSCommentTests: XCTestCase {
    func testQuotedTextInACommentIsNotAValue() {
        let toml = "[container.dns]\nnameservers = [\"1.1.1.1\"]  # was [\"8.8.8.8\"]\noptions = ['rotate'] # 'ndots:5' later\n"
        XCTAssertEqual(ContainerConfigFile.containerDNSDefaults(in: toml),
                       ContainerDNSDefaults(nameservers: ["1.1.1.1"], options: ["rotate"]))
        XCTAssertEqual(ContainerConfigFile.setContainerDNSDefaults(
            ContainerDNSDefaults(nameservers: ["1.1.1.1"], options: ["rotate"]), in: toml), toml)
    }

    func testABracketInACommentDoesNotHideAMultiLineList() {
        let toml = "[container.dns]\nnameservers = [ # see [docs]\n  \"1.1.1.1\",\n]\n"
        XCTAssertNotNil(ContainerConfigFile.unsupportedContainerDNSLayout(in: toml))
    }
}

// MARK: - I4: month files follow write order

final class ActivityMonthOrderTests: XCTestCase {
    func testAnEntryStampedInAnOlderMonthGoesIntoTheNewestFile() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("lada-activity-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = ActivityAuditLog(storage: FileActivityLogStorage(folder: folder), user: "a", version: "1", home: "/Users/a")
        let second = ActivityAuditLog(storage: FileActivityLogStorage(folder: folder), user: "b", version: "1", home: "/Users/b")
        first.append(ActivityEvent(timestamp: Date(timeIntervalSince1970: 1_798_761_601), category: "Images",
                                   title: "new year", detail: ""))   // 2027-01-01T00:00:01Z
        await first.flush()
        second.append(ActivityEvent(timestamp: Date(timeIntervalSince1970: 1_798_761_599), category: "Images",
                                    title: "queued before midnight", detail: ""))   // 2026-12-31T23:59:59Z
        await second.flush()

        let result = await second.verify()
        XCTAssertEqual(result, .intact(entries: 2))
        XCTAssertEqual(try FileActivityLogStorage(folder: folder).months(), ["2027-01"])
    }
}

// MARK: - I5: another Låda instance in the middle of a revert

final class RevertStagingLockTests: XCTestCase {
    private var root: URL!
    private var bundle: VMBundle!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("lada-vm-lock-\(UUID().uuidString)")
        let config = VMConfigTests.linux()
        bundle = VMBundle(url: VMBundle.url(for: config.id, in: root))
        try bundle.create(config)
        try FileManager.default.createDirectory(at: bundle.snapshotsFolderURL, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func staging(age: TimeInterval) throws -> URL {
        let url = bundle.snapshotsFolderURL.appendingPathComponent(".revert-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let date = Date().addingTimeInterval(-age)
        try FileManager.default.setAttributes([.creationDate: date, .modificationDate: date], ofItemAtPath: url.path)
        return url
    }

    func testAScanLeavesTheStagingFolderOfARevertInProgress() throws {
        let reverting = VMSnapshotStore(bundle: bundle)
        let scanning = VMSnapshotStore(bundle: bundle)   // the other Låda instance
        let old = try staging(age: 7200)
        try reverting.withRevertLock {
            scanning.removeStaleStagingFolders()
            XCTAssertTrue(FileManager.default.fileExists(atPath: old.path), "deleted while a revert held the bundle")
        }
        scanning.removeStaleStagingFolders()
        XCTAssertFalse(FileManager.default.fileExists(atPath: old.path))
    }

    func testAScanLeavesRecentStagingFolders() throws {
        let fresh = try staging(age: 60)
        VMSnapshotStore(bundle: bundle).removeStaleStagingFolders()
        XCTAssertTrue(FileManager.default.fileExists(atPath: fresh.path))
    }

    func testASecondRevertOfTheSameBundleIsRefused() throws {
        let first = VMSnapshotStore(bundle: bundle)
        let second = VMSnapshotStore(bundle: bundle)
        try first.withRevertLock {
            XCTAssertThrowsError(try second.withRevertLock {})
        }
        XCTAssertNoThrow(try second.withRevertLock {})
    }
}

// MARK: - N1: snapshot cycles

final class SnapshotCycleRepairTests: XCTestCase {
    func testTheEdgeClosingTheCycleIsCutNotTheNodeLeadingIntoIt() {
        let a = UUID(), b = UUID(), x = UUID()
        let date = Date(timeIntervalSince1970: 0)
        let tree = VMSnapshotTree(snapshots: [
            VMSnapshot(id: x, parentID: a, name: "x", note: "", createdAt: date, hasState: false),
            VMSnapshot(id: a, parentID: b, name: "a", note: "", createdAt: date, hasState: false),
            VMSnapshot(id: b, parentID: a, name: "b", note: "", createdAt: date, hasState: false)
        ], currentParentID: x)
        let clean = tree.sanitized()
        XCTAssertEqual(clean.snapshot(x)?.parentID, a, "x isn't part of the cycle")
        for node in clean.snapshots {
            var next = node.parentID
            var steps = 0
            while let current = next, steps <= clean.snapshots.count {
                next = clean.snapshot(current)?.parentID
                steps += 1
            }
            XCTAssertNil(next, "a cycle is left above \(node.name)")
        }
        XCTAssertEqual(clean.roots.count, 1)
    }
}

// MARK: - N3: Load More after new entries

@MainActor
final class ActivityLoadMoreTests: XCTestCase {
    func testLoadMoreAfterNewEntriesShowsNoEntryTwice() async {
        let state = AppState(preferences: AppPreferences(), injectedService: MockContainerRuntimeService())
        for index in 0..<5 { state.recordActivity(category: "Images", title: "Pull \(index)", detail: "") }
        let model = ActivityLogModel(log: state.activityLog, pageSize: 2)
        await model.reload()
        state.recordActivity(category: "Images", title: "Pull 5", detail: "")
        await model.loadMore()
        await model.loadMore()
        await model.loadMore()
        XCTAssertEqual(model.entries.count, Set(model.entries.map(\.id)).count, model.entries.map(\.title).joined(separator: ", "))
        XCTAssertEqual(Set(model.entries.map(\.title)), Set((0..<5).map { "Pull \($0)" }))
    }
}

// MARK: - N5: a clone joins its source's folder

@MainActor
final class CloneIntoFolderTests: XCTestCase {
    func testACloneFromASnapshotJoinsTheSourceVMsFolder() async throws {
        let state = AppState(preferences: AppPreferences(), injectedService: MockContainerRuntimeService())
        let vms = state.virtualMachines
        let vm = try XCTUnwrap(vms.machines.first { $0.kind == .linux })
        if vm.state.isActive { try await vms.forceStop(id: vm.id) }
        let snapshot = try await vms.takeSnapshot(id: vm.id, name: "base", note: "")
        let lab = try XCTUnwrap(state.vmFolders.addFolder(named: "Lab"))
        state.vmFolders.move(vm.id, to: lab.id)
        let result = try await state.cloneSnapshot(id: vm.id, snapshotID: snapshot.id, newName: "clone", allowFullCopy: false)
        XCTAssertEqual(state.vmFolders.layout.folders[0].vmIDs, [vm.id, result.id])
    }
}
