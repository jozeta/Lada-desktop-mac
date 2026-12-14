import XCTest
@testable import Lada

private struct Row: Identifiable, Equatable {
    let id: String
}

final class ContainerFolderLayoutTests: XCTestCase {
    private let rows = ["web", "db", "stack:shop", "worker"].map(Row.init)

    func testNewFoldersNeedAUniqueNonEmptyName() throws {
        var layout = ContainerFolderLayout()
        let dev = try layout.addFolder(named: "  Dev  ")
        XCTAssertEqual(dev.name, "Dev")
        XCTAssertThrowsError(try layout.addFolder(named: "dev"))
        XCTAssertThrowsError(try layout.addFolder(named: " "))
        XCTAssertThrowsError(try layout.addFolder(named: String(repeating: "x", count: 65)))
        XCTAssertEqual(ContainerFolderLayout.problem(name: "DEV", excluding: nil, folders: layout.folders),
                       "A folder named “DEV” already exists.")
        XCTAssertNil(ContainerFolderLayout.problem(name: "Dev", excluding: dev.id, folders: layout.folders))
        XCTAssertEqual(layout.suggestedName(), "New Folder")
        _ = try layout.addFolder(named: "New Folder")
        XCTAssertEqual(layout.suggestedName(), "New Folder 2")
    }

    func testRenameKeepsTheItems() throws {
        var layout = ContainerFolderLayout()
        let dev = try layout.addFolder(named: "Dev")
        layout.move("web", to: dev.id)
        try layout.rename(dev.id, to: "Frontend")
        XCTAssertEqual(layout.folders.first?.name, "Frontend")
        XCTAssertEqual(layout.folders.first?.itemIDs, ["web"])
        _ = try layout.addFolder(named: "Backend")
        XCTAssertThrowsError(try layout.rename(dev.id, to: "backend"))
    }

    func testContainersAndStacksMoveIntoAndOutOfFolders() throws {
        var layout = ContainerFolderLayout()
        let dev = try layout.addFolder(named: "Dev")
        let prod = try layout.addFolder(named: "Prod")
        layout.move("web", to: dev.id)
        layout.move("stack:shop", to: dev.id)
        XCTAssertEqual(layout.folders[0].itemIDs, ["web", "stack:shop"])
        XCTAssertEqual(layout.folder(of: "stack:shop")?.id, dev.id)
        // One folder at a time.
        layout.move("stack:shop", to: prod.id)
        XCTAssertEqual(layout.folders[0].itemIDs, ["web"])
        XCTAssertEqual(layout.folders[1].itemIDs, ["stack:shop"])
        // Out to the top level.
        layout.move("web", to: nil)
        XCTAssertNil(layout.folder(of: "web"))
        XCTAssertEqual(layout.folders[0].itemIDs, [])
        // Moving into the folder it's already in changes nothing.
        let before = layout
        layout.move("stack:shop", to: prod.id)
        XCTAssertEqual(layout, before)
        // An unknown folder leaves the item where it was.
        layout.move("stack:shop", to: UUID())
        XCTAssertEqual(layout.folder(of: "stack:shop")?.id, prod.id)
    }

    func testStackItemIDsMatchTheListRows() {
        XCTAssertEqual(ContainerFolderLayout.itemID(stack: "shop"), "stack:shop")
        let stack = ContainerListRow.stack(ContainerStackGroup(name: "shop", members: []))
        XCTAssertEqual(ContainerFolderLayout.itemID(stack: "shop"), stack.id)
    }

    func testGroupingKeepsTheGivenOrderAndSortsFoldersByName() throws {
        var layout = ContainerFolderLayout()
        let zed = try layout.addFolder(named: "zed")
        let alpha = try layout.addFolder(named: "Alpha")
        layout.move("worker", to: zed.id)
        layout.move("web", to: zed.id)
        layout.move("stack:shop", to: alpha.id)
        let grouped = layout.grouped(rows, hideEmptyFolders: false)
        XCTAssertEqual(grouped.folders.map(\.folder.name), ["Alpha", "zed"])
        // Inside a folder, the rows keep the order they were given (the table's sort).
        XCTAssertEqual(grouped.folders[1].items.map(\.id), ["web", "worker"])
        XCTAssertEqual(grouped.folders[0].items.map(\.id), ["stack:shop"])
        XCTAssertEqual(grouped.loose.map(\.id), ["db"])
    }

