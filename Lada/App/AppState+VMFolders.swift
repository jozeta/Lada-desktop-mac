import Foundation

extension AppState {
    /// Låda's known_hosts file under the live runtime; nil under the mock runtime.
    var vmKnownHostsURL: URL? {
        vmGuestShell is LiveVMGuestShell ? VMKnownHosts.defaultURL : nil
    }

    /// Deletes a VM (to the Trash) and takes it out of its folder.
    /// A delete whose Quick Install volume stayed in the Trash is done but throws a warning
    /// (`VMDeletedWithLeftover`): the VM is forgotten here either way.
    public func deleteVirtualMachine(id: UUID) async throws {
        do {
            try await virtualMachines.delete(id: id)
        } catch let leftover as VMDeletedWithLeftover {
            forgetDeletedVirtualMachine(id)
            throw leftover
        }
        forgetDeletedVirtualMachine(id)
    }

    private func forgetDeletedVirtualMachine(_ id: UUID) {
        // Only here: a VM missing from a scan (an unreadable folder) keeps its place.
        vmFolders.forget([id])
        vmWorkspaces.forgetDeleted(id)
        // Its SSH host key goes too (Låda's own known_hosts; nothing to do when there is none).
        if let url = vmKnownHostsURL { try? VMKnownHosts.forget(vmID: id, at: url) }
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
