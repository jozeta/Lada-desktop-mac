import XCTest
@testable import Lada

// MARK: - The tree

final class VMSnapshotTreeTests: XCTestCase {
    private func snap(_ name: String, parent: UUID? = nil, state: Bool = false) -> VMSnapshot {
        VMSnapshot(id: UUID(), parentID: parent, name: name, note: "", createdAt: Date(timeIntervalSince1970: 1_000), hasState: state)
    }

    func testAddingHangsTheSnapshotUnderTheCurrentStateAndMovesTheMarker() {
        var tree = VMSnapshotTree()
        let a = tree.adding(name: "A", note: "", date: Date(), hasState: false, id: UUID())
        XCTAssertNil(a.parentID, "the first snapshot hangs under the base")
        XCTAssertEqual(tree.currentParentID, a.id)
        let b = tree.adding(name: "B", note: "n", date: Date(), hasState: true, id: UUID())
        XCTAssertEqual(b.parentID, a.id)
        XCTAssertEqual(tree.currentParentID, b.id)
        tree.currentParentID = a.id
        let c = tree.adding(name: "C", note: "", date: Date(), hasState: false, id: UUID())
        XCTAssertEqual(c.parentID, a.id, "after a revert to A, the next snapshot forks from A")
        XCTAssertEqual(Set(tree.children(of: a.id).map(\.id)), [b.id, c.id])
        XCTAssertEqual(tree.roots.map(\.id), [a.id])
    }

    func testRemovingReparentsChildrenToTheRemovedSnapshotsParent() {
        var tree = VMSnapshotTree()
        let a = tree.adding(name: "A", note: "", date: Date(), hasState: false, id: UUID())
        let b = tree.adding(name: "B", note: "", date: Date(), hasState: false, id: UUID())
        let c = tree.adding(name: "C", note: "", date: Date(), hasState: false, id: UUID())
        tree.currentParentID = b.id
        let d = tree.adding(name: "D", note: "", date: Date(), hasState: false, id: UUID())

        tree.remove(b.id)
        XCTAssertNil(tree.snapshot(b.id))
        XCTAssertEqual(tree.snapshot(c.id)?.parentID, a.id)
        XCTAssertEqual(tree.snapshot(d.id)?.parentID, a.id)
        XCTAssertEqual(tree.currentParentID, d.id, "the marker stays where it was")

        tree.remove(d.id)
        XCTAssertEqual(tree.currentParentID, a.id, "the current state moves up to the deleted snapshot's parent")
        tree.remove(a.id)
        XCTAssertNil(tree.snapshot(c.id)?.parentID, "children of a root become roots")
        XCTAssertNil(tree.currentParentID, "the current state now descends from the base")
    }

    func testSanitizedDropsDanglingReferencesAndCycles() {
        let a = snap("A")
        var b = snap("B", parent: a.id)
        let c = snap("C", parent: UUID())   // parent missing
        var tree = VMSnapshotTree(snapshots: [a, b, c], currentParentID: UUID())
        // A cycle A → B → A.
        b.parentID = a.id
        var cyclicA = a
        cyclicA.parentID = b.id
        tree.snapshots = [cyclicA, b, c, c]
        let clean = tree.sanitized()
        XCTAssertEqual(clean.snapshots.count, 3, "duplicate ids are dropped")
        XCTAssertNil(clean.snapshot(c.id)?.parentID)
        XCTAssertNil(clean.currentParentID)
        XCTAssertTrue(clean.snapshots.contains { $0.parentID == nil && ($0.id == a.id || $0.id == b.id) }, "the cycle is cut")
        for s in clean.snapshots { XCTAssertFalse(clean.ancestors(of: s.id).contains(s.id)) }
    }

    func testLayoutPlacesBaseSnapshotsAndTheCurrentStateLeftToRight() {
        var tree = VMSnapshotTree()
        let a = tree.adding(name: "A", note: "", date: Date(timeIntervalSince1970: 1), hasState: false, id: UUID())
        let b = tree.adding(name: "B", note: "", date: Date(timeIntervalSince1970: 2), hasState: false, id: UUID())
        tree.currentParentID = a.id
        let c = tree.adding(name: "C", note: "", date: Date(timeIntervalSince1970: 3), hasState: false, id: UUID())
        let nodes = tree.layout()
        func node(_ kind: VMSnapshotTree.LayoutNode.Kind) -> VMSnapshotTree.LayoutNode? { nodes.first { $0.kind == kind } }
        XCTAssertEqual(node(.base)?.column, 0)
        XCTAssertEqual(node(.snapshot(a.id))?.column, 1)
        XCTAssertEqual(node(.snapshot(b.id))?.column, 2)
        XCTAssertEqual(node(.snapshot(c.id))?.column, 2)
        XCTAssertEqual(node(.current)?.column, 3, "“You are here” hangs under C")
        XCTAssertEqual(node(.current)?.parent, .snapshot(c.id))
        XCTAssertEqual(node(.snapshot(b.id))?.row, 0)
        XCTAssertEqual(node(.snapshot(c.id))?.row, 1)
        XCTAssertEqual(Set(nodes.map(\.row)).count, 2, "two leaves, two rows")
        XCTAssertEqual(VMSnapshotTree().layout().map(\.kind), [.base, .current])
    }

    func testDecodesWhatItEncodes() throws {
        var tree = VMSnapshotTree()
        _ = tree.adding(name: "A", note: "before upgrade", date: Date(timeIntervalSince1970: 1_700_000_000), hasState: true, id: UUID())
        let data = try VMSnapshotStore.encoder.encode(tree)
        XCTAssertEqual(try VMSnapshotStore.decoder.decode(VMSnapshotTree.self, from: data), tree)
    }

    func testNameRules() {
        XCTAssertNil(VMSnapshotRules.nameProblem("Before update"))
        XCTAssertNotNil(VMSnapshotRules.nameProblem("   "))
        XCTAssertNotNil(VMSnapshotRules.nameProblem(String(repeating: "x", count: 81)))
        XCTAssertNotNil(VMSnapshotRules.nameProblem("two\nlines"))
        XCTAssertNotNil(VMSnapshotRules.noteProblem(String(repeating: "x", count: 2001)))
    }
}

// MARK: - When each action is allowed

final class VMSnapshotRulesTests: XCTestCase {
    private func vm(_ state: VMState, saved: Bool = false, kind: VMKind = .linux, needsInstall: Bool = false) -> VMSummary {
        let config = kind == .linux ? VMConfigTests.linux() : VMConfigTests.macOS()
        return VMSummary(id: config.id, config: config, bundleURL: URL(fileURLWithPath: "/tmp/x.ladavm"), state: state,
                         hasSavedState: saved, needsInstall: needsInstall)
    }