    func testItemsThatNoLongerExistAreIgnored() throws {
        var layout = ContainerFolderLayout()
        let dev = try layout.addFolder(named: "Dev")
        layout.move("gone", to: dev.id)
        layout.move("web", to: dev.id)
        let grouped = layout.grouped(rows, hideEmptyFolders: false)
        XCTAssertEqual(grouped.folders[0].items.map(\.id), ["web"])
        XCTAssertEqual(grouped.loose.map(\.id), ["db", "stack:shop", "worker"])
    }

    func testEmptyFoldersShowUnlessAFilterIsOn() throws {
        var layout = ContainerFolderLayout()
        let dev = try layout.addFolder(named: "Dev")
        _ = try layout.addFolder(named: "Empty")
        layout.move("web", to: dev.id)
        XCTAssertEqual(layout.grouped(rows, hideEmptyFolders: false).folders.map(\.folder.name), ["Dev", "Empty"])
        XCTAssertEqual(layout.grouped(rows, hideEmptyFolders: true).folders.map(\.folder.name), ["Dev"])
        // Filtered down to rows that aren't in Dev: Dev hides too.
        let filtered = [Row(id: "db")]
        XCTAssertEqual(layout.grouped(filtered, hideEmptyFolders: true).folders.map(\.folder.name), [])
    }

    func testDeletingAFolderMovesItsItemsToTheTopLevel() throws {
        var layout = ContainerFolderLayout()
        let dev = try layout.addFolder(named: "Dev")
        layout.move("web", to: dev.id)
        layout.move("stack:shop", to: dev.id)
        layout.deleteFolder(dev.id)
        XCTAssertTrue(layout.folders.isEmpty)
        XCTAssertEqual(layout.grouped(rows, hideEmptyFolders: false).loose.map(\.id), rows.map(\.id))
    }

    func testForgetRemovesDeletedContainers() throws {
        var layout = ContainerFolderLayout()
        let dev = try layout.addFolder(named: "Dev")
        layout.move("web", to: dev.id)
        layout.move("db", to: dev.id)
        XCTAssertTrue(layout.forget(["web"]))
        XCTAssertEqual(layout.folders[0].itemIDs, ["db"])
        XCTAssertFalse(layout.forget(["nothing"]))
    }

    func testMissingItemsAreCountedAndRemovedPerFolder() throws {
        var layout = ContainerFolderLayout()
        let dev = try layout.addFolder(named: "Dev")
        let prod = try layout.addFolder(named: "Prod")
        for id in ["web", "gone", "stack:shop", "stack:old"] { layout.move(id, to: dev.id) }
        layout.move("elsewhere", to: prod.id)
        let known: Set<String> = ["web", "stack:shop"]
        XCTAssertEqual(layout.missingItems(in: dev.id, known: known), ["gone", "stack:old"])
        // Only what the menu listed, and only if still missing at the click: "gone" came back.
        let atClick: Set<String> = ["web", "stack:shop", "gone", "db"]
        XCTAssertTrue(layout.removeMissingItems(in: dev.id, listed: ["gone", "stack:old"], known: atClick))
        XCTAssertEqual(layout.folders[0].itemIDs, ["web", "gone", "stack:shop"])
        // Other folders are left alone.
        XCTAssertEqual(layout.folders[1].itemIDs, ["elsewhere"])
        XCTAssertFalse(layout.removeMissingItems(in: dev.id, listed: ["stack:old"], known: atClick))
        XCTAssertEqual(layout.missingItems(in: UUID(), known: known), [])
    }

    func testFolderItemsAreLooseContainersAndWholeStacks() {
        let items = ContainerFolderLayout.items(for: [
            ContainerModel(id: "web", imageReference: "nginx", state: .running),
            ContainerModel(id: "shop-db", imageReference: "postgres", state: .stopped,
                           configuration: ContainerConfigurationModel(labels: ["com.lada.compose.project": "shop"]))
        ])
        XCTAssertEqual(items, ["web", "stack:shop"])
    }

    func testCollapsedAndCounts() throws {
        var layout = ContainerFolderLayout()
        let dev = try layout.addFolder(named: "Dev")
        layout.setCollapsed(dev.id, true)
        XCTAssertEqual(layout.folders[0].collapsed, true)
        XCTAssertEqual(ContainerFolderLayout.countText(containers: 3), "3 containers")
        XCTAssertEqual(ContainerFolderLayout.countText(containers: 1), "1 container")
        XCTAssertEqual(ContainerFolderLayout.countText(containers: 0), "Empty")
    }

