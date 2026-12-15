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
        let presenter = FakeSnapshotWaitPresenter()
        let quit = await AppDelegate.saveAll(service, presenter: presenter)

        XCTAssertTrue(quit)
        XCTAssertEqual(presenter.shown, [[vm.name]])
        XCTAssertEqual(presenter.hidden, 1)
        XCTAssertEqual(presenter.asked, 0)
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

// MARK: - Quit's wait for snapshots: progress, Cancel and the timeout question

@MainActor
private final class FakeSnapshotWaitPresenter: SnapshotWaitPresenter {
    var shown: [[String]] = []
    var hidden = 0
    var cancelRequested = false
    var answers: [SnapshotWaitDecision] = []
    private(set) var asked = 0

    func showProgress(_ names: [String]) { shown.append(names) }
    func hideProgress() { hidden += 1 }
    func askAfterTimeout(_ names: [String]) async -> SnapshotWaitDecision {
        asked += 1
        return answers.isEmpty ? .cancelQuit : answers.removeFirst()
    }
}

@MainActor
final class QuitSnapshotWaitTests: XCTestCase {
    private var service: MockVirtualMachineService!
    private var vm: VMSummary!

    override func setUp() async throws {
        service = MockVirtualMachineService.withSampleMachines(networks: MockVMNetworkService())
        vm = try XCTUnwrap(service.machines.first { $0.state == .running })
        service.simulateSnapshotInProgress(id: vm.id)
    }

    func testCancelInTheProgressWindowCancelsTheQuit() async {
        let presenter = FakeSnapshotWaitPresenter()
        Task {
            try? await Task.sleep(for: .milliseconds(200))
            presenter.cancelRequested = true
        }
        let quit = await AppDelegate.saveAll(service, presenter: presenter, timeout: .seconds(30))
        XCTAssertFalse(quit)
        XCTAssertEqual(service.machine(vm.id)?.state, .saving, "the snapshot goes on")
        XCTAssertEqual(presenter.hidden, 1)
        XCTAssertEqual(presenter.asked, 0)
    }

    func testTimeoutAskedCancelQuitCancels() async {
        let presenter = FakeSnapshotWaitPresenter()
        presenter.answers = [.cancelQuit]
        let quit = await AppDelegate.stopAll(service, grace: .zero, presenter: presenter, timeout: .milliseconds(200))
        XCTAssertFalse(quit)
        XCTAssertEqual(presenter.asked, 1)
        XCTAssertEqual(service.machine(vm.id)?.state, .saving)
    }

    func testTimeoutStopAnywayStopsTheVMWithoutSaving() async {
        let presenter = FakeSnapshotWaitPresenter()
        presenter.answers = [.stopAnyway]
        let quit = await AppDelegate.saveAll(service, presenter: presenter, timeout: .milliseconds(200))
        XCTAssertTrue(quit)
        XCTAssertEqual(service.machine(vm.id)?.state, .stopped)
        XCTAssertEqual(service.machine(vm.id)?.hasSavedState, false)
        XCTAssertEqual(presenter.asked, 1)
    }

    func testKeepWaitingWaitsAnotherRoundThenSaves() async {
        let presenter = FakeSnapshotWaitPresenter()
        presenter.answers = [.keepWaiting]
        let id = vm.id
        let service = service!
        Task {
            try? await Task.sleep(for: .milliseconds(350))
            service.finishSnapshotInProgress(id: id)
        }
        let quit = await AppDelegate.saveAll(service, presenter: presenter, timeout: .milliseconds(250))
        XCTAssertTrue(quit)
        XCTAssertEqual(presenter.asked, 1)
        XCTAssertEqual(service.machine(id)?.hasSavedState, true)
    }

    func testTheTimeoutQuestionSaysTheSnapshotIsLost() {
        let text = SnapshotWaitDecision.timeoutQuestion(["web"])
        XCTAssertTrue(text.message.contains("web"), text.message)
        XCTAssertTrue(text.detail.contains("snapshot") && text.detail.contains("lost"), text.detail)
        XCTAssertEqual(SnapshotWaitDecision.progressText(["web"]), "Waiting for the snapshot of “web” to finish…")
        XCTAssertEqual(SnapshotWaitDecision.progressText(["a", "b"]), "Waiting for the snapshots of “a” and “b” to finish…")
    }
}

// MARK: - A second Quit while the first one waits

@MainActor
final class QuitInFlightTests: XCTestCase {
    func testASecondQuitWhileTheFirstWaitsIsRefusedAndRepliedOnce() async throws {
        let service = MockVirtualMachineService.withSampleMachines(networks: MockVMNetworkService())
        XCTAssertFalse(service.activeMachines.isEmpty)
        let inFlight = QuitInFlight()
        var asked = 0
        var replies: [Bool] = []
        var release: CheckedContinuation<Void, Never>?
        func quit() -> NSApplication.TerminateReply {
            AppDelegate.terminateReply(service, inFlight: inFlight,
                                       ask: { _ in asked += 1; return .save },
                                       settle: { _ in
                                           await withCheckedContinuation { release = $0 }
                                           return true
                                       },
                                       reply: { replies.append($0) })
        }

        XCTAssertEqual(quit(), .terminateLater)
        while release == nil { await Task.yield() }
        XCTAssertEqual(quit(), .terminateCancel, "a second Quit while waiting")
        XCTAssertEqual(asked, 1, "no second Save / Stop question")
        release?.resume()
        while replies.isEmpty { await Task.yield() }
        XCTAssertEqual(replies, [true])
        XCTAssertFalse(inFlight.active)
    }

    func testCancellingTheQuestionEndsTheQuit() {
        let service = MockVirtualMachineService.withSampleMachines(networks: MockVMNetworkService())
        let inFlight = QuitInFlight()
        let reply = AppDelegate.terminateReply(service, inFlight: inFlight, ask: { _ in .cancel },
                                               settle: { _ in true }, reply: { _ in XCTFail("no reply after Cancel") })
        XCTAssertEqual(reply, .terminateCancel)
        XCTAssertFalse(inFlight.active)
    }