    func testTakeIsAllowedStoppedRunningOrPausedOnly() {
        XCTAssertNil(VMSnapshotRules.takeProblem(vm(.stopped)))
        XCTAssertNil(VMSnapshotRules.takeProblem(vm(.stopped, saved: true)))
        XCTAssertNil(VMSnapshotRules.takeProblem(vm(.running)))
        XCTAssertNil(VMSnapshotRules.takeProblem(vm(.paused)))
        for state in [VMState.starting, .saving, .stopping, .installing, .downloading, .waitingForImage("x")] {
            XCTAssertNotNil(VMSnapshotRules.takeProblem(vm(state)), "\(state)")
        }
        XCTAssertEqual(VMSnapshotRules.takeProblem(vm(.stopped, kind: .macOS, needsInstall: true)),
                       "macOS isn't installed in “sequoia” yet, so there is nothing to snapshot.")
        var damaged = vm(.stopped)
        damaged.damageReason = "Its disk image (Disk.img) is missing."
        XCTAssertNotNil(VMSnapshotRules.takeProblem(damaged))
        var broken = vm(.stopped)
        broken.snapshotsDamageReason = "x"
        XCTAssertNotNil(VMSnapshotRules.takeProblem(broken))
    }

    func testRevertNeedsAStoppedVM() {
        XCTAssertNil(VMSnapshotRules.revertProblem(vm(.stopped)))
        XCTAssertNil(VMSnapshotRules.revertProblem(vm(.stopped, saved: true)))
        XCTAssertEqual(VMSnapshotRules.revertProblem(vm(.running)), "Shut down or save “ubuntu-dev” before reverting it to a snapshot.")
        XCTAssertNotNil(VMSnapshotRules.revertProblem(vm(.paused)))
    }

    func testWhatARevertWouldLoseIsSpelledOut() {
        XCTAssertEqual(VMSnapshotRules.revertLoses(vm(.stopped)),
                       "Changes to “ubuntu-dev” since its base are lost unless you take a snapshot of the current state first.")
        XCTAssertEqual(VMSnapshotRules.revertLoses(vm(.stopped, saved: true)),
                       "Changes to “ubuntu-dev” since its base, and its saved state, are lost unless you take a snapshot of the current state first.")
        var tree = VMSnapshotTree()
        let parent = tree.adding(name: "Clean", note: "", date: Date(), hasState: false, id: UUID())
        var withParent = vm(.stopped)
        withParent.snapshots = tree
        XCTAssertEqual(VMSnapshotRules.revertLoses(withParent),
                       "Changes to “ubuntu-dev” since “Clean” are lost unless you take a snapshot of the current state first.")
        withParent.interruptedRevertID = parent.id
        XCTAssertTrue(VMSnapshotRules.revertLoses(withParent).contains("can't be kept as a snapshot"))
    }
}

// MARK: - Files on disk (APFS clones in the temporary folder)