    func testSanitizedKeepsEachItemInOneFolder() {
        let folderID = UUID()
        let layout = ContainerFolderLayout(folders: [
            ContainerFolder(id: folderID, name: "Dev", itemIDs: ["web", "web", "db"]),
            ContainerFolder(id: folderID, name: "Copy", itemIDs: []),
            ContainerFolder(name: "Prod", itemIDs: ["web", "stack:shop"])
        ]).sanitized()
        XCTAssertEqual(layout.folders.map(\.name), ["Dev", "Prod"])
        XCTAssertEqual(layout.folders[0].itemIDs, ["web", "db"])
        XCTAssertEqual(layout.folders[1].itemIDs, ["stack:shop"])
    }

    func testFolderRowIDsNeverCollideWithContainersOrStacks() {
        let folder = ContainerFolder(name: "Dev")
        let row = ContainerListRow.folder(ContainerFolderGroup(folder: folder, rows: []))
        XCTAssertEqual(row.id, "folder:\(folder.id.uuidString)")
        XCTAssertTrue(ContainerListRow.isFolderID(row.id))
        XCTAssertFalse(ContainerListRow.isFolderID("web"))
        XCTAssertFalse(ContainerListRow.isFolderID("stack:shop"))
    }
}

@MainActor
final class ContainerFolderStoreTests: XCTestCase {
    private func tempDir() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("lada-container-folders-\(UUID().uuidString)")
    }

    func testSavesAndLoads() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ContainerFolderStore(url: dir.appendingPathComponent("ContainerFolders.json"))
        XCTAssertEqual(store.load().layout, ContainerFolderLayout())
        XCTAssertNil(store.load().problem)

        let model = ContainerFolderModel(store: store)
        let dev = try XCTUnwrap(model.addFolder(named: "Dev"))
        model.move("web", to: dev.id)
        model.move("stack:shop", to: dev.id)
        model.setCollapsed(dev.id, true)

        let reloaded = ContainerFolderModel(store: store)
        XCTAssertEqual(reloaded.layout.folders.map(\.name), ["Dev"])
        XCTAssertEqual(reloaded.layout.folders.first?.itemIDs, ["web", "stack:shop"])
        XCTAssertEqual(reloaded.layout.folders.first?.collapsed, true)
    }

    func testADamagedFileIsMovedAsideNotOverwritten() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let store = ContainerFolderStore(url: dir.appendingPathComponent("ContainerFolders.json"))
        try Data("{ damaged".utf8).write(to: store.url)

        let model = ContainerFolderModel(store: store)
        XCTAssertEqual(model.layout, ContainerFolderLayout())
        let aside = try FileManager.default.contentsOfDirectory(atPath: dir.path)
            .filter { $0.hasPrefix("ContainerFolders.damaged-") && $0.hasSuffix(".json") }
        XCTAssertEqual(aside.count, 1)
        XCTAssertTrue(model.loadProblem?.contains("container folders") ?? false, model.loadProblem ?? "no problem")
        XCTAssertTrue(model.loadProblem?.contains(aside[0]) ?? false, model.loadProblem ?? "no problem")
        _ = model.addFolder(named: "Dev")
        XCTAssertEqual(try String(contentsOf: dir.appendingPathComponent(aside[0]), encoding: .utf8), "{ damaged")
    }

    func testTheDefaultFileIsNotTheVMFoldersFile() {
        XCTAssertEqual(ContainerFolderStore.defaultURL().lastPathComponent, "ContainerFolders.json")
        XCTAssertNotEqual(ContainerFolderStore.defaultURL(), VMFolderStore.defaultURL())
    }

    func testOnlyKnownItemsCanBeMoved() throws {
        let model = ContainerFolderModel(store: nil)
        model.knownItems = { ["web", "stack:shop"] }
        let dev = try XCTUnwrap(model.addFolder(named: "Dev"))
        model.move("shop-db", to: dev.id)  // a stack member: not movable on its own
        model.move("gone", to: dev.id)
        XCTAssertEqual(model.layout.folders[0].itemIDs, [])
        model.move("stack:shop", to: dev.id)
        XCTAssertEqual(model.layout.folders[0].itemIDs, ["stack:shop"])
        // Taking an item out works even when it no longer exists.
        model.knownItems = { [] }
        model.move("stack:shop", to: nil)
        XCTAssertEqual(model.layout.folders[0].itemIDs, [])
    }

    func testARefusedNameIsReportedAndClearedByTheNextChange() throws {
        let model = ContainerFolderModel(store: nil)
        let dev = try XCTUnwrap(model.addFolder(named: "Dev"))
        XCTAssertNil(model.addFolder(named: "dev"))
        XCTAssertEqual(model.problem, "A folder named “dev” already exists.")
        XCTAssertTrue(model.rename(dev.id, to: "Dev"))
        XCTAssertNil(model.problem)
    }

    /// Opening or cancelling the name prompt clears a refused name, never a save failure.
    func testClearingARefusalKeepsASaveFailure() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let blocker = dir.appendingPathComponent("not-a-folder")
        try Data("x".utf8).write(to: blocker)
        let model = ContainerFolderModel(store: ContainerFolderStore(url: blocker.appendingPathComponent("ContainerFolders.json")))
        XCTAssertNotNil(model.addFolder(named: "Dev"))
        let saveFailure = try XCTUnwrap(model.problem)
        XCTAssertTrue(saveFailure.hasPrefix("Couldn't save the container folders"), saveFailure)
        XCTAssertNil(model.addFolder(named: "dev"))
        XCTAssertTrue(model.problem?.contains("already exists") ?? false)
        model.clearRefusal()
        XCTAssertEqual(model.problem, saveFailure)
        // A no-op change doesn't hide it either.
        model.setCollapsed(UUID(), true)
        XCTAssertEqual(model.problem, saveFailure)
    }

    func testTheMockRuntimeGetsInMemoryContainerFolders() {
        let state = AppState(preferences: AppPreferences(), injectedService: MockContainerRuntimeService())
        XCTAssertNil(state.containerFolders.store)
    }

    func testDeletingAContainerInLadaTakesItOutOfItsFolder() async throws {
        let state = AppState(preferences: AppPreferences(), injectedService: MockContainerRuntimeService())
        await state.refreshAll(isUserInitiated: true)
        let containers = state.containers.filter { $0.composeProject == nil }
        XCTAssertGreaterThanOrEqual(containers.count, 2)
        let first = containers[0], second = containers[1]
        let dev = try XCTUnwrap(state.containerFolders.addFolder(named: "Dev"))
        state.containerFolders.move(first.id, to: dev.id)
        state.containerFolders.move(second.id, to: dev.id)
        XCTAssertEqual(state.containerFolders.layout.folders[0].itemIDs, [first.id, second.id])

        // A redeploy (stack or Dockerfile) replaces the container under the same name: kept.
        try await state.deleteContainer(id: second.id, force: true, keepFolderPlace: true)
        XCTAssertEqual(state.containerFolders.layout.folders[0].itemIDs, [first.id, second.id])

        try await state.deleteContainer(id: first.id, force: true)
        XCTAssertEqual(state.containerFolders.layout.folders[0].itemIDs, [second.id])
    }

    /// Containers removed outside Låda keep their folder entry, so one created again with the same
    /// name returns to its folder; refreshes never change the folders.
    func testContainersRemovedOutsideLadaKeepTheirPlace() async throws {
        let mock = MockContainerRuntimeService()
        let state = AppState(preferences: AppPreferences(), injectedService: mock)
        await state.refreshAll(isUserInitiated: true)
        let target = try XCTUnwrap(state.containers.first { $0.composeProject == nil })
        let dev = try XCTUnwrap(state.containerFolders.addFolder(named: "Dev"))
        state.containerFolders.move(target.id, to: dev.id)
        try await mock.deleteContainer(id: target.id, force: true)
        await state.refreshAll(isUserInitiated: true)
        XCTAssertFalse(state.containers.contains { $0.id == target.id })
        XCTAssertEqual(state.containerFolders.layout.folders[0].itemIDs, [target.id])
    }

    /// Remove Missing Items asks the runtime again: it works with no container left at all, and an
    /// entry whose container came back meanwhile (but Låda's list hasn't caught up) stays.
    func testRemoveMissingItemsChecksAFreshList() async throws {
        let mock = MockContainerRuntimeService()
        let state = AppState(preferences: AppPreferences(), injectedService: mock)
        await state.refreshAll(isUserInitiated: true)
        let target = try XCTUnwrap(state.containers.first { $0.composeProject == nil })
        let dev = try XCTUnwrap(state.containerFolders.addFolder(named: "Dev"))
        state.containerFolders.knownItems = nil   // entries for containers removed outside Låda
        for id in [target.id, "gone", "stack:old"] { state.containerFolders.move(id, to: dev.id) }
        XCTAssertEqual(state.containerFolders.layout.folders[0].itemIDs.count, 3)
        state.containers = []   // Låda's own list is behind: the target still exists
        let removed = try await state.removeMissingFolderItems(in: dev.id, listed: [target.id, "gone", "stack:old"])
        XCTAssertEqual(removed, 2)
        XCTAssertEqual(state.containerFolders.layout.folders[0].itemIDs, [target.id])
        // The count is what really left: a folder gone meanwhile changes nothing.
        let none = try await state.removeMissingFolderItems(in: UUID(), listed: ["x"], known: [])
        XCTAssertEqual(none, 0)
    }

    func testPruneStoppedForgetsOnlyThePrunedContainers() async throws {
        let state = AppState(preferences: AppPreferences(), injectedService: MockContainerRuntimeService())
        await state.refreshAll(isUserInitiated: true)
        let running = try XCTUnwrap(state.containers.first { $0.state == .running && $0.composeProject == nil })
        let stopped = try XCTUnwrap(state.containers.first { $0.state != .running && $0.composeProject == nil })
        let dev = try XCTUnwrap(state.containerFolders.addFolder(named: "Dev"))
        state.containerFolders.move(running.id, to: dev.id)
        state.containerFolders.move(stopped.id, to: dev.id)
        _ = try await state.pruneStoppedContainers()
        XCTAssertEqual(state.containerFolders.layout.folders[0].itemIDs, [running.id])
    }

    /// The prune's candidates come from a fresh list: a container Låda still shows as running
    /// but that has stopped is pruned and forgotten too, and its restart policy goes with it.
    func testPruneStoppedReadsAFreshListAndDropsThePolicies() async throws {
        let mock = MockContainerRuntimeService()
        let state = AppState(preferences: AppPreferences(), injectedService: mock)
        await state.refreshAll(isUserInitiated: true)
        let running = try XCTUnwrap(state.containers.first { $0.state == .running && $0.composeProject == nil })
        let dev = try XCTUnwrap(state.containerFolders.addFolder(named: "Dev"))
        state.containerFolders.move(running.id, to: dev.id)
        state.restartPolicyStore.setPolicy(.onFailure, for: running.id)
        try await mock.stopContainer(id: running.id, timeoutSeconds: 1)  // stopped outside Låda's view
        XCTAssertEqual(state.containers.first { $0.id == running.id }?.state, .running)
        _ = try await state.pruneStoppedContainers()
        XCTAssertEqual(state.containerFolders.layout.folders[0].itemIDs, [])
        XCTAssertNil(state.restartPolicyStore.entries[running.id])
    }

    /// A prune that fails partway still forgets what it removed.
    func testAFailedPruneStillForgetsWhatIsGone() async throws {
        let mock = MockContainerRuntimeService()
        let state = AppState(preferences: AppPreferences(), injectedService: mock)
        await state.refreshAll(isUserInitiated: true)
        let stopped = try XCTUnwrap(state.containers.first { $0.state != .running && $0.composeProject == nil })
        let dev = try XCTUnwrap(state.containerFolders.addFolder(named: "Dev"))
        state.containerFolders.move(stopped.id, to: dev.id)
        mock.failingOperations = ["pruneContainers"]
        // What the prune got through before it failed: gone once the list before the prune is read.
        let id = stopped.id
        mock.afterListSnapshot = { [mock] operation in
            if operation == "listContainers" { try? await mock.deleteContainer(id: id, force: true) }
        }
        do {
            _ = try await state.pruneStoppedContainers()
            XCTFail("The prune should fail")
        } catch {}
        XCTAssertEqual(state.containerFolders.layout.folders[0].itemIDs, [])
    }

    /// A batch delete lists the containers once at the end, not once per stack member.
    func testABulkDeleteListsContainersOnce() async throws {
        let (state, mock) = await stackState()
        let before = mock.recordedOperations.filter { $0 == "listContainers" }.count
        await state.deleteContainers(ids: ["shop-web", "shop-db"])
        let lists = mock.recordedOperations.filter { $0 == "listContainers" }.count - before
        // One for the folders, plus whatever the refresh after the operation does.
        let refreshLists = await refreshListCount(mock)
        XCTAssertEqual(lists, 1 + refreshLists)
    }

    /// How many container lists one refresh after a change makes (measured, not assumed).
    private func refreshListCount(_ mock: MockContainerRuntimeService) async -> Int {
        let probe = AppState(preferences: AppPreferences(), injectedService: mock)
        let before = mock.recordedOperations.filter { $0 == "listContainers" }.count
        await probe.refreshAfterChange()
        return mock.recordedOperations.filter { $0 == "listContainers" }.count - before
    }

    private func stackState() async -> (AppState, MockContainerRuntimeService) {
        let mock = MockContainerRuntimeService()
        func member(_ id: String, _ state: ContainerState) -> ContainerModel {
            ContainerModel(id: id, imageReference: "alpine", state: state,
                           configuration: ContainerConfigurationModel(labels: ["com.lada.compose.project": "shop"]))
        }
        mock.simulatedContainers += [member("shop-web", .running), member("shop-db", .stopped)]
        let state = AppState(preferences: AppPreferences(), injectedService: mock)
        await state.refreshAll(isUserInitiated: true)
        return (state, mock)
    }

    func testDeletingTheLastMemberOfAStackForgetsTheStack() async throws {
        let (state, _) = await stackState()
        let dev = try XCTUnwrap(state.containerFolders.addFolder(named: "Dev"))
        state.containerFolders.move("stack:shop", to: dev.id)
        try await state.deleteContainer(id: "shop-web", force: true)
        XCTAssertEqual(state.containerFolders.layout.folders[0].itemIDs, ["stack:shop"])
        try await state.deleteContainer(id: "shop-db", force: true)
        XCTAssertEqual(state.containerFolders.layout.folders[0].itemIDs, [])
    }

    func testBulkDeletingAWholeStackForgetsTheStack() async throws {
        let (state, _) = await stackState()
        let dev = try XCTUnwrap(state.containerFolders.addFolder(named: "Dev"))
        state.containerFolders.move("stack:shop", to: dev.id)
        await state.deleteContainers(ids: ["shop-web", "shop-db"])
        XCTAssertEqual(state.containerFolders.layout.folders[0].itemIDs, [])
    }

    func testPruneStoppedForgetsAStackWhoseMembersAreAllGone() async throws {
        let (state, _) = await stackState()
        try await state.stopContainer(id: "shop-web")
        await state.refreshAll(isUserInitiated: true)
        let dev = try XCTUnwrap(state.containerFolders.addFolder(named: "Dev"))
        state.containerFolders.move("stack:shop", to: dev.id)
        _ = try await state.pruneStoppedContainers()
        XCTAssertEqual(state.containerFolders.layout.folders[0].itemIDs, [])
    }

    func testARedeployedStackMemberKeepsTheStacksPlace() async throws {
        let (state, _) = await stackState()
        let dev = try XCTUnwrap(state.containerFolders.addFolder(named: "Dev"))
        state.containerFolders.move("stack:shop", to: dev.id)
        try await state.deleteContainer(id: "shop-web", force: true, keepFolderPlace: true)
        try await state.deleteContainer(id: "shop-db", force: true, keepFolderPlace: true)
        XCTAssertEqual(state.containerFolders.layout.folders[0].itemIDs, ["stack:shop"])
    }

    func testBulkDeleteTakesTheDeletedContainersOutOfTheirFolders() async throws {
        let state = AppState(preferences: AppPreferences(), injectedService: MockContainerRuntimeService())
        await state.refreshAll(isUserInitiated: true)
        let target = try XCTUnwrap(state.containers.first { $0.composeProject == nil })
        let dev = try XCTUnwrap(state.containerFolders.addFolder(named: "Dev"))
        state.containerFolders.move(target.id, to: dev.id)
        await state.deleteContainers(ids: [target.id])
        XCTAssertEqual(state.containerFolders.layout.folders[0].itemIDs, [])
    }
}

