import Foundation

/// Snapshot actions as the UI runs them: each one is logged in Activity (and VM disk usage is
/// measured again afterwards) through `VMActions.run`.
@MainActor
enum VMSnapshotActions {
    private static func name(_ appState: AppState, _ id: UUID) -> String {
        appState.virtualMachines.machine(id)?.name ?? "VM"
    }

    static func take(appState: AppState, id: UUID, name snapshotName: String, note: String) async {
        let service = appState.virtualMachines
        let vmName = name(appState, id)
        await VMActions.run(appState, "Take snapshot of \(vmName)") {
            let snapshot = try await service.takeSnapshot(id: id, name: snapshotName, note: note)
            return snapshot.hasState
                ? "Took snapshot “\(snapshot.name)” of “\(vmName)”, with its memory state."
                : "Took snapshot “\(snapshot.name)” of “\(vmName)”."
        }
    }

    static func revert(appState: AppState, id: UUID, snapshotID: UUID, current: VMCurrentStateChoice) async {
        let service = appState.virtualMachines
        let vmName = name(appState, id)
        let snapshotName = service.machine(id)?.snapshots.snapshot(snapshotID)?.name ?? "snapshot"
        await VMActions.run(appState, "Revert \(vmName) to a snapshot") {
            try await service.revert(id: id, to: snapshotID, current: current)
            switch current {
            case .snapshotFirst(let kept, _):
                return "Kept the current state of “\(vmName)” as “\(kept)”, then reverted it to “\(snapshotName)”."
            case .discard:
                return "Reverted “\(vmName)” to “\(snapshotName)”; the changes since then were discarded."
            }
        }
    }

    static func delete(appState: AppState, id: UUID, snapshotID: UUID) async {
        let service = appState.virtualMachines
        let vmName = name(appState, id)
        let snapshotName = service.machine(id)?.snapshots.snapshot(snapshotID)?.name ?? "snapshot"
        await VMActions.run(appState, "Delete snapshot of \(vmName)") {
            try await service.deleteSnapshot(id: id, snapshotID: snapshotID)
            return "Deleted snapshot “\(snapshotName)” of “\(vmName)”; the snapshots taken after it were kept."
        }
    }

    /// After an interrupted revert: keeps the files as they are (the user confirmed the risk).
    static func keepCurrentFiles(appState: AppState, id: UUID) async {
        let vmName = name(appState, id)
        await VMActions.run(appState, "Keep current files of \(vmName)") {
            try await appState.virtualMachines.keepCurrentFiles(id: id)
            return "Kept the files of “\(vmName)” as an interrupted revert left them; it can start again."
        }
    }

    static func rename(appState: AppState, id: UUID, snapshotID: UUID, name newName: String, note: String) async {
        let service = appState.virtualMachines
        let vmName = name(appState, id)
        await VMActions.run(appState, "Rename snapshot of \(vmName)") {
            try await service.updateSnapshot(id: id, snapshotID: snapshotID, name: newName, note: note)
            return "Saved the name and note of snapshot “\(newName.trimmingCharacters(in: .whitespacesAndNewlines))” of “\(vmName)”."
        }
    }

    enum CloneOutcome: Equatable {
        case done
        /// The volume can't make APFS clones: offer a full copy (the reason in plain words).
        case needsFullCopy(String)
        case failed
    }

    /// Clones the snapshot into a new VM and selects it. On a volume without APFS clones nothing
    /// is copied: the outcome says so, and the caller offers a full copy (`allowFullCopy`).
    @discardableResult
    static func clone(appState: AppState, id: UUID, snapshotID: UUID, newName: String, allowFullCopy: Bool) async -> CloneOutcome {
        let service = appState.virtualMachines
        let vmName = name(appState, id)
        let snapshotName = service.machine(id)?.snapshots.snapshot(snapshotID)?.name ?? "snapshot"
        var outcome = CloneOutcome.failed
        await VMActions.run(appState, "Clone snapshot of \(vmName)") {
            do {
                let result = try await appState.cloneSnapshot(id: id, snapshotID: snapshotID, newName: newName, allowFullCopy: allowFullCopy)
                appState.selectedVirtualMachineID = result.id
                outcome = .done
                let how = result.usedFullCopy ? "as a full copy" : "sharing its disk blocks"
                return "Made “\(newName)” from snapshot “\(snapshotName)” of “\(vmName)”, \(how)."
            } catch let error as LadaError where VMErrors.isCloneUnsupported(error) {
                outcome = .needsFullCopy(error.explanation)
                throw error
            }
        }
        // The clone sheet shows the reason with its full-copy offer; no second alert (any other
        // error that is showing stays).
        if case .needsFullCopy = outcome, let shown = appState.activeError, VMErrors.isCloneUnsupported(shown) {
            appState.activeError = nil
        }
        return outcome
    }
}