final class VMSnapshotStoreTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("lada-vm-snap-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    /// A bundle with a small disk, NVRAM, identity and MAC files, as a stopped Linux VM has.
    private func makeBundle(_ config: VMConfig = VMConfigTests.linux(), disk: String = "disk-v1") throws -> (VMBundle, VMConfig) {
        let bundle = VMBundle(url: VMBundle.url(for: config.id, in: root))
        try bundle.create(config)
        try Data(disk.utf8).write(to: bundle.diskURL)
        try Data("nvram-v1".utf8).write(to: bundle.efiVariableStoreURL)
        try Data("machine-id".utf8).write(to: bundle.machineIdentifierURL)
        try "02:11:22:33:44:55".write(to: bundle.macAddressURL, atomically: true, encoding: .utf8)
        return (bundle, config)
    }

    private func text(_ url: URL) -> String? { (try? Data(contentsOf: url)).map { String(decoding: $0, as: UTF8.self) } }

    func testCaptureClonesTheFilesAndRecordsTheTree() throws {
        let (bundle, _) = try makeBundle()
        let store = VMSnapshotStore(bundle: bundle)
        let snapshot = try store.capture(name: "Clean install", note: "fresh", date: Date())
        let folder = store.folder(for: snapshot.id)
        XCTAssertEqual(text(folder.appendingPathComponent("Disk.img")), "disk-v1")
        XCTAssertEqual(text(folder.appendingPathComponent("NVRAM")), "nvram-v1")
        XCTAssertNotNil(text(folder.appendingPathComponent("config.json")))
        XCTAssertFalse(snapshot.hasState)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("SaveFile.vzvmsave").path))
        let tree = try store.readTree()
        XCTAssertEqual(tree.snapshots, [snapshot])
        XCTAssertEqual(tree.currentParentID, snapshot.id)
        XCTAssertEqual(bundle.snapshotsIndexURL.deletingLastPathComponent().lastPathComponent, "Snapshots")

        // Writing the VM's disk afterwards leaves the snapshot alone (copy-on-write).
        try Data("disk-v2".utf8).write(to: bundle.diskURL)
        XCTAssertEqual(text(folder.appendingPathComponent("Disk.img")), "disk-v1")
    }

    func testCaptureOfASavedVMKeepsItsState() throws {
        let (bundle, _) = try makeBundle()
        try Data("state".utf8).write(to: bundle.saveFileURL)
        let snapshot = try VMSnapshotStore(bundle: bundle).capture(name: "Saved", note: "", date: Date())
        XCTAssertTrue(snapshot.hasState)
        XCTAssertTrue(FileManager.default.fileExists(atPath: bundle.saveFileURL.path), "the VM keeps its own saved state")
    }

    func testCaptureWithAStateAlreadyInTheFolder() throws {
        let (bundle, _) = try makeBundle()
        let store = VMSnapshotStore(bundle: bundle)
        let id = UUID()
        let folder = try store.prepareFolder(for: id)
        try Data("live-state".utf8).write(to: folder.appendingPathComponent("SaveFile.vzvmsave"))
        let snapshot = try store.capture(name: "Running", note: "", date: Date(), id: id)
        XCTAssertTrue(snapshot.hasState)
        XCTAssertEqual(text(folder.appendingPathComponent("SaveFile.vzvmsave")), "live-state")
    }

    func testFailedCaptureLeavesNothingBehind() throws {
        let (bundle, _) = try makeBundle()
        var store = VMSnapshotStore(bundle: bundle)
        store.cloner = .refusing(errno: ENOTSUP)
        XCTAssertThrowsError(try store.capture(name: "x", note: "", date: Date())) { error in
            XCTAssertTrue(VMErrors.isCloneUnsupported(error))
            XCTAssertTrue((error as? LadaError)?.explanation.contains("APFS") == true)
        }
        XCTAssertEqual(try store.readTree().snapshots, [])
        let leftovers = (try? FileManager.default.contentsOfDirectory(atPath: bundle.snapshotsFolderURL.path)) ?? []
        XCTAssertTrue(leftovers.filter { $0 != "snapshots.json" }.isEmpty, "\(leftovers)")
    }

    func testRevertSwapsTheFilesBackAndKeepsTheName() throws {
        var (bundle, config) = try makeBundle()
        let store = VMSnapshotStore(bundle: bundle)
        let first = try store.capture(name: "v1", note: "", date: Date())
        // Change everything after the snapshot: disk, NVRAM, settings, and save a state.
        try Data("disk-v2".utf8).write(to: bundle.diskURL)
        try Data("nvram-v2".utf8).write(to: bundle.efiVariableStoreURL)
        config.name = "renamed"
        config.cpus = 2
        config.startAtLaunch = true
        try bundle.writeConfig(config)
        try Data("state-v2".utf8).write(to: bundle.saveFileURL)

        let reverted = try store.revert(to: first.id)
        XCTAssertEqual(reverted.id, first.id)
        XCTAssertEqual(text(bundle.diskURL), "disk-v1")
        XCTAssertEqual(text(bundle.efiVariableStoreURL), "nvram-v1")
        XCTAssertFalse(FileManager.default.fileExists(atPath: bundle.saveFileURL.path), "the snapshot had no state")
        let after = try bundle.readConfig()
        XCTAssertEqual(after.cpus, 4, "the hardware comes back with the snapshot")
        XCTAssertEqual(after.name, "renamed", "the name stays")
        XCTAssertTrue(after.startAtLaunch, "Start at launch stays")
        XCTAssertEqual(try store.readTree().currentParentID, first.id)
        XCTAssertEqual(text(store.folder(for: first.id).appendingPathComponent("Disk.img")), "disk-v1", "the snapshot itself is untouched")
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: bundle.snapshotsFolderURL.path)
        XCTAssertFalse(leftovers.contains { $0.hasPrefix(".revert") }, "\(leftovers)")
        // The VM is still a valid bundle.
        XCTAssertNil(VMBundleScanner.scan(root: root).first?.damageReason)
    }

    func testRevertToAStateSnapshotRestoresTheSavedState() throws {
        let (bundle, _) = try makeBundle()
        try Data("state-v1".utf8).write(to: bundle.saveFileURL)
        let store = VMSnapshotStore(bundle: bundle)
        let snapshot = try store.capture(name: "running", note: "", date: Date())
        try FileManager.default.removeItem(at: bundle.saveFileURL)
        _ = try store.revert(to: snapshot.id)
        XCTAssertEqual(text(bundle.saveFileURL), "state-v1")
        XCTAssertTrue(VMBundleScanner.scan(root: root).first?.hasSavedState == true)
    }

    func testFailedRevertChangesNothing() throws {
        let (bundle, _) = try makeBundle()
        var store = VMSnapshotStore(bundle: bundle)
        let snapshot = try store.capture(name: "v1", note: "", date: Date())
        try Data("disk-v2".utf8).write(to: bundle.diskURL)
        try Data("state".utf8).write(to: bundle.saveFileURL)
        store.cloner = .refusing(errno: EXDEV)
        XCTAssertThrowsError(try store.revert(to: snapshot.id))
        XCTAssertEqual(text(bundle.diskURL), "disk-v2")
        XCTAssertEqual(text(bundle.saveFileURL), "state", "the current saved state is kept")
        XCTAssertThrowsError(try store.revert(to: UUID()), "an unknown snapshot")
    }

    func testDeleteRemovesTheFilesAndReparents() throws {
        let (bundle, _) = try makeBundle()
        let store = VMSnapshotStore(bundle: bundle)
        let a = try store.capture(name: "A", note: "", date: Date())
        let b = try store.capture(name: "B", note: "", date: Date())
        let c = try store.capture(name: "C", note: "", date: Date())
        try store.delete(b.id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.folder(for: b.id).path))
        let tree = try store.readTree()
        XCTAssertEqual(tree.snapshot(c.id)?.parentID, a.id)
        XCTAssertEqual(tree.currentParentID, c.id)
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.folder(for: c.id).appendingPathComponent("Disk.img").path))
        XCTAssertThrowsError(try store.delete(b.id), "already gone")
    }

    func testRenameAndNote() throws {
        let (bundle, _) = try makeBundle()
        let store = VMSnapshotStore(bundle: bundle)
        let a = try store.capture(name: "A", note: "", date: Date())
        try store.update(a.id, name: "  Before kernel  ", note: "works")
        XCTAssertEqual(try store.readTree().snapshot(a.id)?.name, "Before kernel")
        XCTAssertEqual(try store.readTree().snapshot(a.id)?.note, "works")
        XCTAssertThrowsError(try store.update(a.id, name: "", note: ""))
    }

    func testADamagedIndexIsReportedNotOverwritten() throws {
        let (bundle, _) = try makeBundle()
        try FileManager.default.createDirectory(at: bundle.snapshotsFolderURL, withIntermediateDirectories: true)
        try Data("{not json".utf8).write(to: bundle.snapshotsIndexURL)
        let store = VMSnapshotStore(bundle: bundle)
        XCTAssertThrowsError(try store.readTree())
        XCTAssertThrowsError(try store.capture(name: "x", note: "", date: Date()))
        XCTAssertEqual(text(bundle.snapshotsIndexURL), "{not json")
        let entry = try XCTUnwrap(VMBundleScanner.scan(root: root).first)
        XCTAssertNotNil(entry.snapshotsDamageReason)
        XCTAssertNil(entry.damageReason, "the VM itself still works")
    }

    func testScanReadsTheTree() throws {
        let (bundle, _) = try makeBundle()
        let snapshot = try VMSnapshotStore(bundle: bundle).capture(name: "A", note: "", date: Date())
        let entry = try XCTUnwrap(VMBundleScanner.scan(root: root).first)
        XCTAssertEqual(entry.snapshots.snapshots.map(\.id), [snapshot.id])
        XCTAssertEqual(VMSummary(entry: entry).snapshots.snapshots.map(\.id), [snapshot.id])
    }

    // MARK: Clone to a new VM

    /// A snapshot taken during a Quick Install: its clone has no seed, and a revert after the
    /// installation finished (seed deleted) boots without one.
    func testQuickInstallSeedNeverOutlivesItsVolume() throws {
        var (bundle, config) = try makeBundle()
        config.quickInstallSeed = true
        try bundle.writeConfig(config)
        try Data("seed".utf8).write(to: bundle.quickInstallSeedURL)
        let store = VMSnapshotStore(bundle: bundle)
        let snapshot = try store.capture(name: "installing", note: "", date: Date())
        let result = try store.cloneToNewVM(snapshot.id, name: "clone", root: root, newMacMachineIdentifier: { Data("id".utf8) })
        let clone = VMBundle(url: VMBundle.url(for: result.id, in: root))
        XCTAssertFalse(try clone.readConfig().quickInstallSeed)
        XCTAssertFalse(FileManager.default.fileExists(atPath: clone.quickInstallSeedURL.path))

        _ = try store.revert(to: snapshot.id)
        XCTAssertTrue(try bundle.readConfig().quickInstallSeed, "the seed is still there: the installation goes on")
        try FileManager.default.removeItem(at: bundle.quickInstallSeedURL)
        _ = try store.revert(to: snapshot.id)
        XCTAssertFalse(try bundle.readConfig().quickInstallSeed)
    }

    func testCloneMakesAValidBundleWithItsOwnIdentityAndNoState() throws {
        let (bundle, config) = try makeBundle()
        try Data("state".utf8).write(to: bundle.saveFileURL)
        let store = VMSnapshotStore(bundle: bundle)
        let snapshot = try store.capture(name: "A", note: "", date: Date())
        XCTAssertTrue(snapshot.hasState)
        try Data("disk-v2".utf8).write(to: bundle.diskURL)

        let result = try store.cloneToNewVM(snapshot.id, name: "clone", root: root, newMacMachineIdentifier: { Data("new-mac-id".utf8) })
        XCTAssertFalse(result.usedFullCopy)
        XCTAssertNotEqual(result.id, config.id)
        let clone = VMBundle(url: VMBundle.url(for: result.id, in: root))
        XCTAssertEqual(text(clone.diskURL), "disk-v1", "the clone starts from the snapshot, not the current disk")
        XCTAssertEqual(text(clone.efiVariableStoreURL), "nvram-v1")
        for url in [clone.saveFileURL, clone.macAddressURL, clone.machineIdentifierURL, clone.snapshotsFolderURL] {
            XCTAssertFalse(FileManager.default.fileExists(atPath: url.path), url.lastPathComponent)
        }
        let cloneConfig = try clone.readConfig()
        XCTAssertEqual(cloneConfig.id, result.id)
        XCTAssertEqual(cloneConfig.name, "clone")
        XCTAssertNil(cloneConfig.macAddress)
        XCTAssertFalse(cloneConfig.startAtLaunch)
        XCTAssertEqual(cloneConfig.diskAllocation, .sparse)
        let entry = try XCTUnwrap(VMBundleScanner.scan(root: root).first { $0.id == result.id })
        XCTAssertNil(entry.damageReason)
        XCTAssertFalse(entry.hasSavedState, "a clone never shares a saved state")
        XCTAssertTrue(entry.snapshots.snapshots.isEmpty)
        // The source keeps everything.
        XCTAssertEqual(text(bundle.saveFileURL), "state")
    }

    func testMacOSCloneGetsANewMachineIdentifier() throws {
        let config = VMConfigTests.macOS()
        let (bundle, _) = try makeBundle(config)
        try Data("aux".utf8).write(to: bundle.auxiliaryStorageURL)
        try Data("model".utf8).write(to: bundle.hardwareModelURL)
        let store = VMSnapshotStore(bundle: bundle)
        let snapshot = try store.capture(name: "A", note: "", date: Date())
        let result = try store.cloneToNewVM(snapshot.id, name: "mac clone", root: root, newMacMachineIdentifier: { Data("new-mac-id".utf8) })
        let clone = VMBundle(url: VMBundle.url(for: result.id, in: root))
        XCTAssertEqual(text(clone.machineIdentifierURL), "new-mac-id")
        XCTAssertEqual(text(clone.auxiliaryStorageURL), "aux")
        XCTAssertEqual(text(clone.hardwareModelURL), "model")
        XCTAssertEqual(VMBundleScanner.scan(root: root).first { $0.id == result.id }?.needsInstall, false)
    }

    func testCloneOnAVolumeWithoutClonesIsRefusedUnlessAFullCopyIsChosen() throws {
        let (bundle, _) = try makeBundle()
        var store = VMSnapshotStore(bundle: bundle)
        let snapshot = try store.capture(name: "A", note: "", date: Date())
        store.cloner = .refusing(errno: ENOTSUP)
        XCTAssertThrowsError(try store.cloneToNewVM(snapshot.id, name: "c", root: root, newMacMachineIdentifier: { Data() })) { error in
            XCTAssertTrue(VMErrors.isCloneUnsupported(error))
            XCTAssertTrue((error as? LadaError)?.suggestedRemediation.contains("full copy") == true)
        }
        XCTAssertEqual(VMBundleScanner.scan(root: root).count, 1, "no half-made bundle is left")

        let result = try store.cloneToNewVM(snapshot.id, name: "c", root: root, allowFullCopy: true, newMacMachineIdentifier: { Data() })
        XCTAssertTrue(result.usedFullCopy)
        XCTAssertEqual(text(VMBundle(url: VMBundle.url(for: result.id, in: root)).diskURL), "disk-v1")
    }

    func testCloneOfAnUnknownSnapshotFails() throws {
        let (bundle, _) = try makeBundle()
        XCTAssertThrowsError(try VMSnapshotStore(bundle: bundle).cloneToNewVM(UUID(), name: "c", root: root, newMacMachineIdentifier: { Data() }))
    }

    // MARK: Sizes

    func testSizesAreMeasuredFromAllocatedBlocks() throws {
        let (bundle, _) = try makeBundle()
        try Data(repeating: 7, count: 1_048_576).write(to: bundle.diskURL)
        let store = VMSnapshotStore(bundle: bundle)
        let snapshot = try store.capture(name: "A", note: "", date: Date())
        let size = try XCTUnwrap(VMStorageMeasure.measure(store.folder(for: snapshot.id)))
        XCTAssertGreaterThanOrEqual(size.allocatedBytes, 1_048_576)
        // The clone shares the disk's blocks, so almost none of them are its own.
        // APFS reports each file's private size; the temporary folder is on APFS.
        let own = try XCTUnwrap(size.privateBytes)
        XCTAssertLessThan(own, 1_048_576, "a fresh clone's disk blocks are shared")
        let original = try XCTUnwrap(VMStorageMeasure.measure(bundle.diskURL))
        XCTAssertGreaterThanOrEqual(original.allocatedBytes, 1_048_576)
        XCTAssertNil(VMStorageMeasure.measure(root.appendingPathComponent("missing")))
    }
}