final class ContainerFolderSelectionTests: XCTestCase {
    private func c(_ id: String) -> ContainerModel { ContainerModel(id: id, imageReference: "alpine", state: .running) }

    private func pick(_ old: Set<String>, _ new: Set<String>, _ visible: [String],
                      arrow: BulkSelection.Arrow?) -> Set<String>? {
        BulkSelection.withoutFolderRows(old: old, new: new, visibleRowIDs: visible, arrow: arrow)
    }

    func testArrowingOntoAFolderStepsOverIt() {
        let f1 = "folder:\(UUID().uuidString)", f2 = "folder:\(UUID().uuidString)"
        // f1 › a, f2 (collapsed or empty), loose b, c
        let visible = [f1, "a", f2, "b", "c"]
        XCTAssertEqual(pick(["a"], [f2], visible, arrow: .down), ["b"])
        XCTAssertEqual(pick(["b"], [f2], visible, arrow: .up), ["a"])
        XCTAssertEqual(pick(["a"], [f1], visible, arrow: .up), ["a"], "nothing above f1")
        XCTAssertEqual(pick(["c"], [f1], ["c", f1], arrow: .down), ["c"], "nothing after the folder")
        // From no selection, or one hidden in a collapsed folder: the arrow's direction decides.
        XCTAssertEqual(pick([], [f1], visible, arrow: .down), ["a"])
        XCTAssertEqual(pick([], [f2], [f1, "a", f2], arrow: .up), ["a"])
        XCTAssertEqual(pick(["hidden"], [f2], visible, arrow: .down), ["b"])
        // Several rows (⌘-clicked, or a stack with its members): the arrow decides, not positions.
        XCTAssertEqual(pick(["a", "c"], [f2], visible, arrow: .down), ["b"])
        XCTAssertEqual(pick(["stack:shop", "shop-web"], [f2], [f1, "stack:shop", "shop-web", f2, "b"], arrow: .down), ["b"])
        // ⇧-arrow: the selection grows past the folder.
        XCTAssertEqual(pick(["a"], ["a", f2], visible, arrow: .down), ["a", "b"])
        // Whichever row the table keeps as its anchor: a ⇧↓ that comes back with the folder again
        // grows past the rows already selected, and a ⇧↑ back over the folder just drops it.
        XCTAssertEqual(pick(["a", "b"], ["a", f2, "b"], visible, arrow: .down), ["a", "b", "c"])
        XCTAssertEqual(pick(["a", "b"], ["a", f2], visible, arrow: .up), ["a"])
        // A collapsed stack's hidden members in the old selection don't make ⇧↓ look like a shrink.
        XCTAssertEqual(pick(["stack:s", "m1", "m2"], ["stack:s", f2], [f1, "stack:s", f2, "b"], arrow: .down), ["stack:s", "b"])
        // Rows hidden in a collapsed folder never come back into the selection.
        XCTAssertEqual(pick(["a", "hidden"], ["a", f2], visible, arrow: .down), ["a", "b"])
        XCTAssertNil(pick(["a"], ["b"], visible, arrow: .down), "no folder: nothing to change")
    }