    func testAnUpdateWhileAQuitWaitsIsRefused() async {
        let service = MockVirtualMachineService.withSampleMachines(networks: MockVMNetworkService())
        let inFlight = QuitInFlight()
        XCTAssertTrue(inFlight.begin())
        let ok = await AppDelegate.prepareActiveMachinesForUpdate(service, inFlight: inFlight)
        XCTAssertFalse(ok)
        XCTAssertTrue(inFlight.active, "the waiting quit still owns it")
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
        let clock: @Sendable () -> Date = { Date(timeIntervalSince1970: 1_798_761_602) }
        let first = ActivityAuditLog(storage: FileActivityLogStorage(folder: folder), user: "a", version: "1", home: "/Users/a",
                                     clock: clock)
        let second = ActivityAuditLog(storage: FileActivityLogStorage(folder: folder), user: "b", version: "1", home: "/Users/b",
                                      clock: clock)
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

// MARK: - A month file dated in the future (the Mac's clock was set ahead)

final class ActivityFutureMonthTests: XCTestCase {
    private var folder: URL!
    // 2026-12-13T12:00:00Z and 2027-06-01T12:00:00Z.
    private let today = Date(timeIntervalSince1970: 1_797_163_200)
    private let ahead = Date(timeIntervalSince1970: 1_811_851_200)

    override func setUp() {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("lada-activity-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: folder)
    }

    private func log(at date: Date) -> ActivityAuditLog {
        ActivityAuditLog(storage: FileActivityLogStorage(folder: folder), user: "a", version: "1", home: "/Users/a",
                         clock: { date })
    }

    private func record(_ title: String, at date: Date) async {
        let log = log(at: date)
        log.append(ActivityEvent(timestamp: date, category: "Images", title: title, detail: ""))
        await log.flush()
    }

    func testEntriesAfterTheClockIsFixedGoIntoThisMonthAndStillVerify() async throws {
        await record("before", at: today)
        await record("clock ahead 1", at: ahead)
        await record("clock ahead 2", at: ahead)
        await record("fixed 1", at: today)
        await record("fixed 2", at: today)

        let storage = FileActivityLogStorage(folder: folder)
        XCTAssertEqual(try storage.months(), ["2026-12", "2027-06"])
        XCTAssertEqual(try storage.lines(month: "2027-06").count, 2, "later entries aren't captured by the future file")
        // Every line follows the one written before it, but a file dated in the future is never "intact".
        let result = await log(at: today).verify()
        XCTAssertEqual(result, .futureDated(files: ["activity-2027-06.jsonl"], entries: 5))
        XCTAssertFalse(result.isIntact)
        XCTAssertTrue(result.message.contains("activity-2027-06.jsonl"), result.message)
    }

    func testRightAfterTheClockIsFixedTheFutureFileIsNamed() async {
        await record("before", at: today)
        await record("clock ahead", at: ahead)
        let result = await log(at: today).verify()
        XCTAssertEqual(result, .futureDated(files: ["activity-2027-06.jsonl"], entries: 2))
    }

    func testAllFilesFutureDatedIsNotIntact() async {
        await record("first", at: ahead)
        await record("second", at: ahead)
        await record("clock back", at: today)
        let result = await log(at: today).verify()
        XCTAssertFalse(result.isIntact, "\(result)")
    }

    func testARenamedToFutureFileWithAnEditedTailIsNotIntact() async throws {
        await record("one", at: today)
        await record("two", at: today)
        await record("three", at: today)
        let fm = FileManager.default
        try fm.moveItem(at: folder.appendingPathComponent("activity-2026-12.jsonl"),
                        to: folder.appendingPathComponent("activity-2027-06.jsonl"))
        await record("after the rename", at: today)
        let url = folder.appendingPathComponent("activity-2027-06.jsonl")
        let text = try String(contentsOf: url, encoding: .utf8).replacingOccurrences(of: "three", with: "THREE")
        try text.write(to: url, atomically: true, encoding: .utf8)
        let result = await log(at: today).verify()
        guard case .broken = result else { return XCTFail("\(result)") }
    }

    func testAnUntouchedRenamedToFutureFileIsStillNotIntact() async throws {
        await record("one", at: today)
        await record("two", at: today)
        try FileManager.default.moveItem(at: folder.appendingPathComponent("activity-2026-12.jsonl"),
                                         to: folder.appendingPathComponent("activity-2027-06.jsonl"))
        await record("after the rename", at: today)
        let result = await log(at: today).verify()
        XCTAssertEqual(result, .futureDated(files: ["activity-2027-06.jsonl"], entries: 3))
    }

    func testANormalMonthRolloverIsIntact() async {
        let lastOfNovember = Date(timeIntervalSince1970: 1_796_083_199)   // 2026-11-30T23:59:59Z
        await record("november", at: lastOfNovember)
        await record("december 1", at: today)
        await record("december 2", at: today)
        let result = await log(at: today).verify()
        XCTAssertEqual(result, .intact(entries: 3))
    }

    func testAChainStartedAgainIsDetected() async throws {
        await record("first ever", at: today)
        await record("second", at: today)
        // Replace the whole log with a new chain (the head and every file), keeping the genesis.
        let storage = FileActivityLogStorage(folder: folder)
        try storage.deleteMonth("2026-12")
        try FileManager.default.removeItem(at: folder.appendingPathComponent("activity-head"))
        await record("forged first", at: today)
        let result = await log(at: today).verify()
        guard case .broken = result else { return XCTFail("\(result)") }
    }

    func testDeleteLogStartsANewGenesis() async throws {
        await record("first", at: today)
        try await log(at: today).deleteAll()
        await record("new first", at: today)
        let result = await log(at: today).verify()
        XCTAssertEqual(result, .intact(entries: 1))
    }

    func testALogFromBeforeTheGenesisFileGetsOneFromItsFirstEntry() async throws {
        await record("first", at: today)
        await record("second", at: today)
        try FileManager.default.removeItem(at: folder.appendingPathComponent("activity-genesis"))
        await record("third", at: today)
        let storage = FileActivityLogStorage(folder: folder)
        let first = try XCTUnwrap(storage.lines(month: "2026-12").first)
        XCTAssertEqual(storage.readGenesis(), ActivityAuditLog.hash(first))
        let result = await log(at: today).verify()
        XCTAssertEqual(result, .intact(entries: 3))
    }

    func testAHeadOneBehindAFutureFileIsRepaired() async throws {
        await record("before", at: today)
        await record("clock ahead", at: ahead)
        await record("fixed 1", at: today)
        // Låda stopped after writing "fixed 1", before the head: the head is one entry behind, and
        // that entry is in this month's file, not the newest-named one.
        let storage = FileActivityLogStorage(folder: folder)
        let ahead = try XCTUnwrap(storage.lines(month: "2027-06").first)
        try storage.writeHead(ActivityAuditLog.hash(ahead))
        await record("fixed 2", at: today)
        let result = await log(at: today).verify()
        XCTAssertEqual(result, .futureDated(files: ["activity-2027-06.jsonl"], entries: 4))
    }

    func testAnEditedEntryInAFutureFileIsReported() async throws {
        await record("before", at: today)
        await record("clock ahead 1", at: ahead)
        await record("clock ahead 2", at: ahead)
        await record("fixed", at: today)
        let url = folder.appendingPathComponent("activity-2027-06.jsonl")
        let text = try String(contentsOf: url, encoding: .utf8).replacingOccurrences(of: "clock ahead 1", with: "clock ahead X")
        try text.write(to: url, atomically: true, encoding: .utf8)
        let result = await log(at: today).verify()
        guard case .broken(let file, let line, _) = result else { return XCTFail("\(result)") }
        XCTAssertEqual(file, "activity-2027-06.jsonl")
        XCTAssertEqual(line, 2)
    }

    func testActivityNotesAFutureDatedFileOnce() async {
        await record("before", at: today)
        await record("clock ahead", at: ahead)
        let log = log(at: today)
        _ = await log.page(filter: ActivityLogFilter())
        let problem = await log.readProblem()
        XCTAssertEqual(problem?.components(separatedBy: "activity-2027-06.jsonl").count, 2, problem ?? "no note")
        XCTAssertTrue(problem?.contains("clock") == true, problem ?? "")
    }

    func testPruneDeletesOldFilesButNeverTheFutureDatedNewestOne() async throws {
        let old = Date(timeIntervalSince1970: 1_768_478_400)   // 2026-01-15
        await record("old", at: old)
        await record("clock ahead", at: ahead)
        await record("fixed", at: today)
        let deleted = await log(at: today).prune(retention: .days90, now: today)
        XCTAssertEqual(deleted, ["2026-01"])
        XCTAssertEqual(try FileActivityLogStorage(folder: folder).months(), ["2026-12", "2027-06"])
    }
}

// MARK: - Retention cuts are recorded, so Verify tells them from entries removed by hand

final class ActivityRetentionCutTests: XCTestCase {
    private var folder: URL!
    // 12:00 UTC on 2026-11-15, 2026-12-10, 2027-01-20, 2027-02-10 and 2027-02-15.
    private let nov = Date(timeIntervalSince1970: 1_794_744_000)
    private let dec = Date(timeIntervalSince1970: 1_796_904_000)
    private let jan = Date(timeIntervalSince1970: 1_800_446_400)
    private let feb = Date(timeIntervalSince1970: 1_802_260_800)
    private let later = Date(timeIntervalSince1970: 1_802_692_800)

    override func setUp() {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("lada-activity-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: folder)
    }

    private func log(at date: Date) -> ActivityAuditLog {
        ActivityAuditLog(storage: FileActivityLogStorage(folder: folder), user: "a", version: "1", home: "/Users/a",
                         clock: { date })
    }

    private func record(_ title: String, at date: Date) async {
        let log = log(at: date)
        log.append(ActivityEvent(timestamp: date, category: "Images", title: title, detail: ""))
        await log.flush()
    }

    /// The re-review's sim.py: Nov n1 n2, Dec d1 d2, clock ahead → Feb e1 e2, clock back → Dec d3,
    /// then Jan j1. Retention deletes Nov and Dec, which both later files point into.
    func testPruningAMonthThatALaterFilePointsIntoStaysIntact() async throws {
        await record("n1", at: nov)
        await record("n2", at: nov)
        await record("d1", at: dec)
        await record("d2", at: dec)
        await record("e1", at: feb)
        await record("e2", at: feb)
        await record("d3", at: dec)
        await record("j1", at: jan)
        XCTAssertEqual(try FileActivityLogStorage(folder: folder).months(), ["2026-11", "2026-12", "2027-01", "2027-02"])
        let before = await log(at: later).verify()
        XCTAssertEqual(before, .intact(entries: 8))

        let deleted = await log(at: later).prune(retention: .days30, now: later)
        XCTAssertEqual(deleted, ["2026-11", "2026-12"])
        let after = await log(at: later).verify()
        XCTAssertEqual(after, .intact(entries: 3))

        await record("f1", at: later)
        let next = await log(at: later).verify()
        XCTAssertEqual(next, .intact(entries: 4))
    }

    func testDeletingTheOldestFileByHandIsReported() async throws {
        await record("n1", at: nov)
        await record("n2", at: nov)
        await record("d1", at: dec)
        try FileActivityLogStorage(folder: folder).deleteMonth("2026-11")
        let result = await log(at: dec).verify()
        guard case .broken(let file, let line, _) = result else { return XCTFail("\(result)") }
        XCTAssertEqual(file, "activity-2026-12.jsonl")
        XCTAssertEqual(line, 1)
    }

    func testDeletingTheFirstLinesByHandIsReported() async throws {
        await record("n1", at: nov)
        await record("n2", at: nov)
        await record("n3", at: nov)
        let url = folder.appendingPathComponent("activity-2026-11.jsonl")
        let lines = try String(contentsOf: url, encoding: .utf8).split(separator: "\n")
        try (lines.dropFirst(2).joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
        let result = await log(at: nov).verify()
        guard case .broken = result else { return XCTFail("\(result)") }
    }

    func testRemovingTheEndOfASegmentAfterARetentionCutIsReported() async throws {
        await record("n1", at: nov)
        await record("d1", at: dec)
        await record("d2", at: dec)
        await record("e1", at: feb)
        await record("e2", at: feb)
        await record("d3", at: dec)
        await record("j1", at: jan)
        _ = await log(at: later).prune(retention: .days30, now: later)
        // e2 ends its part of the chain (d3, after it, went with December): remove e2 by hand.
        let url = folder.appendingPathComponent("activity-2027-02.jsonl")
        let lines = try String(contentsOf: url, encoding: .utf8).split(separator: "\n")
        try (lines.dropLast().joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
        let result = await log(at: later).verify()
        guard case .broken = result else { return XCTFail("\(result)") }
    }

    func testPruningEverythingThenWritingStaysIntact() async {
        await record("n1", at: nov)
        await record("n2", at: nov)
        _ = await log(at: later).prune(retention: .days30, now: later)
        await record("after", at: later)
        let result = await log(at: later).verify()
        XCTAssertEqual(result, .intact(entries: 1))
    }

    func testALogPrunedBeforeTheRecordExistedStillVerifies() async throws {
        await record("n1", at: nov)
        await record("d1", at: dec)
        await record("d2", at: dec)
        // Pruned by an older Låda: the file is gone and there is no record of the cut.
        let storage = FileActivityLogStorage(folder: folder)
        try storage.deleteMonth("2026-11")
        try FileManager.default.removeItem(at: folder.appendingPathComponent("activity-pruned"))
        let result = await log(at: dec).verify()
        XCTAssertEqual(result, .intact(entries: 2))
        await record("d3", at: dec)
        let next = await log(at: dec).verify()
        XCTAssertEqual(next, .intact(entries: 3))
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

// MARK: - Second branch review: audit log edge cases

/// Memory storage whose first append fails (a full disk, say).
private final class FailingFirstAppendStorage: ActivityLogStorage {
    let inner = MemoryActivityLogStorage()
    var failNext = true
    var location: URL? { nil }
    func months() throws -> [String] { try inner.months() }
    func lines(month: String) throws -> [Data] { try inner.lines(month: month) }
    func append(line: String, month: String) throws {
        if failNext { failNext = false; throw CocoaError(.fileWriteOutOfSpace) }
        try inner.append(line: line, month: month)
    }
    func withLock<T>(_ body: () throws -> T) throws -> T { try body() }
    func withSharedLock<T>(_ body: () -> T) -> T { body() }
    func deleteMonth(_ month: String) throws { try inner.deleteMonth(month) }
    func readHead() -> String? { inner.readHead() }
    func writeHead(_ hash: String) throws { try inner.writeHead(hash) }
    func readGenesis() -> String? { inner.readGenesis() }
    func writeGenesis(_ hash: String) throws { try inner.writeGenesis(hash) }
    func readCuts() throws -> ActivityRetentionCuts? { try inner.readCuts() }
    func writeCuts(_ cuts: ActivityRetentionCuts) throws { try inner.writeCuts(cuts) }
    func deleteAll() throws { try inner.deleteAll() }
}

final class ActivityLogEdgeCaseTests: XCTestCase {
    private var folder: URL!
    private let today = Date(timeIntervalSince1970: 1_797_163_200)   // 2026-12-13
    private let ahead = Date(timeIntervalSince1970: 1_811_851_200)   // 2027-06-01

    override func setUp() {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("lada-activity-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: folder)
    }

    private func log(at date: Date) -> ActivityAuditLog {
        ActivityAuditLog(storage: FileActivityLogStorage(folder: folder), user: "a", version: "1", home: "/Users/a",
                         clock: { date })
    }

    private func record(_ title: String, at date: Date) async {
        let log = log(at: date)
        log.append(ActivityEvent(timestamp: date, category: "Images", title: title, detail: ""))
        await log.flush()
    }

    /// I2: a first write that fails must not leave the genesis of a line that was never stored.
    func testAFailedFirstWriteDoesntRecordItsGenesis() async {
        let storage = FailingFirstAppendStorage()
        let now = today
        let log = ActivityAuditLog(storage: storage, user: "a", version: "1", home: "/Users/a", clock: { now })
        log.append(ActivityEvent(timestamp: today, category: "Images", title: "lost", detail: ""))
        await log.flush()
        let problem = await log.writeProblem()
        XCTAssertNotNil(problem)
        XCTAssertNil(storage.readGenesis())
        log.append(ActivityEvent(timestamp: today, category: "Images", title: "stored", detail: ""))
        await log.flush()
        let result = await log.verify()
        XCTAssertEqual(result, .intact(entries: 1))
    }

    /// I3: Låda 1.31.1–1.31.3 continued the chain from this month's last entry after a clock set
    /// ahead was fixed, so two entries share a `prev` (one of them in the future-dated file).
    private func line(_ title: String, prev: String, at date: Date) throws -> String {
        let entry = ActivityLogEntry(id: UUID(), correlationID: "c", timestamp: date, startedAt: date, category: "Images",
                                     title: title, detail: "", redactedCommand: nil, outcome: .success, durationMs: nil,
                                     user: "a", version: "1.31.3", prev: prev)
        return String(decoding: try ActivityAuditLog.encoder().encode(entry), as: UTF8.self)
    }

    /// Any fork (two entries following the same one) is a change, also the shape unreleased 1.31
    /// test builds wrote after a clock set ahead was fixed (one side in a future-dated file).
    func testAForkIsReportedEvenWithOneSideInAFutureDatedFile() async throws {
        let storage = FileActivityLogStorage(folder: folder)
        let a = try line("before", prev: "", at: today)
        let f1 = try line("clock ahead 1", prev: ActivityAuditLog.hash(a), at: ahead)
        let f2 = try line("clock ahead 2", prev: ActivityAuditLog.hash(f1), at: ahead)
        let b = try line("fixed", prev: ActivityAuditLog.hash(a), at: today)
        try storage.append(line: a, month: "2026-12")
        try storage.append(line: f1, month: "2027-06")
        try storage.append(line: f2, month: "2027-06")
        try storage.append(line: b, month: "2026-12")
        try storage.writeHead(ActivityAuditLog.hash(b))

        let before = await log(at: today).verify()
        guard case .broken = before else { return XCTFail("\(before)") }
        await record("after the upgrade", at: today)
        let recorded = try FileActivityLogStorage(folder: folder).readCuts()
        XCTAssertEqual(recorded?.text.contains("fork"), false)
        let after = await log(at: today).verify()
        guard case .broken = after else { return XCTFail("\(after)") }
    }

    func testAForkInOneFileIsReported() async throws {
        let storage = FileActivityLogStorage(folder: folder)
        let a = try line("first", prev: "", at: today)
        let b = try line("one side", prev: ActivityAuditLog.hash(a), at: today)
        let c = try line("other side", prev: ActivityAuditLog.hash(a), at: today)
        try storage.append(line: a, month: "2026-12")
        try storage.append(line: b, month: "2026-12")
        try storage.append(line: c, month: "2026-12")
        try storage.writeHead(ActivityAuditLog.hash(c))
        let result = await log(at: today).verify()
        guard case .broken(let file, let line, _) = result else { return XCTFail("\(result)") }
        XCTAssertEqual(file, "activity-2026-12.jsonl")
        XCTAssertEqual(line, 3)
    }

    /// N1: an unreadable `activity-pruned` is reported and never overwritten.
    func testAnUnreadableCutsRecordIsReportedNotReplaced() async throws {
        await record("one", at: today)
        let cuts = folder.appendingPathComponent("activity-pruned")
        try FileManager.default.removeItem(at: cuts)
        try FileManager.default.createDirectory(at: cuts, withIntermediateDirectories: true)
        await record("two", at: today)
        var isDirectory: ObjCBool = false
        XCTAssertTrue(FileManager.default.fileExists(atPath: cuts.path, isDirectory: &isDirectory) && isDirectory.boolValue)
        let result = await log(at: today).verify()
        guard case .unreadable(let file, _) = result else { return XCTFail("\(result)") }
        XCTAssertEqual(file, "activity-pruned")
    }

    /// N3: with no head, the chain goes on from the entry nothing follows, not the newest-named file's.
    func testWithoutAHeadTheChainGoesOnFromItsTrueEnd() async throws {
        await record("before", at: today)
        await record("clock ahead", at: ahead)
        await record("fixed", at: today)
        try FileManager.default.removeItem(at: folder.appendingPathComponent("activity-head"))
        await record("next", at: today)
        let result = await log(at: today).verify()
        XCTAssertEqual(result, .futureDated(files: ["activity-2027-06.jsonl"], entries: 4))
    }
}

// MARK: - Second branch review: vulnerable images and internal networks

@MainActor
final class VulnerableLabEntryPointTests: XCTestCase {
    private func makeState(_ mock: MockContainerRuntimeService) async -> AppState {
        let preferences = AppPreferences()
        preferences.hasCompletedFirstLaunchSetup = true
        let state = AppState(preferences: preferences, injectedService: mock)
        await state.refreshAll(isUserInitiated: false)
        return state
    }

    private func request(_ image: String, network: String = "default") -> ContainerCreateRequest {
        var request = ContainerCreateRequest(imageReference: image, cpus: 2, memoryMB: 1024)
        request.networkName = network
        return request
    }

    func testLabImagesAreKnownFromTheirReference() {
        for reference in ["bkimminich/juice-shop", "bkimminich/juice-shop:v20.5.0", "docker.io/bkimminich/juice-shop:latest",
                          "index.docker.io/BKimminich/juice-shop@sha256:abc", "ghcr.io/digininja/dvwa:5c41a21"] {
            XCTAssertTrue(VulnerableLab.isVulnerable(imageReference: reference), reference)
        }
        for reference in ["nginx:1.29", "docker.io/library/nginx", "juice-shop", "example.com/bkimminich/juice-shop", ""] {
            XCTAssertFalse(VulnerableLab.isVulnerable(imageReference: reference), reference)
        }
    }

    /// I4: Run from Images (or Duplicate, Containers → New, the Dockerfile editor) gets the lab rule too.
    func testRunFromImagesPutsALabImageOnTheInternalNetwork() async {
        let mock = MockContainerRuntimeService()
        let state = await makeState(mock)
        await state.presentCreateContainer(with: request("docker.io/bkimminich/juice-shop:latest"))?.value
        XCTAssertTrue(state.showCreateContainerSheet)
        XCTAssertTrue(state.createContainerRequiresInternalNetwork)
        XCTAssertEqual(state.createContainerInitialRequest?.networkName, VulnerableLab.networkName)
        XCTAssertEqual(mock.recordedOperations.filter { $0 == "createNetwork:lada-lab" }.count, 1)
    }

    /// I1: the next Create sheet doesn't inherit the lab's rule or problem.
    func testAnotherCreateAfterALabResetsTheRule() async {
        let mock = MockContainerRuntimeService()
        let state = await makeState(mock)
        await state.presentCreateContainer(with: request("bkimminich/juice-shop"))?.value
        state.createContainerSheetDismissed()
        XCTAssertFalse(state.createContainerRequiresInternalNetwork)
        XCTAssertNil(state.createContainerProblem)
        state.createContainerRequiresInternalNetwork = true
        state.createContainerProblem = "left over"
        await state.presentCreateContainer(with: nil)?.value
        XCTAssertFalse(state.createContainerRequiresInternalNetwork)
        XCTAssertNil(state.createContainerProblem)
    }

    /// I4: whatever path reached it, a lab image never starts on an open network.
    func testDeployRefusesALabImageOnAnOpenNetwork() async {
        let mock = MockContainerRuntimeService()
        let state = await makeState(mock)
        await state.buildAndDeployContainer(request: request("bkimminich/juice-shop:v20.5.0"), onProgressLine: { _ in })
        XCTAssertFalse(mock.recordedOperations.contains { $0.hasPrefix("createOrRunContainer:") }, "\(mock.recordedOperations)")
        XCTAssertNotNil(state.activeError)
        XCTAssertNotNil(VulnerableLab.createProblem(request: request("bkimminich/juice-shop"), networks: state.networks))
        XCTAssertNil(VulnerableLab.createProblem(request: request("nginx:1.29"), networks: state.networks))
    }

    /// N2: two Deploys at once create the lab network once and neither reports a failure.
    func testTwoLabDeploysAtOnceShareOneNetworkCreate() async {
        let mock = MockContainerRuntimeService()
        let state = await makeState(mock)
        async let first = state.prepareVulnerableLabNetwork()
        async let second = state.prepareVulnerableLabNetwork()
        let results = await [first, second]
        XCTAssertEqual(results.map(\.problem), [nil, nil])
        XCTAssertEqual(mock.recordedOperations.filter { $0 == "createNetwork:lada-lab" }.count, 1)
    }
}

@MainActor
final class StackVulnerableImageTests: XCTestCase {
    private func start(_ yaml: String) async -> (MockContainerRuntimeService, StackWorkspace) {
        let mock = MockContainerRuntimeService()
        let preferences = AppPreferences()
        preferences.hasCompletedFirstLaunchSetup = true
        let state = AppState(preferences: preferences, injectedService: mock)
        await state.refreshAll(isUserInitiated: false)
        let work = StackWorkspace()
        work.yamlText = yaml
        await work.start(appState: state)
        return (mock, work)
    }

    func testAVulnerableImageInAnOpenStackStartsNothing() async {
        let (mock, work) = await start("name: mine\nservices:\n  shop:\n    image: bkimminich/juice-shop:latest\n  web:\n    image: nginx:1.29\n")
        XCTAssertFalse(mock.recordedOperations.contains { $0.hasPrefix("createOrRunContainer:") }, "\(work.consoleLines)")
        XCTAssertTrue(work.consoleLines.contains { $0.contains("shop") && $0.contains("internal") }, "\(work.consoleLines)")
    }

    func testAVulnerableImageInAnInternalStackStarts() async {
        let yaml = "name: mine\nservices:\n  shop:\n    image: bkimminich/juice-shop:latest\nnetworks:\n  default:\n    internal: true\n"
        let (mock, work) = await start(yaml)
        XCTAssertTrue(mock.recordedOperations.contains { $0.hasPrefix("createOrRunContainer:") }, "\(work.consoleLines)")
    }

    func testAnOrdinaryOpenStackStillStarts() async {
        let (mock, work) = await start("name: mine\nservices:\n  web:\n    image: nginx:1.29\n")
        XCTAssertTrue(mock.recordedOperations.contains { $0.hasPrefix("createOrRunContainer:") }, "\(work.consoleLines)")
    }
}

final class ComposeInternalNetworkTests: XCTestCase {
    private let base = "services:\n  app:\n    image: nginx:1.29\nnetworks:\n"

    func testTheFlowMappingFormIsRead() {
        XCTAssertTrue(ComposeParser.parse(yaml: base + "  default: {internal: true}\n").usesInternalNetwork)
        XCTAssertTrue(ComposeParser.parse(yaml: base + "  default: { driver: bridge, internal: true }\n").usesInternalNetwork)
        XCTAssertFalse(ComposeParser.parse(yaml: base + "  default: {internal: false}\n").usesInternalNetwork)
    }

    func testMixedInternalAndOpenNetworksAreRefused() {
        let mixed = ComposeParser.parse(yaml: base + "  default:\n    internal: true\n  web: {}\n")
        XCTAssertFalse(mixed.usesInternalNetwork)
        XCTAssertNotNil(mixed.mixedInternalNetworksProblem)
        XCTAssertNil(ComposeParser.parse(yaml: base + "  default:\n    internal: true\n").mixedInternalNetworksProblem)
        XCTAssertNil(ComposeParser.parse(yaml: base + "  default: {}\n").mixedInternalNetworksProblem)
    }

    @MainActor
    func testAMixedStackStartsNothing() async {
        let mock = MockContainerRuntimeService()
        let preferences = AppPreferences()
        preferences.hasCompletedFirstLaunchSetup = true
        let state = AppState(preferences: preferences, injectedService: mock)
        await state.refreshAll(isUserInitiated: false)
        let work = StackWorkspace()
        work.yamlText = "name: mix\n" + base + "  default:\n    internal: true\n  web: {}\n"
        await work.start(appState: state)
        XCTAssertFalse(mock.recordedOperations.contains { $0.hasPrefix("createOrRunContainer:") }, "\(work.consoleLines)")
        XCTAssertFalse(mock.recordedOperations.contains { $0.hasPrefix("createNetwork:") }, "\(work.consoleLines)")
    }
}

// MARK: - Quick Install review: completion marker, reserved names, profiles, staging

private let qiHash = "$6$saltstring$svn8UoSVapNtMuq1ukKS4tPQd8iKwSMHWjl/O817G3uBnIFNjnQJuesI68u4OTLiBFdcbYEdFCoEOfaS35inz1"
private let qiKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGZha2VrZXlmYWtla2V5ZmFrZWtleWZha2VrZXk lada@mac" // secret-scan:allow
private let qiVMID = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
private let qiDefaults = QuickInstallHostDefaults(timeZone: "UTC", locale: "en_US.UTF-8", keyboard: "us")

private func qiSeedText(_ profile: QuickInstallProfile) throws -> String {
    let request = QuickInstallRequest(vmID: qiVMID, vmName: "web", username: "zeta", passwordHash: qiHash,
                                      ladaPublicKey: qiKey, profile: profile)
    return try QuickInstallGenerator.seed(for: request, defaults: qiDefaults).files[0].contents
}

/// I1: only the installer's own completion marker finishes a Quick Install.
final class QuickInstallCompletionMarkerTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("lada-qi-status-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: folder) }

    func testAGuestStopWithoutTheMarkerKeepsTheInstaller() {
        var config = VMConfigTests.linux()
        config.quickInstallSeed = true
        XCTAssertTrue(LiveVirtualMachineService.finishesQuickInstall(config, markerFound: true))
        XCTAssertFalse(LiveVirtualMachineService.finishesQuickInstall(config, markerFound: false))
        config.quickInstallSeed = false
        XCTAssertFalse(LiveVirtualMachineService.finishesQuickInstall(config, markerFound: true))
    }

    func testTheStatusDiskStartsWaitingAndReadsTheMarker() throws {
        let url = folder.appendingPathComponent("QuickInstallStatus.img")
        try QuickInstallStatusDisk.prepare(at: url)
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        XCTAssertEqual((attributes[.size] as? NSNumber)?.intValue, QuickInstallStatusDisk.size)
        XCTAssertTrue(try Data(contentsOf: url).starts(with: Data("LADA-QI-WAITING\n".utf8)))
        XCTAssertFalse(QuickInstallStatusDisk.isFinished(at: url, vmID: qiVMID))

        // What the guest's command writes: the marker over the first bytes, the rest untouched.
        let handle = try FileHandle(forWritingTo: url)
        try handle.write(contentsOf: Data("LADA-QI-DONE-\(qiVMID.uuidString.lowercased())\n".utf8))
        try handle.close()
        XCTAssertTrue(QuickInstallStatusDisk.isFinished(at: url, vmID: qiVMID))
        XCTAssertFalse(QuickInstallStatusDisk.isFinished(at: url, vmID: UUID()), "another VM's marker doesn't count")
        try QuickInstallStatusDisk.prepare(at: url)
        XCTAssertTrue(QuickInstallStatusDisk.isFinished(at: url, vmID: qiVMID), "an existing disk is left as it is")
        XCTAssertFalse(QuickInstallStatusDisk.isFinished(at: folder.appendingPathComponent("missing.img"), vmID: qiVMID))
    }

    private func quickInstallBundle(marker: Bool, name: String = "qi") throws -> (VMBundle, VMConfig) {
        var config = VMConfigTests.linux()
        config.id = name == "qi" ? qiVMID : UUID()
        config.installerPath = "/tmp/installer.iso"
        config.quickInstallSeed = true
        let bundle = VMBundle(url: folder.appendingPathComponent("\(name).ladavm", isDirectory: true))
        try bundle.create(config)
        try Data("seed".utf8).write(to: bundle.quickInstallSeedURL)
        try QuickInstallStatusDisk.prepare(at: bundle.quickInstallStatusURL)
        if marker {
            let handle = try FileHandle(forWritingTo: bundle.quickInstallStatusURL)
            try handle.write(contentsOf: Data("LADA-QI-DONE-\(config.id.uuidString.lowercased())\n".utf8))
            try handle.close()
        }
        return (bundle, config)
    }

    /// Every cold boot (also the fallback after a failed restore) checks the status disk first.
    func testAColdBootFinishesOrResetsFirst() throws {
        let (bundle, config) = try quickInstallBundle(marker: true)
        let (finished, note) = try LiveVirtualMachineService.prepareColdBoot(config, bundle: bundle)
        XCTAssertNil(finished.installerPath)
        XCTAssertFalse(finished.quickInstallSeed)
        XCTAssertNotNil(note)
        XCTAssertFalse(FileManager.default.fileExists(atPath: bundle.quickInstallSeedURL.path))
        XCTAssertNil(try bundle.readConfig().installerPath)

        try FileManager.default.removeItem(at: bundle.url)
        let (fresh, freshConfig) = try quickInstallBundle(marker: false)
        let (same, none) = try LiveVirtualMachineService.prepareColdBoot(freshConfig, bundle: fresh)
        XCTAssertTrue(same.quickInstallSeed)
        XCTAssertNil(none)
        XCTAssertFalse(QuickInstallStatusDisk.isFinished(at: fresh.quickInstallStatusURL, vmID: qiVMID))
    }

    /// A seed or status disk left after a finish (deleting failed) goes at the next scan or start.
    private func markFinishedOnDisk(_ bundle: VMBundle, _ config: VMConfig) throws {
        var finished = config
        finished.installerPath = nil
        finished.quickInstallSeed = false
        try bundle.writeConfig(finished) // the settings were written, the deletes failed
    }

    /// Leftovers of a finish are deleted at the next start, judged from the settings on disk.
    func testLeftoverQuickInstallFilesAreDeletedAtTheNextStart() throws {
        try XCTSkipIf(getuid() == 0, "root ignores the read-only folder that makes a delete fail")
        let (bundle, config) = try quickInstallBundle(marker: true)
        try markFinishedOnDisk(bundle, config)
        XCTAssertNil(LiveVirtualMachineService.removeQuickInstallLeftovers(bundle: bundle))
        XCTAssertFalse(FileManager.default.fileExists(atPath: bundle.quickInstallSeedURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: bundle.quickInstallStatusURL.path))

        // Still in use on disk: left alone.
        let (active, _) = try quickInstallBundle(marker: false, name: "active")
        XCTAssertNil(LiveVirtualMachineService.removeQuickInstallLeftovers(bundle: active))
        XCTAssertTrue(FileManager.default.fileExists(atPath: active.quickInstallSeedURL.path))

        // Waiting for its image: left alone.
        let (pending, pendingConfig) = try quickInstallBundle(marker: false, name: "pending")
        var waiting = pendingConfig
        waiting.installerPath = nil
        waiting.quickInstallSeed = false
        waiting.pendingImageID = "ubuntu-24.04"
        try pending.writeConfig(waiting)
        XCTAssertNil(LiveVirtualMachineService.removeQuickInstallLeftovers(bundle: pending))
        XCTAssertTrue(FileManager.default.fileExists(atPath: pending.quickInstallSeedURL.path))

        // Can't be deleted: said in plain words.
        let (stuck, stuckConfig) = try quickInstallBundle(marker: true, name: "stuck")
        try markFinishedOnDisk(stuck, stuckConfig)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: stuck.url.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: stuck.url.path) }
        let problem = LiveVirtualMachineService.removeQuickInstallLeftovers(bundle: stuck)
        XCTAssertTrue(problem?.hasPrefix(VMQuickInstallNote.leftoverPrefix) == true)
        XCTAssertTrue(problem?.contains("Quick Install volume") == true)
    }

    private func finishedEntry(_ bundle: VMBundle, _ config: VMConfig, folder name: String) -> VMBundleEntry {
        var finished = config
        finished.installerPath = nil
        finished.quickInstallSeed = false
        return VMBundleEntry(id: config.id, url: bundle.url, config: finished, damageReason: nil,
                             hasSavedState: false, needsInstall: false, folderName: name)
    }

    /// `createBundle` writes the settings (seed on) before the seed exists, so a scan in between
    /// sees no seed: the settings on disk decide, and the new seed survives the scan.
    func testAScanDuringCreateKeepsTheNewSeed() throws {
        let (bundle, config) = try quickInstallBundle(marker: false, name: "fresh")
        var onDisk = config
        onDisk.installerPath = nil // only the seed flag on disk protects it
        try bundle.writeConfig(onDisk)
        let entry = finishedEntry(bundle, config, folder: "fresh") // what the scan saw
        let merged = LiveVirtualMachineService.merge(entries: [entry], previous: [], liveIDs: [])
        XCTAssertTrue(FileManager.default.fileExists(atPath: bundle.quickInstallSeedURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: bundle.quickInstallStatusURL.path))
        XCTAssertNil(merged.first?.note)
    }

    /// A scan deletes a finished install's leftovers; a running VM's are left for later.
    func testAScanDeletesLeftoversOfStoppedVMsOnly() throws {
        let (bundle, config) = try quickInstallBundle(marker: true, name: "done")
        try markFinishedOnDisk(bundle, config)
        let entry = finishedEntry(bundle, config, folder: "done")
        _ = LiveVirtualMachineService.merge(entries: [entry], previous: [], liveIDs: [config.id])
        XCTAssertTrue(FileManager.default.fileExists(atPath: bundle.quickInstallSeedURL.path), "running: left alone")
        _ = LiveVirtualMachineService.merge(entries: [entry], previous: [], liveIDs: [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: bundle.quickInstallSeedURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: bundle.quickInstallStatusURL.path))
    }

    /// The leftover warning is worked out again at every scan: it stays while the file is stuck
    /// and goes once it's gone, also when it follows another note.
    func testTheLeftoverNoteFollowsTheFiles() throws {
        try XCTSkipIf(getuid() == 0, "root ignores the read-only folder that makes a delete fail")
        let (bundle, config) = try quickInstallBundle(marker: true, name: "stuck2")
        try markFinishedOnDisk(bundle, config)
        let entry = finishedEntry(bundle, config, folder: "stuck2")
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: bundle.url.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: bundle.url.path) }
        var first = try XCTUnwrap(LiveVirtualMachineService.merge(entries: [entry], previous: [], liveIDs: []).first)
        let warning = try XCTUnwrap(first.note)
        XCTAssertTrue(warning.hasPrefix(VMQuickInstallNote.leftoverPrefix))
        XCTAssertTrue(warning.contains("password hash"))
        first.note = "Restored from the saved state. " + warning
        let second = try XCTUnwrap(LiveVirtualMachineService.merge(entries: [entry], previous: [first], liveIDs: []).first)
        XCTAssertEqual(second.note, "Restored from the saved state. " + warning, "still stuck: said once, not twice")

        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: bundle.url.path)
        let third = try XCTUnwrap(LiveVirtualMachineService.merge(entries: [entry], previous: [second], liveIDs: []).first)
        XCTAssertEqual(third.note, "Restored from the saved state.", "deleted: the warning goes")
        XCTAssertFalse(FileManager.default.fileExists(atPath: bundle.quickInstallSeedURL.path))
    }

    func testOnlyTheVolumeWarningMentionsThePasswordHash() throws {
        try XCTSkipIf(getuid() == 0, "root ignores the read-only folder that makes a delete fail")
        let (bundle, config) = try quickInstallBundle(marker: true, name: "statusonly")
        try markFinishedOnDisk(bundle, config)
        try FileManager.default.removeItem(at: bundle.quickInstallSeedURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: bundle.url.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: bundle.url.path) }
        let note = try XCTUnwrap(LiveVirtualMachineService.removeQuickInstallLeftovers(bundle: bundle))
        XCTAssertTrue(note.contains("Quick Install status disk"))
        XCTAssertFalse(note.contains("password hash"), note)
    }

    /// A finish whose seed can't be deleted is still a finish: the note says so and names the
    /// leftover, instead of "Couldn't detach the installer".
    func testAFinishWithAStuckSeedSaysItFinishedAndWhatIsLeft() throws {
        try XCTSkipIf(getuid() == 0, "root ignores the read-only folder that makes a delete fail")
        let (bundle, config) = try quickInstallBundle(marker: true, name: "stuckseed")
        // The seed as a folder holding a read-only folder: the settings can be written, the seed can't be deleted.
        try FileManager.default.removeItem(at: bundle.quickInstallSeedURL)
        let locked = bundle.quickInstallSeedURL.appendingPathComponent("locked", isDirectory: true)
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: locked.appendingPathComponent("file"))
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: locked.path) }
        let note = try LiveVirtualMachineService.finishWithNote(config, bundle: bundle)
        XCTAssertTrue(note.hasPrefix("Installation finished"), note)
        XCTAssertTrue(note.contains(VMQuickInstallNote.leftoverPrefix + " Quick Install volume"), note)
        XCTAssertTrue(note.contains("password hash"), note)
        XCTAssertNil(try bundle.readConfig().installerPath)
        XCTAssertFalse(try bundle.readConfig().quickInstallSeed)
    }

