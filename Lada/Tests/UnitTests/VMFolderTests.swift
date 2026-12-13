import XCTest
@testable import Lada

private struct Item: Identifiable, Equatable {
    let id: UUID
}

final class VMFolderLayoutTests: XCTestCase {
    private let a = UUID(), b = UUID(), c = UUID(), d = UUID()
    private var items: [Item] { [a, b, c, d].map(Item.init) }

    func testNewFoldersNeedAUniqueNonEmptyName() throws {
        var layout = VMFolderLayout()
        let lab = try layout.addFolder(named: "  Lab  ")
        XCTAssertEqual(lab.name, "Lab")
        XCTAssertThrowsError(try layout.addFolder(named: "lab"))
        XCTAssertThrowsError(try layout.addFolder(named: "   "))
        XCTAssertThrowsError(try layout.addFolder(named: String(repeating: "x", count: 65)))
        XCTAssertEqual(VMFolderLayout.problem(name: "LAB", excluding: nil, folders: layout.folders),
                       "A folder named “LAB” already exists.")
        XCTAssertNil(VMFolderLayout.problem(name: "Lab", excluding: lab.id, folders: layout.folders))
        XCTAssertEqual(layout.suggestedName(), "New Folder")
        _ = try layout.addFolder(named: "New Folder")
        XCTAssertEqual(layout.suggestedName(), "New Folder 2")
    }

    func testRenameKeepsTheVMs() throws {
        var layout = VMFolderLayout()
        let lab = try layout.addFolder(named: "Lab")
        layout.move(a, to: lab.id)
        try layout.rename(lab.id, to: "Servers")
        XCTAssertEqual(layout.folders.first?.name, "Servers")
        XCTAssertEqual(layout.folders.first?.vmIDs, [a])
        _ = try layout.addFolder(named: "Desktops")
        XCTAssertThrowsError(try layout.rename(lab.id, to: "desktops"))
    }

    func testUngroupedVMsKeepTheServiceOrderAndFoldersTheirOwn() throws {
        var layout = VMFolderLayout()
        let lab = try layout.addFolder(named: "Lab")
        layout.move(c, to: lab.id)
        layout.move(a, to: lab.id)
        let grouped = layout.grouped(items)
        XCTAssertEqual(grouped.folders.count, 1)
        XCTAssertEqual(grouped.folders[0].items.map(\.id), [c, a])
        XCTAssertEqual(grouped.loose.map(\.id), [b, d])
    }

    func testMovingIntoAndOutOfFoldersAndReordering() throws {
        var layout = VMFolderLayout()
        let lab = try layout.addFolder(named: "Lab")
        let web = try layout.addFolder(named: "Web")
        layout.move(a, to: lab.id)
        layout.move(b, to: lab.id)
        layout.move(c, to: lab.id, before: a)
        XCTAssertEqual(layout.folders[0].vmIDs, [c, a, b])
        // A VM is in one folder at a time.
        layout.move(a, to: web.id)
        XCTAssertEqual(layout.folders[0].vmIDs, [c, b])
        XCTAssertEqual(layout.folders[1].vmIDs, [a])
        XCTAssertEqual(layout.folder(of: a)?.id, web.id)
        // Out to the top level, before another loose VM.
        layout.move(c, to: nil, before: d)
        XCTAssertNil(layout.folder(of: c))
        XCTAssertEqual(layout.grouped(items).loose.map(\.id), [c, d])
        // Dropping a VM on itself changes nothing.
        let before = layout
        layout.move(b, to: lab.id, before: b)
        XCTAssertEqual(layout, before)
        // An unknown folder leaves the VM where it was.
        layout.move(b, to: UUID())
        XCTAssertEqual(layout.folder(of: b)?.id, lab.id)
    }

    func testDroppingAVMOnItselfKeepsItsPlace() throws {
        var layout = VMFolderLayout()
        let lab = try layout.addFolder(named: "Lab")
        layout.move(a, to: lab.id)
        layout.move(b, to: lab.id)
        layout.move(c, to: lab.id)
        layout.move(a, to: lab.id, before: a)
        XCTAssertEqual(layout.folders[0].vmIDs, [a, b, c])
    }