    /// ⇧↓ from a selected collapsed stack past a folder, through the cascade the list runs next:
    /// the stack stays selected.
    func testAStackStaysSelectedWhenShiftArrowCrossesAFolder() {
        let folder = ContainerFolder(name: "F", collapsed: true)
        let stack = ContainerStackGroup(name: "s", members: [c("m1"), c("m2")])
        let rows: [ContainerListRow] = [.stack(stack), .folder(ContainerFolderGroup(folder: folder, rows: [])), .container(c("b"))]
        let old: Set<String> = ["stack:s", "m1", "m2"]
        let new: Set<String> = ["stack:s", "folder:\(folder.id.uuidString)"]
        let visible = ["stack:s", "folder:\(folder.id.uuidString)", "b"]
        let picked = BulkSelection.withoutFolderRows(old: old, new: new, visibleRowIDs: visible, arrow: .down) ?? new
        XCTAssertEqual(BulkSelection.cascade(from: new, to: picked, rows: rows, collapsedStacks: ["s"]), ["stack:s", "m1", "m2", "b"])
        // Shrinking back over the folder, and ⇧↓ with no folder in between, keep it too.
        let shrunk = BulkSelection.withoutFolderRows(old: ["stack:s", "m1", "m2", "b"], new: ["stack:s", "folder:\(folder.id.uuidString)"],
                                                     visibleRowIDs: visible, arrow: .up) ?? []
        XCTAssertEqual(BulkSelection.cascade(from: ["stack:s", "m1", "m2", "b"], to: shrunk, rows: rows, collapsedStacks: ["s"]),
                       ["stack:s", "m1", "m2"])
        XCTAssertEqual(BulkSelection.cascade(from: old, to: ["stack:s", "b"], rows: rows, collapsedStacks: ["s"]),
                       ["stack:s", "m1", "m2", "b"])
        // Expanded, ⌘-clicking a member off still drops the stack's own selection.
        XCTAssertEqual(BulkSelection.cascade(from: old, to: ["stack:s", "m1"], rows: rows), ["m1"])
    }