    func testTheLeftoverPartIsRemovedWhereverItIs() {
        let warning = "Låda couldn't delete the Quick Install volume (x.ladavm); delete it by hand, it holds the password hash."
        XCTAssertNil(LiveVirtualMachineService.withoutLeftoverNote(warning))
        XCTAssertEqual(LiveVirtualMachineService.withoutLeftoverNote("Restored. " + warning), "Restored.")
        XCTAssertEqual(LiveVirtualMachineService.withoutLeftoverNote("A. " + warning + " B."), "A. B.")
        XCTAssertEqual(LiveVirtualMachineService.withoutLeftoverNote("Other."), "Other.")
        // Some other wording after the prefix: only that sentence goes.
        XCTAssertEqual(LiveVirtualMachineService.withoutLeftoverNote("A. Låda couldn't delete the x (y.ladavm). B  stays."), "A. B  stays.")
        XCTAssertEqual(LiveVirtualMachineService.withoutLeftoverNote("A.  Låda couldn't delete the x"), "A.")
    }

    /// A start's note keeps every part: what happened to the saved state and the leftover problem.
    func testStartNotesAreJoinedNotReplaced() {
        XCTAssertEqual(LiveVirtualMachineService.joinedNote(["Restored from the saved state.", "Låda couldn't delete x."]),
                       "Restored from the saved state. Låda couldn't delete x.")
        XCTAssertNil(LiveVirtualMachineService.joinedNote([nil, nil]))
        XCTAssertEqual(LiveVirtualMachineService.joinedNote([nil, "Only this."]), "Only this.")
    }

