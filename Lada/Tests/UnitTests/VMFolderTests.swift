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
}
