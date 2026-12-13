import XCTest
@testable import Lada

final class VMSnapshotManagerModelTests: XCTestCase {
    /// Base → A → B, A → C (forked after a revert to A), C → current.
    private func forkedTree() -> (VMSnapshotTree, a: VMSnapshot, b: VMSnapshot, c: VMSnapshot) {
        var tree = VMSnapshotTree()
        let a = tree.adding(name: "Clean install", note: "", date: Date(timeIntervalSince1970: 1), hasState: false, id: UUID())
        let b = tree.adding(name: "Before update", note: "", date: Date(timeIntervalSince1970: 2), hasState: true, id: UUID())
        tree.currentParentID = a.id
        let c = tree.adding(name: "Tools", note: "", date: Date(timeIntervalSince1970: 3), hasState: false, id: UUID())
        return (tree, a, b, c)
    }

    func testGeometryPlacesNodesLeftToRightAndConnectsThem() throws {
        let (tree, a, b, c) = forkedTree()
        let geometry = VMSnapshotTreeGeometry(tree: tree)
        let base = try XCTUnwrap(geometry.node(.base))
        let nodeA = try XCTUnwrap(geometry.node(.snapshot(a.id)))
        let nodeB = try XCTUnwrap(geometry.node(.snapshot(b.id)))
        let nodeC = try XCTUnwrap(geometry.node(.snapshot(c.id)))
        let current = try XCTUnwrap(geometry.node(.current))
        XCTAssertLessThan(base.frame.maxX, nodeA.frame.minX)
        XCTAssertEqual(nodeB.frame.minX, nodeC.frame.minX, "siblings share a column")
        XCTAssertLessThan(nodeB.frame.maxY, nodeC.frame.minY, "siblings get their own rows")
        XCTAssertLessThan(nodeC.frame.maxX, current.frame.minX)
        XCTAssertEqual(geometry.edges.count, 4)
        XCTAssertEqual(geometry.edges.filter(\.toCurrent).count, 1)
        XCTAssertTrue(geometry.edges.contains { $0.from == CGPoint(x: nodeA.frame.maxX, y: nodeA.frame.midY) && $0.to == CGPoint(x: nodeB.frame.minX, y: nodeB.frame.midY) })
        XCTAssertGreaterThanOrEqual(geometry.size.width, current.frame.maxX)
        XCTAssertGreaterThanOrEqual(geometry.size.height, nodeC.frame.maxY)
        // No overlaps.
        for (i, n) in geometry.nodes.enumerated() {
            for m in geometry.nodes[(i + 1)...] { XCTAssertFalse(n.frame.intersects(m.frame), "\(n.kind) overlaps \(m.kind)") }
        }
    }

    func testKeyboardMovesAlongTheTree() {
        let (tree, a, b, c) = forkedTree()
        let geometry = VMSnapshotTreeGeometry(tree: tree)
        XCTAssertEqual(geometry.move(from: .base, .right), .snapshot(a.id))
        XCTAssertEqual(geometry.move(from: .snapshot(a.id), .right), .snapshot(b.id))
        XCTAssertEqual(geometry.move(from: .snapshot(b.id), .down), .snapshot(c.id))
        XCTAssertEqual(geometry.move(from: .snapshot(c.id), .up), .snapshot(b.id))
        XCTAssertEqual(geometry.move(from: .snapshot(c.id), .right), .current)
        XCTAssertEqual(geometry.move(from: .current, .left), .snapshot(c.id))
        XCTAssertEqual(geometry.move(from: .base, .left), .base)
        XCTAssertEqual(geometry.move(from: .snapshot(b.id), .up), .snapshot(b.id))
    }

    func testSuggestionsAndWords() {
        let (tree, a, b, _) = forkedTree()
        XCTAssertEqual(VMSnapshotManagerText.suggestedSnapshotName(tree), "Snapshot 4")
        XCTAssertEqual(VMSnapshotManagerText.suggestedSnapshotName(VMSnapshotTree()), "Snapshot 1")
        XCTAssertEqual(VMSnapshotManagerText.suggestedCloneName(vm: "ubuntu", snapshot: "Clean install", existingNames: ["ubuntu"]),
                       "ubuntu (Clean install)")
        XCTAssertEqual(VMSnapshotManagerText.suggestedCloneName(vm: "ubuntu", snapshot: "a/b:c", existingNames: ["ubuntu (a-b-c)"]),
                       "ubuntu (a-b-c) 2")
        let long = VMSnapshotManagerText.suggestedCloneName(vm: String(repeating: "v", count: 40), snapshot: String(repeating: "s", count: 40),
                                                            existingNames: [])
        XCTAssertNil(VMConfigurationBuilder.nameProblem(long, existingNames: []), long)

        XCTAssertEqual(VMSnapshotManagerText.deleteMessage(a, in: tree),
                       "Its files are deleted. The 2 snapshots taken after it are kept and now follow Base. The virtual machine itself doesn't change, and VMs cloned from this snapshot keep working.")
        XCTAssertTrue(VMSnapshotManagerText.deleteMessage(b, in: tree).contains("including the memory state"))
        XCTAssertNil(VMSnapshotManagerText.size(nil), "nothing measured, nothing shown")
        XCTAssertEqual(VMSnapshotManagerText.size(VMStorageSize(allocatedBytes: 2_000_000_000, privateBytes: 1_000_000)),
                       "1 MB of its own (2 GB allocated, the rest shared through APFS clones)")
        XCTAssertTrue(VMSnapshotManagerText.cloneSummary(b, vmName: "ubuntu", size: nil).contains("memory state isn't copied"))
    }