    /// If the new settings can't be written, the marker and the seed stay, so nothing reruns.
    func testFinishingWritesTheSettingsBeforeDeletingAnything() throws {
        let (bundle, config) = try quickInstallBundle(marker: true)
        try FileManager.default.removeItem(at: bundle.configURL)
        try FileManager.default.createDirectory(at: bundle.configURL, withIntermediateDirectories: false) // writing fails
        XCTAssertThrowsError(try LiveVirtualMachineService.finishQuickInstall(config, bundle: bundle))
        XCTAssertTrue(FileManager.default.fileExists(atPath: bundle.quickInstallSeedURL.path))
        XCTAssertTrue(QuickInstallStatusDisk.isFinished(at: bundle.quickInstallStatusURL, vmID: qiVMID))
    }

    func testAFinishedInstallIsNeverStartedAgain() {
        var config = VMConfigTests.linux()
        config.quickInstallSeed = true
        // The marker is there (Låda quit before the guest stopped, or detaching failed): finish, never reset.
        XCTAssertEqual(LiveVirtualMachineService.quickInstallStart(config, restoring: false, markerFound: true), .finishFirst)
        XCTAssertEqual(LiveVirtualMachineService.quickInstallStart(config, restoring: false, markerFound: false), .resetStatusDisk)
        XCTAssertEqual(LiveVirtualMachineService.quickInstallStart(config, restoring: true, markerFound: false), .none,
                       "a restore keeps the disk the saved state saw")
        XCTAssertEqual(LiveVirtualMachineService.quickInstallStart(config, restoring: true, markerFound: true), .none,
                       "and the devices it was saved with")
        config.quickInstallSeed = false
        XCTAssertEqual(LiveVirtualMachineService.quickInstallStart(config, restoring: false, markerFound: true), .none)
    }