    func testReorderingTheTopLevelKeepsTheOthersWhereTheyAreAndNewVMsGoLast() {
        var layout = VMFolderLayout()
        layout.move(d, to: nil, before: b, looseOrder: [a, b, c, d])
        XCTAssertEqual(layout.grouped(items).loose.map(\.id), [a, d, b, c])
        let e = UUID()
        XCTAssertEqual(layout.grouped(items + [Item(id: e)]).loose.map(\.id), [a, d, b, c, e])
    }

    func testDeletingAFolderMovesItsVMsToTheTopLevel() throws {
        var layout = VMFolderLayout()
        let lab = try layout.addFolder(named: "Lab")
        layout.move(b, to: lab.id)
        layout.move(d, to: lab.id)
        layout.deleteFolder(lab.id)
        XCTAssertTrue(layout.folders.isEmpty)
        XCTAssertEqual(layout.grouped(items).loose.map(\.id), [a, b, c, d])
    }

    func testDeletedVMsArePruned() throws {
        var layout = VMFolderLayout()
        let lab = try layout.addFolder(named: "Lab")
        layout.move(a, to: lab.id)
        layout.move(b, to: lab.id)
        layout.move(c, to: nil, before: d)
        XCTAssertTrue(layout.forget([a, c]))
        XCTAssertEqual(layout.folders[0].vmIDs, [b])
        XCTAssertFalse(layout.topLevelOrder.contains(c))
        XCTAssertFalse(layout.forget([UUID()]))
    }

    func testCollapsedAndCounts() throws {
        var layout = VMFolderLayout()
        let lab = try layout.addFolder(named: "Lab")
        layout.setCollapsed(lab.id, true)
        XCTAssertEqual(layout.folders[0].collapsed, true)
        XCTAssertEqual(VMFolderLayout.countText(total: 3, running: 1), "3 VMs · 1 running")
        XCTAssertEqual(VMFolderLayout.countText(total: 1, running: 0), "1 VM")
        XCTAssertEqual(VMFolderLayout.countText(total: 0, running: 0), "Empty")
    }
}

@MainActor
final class VMFolderStoreTests: XCTestCase {
    func testSavesAndLoadsAndReportsADamagedFile() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lada-folders-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = VMFolderStore(url: dir.appendingPathComponent("VMFolders.json"))
        XCTAssertEqual(store.load().layout, VMFolderLayout())
        XCTAssertNil(store.load().problem)

        let model = VMFolderModel(store: store)
        let lab = try XCTUnwrap(model.addFolder(named: "Lab"))
        let vm = UUID()
        model.move(vm, to: lab.id)
        model.setCollapsed(lab.id, true)

        let reloaded = VMFolderModel(store: store)
        XCTAssertEqual(reloaded.layout.folders.map(\.name), ["Lab"])
        XCTAssertEqual(reloaded.layout.folders.first?.vmIDs, [vm])
        XCTAssertEqual(reloaded.layout.folders.first?.collapsed, true)