    /// Anything but an arrow key (a click, a double-click to rename, type-select) never moves the
    /// selection to another row: a folder alone keeps the earlier selection.
    func testClickingAFolderKeepsTheSelection() {
        let f1 = "folder:\(UUID().uuidString)", f2 = "folder:\(UUID().uuidString)"
        let visible = [f1, "a", f2, "b", "c"]
        XCTAssertEqual(pick(["a"], [f2], visible, arrow: nil), ["a"], "adjacent folder")
        XCTAssertEqual(pick(["c"], [f1], visible, arrow: nil), ["c"])
        XCTAssertEqual(pick([], [f1], visible, arrow: nil), [])
        XCTAssertEqual(pick(["a"], [f1, "b"], visible, arrow: nil), ["b"], "⌘-click with a row: the row stays")
    }

    func testNavigationKeysHaveADirection() {
        XCTAssertEqual(ContainersView.arrowKey(NSEvent.SpecialKey.pageDown), .down)
        XCTAssertEqual(ContainersView.arrowKey(NSEvent.SpecialKey.end), .down)
        XCTAssertEqual(ContainersView.arrowKey(NSEvent.SpecialKey.home), .up)
        XCTAssertEqual(ContainersView.arrowKey(NSEvent.SpecialKey.upArrow), .up)
        XCTAssertNil(ContainersView.arrowKey(NSEvent.SpecialKey.tab))
        XCTAssertNil(ContainersView.arrowKey(nil as NSEvent.SpecialKey?))
    }