// MARK: - The services

@MainActor
final class VMSnapshotServiceTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("lada-vm-snapsvc-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func liveWithVM() async throws -> (LiveVirtualMachineService, VMConfig, VMBundle) {
        let service = LiveVirtualMachineService(root: root, networks: MockVMNetworkService())
        var config = VMConfigTests.linux()
        config.diskGB = 8
        try await service.create(config)
        let bundle = VMBundle(url: VMBundle.url(for: config.id, in: root))
        try Data("disk-v1".utf8).write(to: bundle.diskURL)
        return (service, config, bundle)
    }

    func testLiveTakeRevertDeleteOnAStoppedVM() async throws {
        let (service, config, bundle) = try await liveWithVM()
        let a = try await service.takeSnapshot(id: config.id, name: "A", note: "first")
        XCTAssertEqual(service.machine(config.id)?.snapshots.snapshots.map(\.id), [a.id])
        XCTAssertFalse(a.hasState)

        try Data("disk-v2".utf8).write(to: bundle.diskURL)
        try await service.revert(id: config.id, to: a.id, current: .snapshotFirst(name: "Before revert", note: ""))
        let tree = try XCTUnwrap(service.machine(config.id)?.snapshots)
        XCTAssertEqual(tree.snapshots.count, 2, "the current state was kept as a snapshot")
        let kept = try XCTUnwrap(tree.snapshots.first { $0.name == "Before revert" })
        XCTAssertEqual(kept.parentID, a.id)
        XCTAssertEqual(tree.currentParentID, a.id)
        XCTAssertEqual(String(decoding: try Data(contentsOf: bundle.diskURL), as: UTF8.self), "disk-v1")
        let keptDisk = VMSnapshotStore(bundle: bundle).folder(for: kept.id).appendingPathComponent("Disk.img")
        XCTAssertEqual(String(decoding: try Data(contentsOf: keptDisk), as: UTF8.self), "disk-v2")

        try await service.deleteSnapshot(id: config.id, snapshotID: a.id)
        XCTAssertEqual(service.machine(config.id)?.snapshots.snapshot(kept.id)?.parentID, nil)
        XCTAssertNil(service.machine(config.id)?.snapshots.currentParentID)

        try await service.updateSnapshot(id: config.id, snapshotID: kept.id, name: "Kept", note: "n")
        XCTAssertEqual(service.machine(config.id)?.snapshots.snapshot(kept.id)?.name, "Kept")
    }

    func testLiveRevertDiscardAndSavedStateFlag() async throws {
        let (service, config, bundle) = try await liveWithVM()
        let a = try await service.takeSnapshot(id: config.id, name: "A", note: "")
        try Data("state".utf8).write(to: bundle.saveFileURL)
        service.refresh()
        XCTAssertEqual(service.machine(config.id)?.hasSavedState, true)
        try await service.revert(id: config.id, to: a.id, current: .discard)
        XCTAssertEqual(service.machine(config.id)?.hasSavedState, false)
        XCTAssertEqual(service.machine(config.id)?.snapshots.snapshots.count, 1)
    }

    func testLiveCloneAppearsInTheListAndDuplicateDropsSnapshots() async throws {
        let (service, config, bundle) = try await liveWithVM()
        let a = try await service.takeSnapshot(id: config.id, name: "A", note: "")
        let result = try await service.cloneSnapshot(id: config.id, snapshotID: a.id, newName: "from A", allowFullCopy: false)
        XCTAssertEqual(service.machine(result.id)?.name, "from A")
        XCTAssertEqual(service.machine(result.id)?.state, .stopped)
        do {
            _ = try await service.cloneSnapshot(id: config.id, snapshotID: a.id, newName: "from A", allowFullCopy: false)
            XCTFail("the name is taken")
        } catch {}

        let copy = try await service.duplicate(id: config.id, newName: "dup")
        XCTAssertFalse(FileManager.default.fileExists(atPath: VMBundle(url: VMBundle.url(for: copy, in: root)).snapshotsFolderURL.path),
                       "a duplicate never takes the original's snapshots or their saved states")
        XCTAssertTrue(FileManager.default.fileExists(atPath: bundle.snapshotsFolderURL.path))

        let sizes = await service.snapshotSizes(id: config.id)
        XCTAssertNotNil(sizes[a.id])
        let cloneSize = await service.storageSize(id: result.id)
        XCTAssertNotNil(cloneSize)
    }

    func testMockFollowsTheSameRules() async throws {
        let vms = MockVirtualMachineService.withSampleMachines()
        let running = try XCTUnwrap(vms.machines.first { $0.state == .running })
        let a = try await vms.takeSnapshot(id: running.id, name: "Live", note: "")
        XCTAssertTrue(a.hasState, "a snapshot of a running VM keeps its memory state")
        XCTAssertEqual(vms.machine(running.id)?.state, .running, "it keeps running")
        do {
            try await vms.revert(id: running.id, to: a.id, current: .discard)
            XCTFail("revert needs a stopped VM")
        } catch {}
        try await vms.stop(id: running.id)
        let b = try await vms.takeSnapshot(id: running.id, name: "Off", note: "")
        XCTAssertFalse(b.hasState)
        try await vms.revert(id: running.id, to: a.id, current: .snapshotFirst(name: "Mine", note: ""))
        XCTAssertEqual(vms.machine(running.id)?.hasSavedState, true, "reverting to a state snapshot leaves a saved state")
        XCTAssertEqual(vms.machine(running.id)?.snapshots.snapshots.count, 3)
        try await vms.deleteSnapshot(id: running.id, snapshotID: a.id)
        XCTAssertEqual(vms.machine(running.id)?.snapshots.snapshot(b.id)?.parentID, nil)
        let clone = try await vms.cloneSnapshot(id: running.id, snapshotID: b.id, newName: "clone of off", allowFullCopy: false)
        XCTAssertEqual(vms.machine(clone.id)?.hasSavedState, false)
        XCTAssertTrue(vms.machine(clone.id)?.snapshots.snapshots.isEmpty == true)
        do {
            _ = try await vms.takeSnapshot(id: running.id, name: " ", note: "")
            XCTFail("a name is needed")
        } catch {}
    }
}