        try Data("not json".utf8).write(to: store.url)
        let damaged = VMFolderModel(store: store)
        XCTAssertEqual(damaged.layout, VMFolderLayout())
        XCTAssertNotNil(damaged.loadProblem)
    }

    func testADamagedFileIsMovedAsideNotOverwritten() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lada-folders-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let store = VMFolderStore(url: dir.appendingPathComponent("VMFolders.json"))
        try Data("{ damaged".utf8).write(to: store.url)

        let model = VMFolderModel(store: store)
        let aside = try FileManager.default.contentsOfDirectory(atPath: dir.path)
            .filter { $0.hasPrefix("VMFolders.damaged-") && $0.hasSuffix(".json") }
        XCTAssertEqual(aside.count, 1)
        XCTAssertEqual(try String(contentsOf: dir.appendingPathComponent(aside[0]), encoding: .utf8), "{ damaged")
        XCTAssertTrue(model.loadProblem?.contains(aside[0]) ?? false, model.loadProblem ?? "no problem")
        _ = model.addFolder(named: "Lab")
        XCTAssertEqual(try String(contentsOf: dir.appendingPathComponent(aside[0]), encoding: .utf8), "{ damaged")
    }

    func testAHandEditedFileWithDuplicatesIsCleanedOnLoad() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lada-folders-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = VMFolderStore(url: dir.appendingPathComponent("VMFolders.json"))
        let vm = UUID(), other = UUID(), folderID = UUID()
        try store.save(VMFolderLayout(folders: [
            VMFolder(id: folderID, name: "Lab", vmIDs: [vm, vm, other]),
            VMFolder(id: folderID, name: "Copy", vmIDs: []),
            VMFolder(name: "Web", vmIDs: [vm])
        ], topLevelOrder: [other, other]))
        let layout = store.load().layout
        XCTAssertEqual(layout.folders.map(\.name), ["Lab", "Web"])
        XCTAssertEqual(layout.folders[0].vmIDs, [vm, other])
        XCTAssertEqual(layout.folders[1].vmIDs, [])
        XCTAssertEqual(layout.topLevelOrder, [])
    }

    func testOnlyKnownVMsCanBeMoved() throws {
        let model = VMFolderModel(store: nil)
        let known = UUID()
        model.knownVMs = { [known] }
        let lab = try XCTUnwrap(model.addFolder(named: "Lab"))
        model.move(UUID(), to: lab.id)
        model.move(UUID(), to: nil)
        XCTAssertEqual(model.layout.folders[0].vmIDs, [])
        XCTAssertEqual(model.layout.topLevelOrder, [])
        model.move(known, to: lab.id, before: UUID())
        XCTAssertEqual(model.layout.folders[0].vmIDs, [known])
    }

    func testANoOpChangeClearsAnEarlierRefusal() throws {
        let model = VMFolderModel(store: nil)
        let lab = try XCTUnwrap(model.addFolder(named: "Lab"))
        XCTAssertNil(model.addFolder(named: "lab"))
        XCTAssertNotNil(model.problem)
        XCTAssertTrue(model.rename(lab.id, to: "Lab"))
        XCTAssertNil(model.problem)
    }

    func testTheMockKeepsFoldersInMemory() {
        let model = VMFolderModel(store: nil)
        XCTAssertNotNil(model.addFolder(named: "Lab"))
        XCTAssertNil(model.addFolder(named: "lab"))
        XCTAssertEqual(model.problem, "A folder named “lab” already exists.")
        XCTAssertEqual(model.layout.folders.count, 1)
    }

    func testTheMockRuntimeGetsInMemoryFolders() {
        let state = AppState(preferences: AppPreferences(), injectedService: MockContainerRuntimeService())
        XCTAssertNil(state.vmFolders.store)
    }

    func testFoldersLoseAVMOnlyWhenLadaDeletesIt() async throws {
        let state = AppState(preferences: AppPreferences(), injectedService: MockContainerRuntimeService())
        let vms = state.virtualMachines
        let first = try XCTUnwrap(vms.machines.first)
        let second = try XCTUnwrap(vms.machines.last)
        let lab = try XCTUnwrap(state.vmFolders.addFolder(named: "Lab"))
        state.vmFolders.move(first.id, to: lab.id)
        state.vmFolders.move(second.id, to: lab.id)
        // A foreign id (another Låda's drag, a stale drop) is refused.
        state.vmFolders.move(UUID(), to: lab.id)
        XCTAssertEqual(state.vmFolders.layout.folders[0].vmIDs, [first.id, second.id])

        // Gone from the list without a Låda delete (a scan that couldn't read the folder): kept.
        if second.state.isActive { try await vms.forceStop(id: second.id) }
        try await vms.delete(id: second.id)
        XCTAssertEqual(state.vmFolders.layout.folders[0].vmIDs, [first.id, second.id])

        if first.state.isActive { try await vms.forceStop(id: first.id) }
        try await state.deleteVirtualMachine(id: first.id)
        XCTAssertEqual(state.vmFolders.layout.folders[0].vmIDs, [second.id])
    }

    func testADuplicateJoinsItsOriginalsFolder() async throws {
        let state = AppState(preferences: AppPreferences(), injectedService: MockContainerRuntimeService())
        let vms = state.virtualMachines
        let original = try XCTUnwrap(vms.machines.first { $0.kind == .linux })
        if original.state.isActive { try await vms.forceStop(id: original.id) }
        let lab = try XCTUnwrap(state.vmFolders.addFolder(named: "Lab"))
        state.vmFolders.move(original.id, to: lab.id)
        let copy = try await state.duplicateVirtualMachine(id: original.id, newName: "copy")
        XCTAssertEqual(state.vmFolders.layout.folders[0].vmIDs, [original.id, copy])
    }
}
