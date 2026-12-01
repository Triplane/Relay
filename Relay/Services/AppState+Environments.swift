import Foundation

/// Environments, and collection and folder variables.
///
/// Every edit here is a single undo step, except switching the active environment, which is
/// selection state like switching workspaces.
extension AppState {
    // MARK: - Lookup

    /// The workspace's active environment, or nil for none (including an id left behind by a
    /// deleted environment).
    func activeEnvironment(in workspace: Workspace) -> WorkspaceEnvironment? {
        guard let environmentId = activeEnvironmentIds[workspace.id] else { return nil }
        return workspace.environments.first { $0.id == environmentId }
    }

    func activeEnvironment(forWorkspace workspaceId: UUID) -> WorkspaceEnvironment? {
        guard let workspace = workspaces.first(where: { $0.id == workspaceId }) else { return nil }
        return activeEnvironment(in: workspace)
    }

    func environment(_ environmentId: UUID, in workspaceId: UUID) -> WorkspaceEnvironment? {
        workspaces.first { $0.id == workspaceId }?.environments.first { $0.id == environmentId }
    }

    // MARK: - Active Environment

    /// Makes an environment active for its workspace, or clears it with nil. Not undoable.
    func setActiveEnvironment(_ environmentId: UUID?, in workspaceId: UUID) {
        guard activeEnvironmentIds[workspaceId] != environmentId else { return }
        if let environmentId {
            guard environment(environmentId, in: workspaceId) != nil else { return }
            activeEnvironmentIds[workspaceId] = environmentId
        } else {
            activeEnvironmentIds.removeValue(forKey: workspaceId)
        }
        saveAppStateOnly()
    }

    // MARK: - Environments

    /// Adds an environment at the end of the workspace's list. The first environment a workspace
    /// gets becomes active, so its values apply straight away.
    @discardableResult
    func createEnvironment(in workspaceId: UUID, name: String = "New Environment", variables: [KeyValuePair] = [], undoWith undo: UndoRegistrar? = nil) -> UUID? {
        guard !isWorkspaceReadOnly(workspaceId) else { return nil }
        guard let wIdx = workspaces.firstIndex(where: { $0.id == workspaceId }) else { return nil }
        let environment = WorkspaceEnvironment(name: name, variables: variables)
        let index = workspaces[wIdx].environments.count
        let activates = activeEnvironment(in: workspaces[wIdx]) == nil && workspaces[wIdx].environments.isEmpty
        let previousActiveId = activeEnvironmentIds[workspaceId]

        insertEnvironmentSnapshot(environment, in: workspaceId, at: index, activating: activates)

        undo?.register("New Environment", touching: [workspaceId], undo: { [weak self] in
            self?.removeEnvironmentSnapshot(environment.id, in: workspaceId, restoringActiveTo: previousActiveId)
        }, redo: { [weak self] in
            self?.insertEnvironmentSnapshot(environment, in: workspaceId, at: index, activating: activates)
        })
        return environment.id
    }

    /// Copies an environment, placing the copy right after it.
    @discardableResult
    func duplicateEnvironment(_ environmentId: UUID, in workspaceId: UUID, undoWith undo: UndoRegistrar? = nil) -> UUID? {
        guard !isWorkspaceReadOnly(workspaceId) else { return nil }
        guard let wIdx = workspaces.firstIndex(where: { $0.id == workspaceId }),
              let eIdx = workspaces[wIdx].environments.firstIndex(where: { $0.id == environmentId }) else { return nil }
        let source = workspaces[wIdx].environments[eIdx]
        let copy = WorkspaceEnvironment(
            name: "\(source.name) (Copy)",
            // Each row is copied whole, so a secret stays secret (and its value stays out of the
            // workspace folder); only the in-memory id is new.
            variables: source.variables.map { row in
                var copy = row
                copy.id = UUID()
                return copy
            }
        )
        let index = eIdx + 1

        insertEnvironmentSnapshot(copy, in: workspaceId, at: index, activating: false)

        undo?.register("Duplicate Environment", touching: [workspaceId], undo: { [weak self] in
            self?.removeEnvironmentSnapshot(copy.id, in: workspaceId, restoringActiveTo: nil)
        }, redo: { [weak self] in
            self?.insertEnvironmentSnapshot(copy, in: workspaceId, at: index, activating: false)
        })
        return copy.id
    }