// MARK: - Activity

@MainActor
final class VMSnapshotActionsTests: XCTestCase {
    func testSnapshotActionsAreRecordedInActivity() async throws {
        let vms = MockVirtualMachineService.withSampleMachines()
        let state = AppState(preferences: AppPreferences(), injectedService: MockContainerRuntimeService(), virtualMachineService: vms)
        let vm = try XCTUnwrap(vms.machines.first { $0.state == .stopped })
        await VMSnapshotActions.take(appState: state, id: vm.id, name: "Before", note: "")
        let snapshot = try XCTUnwrap(vms.machine(vm.id)?.snapshots.snapshots.first)
        await VMSnapshotActions.rename(appState: state, id: vm.id, snapshotID: snapshot.id, name: "Before update", note: "")
        await VMSnapshotActions.clone(appState: state, id: vm.id, snapshotID: snapshot.id, newName: "clone", allowFullCopy: false)
        await VMSnapshotActions.revert(appState: state, id: vm.id, snapshotID: snapshot.id, current: .discard)
        await VMSnapshotActions.delete(appState: state, id: vm.id, snapshotID: snapshot.id)
        let titles = state.activityEvents.map(\.title)
        for expected in ["Take snapshot of \(vm.name)", "Rename snapshot of \(vm.name)", "Clone snapshot of \(vm.name)",
                         "Revert \(vm.name) to a snapshot", "Delete snapshot of \(vm.name)"] {
            XCTAssertTrue(titles.contains(expected), "\(expected) not in \(titles)")
        }
        XCTAssertTrue(state.activityEvents.allSatisfy { $0.outcome == .success }, "\(state.activityEvents.map(\.detail))")
        XCTAssertNotNil(vms.machine(where: "clone"))
    }
}

extension MockVirtualMachineService {
    fileprivate func machine(where name: String) -> VMSummary? { machines.first { $0.name == name } }
}

// MARK: - Snapshots of running VMs (a fake machine; nothing boots)

