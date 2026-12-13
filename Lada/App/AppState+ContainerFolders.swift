import Foundation

extension AppState {
    /// What the Containers list can put into a folder: containers outside stacks (by ID) and whole
    /// stacks (`stack:<name>`). A stack member moves only with its stack.
    var containerFolderItems: Set<String> {
        ContainerFolderLayout.items(for: containers)
    }

    /// `container prune` from Låda. The candidates are the stopped containers in a fresh list (Låda's
    /// own may be behind). Those the prune removed lose their restart policy and leave their
    /// folders, and so does a stack with no container left; also when the prune fails partway.
    public func pruneStoppedContainers() async throws -> String {
        let listed = try? await runtimeService.listContainers(includeStopped: true)
        let candidates = (listed ?? containers).filter { $0.state != .running }
        do {
            let summary = try await runtimeService.pruneContainers()
            await forgetPruned(candidates)
            return summary
        } catch {
            await forgetPruned(candidates)
            throw error
        }
    }

    private func forgetPruned(_ candidates: [ContainerModel]) async {
        let gone = await forgetFolderItemsGone(candidates)
        if !gone.isEmpty { noteContainersDeleted(ids: gone) }
    }

    /// Låda removed (or may have removed) `candidates`: those a fresh list no longer shows leave
    /// their folders, and a stack among them leaves when none of its containers is left. Only Låda's
    /// own deletes come here; containers removed elsewhere keep their place, so one created again
    /// with the same name returns to its folder. A list that fails forgets nothing. Batch deletes
    /// call this once at the end. Returns the IDs of the candidates that are gone.
    @discardableResult
    func forgetFolderItemsGone(_ candidates: [ContainerModel]) async -> [String] {
        guard !candidates.isEmpty,
              let remaining = try? await runtimeService.listContainers(includeStopped: true) else { return [] }
        let left = Set(remaining.map(\.id))
        let leftStacks = Set(remaining.compactMap(\.composeProject))
        let goneContainers = candidates.filter { !left.contains($0.id) }
        var gone = Set<String>()
        for container in goneContainers {
            if let stack = container.composeProject {
                if !leftStacks.contains(stack) { gone.insert(ContainerFolderLayout.itemID(stack: stack)) }
            } else {
                gone.insert(container.id)
            }
        }
        if !gone.isEmpty { containerFolders.forget(gone) }
        return goneContainers.map(\.id)
    }
}