    func renameEnvironment(_ environmentId: UUID, in workspaceId: UUID, to name: String, undoWith undo: UndoRegistrar? = nil) {
        guard !isWorkspaceReadOnly(workspaceId) else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let oldName = updateEnvironment(environmentId, in: workspaceId, { environment in
                  let oldName = environment.name
                  environment.name = trimmed
                  return oldName
              }), oldName != trimmed else { return }

        undo?.register("Rename Environment", touching: [workspaceId], undo: { [weak self] in
            _ = self?.updateEnvironment(environmentId, in: workspaceId) { $0.name = oldName }
        }, redo: { [weak self] in
            _ = self?.updateEnvironment(environmentId, in: workspaceId) { $0.name = trimmed }
        })
    }

    /// Moves an environment to a final position in its workspace's list.
    func moveEnvironment(_ environmentId: UUID, in workspaceId: UUID, to index: Int, undoWith undo: UndoRegistrar? = nil) {
        guard !isWorkspaceReadOnly(workspaceId) else { return }
        guard let wIdx = workspaces.firstIndex(where: { $0.id == workspaceId }),
              let origin = workspaces[wIdx].environments.firstIndex(where: { $0.id == environmentId }) else { return }
        let target = max(0, min(index, workspaces[wIdx].environments.count - 1))
        guard target != origin else { return }

        applyEnvironmentMove(environmentId, in: workspaceId, to: target)
        undo?.register("Move Environment", touching: [workspaceId], undo: { [weak self] in
            self?.applyEnvironmentMove(environmentId, in: workspaceId, to: origin)
        }, redo: { [weak self] in
            self?.applyEnvironmentMove(environmentId, in: workspaceId, to: target)
        })
    }

    /// Deletes an environment. Undo puts it back, active again if it was.
    func deleteEnvironment(_ environmentId: UUID, in workspaceId: UUID, undoWith undo: UndoRegistrar? = nil) {
        guard !isWorkspaceReadOnly(workspaceId) else { return }
        guard let wIdx = workspaces.firstIndex(where: { $0.id == workspaceId }),
              let index = workspaces[wIdx].environments.firstIndex(where: { $0.id == environmentId }) else { return }
        let snapshot = workspaces[wIdx].environments[index]
        let wasActive = activeEnvironmentIds[workspaceId] == environmentId

        removeEnvironmentSnapshot(environmentId, in: workspaceId, restoringActiveTo: nil)

        undo?.register("Delete Environment", touching: [workspaceId], undo: { [weak self] in
            self?.insertEnvironmentSnapshot(snapshot, in: workspaceId, at: index, activating: wasActive)
        }, redo: { [weak self] in
            self?.removeEnvironmentSnapshot(environmentId, in: workspaceId, restoringActiveTo: nil)
        })
    }

    /// Replaces an environment's variables. Records an undo entry restoring the previous values.
    func setEnvironmentVariables(_ environmentId: UUID, in workspaceId: UUID, to variables: [KeyValuePair], actionName: String = "Edit Variables", undoWith undo: UndoRegistrar? = nil) {
        guard !isWorkspaceReadOnly(workspaceId) else { return }
        guard let oldVariables = environment(environmentId, in: workspaceId)?.variables,
              oldVariables != variables else { return }
        _ = updateEnvironment(environmentId, in: workspaceId) { $0.variables = variables }

        // Undo and redo merge by row (`VariableRows.revert`), so values scripts wrote in between survive.
        undo?.register(actionName, touching: [workspaceId], undo: { [weak self] in
            guard let self, let current = self.environment(environmentId, in: workspaceId)?.variables else { return }
            self.setEnvironmentVariables(environmentId, in: workspaceId, to: VariableRows.revert(current: current, applied: variables, original: oldVariables))
        }, redo: { [weak self] in
            guard let self, let current = self.environment(environmentId, in: workspaceId)?.variables else { return }
            self.setEnvironmentVariables(environmentId, in: workspaceId, to: VariableRows.revert(current: current, applied: oldVariables, original: variables))
        })
    }