    func testAvailabilityFollowsSelectionAndState() throws {
        let (tree, a, _, _) = forkedTree()
        let config = VMConfigTests.linux()
        var vm = VMSummary(id: config.id, config: config, bundleURL: URL(fileURLWithPath: "/tmp/x.ladavm"), state: .running, snapshots: tree)
        var actions = VMSnapshotManagerText.availability(selection: .current, vm: vm)
        XCTAssertNil(actions.take)
        XCTAssertEqual(actions.revert, "Select a snapshot in the tree.")
        actions = VMSnapshotManagerText.availability(selection: .snapshot(a.id), vm: vm)
        XCTAssertNotNil(actions.revert, "a running VM can't be reverted")
        XCTAssertNil(actions.clone, "a snapshot can be cloned while the VM runs")
        XCTAssertNil(actions.delete)
        vm.state = .stopped
        XCTAssertNil(VMSnapshotManagerText.availability(selection: .snapshot(a.id), vm: vm).revert)
        XCTAssertNotNil(VMSnapshotManagerText.availability(selection: .snapshot(UUID()), vm: vm).revert)
    }

    func testAvailabilityDuringAnInterruptedRevertAndWhileSaving() throws {
        let (tree, a, b, _) = forkedTree()
        let config = VMConfigTests.linux()
        var vm = VMSummary(id: config.id, config: config, bundleURL: URL(fileURLWithPath: "/tmp/x.ladavm"), state: .stopped, snapshots: tree)
        vm.interruptedRevertID = a.id
        let onTarget = VMSnapshotManagerText.availability(selection: .snapshot(a.id), vm: vm)
        XCTAssertNotNil(onTarget.delete, "the way back can't be deleted")
        XCTAssertNil(onTarget.revert, "reverting again is allowed")
        XCTAssertNotNil(onTarget.take, "mixed files aren't snapshotted")
        let onOther = VMSnapshotManagerText.availability(selection: .snapshot(b.id), vm: vm)
        XCTAssertNil(onOther.delete)
        XCTAssertNil(onOther.revert, "any intact snapshot is a way back")
        XCTAssertNotNil(VMSnapshotRules.revertProblem(vm, keepingCurrent: true))

        vm.interruptedRevertID = nil
        vm.state = .saving
        let saving = VMSnapshotManagerText.availability(selection: .snapshot(a.id), vm: vm)
        XCTAssertNotNil(saving.take)
        XCTAssertNotNil(saving.revert)
        XCTAssertNil(saving.clone, "snapshots don't change while the VM saves")
    }
}

/// Clone from the Snapshot Manager: a volume without APFS clones gets a full-copy offer, never a silent copy.
@MainActor
final class VMSnapshotCloneFlowTests: XCTestCase {
    func testCloneOffersAFullCopyOnlyWhenClonesAreUnsupported() async throws {
        let vms = MockVirtualMachineService.withSampleMachines()
        let state = AppState(preferences: AppPreferences(), injectedService: MockContainerRuntimeService(), virtualMachineService: vms)
        let vm = try XCTUnwrap(vms.machines.first { $0.state == .stopped })
        let snapshot = try await vms.takeSnapshot(id: vm.id, name: "A", note: "")
        vms.cloneUnsupportedReason = "The volume isn't APFS."

        let first = await VMSnapshotActions.clone(appState: state, id: vm.id, snapshotID: snapshot.id, newName: "c1", allowFullCopy: false)
        XCTAssertEqual(first, .needsFullCopy("The volume isn't APFS."))
        XCTAssertNil(vms.machines.first { $0.name == "c1" })
        XCTAssertNil(state.activeError, "the sheet offers the full copy; no extra alert")

        let second = await VMSnapshotActions.clone(appState: state, id: vm.id, snapshotID: snapshot.id, newName: "c1", allowFullCopy: true)
        XCTAssertEqual(second, .done)
        let clone = try XCTUnwrap(vms.machines.first { $0.name == "c1" })
        XCTAssertEqual(state.selectedVirtualMachineID, clone.id)
        XCTAssertTrue(state.activityEvents.first?.detail.contains("as a full copy") == true, "\(state.activityEvents.first?.detail ?? "")")
    }

    func testOtherCloneFailuresAreReportedAsFailures() async throws {
        let vms = MockVirtualMachineService.withSampleMachines()
        let state = AppState(preferences: AppPreferences(), injectedService: MockContainerRuntimeService(), virtualMachineService: vms)
        let vm = try XCTUnwrap(vms.machines.first { $0.state == .stopped })
        let snapshot = try await vms.takeSnapshot(id: vm.id, name: "A", note: "")
        let outcome = await VMSnapshotActions.clone(appState: state, id: vm.id, snapshotID: snapshot.id, newName: vm.name, allowFullCopy: false)
        XCTAssertEqual(outcome, .failed)
        XCTAssertNotNil(state.activeError)
    }
}