    func testStartingTheInstallerAgainClearsAnOldMarker() throws {
        let url = folder.appendingPathComponent("QuickInstallStatus.img")
        try QuickInstallStatusDisk.prepare(at: url)
        let handle = try FileHandle(forWritingTo: url)
        try handle.write(contentsOf: Data("LADA-QI-DONE-\(qiVMID.uuidString.lowercased())\n".utf8))
        try handle.close()
        try QuickInstallStatusDisk.reset(at: url)
        XCTAssertFalse(QuickInstallStatusDisk.isFinished(at: url, vmID: qiVMID))
        XCTAssertTrue(try Data(contentsOf: url).starts(with: Data("LADA-QI-WAITING\n".utf8)))
        let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(mode?.intValue, 0o600)
    }

    func testOldStagingFoldersAreSweptAtLaunch() throws {
        let temp = folder.appendingPathComponent("tmp", isDirectory: true)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        let old = temp.appendingPathComponent("lada-quick-install-\(UUID().uuidString)")
        let recent = temp.appendingPathComponent("lada-quick-install-\(UUID().uuidString)")
        let other = temp.appendingPathComponent("someone-else")
        for url in [old, recent, other] { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false) }
        let now = Date()
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-7200)], ofItemAtPath: old.path)
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-7200)], ofItemAtPath: other.path)
        LiveSeedVolumeBuilder.sweepStaleStaging(in: temp, now: now)
        XCTAssertFalse(FileManager.default.fileExists(atPath: old.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: recent.path), "another Låda may be using it")
        XCTAssertTrue(FileManager.default.fileExists(atPath: other.path))
    }

    func testTheGuestCommandIsPlainAndNamesTheVM() {
        let command = QuickInstallStatusDisk.guestCommand(vmID: qiVMID)
        XCTAssertTrue(command.contains("LADA-QI-WAITING"))
        XCTAssertTrue(command.contains("echo LADA-QI-DONE-11111111-2222-3333-4444-555555555555 |"))
        XCTAssertFalse(command.contains("'"), "fits a YAML single-quoted string")
        XCTAssertFalse(command.contains("\n"))
    }

    func testAutoinstallWritesTheMarkerLast() throws {
        let text = try qiSeedText(QuickInstallProfile.builtIn(.autoinstall))
        XCTAssertTrue(text.hasSuffix("  late-commands:\n    - '\(QuickInstallStatusDisk.guestCommand(vmID: qiVMID))'\n"), text)
    }

    func testAutoinstallAddsTheMarkerAfterTheProfilesLateCommands() throws {
        var profile = QuickInstallProfile.builtIn(.autoinstall)
        profile.extraConfig = "late-commands:\n    - echo one\n    - |\n      echo two\n# note\napt:\n  geoip: false\n"
        let text = try qiSeedText(profile)
        XCTAssertEqual(text.components(separatedBy: "late-commands:").count, 2, "one late-commands key")
        XCTAssertTrue(text.contains("""
          late-commands:
              - echo one
              - |
                echo two
              - '\(QuickInstallStatusDisk.guestCommand(vmID: qiVMID))'
          # note
          apt:
        """), text)
    }

    func testLateCommandsMustBeABlockList() {
        XCTAssertNotNil(QuickInstallValidation.extraConfigProblem("late-commands: [echo one]", type: .autoinstall))
        XCTAssertNotNil(QuickInstallValidation.extraConfigProblem("late-commands:\n  [echo one]", type: .autoinstall))
        XCTAssertNil(QuickInstallValidation.extraConfigProblem("late-commands: # mine\n  - echo one", type: .autoinstall))
        // An empty late-commands (Låda's own item fills it) doesn't bind the next key's lines.
        XCTAssertNil(QuickInstallValidation.extraConfigProblem("late-commands:\napt:\n  geoip: true", type: .autoinstall))
    }

    func testKickstartWritesTheMarkerInALastNoChrootPost() throws {
        var profile = QuickInstallProfile.builtIn(.kickstart)
        profile.extraConfig = "%post\necho hi\n%end\n"
        let text = try qiSeedText(profile)
        XCTAssertTrue(text.hasSuffix("%post\necho hi\n%end\n%post --nochroot\n\(QuickInstallStatusDisk.guestCommand(vmID: qiVMID))\n%end\n"), text)
    }

    // MARK: Known issues 1-4 (review of 6f54462..c68e3c8)

    /// The seed as a folder holding a read-only folder: the settings can be written, the seed can't be deleted.
    private func makeSeedStuck(_ bundle: VMBundle) throws -> URL {
        try FileManager.default.removeItem(at: bundle.quickInstallSeedURL)
        let locked = bundle.quickInstallSeedURL.appendingPathComponent("locked", isDirectory: true)
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: locked.appendingPathComponent("file"))
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: locked.path)
        return locked
    }

    /// 1: a cold boot that finishes the install (also the fallback after a failed restore) says
    /// which Quick Install file it couldn't delete.
    func testAColdBootFinishReportsAStuckSeed() throws {
        try XCTSkipIf(getuid() == 0, "root ignores the read-only folder that makes a delete fail")
        let (bundle, config) = try quickInstallBundle(marker: true, name: "coldstuck")
        let locked = try makeSeedStuck(bundle)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: locked.path) }
        let (finished, note) = try LiveVirtualMachineService.prepareColdBoot(config, bundle: bundle)
        XCTAssertFalse(finished.quickInstallSeed)
        XCTAssertTrue(note?.hasPrefix("Installation finished") == true, note ?? "nil")
        XCTAssertTrue(note?.contains(VMQuickInstallNote.leftoverPrefix + " Quick Install volume") == true, note ?? "nil")
    }

    /// 2: a damaged bundle (a copy made in Finder) is left alone, but a Quick Install volume in it
    /// is named in the damage reason (what the damaged panel shows), once per scan, busy or not,
    /// and the warning goes with the file.
    func testADamagedBundleWithASeedIsReportedNotTouched() throws {
        let (bundle, _) = try quickInstallBundle(marker: true, name: "copy")
        let reason = "Its folder name doesn't match the virtual machine it holds."
        let id = UUID()
        let entry = VMBundleEntry(id: id, url: bundle.url, config: nil, damageReason: reason,
                                  hasSavedState: false, needsInstall: false, folderName: "copy")
        let merged = LiveVirtualMachineService.merge(entries: [entry], previous: [], liveIDs: [])
        XCTAssertTrue(FileManager.default.fileExists(atPath: bundle.quickInstallSeedURL.path), "never deleted")
        let shown = try XCTUnwrap(merged.first?.damageReason)
        XCTAssertTrue(shown.hasPrefix(reason), shown)
        XCTAssertTrue(shown.contains("Quick Install volume"), shown)
        XCTAssertTrue(shown.contains("password hash"), shown)
        XCTAssertNil(merged.first?.note)
        // The same every scan, also while busy.
        let again = LiveVirtualMachineService.merge(entries: [entry], previous: merged, liveIDs: [id])
        let third = LiveVirtualMachineService.merge(entries: [entry], previous: again, liveIDs: [id])
        XCTAssertEqual(third.first?.damageReason, shown)
        XCTAssertNil(third.first?.note)
        try FileManager.default.removeItem(at: bundle.quickInstallSeedURL)
        XCTAssertEqual(LiveVirtualMachineService.merge(entries: [entry], previous: third, liveIDs: []).first?.damageReason, reason)
    }

    /// 3: the seed is deleted where it is, then the folder goes to the Trash; a seed that can't be
    /// deleted doesn't stop the delete, is tried again in the Trash, and is reported when it stays.
    func testDeleteGoesOnWhenTheSeedIsStuck() throws {
        try XCTSkipIf(getuid() == 0, "root ignores the read-only folder that makes a delete fail")
        let (bundle, _) = try quickInstallBundle(marker: true, name: "gone")
        let locked = try makeSeedStuck(bundle)
        let trash = folder.appendingPathComponent("Trash", isDirectory: true)
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        let moved = trash.appendingPathComponent("gone.ladavm", isDirectory: true)
        defer {
            let lockedInTrash = VMBundle(url: moved).quickInstallSeedURL.appendingPathComponent("locked")
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: lockedInTrash.path)
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: locked.path)
        }
        let stuck = try LiveVirtualMachineService.trashBundle(bundle) { url in
            try FileManager.default.moveItem(at: url, to: moved)
            return moved
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: bundle.url.path), "the folder is gone")
        XCTAssertTrue(stuck)
        let warning = VMDeletedWithLeftover(vmName: "gone")
        XCTAssertTrue(warning.warningMessage.contains("password hash"))
        XCTAssertTrue(warning.warningRemedy.contains("Trash"))

        // A seed that can be deleted is deleted before the move: it never reaches the Trash.
        let (plain, _) = try quickInstallBundle(marker: true, name: "plain")
        let plainMoved = trash.appendingPathComponent("plain.ladavm", isDirectory: true)
        var seedReachedTrash = true
        let none = try LiveVirtualMachineService.trashBundle(plain) { url in
            seedReachedTrash = FileManager.default.fileExists(atPath: VMBundle(url: url).quickInstallSeedURL.path)
            try FileManager.default.moveItem(at: url, to: plainMoved)
            return plainMoved
        }
        XCTAssertFalse(none)
        XCTAssertFalse(seedReachedTrash)
    }

    /// 3: a move to the Trash that fails is a failed delete: the folder stays where it was.
    func testAFailedTrashIsAFailedDelete() throws {
        let (bundle, _) = try quickInstallBundle(marker: false, name: "stays")
        struct NoTrash: Error {}
        XCTAssertThrowsError(try LiveVirtualMachineService.trashBundle(bundle) { _ in throw NoTrash() })
        XCTAssertTrue(FileManager.default.fileExists(atPath: bundle.configURL.path))
    }

    /// A move to the Trash that fails after the Quick Install volume was deleted says so: the VM
    /// stays, and its installer will run without the answers.
    func testAFailedTrashAfterTheSeedWentSaysSo() throws {
        struct NoTrash: LocalizedError { var errorDescription: String? { "Permission denied" } }
        let (bundle, _) = try quickInstallBundle(marker: false, name: "seedgone")
        XCTAssertThrowsError(try LiveVirtualMachineService.trashBundle(bundle) { _ in throw NoTrash() }) { error in
            XCTAssertEqual((error as? VMTrashFailed)?.seedDeleted, true)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: bundle.quickInstallSeedURL.path))
        let message = VMTrashFailed(seedDeleted: true, reason: "Permission denied").message(vmName: "web")
        XCTAssertEqual(message, "Couldn't move “web” to the Trash: Permission denied. Its Quick Install volume was already deleted, "
                       + "so if you keep it, its installer starts without the answers and you install by hand.")
        XCTAssertEqual(VMTrashFailed(seedDeleted: false, reason: "Permission denied").message(vmName: "web"),
                       "Couldn't move “web” to the Trash: Permission denied.")
    }

    /// A failed creation whose half-made VM couldn't be removed says so next to its own error.
    func testAFailedCleanupOfANewVMIsReported() {
        struct Boom: LocalizedError { var errorDescription: String? { "The volume couldn't be written" } }
        let error = VMCreationCoordinator.adding(cleanupFailure: "Permission denied", vmName: "web", to: Boom())
        XCTAssertEqual((error as? LadaError)?.explanation,
                       "The volume couldn't be written. The half-made “web” couldn't be removed: Permission denied. Delete it from the list.")
        // A cleanup error of several sentences stays readable.
        let long = VMTrashFailed(seedDeleted: true, reason: "Permission denied").message(vmName: "web")
        let explained = (VMCreationCoordinator.adding(cleanupFailure: long, vmName: "web", to: Boom()) as? LadaError)?.explanation ?? ""
        XCTAssertTrue(explained.hasSuffix("you install by hand. Delete it from the list."), explained)
        XCTAssertFalse(explained.contains("(Couldn't"), explained)
        XCTAssertEqual((VMCreationCoordinator.adding(cleanupFailure: " ", vmName: "web", to: Boom()) as? LadaError)?.explanation,
                       "The volume couldn't be written. The half-made “web” couldn't be removed. Delete it from the list.")
        XCTAssertTrue(VMCreationCoordinator.adding(cleanupFailure: "x", vmName: "web", to: CancellationError()) is LadaError)
    }

    /// 4: a guest that stopped with an error and finished its install keeps the error in the note.
    func testAFinishKeepsTheGuestsError() throws {
        let (bundle, config) = try quickInstallBundle(marker: true, name: "witherror")
        let note = try LiveVirtualMachineService.finishWithNote(config, bundle: bundle,
                                                               stopError: "Stopped with an error: boom")
        XCTAssertTrue(note.hasPrefix("Stopped with an error: boom. Installation finished"), note)
        XCTAssertTrue(note.contains("Installation finished"), note)
    }

    /// A stop error without a full stop still reads as its own sentence.
    func testAStopErrorIsASentence() {
        XCTAssertEqual(LiveVirtualMachineService.sentence("Stopped with an error: boom"), "Stopped with an error: boom.")
        XCTAssertEqual(LiveVirtualMachineService.sentence("Done!"), "Done!")
        XCTAssertEqual(LiveVirtualMachineService.sentence(""), "")
        XCTAssertEqual(VMLiveSnapshot.sentence(" "), "No reason was given.")
        XCTAssertEqual(LiveVirtualMachineService.sentence("Couldn't. (VZErrorDomain error 1.)"), "Couldn't. (VZErrorDomain error 1.)")
        XCTAssertEqual(LiveVirtualMachineService.sentence("Ran `hdiutil`"), "Ran `hdiutil`.")
        XCTAssertEqual(LiveVirtualMachineService.sentence("Shutting down…"), "Shutting down…")
        XCTAssertEqual(LiveVirtualMachineService.sentence(")"), ").")
    }

    /// A failed Quick Install setup keeps saying what failed, as its own sentence, and the Trash
    /// warning is added with its remedy.
    @MainActor func testASetupErrorKeepsWhatFailedWithTheLeftover() throws {
        let leftover = VMDeletedWithLeftover(vmName: "web")
        let original = LadaError(category: .unsupportedOperation, explanation: "Command timed out: `hdiutil`",
                                 exitStatus: 15, diagnosticOutput: "hdiutil: stuck",
                                 suggestedRemediation: "Check whether the container API server is responsive.")
        let combined = try XCTUnwrap(VMCreationCoordinator.adding(leftover, to: original) as? LadaError)
        XCTAssertTrue(combined.explanation.hasPrefix("Command timed out: `hdiutil`. "), combined.explanation)
        XCTAssertTrue(combined.explanation.contains("password hash"))
        XCTAssertEqual(combined.diagnosticOutput, "hdiutil: stuck")
        XCTAssertEqual(combined.exitStatus, 15)
        XCTAssertEqual(combined.category, .invalidConfiguration, "a VM error, not the command's category")
        XCTAssertNotEqual(combined.id, original.id, "never a fixed-id VM error's identity")
        XCTAssertNil(combined.documentationURL)
        XCTAssertFalse(combined.isRetryable)
        XCTAssertFalse(combined.suggestedRemediation.contains("container API"))
        XCTAssertTrue(VMCreationCoordinator.adding(leftover, to: CancellationError()) is VMDeletedWithLeftover)
    }
}