    /// Adds a prebuilt environment, such as an imported one, as a single undo step.
    @discardableResult
    func addEnvironment(_ environment: WorkspaceEnvironment, to workspaceId: UUID, actionName: String, undoWith undo: UndoRegistrar? = nil) -> Bool {
        guard !isWorkspaceReadOnly(workspaceId) else { return false }
        guard let wIdx = workspaces.firstIndex(where: { $0.id == workspaceId }),
              !workspaces[wIdx].environments.contains(where: { $0.id == environment.id }) else { return false }
        let index = workspaces[wIdx].environments.count
        let activates = workspaces[wIdx].environments.isEmpty
        let previousActiveId = activeEnvironmentIds[workspaceId]

        insertEnvironmentSnapshot(environment, in: workspaceId, at: index, activating: activates)

        undo?.register(actionName, touching: [workspaceId], undo: { [weak self] in
            self?.removeEnvironmentSnapshot(environment.id, in: workspaceId, restoringActiveTo: previousActiveId)
        }, redo: { [weak self] in
            self?.insertEnvironmentSnapshot(environment, in: workspaceId, at: index, activating: activates)
        })
        return true
    }

    private func insertEnvironmentSnapshot(_ environment: WorkspaceEnvironment, in workspaceId: UUID, at index: Int, activating: Bool) {
        guard let wIdx = workspaces.firstIndex(where: { $0.id == workspaceId }),
              !workspaces[wIdx].environments.contains(where: { $0.id == environment.id }) else { return }
        workspaces[wIdx].environments.insert(environment, at: min(index, workspaces[wIdx].environments.count))
        scheduleSave()
        if activating {
            activeEnvironmentIds[workspaceId] = environment.id
            saveAppStateOnly()
        }
    }

    private func removeEnvironmentSnapshot(_ environmentId: UUID, in workspaceId: UUID, restoringActiveTo previousActiveId: UUID?) {
        guard let wIdx = workspaces.firstIndex(where: { $0.id == workspaceId }),
              let index = workspaces[wIdx].environments.firstIndex(where: { $0.id == environmentId }) else { return }
        workspaces[wIdx].environments.remove(at: index)
        scheduleSave()
        if activeEnvironmentIds[workspaceId] == environmentId {
            if let previousActiveId {
                activeEnvironmentIds[workspaceId] = previousActiveId
            } else {
                activeEnvironmentIds.removeValue(forKey: workspaceId)
            }
            saveAppStateOnly()
        }
    }

    private func applyEnvironmentMove(_ environmentId: UUID, in workspaceId: UUID, to index: Int) {
        guard let wIdx = workspaces.firstIndex(where: { $0.id == workspaceId }),
              let origin = workspaces[wIdx].environments.firstIndex(where: { $0.id == environmentId }) else { return }
        let environment = workspaces[wIdx].environments.remove(at: origin)
        workspaces[wIdx].environments.insert(environment, at: min(index, workspaces[wIdx].environments.count))
        scheduleSave()
    }

    /// Applies `update` to an environment. Nil if it doesn't exist.
    private func updateEnvironment<Result>(_ environmentId: UUID, in workspaceId: UUID, _ update: (inout WorkspaceEnvironment) -> Result) -> Result? {
        guard let wIdx = workspaces.firstIndex(where: { $0.id == workspaceId }),
              let eIdx = workspaces[wIdx].environments.firstIndex(where: { $0.id == environmentId }) else { return nil }
        let result = update(&workspaces[wIdx].environments[eIdx])
        scheduleSave()
        return result
    }

    // MARK: - Collection And Folder Variables

    /// The collection with this id, in any workspace.
    func collection(withId collectionId: UUID) -> Collection? {
        for workspace in workspaces {
            if let collection = workspace.collections.first(where: { $0.id == collectionId }) { return collection }
        }
        return nil
    }

}
