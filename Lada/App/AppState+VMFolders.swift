import Foundation

extension AppState {
    /// Deletes a VM (to the Trash) and takes it out of its folder.
    public func deleteVirtualMachine(id: UUID) async throws {
        try await virtualMachines.delete(id: id)
        // Only here: a VM missing from a scan (an unreadable folder) keeps its place.
        vmFolders.forget([id])
    }

    /// Clones a snapshot into a new VM, which goes into the source VM's folder.
    public func cloneSnapshot(id: UUID, snapshotID: UUID, newName: String, allowFullCopy: Bool) async throws -> VMCloneResult {
        let result = try await virtualMachines.cloneSnapshot(id: id, snapshotID: snapshotID, newName: newName, allowFullCopy: allowFullCopy)
        if let folder = vmFolders.layout.folder(of: id) { vmFolders.move(result.id, to: folder.id) }
        return result
    }

    /// Duplicates a VM; the copy goes into the original's folder.
    public func duplicateVirtualMachine(id: UUID, newName: String) async throws -> UUID {
        let copy = try await virtualMachines.duplicate(id: id, newName: newName)
        if let folder = vmFolders.layout.folder(of: id) { vmFolders.move(copy, to: folder.id) }
        return copy
    }
}