/// I3: names the installer or a system service already uses are refused.
final class QuickInstallReservedUsernameTests: XCTestCase {
    func testSystemAndReservedNamesAreRefused() {
        for name in ["admin", "daemon", "bin", "www-data", "nobody", "nogroup", "sshd", "sudo", "wheel", "adm", "lxd",
                     "systemd-network", "systemd-anything", "messagebus", "polkitd", "halt"] {
            XCTAssertNotNil(QuickInstallValidation.usernameProblem(name), name)
        }
        XCTAssertEqual(QuickInstallValidation.usernameProblem("root"), "Choose a username other than root.")
        XCTAssertEqual(QuickInstallValidation.usernameProblem("admin"), "“admin” is reserved for the system; choose another username.")
        for name in ["zeta", "dev", "admin2", "systemd"] {
            XCTAssertNil(QuickInstallValidation.usernameProblem(name), name)
        }
    }
}

/// N3–N5: package groups only for kickstart; failed writes change nothing; Duplicate copies the edits.
final class QuickInstallProfileStoreFixTests: XCTestCase {
    func testPackageGroupsOnlyForKickstart() {
        var profile = QuickInstallProfile.builtIn(.autoinstall)
        profile.extraPackages = ["@^minimal-environment"]
        XCTAssertNotNil(QuickInstallValidation.profileProblem(profile))
        profile.extraPackages = ["@core"]
        XCTAssertNotNil(QuickInstallValidation.profileProblem(profile))
        profile.extraPackages = ["htop"]
        XCTAssertNil(QuickInstallValidation.profileProblem(profile))
        var kickstart = QuickInstallProfile.builtIn(.kickstart)
        kickstart.extraPackages = ["@^minimal-environment", "@core", "htop"]
        XCTAssertNil(QuickInstallValidation.profileProblem(kickstart))
    }