    func testFolderItemNamesArePlainWords() {
        XCTAssertEqual(ContainersView.folderItemName("stack:shop"), "stack shop")
        XCTAssertEqual(ContainersView.folderItemName("web"), "web")
    }

    func testVisibleRowIDsFollowWhatIsExpanded() {
        let open = ContainerFolder(name: "B")
        let closed = ContainerFolder(name: "A", collapsed: true)
        let stack = ContainerStackGroup(name: "shop", members: [c("shop-web")])
        let rows: [ContainerListRow] = [
            .folder(ContainerFolderGroup(folder: closed, rows: [.container(c("hidden"))])),
            .folder(ContainerFolderGroup(folder: open, rows: [.stack(stack)])),
            .container(c("loose"))
        ]
        let folderA = "folder:\(closed.id.uuidString)", folderB = "folder:\(open.id.uuidString)"
        XCTAssertEqual(ContainerListRow.visibleRowIDs(in: rows, collapsedStacks: []),
                       [folderA, folderB, "stack:shop", "shop-web", "loose"])
        XCTAssertEqual(ContainerListRow.visibleRowIDs(in: rows, collapsedStacks: ["shop"]),
                       [folderA, folderB, "stack:shop", "loose"])
    }

    func testTheFirstVisibleRowSkipsFoldersAndCollapsedFolders() {
        let closed = ContainerFolder(name: "A", collapsed: true)
        let open = ContainerFolder(name: "B")
        let empty = ContainerFolder(name: "C")
        let rows: [ContainerListRow] = [
            .folder(ContainerFolderGroup(folder: closed, rows: [.container(c("hidden"))])),
            .folder(ContainerFolderGroup(folder: empty, rows: [])),
            .folder(ContainerFolderGroup(folder: open, rows: [.container(c("shown"))])),
            .container(c("loose"))
        ]
        XCTAssertEqual(ContainerListRow.firstVisibleItemID(in: rows), "shown")
        XCTAssertEqual(ContainerListRow.firstVisibleItemID(in: [rows[0], rows[3]]), "loose")
        XCTAssertNil(ContainerListRow.firstVisibleItemID(in: [rows[0]]))
    }
}
