import Foundation
@preconcurrency import Virtualization

/// What a snapshot of a running or paused VM needs from the machine: `VZVirtualMachine` in the app,
/// a fake in tests (no VM is booted there).
@MainActor
protocol VMSnapshotMachine: AnyObject {
    var isRunning: Bool { get }
    /// Stopped (or failed) while the snapshot was taken, e.g. forced off when Låda quit.
    var isStopped: Bool { get }
    var canPause: Bool { get }
    var canResume: Bool { get }
    func pause() async throws
    func resume() async throws
    func saveMachineStateTo(url: URL) async throws
}

extension VZVirtualMachine: VMSnapshotMachine {
    var isRunning: Bool { state == .running }
    var isStopped: Bool { state == .stopped || state == .error }
}

/// A snapshot was taken, but the VM that was running couldn't be resumed: it is still paused. Not
/// a failure of the snapshot (it exists), so it is reported as a warning, never as success.
public struct VMSnapshotTakenButPaused: ActivityWarning, LocalizedError, Equatable {
    public let snapshot: VMSnapshot
    public let vmName: String
    public let reason: String

    public var message: String {
        "Snapshot “\(snapshot.name)” was taken, but “\(vmName)” is still paused: \(VMLiveSnapshot.sentence(reason)) Resume it to continue."
    }

    public var errorDescription: String? { message }
    public var warningMessage: String { message }
    public var warningRemedy: String { "Resume “\(vmName)”. The snapshot is kept; don't take it again." }
}

/// Pause → save the memory state into the snapshot → clone the files → resume (if it ran), with
/// every resume failure said out loud.
@MainActor
enum VMLiveSnapshot {
    /// The snapshot, plus why the VM is still paused when it was running and couldn't be resumed
    /// (nil when it runs again, or was paused to begin with). Throws when no snapshot was made; the
    /// error then also says if the VM stayed paused.
    static func take(machine: some VMSnapshotMachine, vmName: String, store: VMSnapshotStore,
                     name: String, note: String, date: Date = Date()) async throws -> (VMSnapshot, stillPausedReason: String?) {
        if let problem = VMSnapshotRules.nameProblem(name) ?? VMSnapshotRules.noteProblem(note) { throw VMErrors.failure(problem) }
        let wasRunning = machine.isRunning
        let snapshotID = UUID()
        let folder = try store.prepareFolder(for: snapshotID)
        do {
            if machine.isRunning {
                guard machine.canPause else { throw VMErrors.failure("“\(vmName)” can't be paused right now.") }
                try await machine.pause()
            }
            try await machine.saveMachineStateTo(url: folder.appendingPathComponent(VMSnapshotStore.saveFileName))
        } catch {
            try? FileManager.default.removeItem(at: folder)
            let paused = wasRunning ? await resumeProblem(machine) : nil
            let detail = LiveVirtualMachineService.mapped(error).localizedDescription
            let after = machine.isStopped
                ? " “\(vmName)” was stopped while its state was being saved."
                : (paused.map { " “\(vmName)” is still paused: \(sentence($0)) Resume it to continue." } ?? "")
            throw VMErrors.failure("Couldn't save the memory state of “\(vmName)” for the snapshot: \(sentence(detail))" + after,
                                   remedy: "Shut it down and take the snapshot then. Some guests can't be saved while running.")
        }
        let snapshot: VMSnapshot
        do {
            snapshot = try store.capture(name: name, note: note, date: date, id: snapshotID)
        } catch {
            guard wasRunning, let paused = await resumeProblem(machine) else { throw error }
            let explanation = (error as? LadaError)?.explanation ?? error.localizedDescription
            throw VMErrors.failure("\(sentence(explanation)) “\(vmName)” is still paused: \(sentence(paused)) Resume it to continue.")
        }
        return (snapshot, wasRunning ? await resumeProblem(machine) : nil)
    }

    /// Resumes the machine; nil when it runs again, else why it didn't.
    private static func resumeProblem(_ machine: some VMSnapshotMachine) async -> String? {
        // A VM stopped meanwhile (Låda quit) isn't paused: nothing to resume, nothing to report.
        if machine.isStopped { return nil }
        guard machine.canResume else {
            return machine.isRunning ? nil : "The virtual machine can't be resumed right now."
        }
        do {
            try await machine.resume()
            return nil
        } catch {
            return LiveVirtualMachineService.mapped(error).localizedDescription
        }
    }

    /// The text as a sentence (`LiveVirtualMachineService.sentence`); an empty reason says so.
    nonisolated static func sentence(_ text: String) -> String {
        let sentence = LiveVirtualMachineService.sentence(text)
        return sentence.isEmpty ? "No reason was given." : sentence
    }
}