    func testAFailedWriteChangesNothing() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("lada-qi-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = QuickInstallProfileStore(fileURL: folder.appendingPathComponent("p.json"))
        let added = try store.add(name: "Lab", type: .kickstart)
        try store.setDefault(added.id, for: .kickstart)
        let before = store.profiles
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path) }
        var edited = added
        edited.name = "Renamed"
        XCTAssertThrowsError(try store.save(edited))
        XCTAssertThrowsError(try store.add(name: "Other", type: .autoinstall))
        XCTAssertThrowsError(try store.duplicate(added.id))
        XCTAssertThrowsError(try store.reset(QuickInstallProfile.ubuntuID))
        XCTAssertThrowsError(try store.delete(added.id))
        XCTAssertEqual(store.profiles, before)
        XCTAssertEqual(store.defaultProfile(for: .kickstart).id, added.id)
    }

    func testDuplicateCanCopyTheEditedFields() throws {
        let store = QuickInstallProfileStore(fileURL: nil)
        let added = try store.add(name: "Lab", type: .kickstart)
        var edited = added
        edited.hostnamePattern = "lab-{name}"
        edited.extraPackages = ["htop"]
        let copy = try store.duplicate(added.id, using: edited)
        XCTAssertEqual(copy.name, "Lab copy")
        XCTAssertEqual(copy.extraPackages, ["htop"])
        XCTAssertEqual(store.profile(copy.id)?.hostnamePattern, edited.hostnamePattern)
        XCTAssertEqual(store.profile(added.id)?.extraPackages, [], "the original keeps its saved settings")
    }

    func testRowsAndConfirmationsHaveIdentifiers() {
        let id = UUID()
        XCTAssertEqual(AccessibilityID.quickInstallProfileRow(id), "lada.settings.quickInstall.profile.\(id.uuidString)")
        XCTAssertNotEqual(AccessibilityID.quickInstallDiscardChanges, AccessibilityID.quickInstallConfirmDelete)
        XCTAssertNotEqual(AccessibilityID.quickInstallConfirmDelete, AccessibilityID.quickInstallDelete)
    }
}