@MainActor
private final class FakeSnapshotMachine: VMSnapshotMachine {
    var isRunning: Bool
    var isStopped = false
    var canPause = true
    var canResume = true
    var saveError: Error?
    var resumeError: Error?
    private(set) var resumes = 0

    init(running: Bool) { isRunning = running }

    var resumable: Bool { canResume }

    func pause() async throws { isRunning = false }

    func resume() async throws {
        resumes += 1
        if let resumeError { throw resumeError }
        isRunning = true
    }

    func saveMachineStateTo(url: URL) async throws {
        if let saveError { throw saveError }
        try Data("memory".utf8).write(to: url)
    }
}

@MainActor
final class VMLiveSnapshotTests: XCTestCase {
    private var root: URL!
    private var store: VMSnapshotStore!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("lada-vm-live-\(UUID().uuidString)", isDirectory: true)
        let config = VMConfigTests.linux()
        let bundle = VMBundle(url: VMBundle.url(for: config.id, in: root))
        try bundle.create(config)
        try Data("disk".utf8).write(to: bundle.diskURL)
        store = VMSnapshotStore(bundle: bundle)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    func testARunningVMIsSavedSnapshottedAndResumed() async throws {
        let machine = FakeSnapshotMachine(running: true)
        let (snapshot, stillPaused) = try await VMLiveSnapshot.take(machine: machine, vmName: "vm", store: store, name: "Live", note: "")
        XCTAssertTrue(snapshot.hasState)
        XCTAssertNil(stillPaused)
        XCTAssertTrue(machine.isRunning)
    }

    func testAPausedVMStaysPausedWithoutAWarning() async throws {
        let machine = FakeSnapshotMachine(running: false)
        let (_, stillPaused) = try await VMLiveSnapshot.take(machine: machine, vmName: "vm", store: store, name: "Paused", note: "")
        XCTAssertNil(stillPaused)
        XCTAssertEqual(machine.resumes, 0, "a VM the user paused isn't resumed")
    }

    func testAFailedResumeAfterTheSnapshotIsReportedNotHidden() async throws {
        let machine = FakeSnapshotMachine(running: true)
        machine.resumeError = VMErrors.failure("Internal Virtualization error.")
        let (snapshot, stillPaused) = try await VMLiveSnapshot.take(machine: machine, vmName: "vm", store: store, name: "Live", note: "")
        XCTAssertEqual(stillPaused, "Internal Virtualization error.")
        XCTAssertEqual(try store.readTree().snapshots.map(\.id), [snapshot.id], "the snapshot exists: not reported as a failure")
        let warning = VMSnapshotTakenButPaused(snapshot: snapshot, vmName: "vm", reason: try XCTUnwrap(stillPaused))
        XCTAssertEqual(warning.message, "Snapshot “Live” was taken, but “vm” is still paused: Internal Virtualization error. Resume it to continue.")
    }

    func testAVMThatCantResumeIsReported() async throws {
        let machine = FakeSnapshotMachine(running: true)
        machine.canResume = false
        let (_, stillPaused) = try await VMLiveSnapshot.take(machine: machine, vmName: "vm", store: store, name: "Live", note: "")
        XCTAssertNotNil(stillPaused, "no silent success while the VM stays paused")
    }

    func testASaveFailureSaysWhenTheVMStayedPaused() async throws {
        let machine = FakeSnapshotMachine(running: true)
        machine.saveError = VMErrors.failure("The guest can't be saved")
        machine.resumeError = VMErrors.failure("Resume refused")
        do {
            _ = try await VMLiveSnapshot.take(machine: machine, vmName: "vm", store: store, name: "Live", note: "")
            XCTFail("no snapshot was made")
        } catch {
            let text = (error as? LadaError)?.explanation ?? ""
            XCTAssertTrue(text.contains("The guest can't be saved."), text)
            XCTAssertTrue(text.contains("“vm” is still paused: Resume refused."), text)
        }
        XCTAssertEqual(try store.readTree().snapshots, [])
        let folders = (try? FileManager.default.contentsOfDirectory(atPath: store.bundle.snapshotsFolderURL.path)) ?? []
        XCTAssertTrue(folders.isEmpty, "\(folders)")

        // When the resume works, the error is only about the save.
        machine.resumeError = nil
        machine.isRunning = true
        do {
            _ = try await VMLiveSnapshot.take(machine: machine, vmName: "vm", store: store, name: "Live", note: "")
            XCTFail("no snapshot was made")
        } catch {
            XCTAssertFalse(((error as? LadaError)?.explanation ?? "").contains("still paused"))
            XCTAssertTrue(machine.isRunning)
        }
    }

    func testTheWarningReachesActivityAndTheVM() async throws {
        let vms = MockVirtualMachineService.withSampleMachines()
        vms.snapshotResumeFailure = "Internal error."
        let state = AppState(preferences: AppPreferences(), injectedService: MockContainerRuntimeService(), virtualMachineService: vms)
        let running = try XCTUnwrap(vms.machines.first { $0.state == .running })
        await VMSnapshotActions.take(appState: state, id: running.id, name: "Live", note: "")
        let event = try XCTUnwrap(state.activityEvents.first { $0.title == "Take snapshot of \(running.name)" })
        XCTAssertEqual(event.outcome, .warning)
        XCTAssertTrue(event.detail.contains("was taken, but"), event.detail)
        XCTAssertEqual(vms.machine(running.id)?.state, .paused)
        XCTAssertTrue(vms.machine(running.id)?.note?.contains("still paused") == true)
        XCTAssertEqual(vms.machine(running.id)?.snapshots.snapshots.count, 1)
        XCTAssertTrue(state.activeError?.explanation.contains("still paused") == true)
    }
}

// MARK: - Review fixes on disk

final class VMSnapshotStoreHardeningTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("lada-vm-hard-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func makeBundle(_ config: VMConfig = VMConfigTests.linux()) throws -> VMBundle {
        let bundle = VMBundle(url: VMBundle.url(for: config.id, in: root))
        try bundle.create(config)
        try Data("disk".utf8).write(to: bundle.diskURL)
        return bundle
    }

    @MainActor
    func testAnInterruptedRevertIsReportedAndBlocksStartUntilRevertedAgain() async throws {
        let service = LiveVirtualMachineService(root: root, networks: MockVMNetworkService())
        var config = VMConfigTests.linux()
        config.diskGB = 8
        try await service.create(config)
        let bundle = VMBundle(url: VMBundle.url(for: config.id, in: root))
        let store = VMSnapshotStore(bundle: bundle)
        let snapshot = try store.capture(name: "A", note: "", date: Date())
        // Låda stopped mid-revert: the marker and a staging folder are left.
        try snapshot.id.uuidString.write(to: store.interruptedRevertURL, atomically: true, encoding: .utf8)
        let stale = bundle.snapshotsFolderURL.appendingPathComponent(".revert-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: stale, withIntermediateDirectories: true)
        service.refresh()
        let vm = try XCTUnwrap(service.machine(config.id))
        XCTAssertEqual(vm.interruptedRevertID, snapshot.id)
        XCTAssertEqual(VMSnapshotRules.interruptedRevertProblem(vm),
                       "Reverting “ubuntu-dev” to “A” was interrupted, so its files may be mixed. Revert it to a snapshot again, or keep its current files, before starting it.")
        XCTAssertNotNil(VMSnapshotRules.takeProblem(vm))
        XCTAssertNil(VMSnapshotRules.revertProblem(vm), "reverting again is the way out")
        do {
            try await service.start(id: config.id)
            XCTFail("a mixed bundle must not boot")
        } catch {
            XCTAssertTrue((error as? LadaError)?.explanation.contains("interrupted") == true, "\(error)")
        }
        try await service.revert(id: config.id, to: snapshot.id, current: .discard)
        XCTAssertNil(service.machine(config.id)?.interruptedRevertID)
        XCTAssertFalse(FileManager.default.fileExists(atPath: stale.path), "stale staging folders are removed")
    }

    func testRevertRefusesAMacOSSnapshotWithoutItsBootFiles() throws {
        let bundle = try makeBundle(VMConfigTests.macOS())
        try Data("aux".utf8).write(to: bundle.auxiliaryStorageURL)
        try Data("model".utf8).write(to: bundle.hardwareModelURL)
        let store = VMSnapshotStore(bundle: bundle)
        let snapshot = try store.capture(name: "A", note: "", date: Date())
        try FileManager.default.removeItem(at: store.folder(for: snapshot.id).appendingPathComponent("AuxiliaryStorage"))
        XCTAssertThrowsError(try store.revert(to: snapshot.id)) { error in
            XCTAssertEqual((error as? LadaError)?.explanation, "The snapshot “A” is missing its AuxiliaryStorage.")
        }
        XCTAssertThrowsError(try store.cloneToNewVM(snapshot.id, name: "c", root: root, newMacMachineIdentifier: { Data() }))
    }

    func testCloneRefusesASnapshotWithoutADisk() throws {
        let bundle = try makeBundle()
        let store = VMSnapshotStore(bundle: bundle)
        let snapshot = try store.capture(name: "A", note: "", date: Date())
        try FileManager.default.removeItem(at: store.folder(for: snapshot.id).appendingPathComponent("Disk.img"))
        XCTAssertThrowsError(try store.cloneToNewVM(snapshot.id, name: "c", root: root, newMacMachineIdentifier: { Data() }))
        XCTAssertEqual(VMBundleScanner.scan(root: root).count, 1, "no damaged clone is left")
    }

    func testRevertDropsEFIVariablesTheSnapshotDidntHave() throws {
        let bundle = try makeBundle()
        let store = VMSnapshotStore(bundle: bundle)
        let snapshot = try store.capture(name: "Before first boot", note: "", date: Date())
        try Data("efi".utf8).write(to: bundle.efiVariableStoreURL)
        try Data("id".utf8).write(to: bundle.machineIdentifierURL)
        try store.revert(to: snapshot.id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: bundle.efiVariableStoreURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: bundle.machineIdentifierURL.path), "the identity stays")
    }

    func testANewerSnapshotListIsRefusedAndKept() throws {
        let bundle = try makeBundle()
        try FileManager.default.createDirectory(at: bundle.snapshotsFolderURL, withIntermediateDirectories: true)
        let newer = #"{"version":2,"snapshots":[]}"#
        try Data(newer.utf8).write(to: bundle.snapshotsIndexURL)
        let store = VMSnapshotStore(bundle: bundle)
        XCTAssertThrowsError(try store.capture(name: "x", note: "", date: Date()))
        XCTAssertEqual(String(decoding: try Data(contentsOf: bundle.snapshotsIndexURL), as: UTF8.self), newer)
        XCTAssertEqual(VMBundleScanner.scan(root: root).first?.snapshotsDamageReason, "Its snapshot list was written by a newer version of Låda.")
    }

    func testAFullCopyKeepsASparseDiskSparse() throws {
        let bundle = try makeBundle()
        let handle = try FileHandle(forWritingTo: bundle.diskURL)
        try handle.truncate(atOffset: 512 * 1_048_576)
        try handle.close()
        var store = VMSnapshotStore(bundle: bundle)
        let snapshot = try store.capture(name: "A", note: "", date: Date())
        store.cloner = .refusing(errno: ENOTSUP)
        let result = try store.cloneToNewVM(snapshot.id, name: "c", root: root, allowFullCopy: true, newMacMachineIdentifier: { Data() })
        let disk = VMBundle(url: VMBundle.url(for: result.id, in: root)).diskURL
        let size = try XCTUnwrap(VMStorageMeasure.measure(disk))
        XCTAssertLessThan(size.allocatedBytes, 64 * 1_048_576, "the holes stay holes")
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: disk.path)[.size] as? Int, 512 * 1_048_576)
    }
}

// MARK: - The Mock Sandbox's config.toml

@MainActor
final class MockSandboxConfigTests: XCTestCase {
    func testTheMockSandboxNeverWritesTheRealConfig() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lada-sandbox-cfg-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let real = dir.appendingPathComponent("real.toml")
        let original = "[dns]\ndomain = \"real\"\n"
        try original.write(to: real, atomically: true, encoding: .utf8)

        let state = AppState(preferences: AppPreferences(), injectedService: MockContainerRuntimeService())
        XCTAssertNil(state.sandboxMock)
        state.injectedMockActsAsSandbox = true
        XCTAssertNotNil(state.sandboxMock, "the Mock Sandbox is active")
        state.containerConfigURL = real
        state.mockSandboxConfigURL = dir.appendingPathComponent("sandbox/config.toml")

        XCTAssertTrue(state.setDefaultDNSDomain("sandbox"))
        XCTAssertTrue(state.saveContainerDNSDefaults(ContainerDNSDefaults(nameservers: ["1.1.1.1"])))
        XCTAssertEqual(try String(contentsOf: real, encoding: .utf8), original, "the real config.toml is untouched")
        let sandbox = try String(contentsOf: state.mockSandboxConfigURL, encoding: .utf8)
        XCTAssertTrue(sandbox.contains("sandbox"), sandbox)
        XCTAssertEqual(state.loadContainerDNSDefaults().nameservers, ["1.1.1.1"])
        XCTAssertFalse(state.containerConfigPathForDisplay.contains("real.toml"))
    }
}

// MARK: - Recovering from an interrupted revert (never stranded)