private final class StagingRecorder: CommandExecuting, @unchecked Sendable {
    private let lock = NSLock()
    private var sourcePaths: [String] = []
    var sources: [String] { lock.withLock { sourcePaths } }

    func execute(executablePath: String, arguments: [String], environment: [String: String]?, stdinData: Data?,
                 timeoutSeconds: TimeInterval?) async throws -> CommandExecutionResult {
        lock.withLock { sourcePaths.append(arguments[arguments.count - 1]) }
        FileManager.default.createFile(atPath: arguments[arguments.count - 2], contents: Data("iso".utf8))
        return CommandExecutionResult(executablePath: executablePath, redactedCommand: "", exitStatus: 0, stdout: "",
                                      stderr: "", durationMs: 1)
    }

    func stream(executablePath: String, arguments: [String], environment: [String: String]?,
                onStdoutLine: @escaping @Sendable (String) -> Void, onStderrLine: @escaping @Sendable (String) -> Void) async throws -> CommandExecutionResult {
        try await execute(executablePath: executablePath, arguments: arguments, environment: environment, stdinData: nil, timeoutSeconds: nil)
    }
}

/// N1, N2: a seed that was never written doesn't make the VM unstartable; the hash is never staged in the bundle.
final class QuickInstallSeedLifecycleTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("lada-qi-scan-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    private func makeBundle() throws -> VMBundle {
        var config = VMConfigTests.linux(name: "qi")
        config.quickInstallSeed = true
        let bundle = VMBundle(url: VMBundle.url(for: config.id, in: root))
        try bundle.create(config)
        try VMBundle.createSparseDisk(at: bundle.diskURL, sizeGB: config.diskGB)
        return bundle
    }

    func testAMissingSeedIsntExpected() throws {
        let bundle = try makeBundle()
        XCTAssertEqual(VMBundleScanner.scan(root: root).first?.config?.quickInstallSeed, false)
        FileManager.default.createFile(atPath: bundle.quickInstallSeedURL.path, contents: Data("iso".utf8))
        XCTAssertEqual(VMBundleScanner.scan(root: root).first?.config?.quickInstallSeed, true)
    }

    func testOldStagingFoldersAreSwept() throws {
        let bundle = try makeBundle()
        let staging = bundle.url.appendingPathComponent(".quick-install-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: staging.appendingPathComponent("files"), withIntermediateDirectories: true)
        _ = VMBundleScanner.scan(root: root)
        XCTAssertFalse(FileManager.default.fileExists(atPath: staging.path))
    }

    func testTheSeedIsStagedOutsideTheBundle() async throws {
        let bundle = try makeBundle()
        let runner = StagingRecorder()
        let seed = QuickInstallSeed(label: "CIDATA", files: [.init(name: "user-data", contents: "x\n")])
        try await LiveSeedVolumeBuilder(runner: runner).build(seed, to: bundle.quickInstallSeedURL)
        let source = try XCTUnwrap(runner.sources.first)
        XCTAssertFalse(source.hasPrefix(bundle.url.path), source)
        XCTAssertFalse(FileManager.default.fileExists(atPath: URL(fileURLWithPath: source).deletingLastPathComponent().path),
                       "the staging folder is removed")
        XCTAssertTrue(FileManager.default.fileExists(atPath: bundle.quickInstallSeedURL.path))
    }
}