@MainActor
final class VMInterruptedRevertRecoveryTests: XCTestCase {
    private var root: URL!
    private var service: LiveVirtualMachineService!
    private var config: VMConfig!
    private var bundle: VMBundle!
    private var store: VMSnapshotStore { VMSnapshotStore(bundle: bundle) }

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("lada-vm-recover-\(UUID().uuidString)", isDirectory: true)
        service = LiveVirtualMachineService(root: root, networks: MockVMNetworkService())
        config = VMConfigTests.linux()
        config.diskGB = 8
        try await service.create(config)
        bundle = VMBundle(url: VMBundle.url(for: config.id, in: root))
        try Data("disk-a".utf8).write(to: bundle.diskURL)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    /// Låda stopped half-way through a revert to `target`.
    private func interrupt(to target: UUID) throws {
        try target.uuidString.write(to: store.interruptedRevertURL, atomically: true, encoding: .utf8)
        service.refresh()
        XCTAssertEqual(service.machine(config.id)?.interruptedRevertID, target)
    }

    private func text(_ url: URL) -> String? { (try? Data(contentsOf: url)).map { String(decoding: $0, as: UTF8.self) } }

    func testRevertingToAnyOtherIntactSnapshotRecovers() async throws {
        let a = try store.capture(name: "A", note: "", date: Date())
        try Data("disk-b".utf8).write(to: bundle.diskURL)
        let b = try store.capture(name: "B", note: "", date: Date())
        try interrupt(to: b.id)
        try await service.revert(id: config.id, to: a.id, current: .discard)
        XCTAssertNil(service.machine(config.id)?.interruptedRevertID)
        XCTAssertEqual(text(bundle.diskURL), "disk-a")
    }

    func testTheInterruptedTargetCantBeDeletedButOthersCan() async throws {
        let a = try store.capture(name: "A", note: "", date: Date())
        let b = try store.capture(name: "B", note: "", date: Date())
        try interrupt(to: a.id)
        XCTAssertThrowsError(try store.delete(a.id), "engine guard")
        do {
            try await service.deleteSnapshot(id: config.id, snapshotID: a.id)
            XCTFail("the way back must stay")
        } catch {
            XCTAssertTrue((error as? LadaError)?.explanation.contains("interrupted revert") == true, "\(error)")
        }
        XCTAssertNotNil(service.machine(config.id)?.snapshots.snapshot(a.id))
        try await service.deleteSnapshot(id: config.id, snapshotID: b.id)
        XCTAssertNil(service.machine(config.id)?.snapshots.snapshot(b.id))
    }

    func testMixedFilesAreNeverKeptAsASnapshot() async throws {
        let a = try store.capture(name: "A", note: "", date: Date())
        try interrupt(to: a.id)
        do {
            try await service.revert(id: config.id, to: a.id, current: .snapshotFirst(name: "Keep", note: ""))
            XCTFail("snapshot first must be refused while the files may be mixed")
        } catch {
            XCTAssertTrue((error as? LadaError)?.explanation.contains("can't be kept as a snapshot") == true, "\(error)")
        }
        XCTAssertThrowsError(try store.capture(name: "x", note: "", date: Date()), "engine guard")
        XCTAssertEqual(service.machine(config.id)?.snapshots.snapshots.count, 1)
        try await service.revert(id: config.id, to: a.id, current: .discard)
        XCTAssertNil(service.machine(config.id)?.interruptedRevertID)
    }

    func testATargetDeletedOutsideLadaCanStillBeRecovered() async throws {
        let a = try store.capture(name: "A", note: "", date: Date())
        let b = try store.capture(name: "B", note: "", date: Date())
        try interrupt(to: b.id)
        // Someone removed B's folder and entry in Finder.
        var tree = try store.readTree()
        tree.remove(b.id)
        try store.writeTree(tree)
        try FileManager.default.removeItem(at: store.folder(for: b.id))
        service.refresh()
        let vm = try XCTUnwrap(service.machine(config.id))
        XCTAssertTrue(VMSnapshotRules.interruptedRevertProblem(vm)?.contains("a snapshot that no longer exists") == true)
        // Another snapshot is a way back …
        try await service.revert(id: config.id, to: a.id, current: .discard)
        XCTAssertNil(service.machine(config.id)?.interruptedRevertID)
    }

    func testKeepingTheCurrentFilesIsTheLastWayOut() async throws {
        let a = try store.capture(name: "A", note: "", date: Date())
        try interrupt(to: a.id)
        // The only snapshot can't be reverted to (its disk is gone) and can't be deleted.
        try FileManager.default.removeItem(at: store.folder(for: a.id).appendingPathComponent("Disk.img"))
        do {
            try await service.revert(id: config.id, to: a.id, current: .discard)
            XCTFail("a snapshot without a disk can't be restored")
        } catch {}
        XCTAssertNotNil(service.machine(config.id)?.interruptedRevertID)
        try await service.keepCurrentFiles(id: config.id)
        let vm = try XCTUnwrap(service.machine(config.id))
        XCTAssertNil(vm.interruptedRevertID)
        XCTAssertNil(VMSnapshotRules.takeProblem(vm), "snapshots work again")
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.interruptedRevertURL.path))
        do {
            try await service.start(id: config.id)
        } catch {
            XCTAssertFalse((error as? LadaError)?.explanation.contains("interrupted") == true, "start no longer refuses for the revert: \(error)")
        }
        try await service.deleteSnapshot(id: config.id, snapshotID: a.id)
    }

    func testAScanRemovesStaleStagingFolders() throws {
        let stale = bundle.snapshotsFolderURL.appendingPathComponent(".revert-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: stale, withIntermediateDirectories: true)
        // Older than the hour a revert in another Låda instance could still be using it.
        let old = Date().addingTimeInterval(-7200)
        try FileManager.default.setAttributes([.creationDate: old, .modificationDate: old], ofItemAtPath: stale.path)
        let snapshot = try store.capture(name: "A", note: "", date: Date())
        service.refresh()
        XCTAssertFalse(FileManager.default.fileExists(atPath: stale.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.folder(for: snapshot.id).path), "snapshots are untouched")
        XCTAssertTrue(FileManager.default.fileExists(atPath: bundle.snapshotsIndexURL.path))
    }

    func testTheMockFollowsTheSameRecoveryRules() async throws {
        let vms = MockVirtualMachineService.withSampleMachines()
        let vm = try XCTUnwrap(vms.machines.first { $0.state == .stopped })
        let a = try await vms.takeSnapshot(id: vm.id, name: "A", note: "")
        vms.simulateInterruptedRevert(id: vm.id, snapshotID: a.id)
        do { try await vms.start(id: vm.id); XCTFail("start refused") } catch {}
        do { try await vms.deleteSnapshot(id: vm.id, snapshotID: a.id); XCTFail("target kept") } catch {}
        do {
            try await vms.revert(id: vm.id, to: a.id, current: .snapshotFirst(name: "k", note: ""))
            XCTFail("snapshot first refused")
        } catch {}
        try await vms.keepCurrentFiles(id: vm.id)
        XCTAssertNil(vms.machine(vm.id)?.interruptedRevertID)
        vms.simulateInterruptedRevert(id: vm.id, snapshotID: a.id)
        try await vms.revert(id: vm.id, to: a.id, current: .discard)
        XCTAssertNil(vms.machine(vm.id)?.interruptedRevertID)
    }
}
