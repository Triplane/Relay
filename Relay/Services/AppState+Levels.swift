import Foundation

/// Where a level sits: its workspace, its collection, and the folders above it, innermost first.
/// A folder level's own folder comes first in `folders`.
struct LevelPlacement {
    var workspace: Workspace?
    var collection: Collection?
    var folders: [CollectionFolder]

    static let none = LevelPlacement(workspace: nil, collection: nil, folders: [])
}

/// A setting that can be set at some levels: where it's kept on each kind of level (nil where it
/// can't be set), the undo step's name, and how undo merges with later changes.
struct LevelProperty<Value: Equatable> {
    var request: WritableKeyPath<HTTPRequestModel, Value>?
    var folder: WritableKeyPath<CollectionFolder, Value>?
    var collection: WritableKeyPath<Collection, Value>?
    var workspace: WritableKeyPath<Workspace, Value>?
    var globals: WritableKeyPath<GlobalSettings, Value>?
    /// The undo step's name when the caller doesn't give one.
    var actionName: (Level) -> String
    /// What undo puts back: `original`, unless the property merges with what changed since
    /// (`current`) as variables do by row.
    var revert: (_ current: Value, _ applied: Value, _ original: Value) -> Value = { _, _, original in original }
}

extension LevelProperty where Value == AuthPolicy {
    static let auth = LevelProperty(
        request: \.auth, folder: \.auth, collection: \.auth, workspace: \.auth, globals: \.auth,
        actionName: { level in
            switch level {
            case .request: "Change Auth"
            case .folder: "Edit Folder Auth"
            case .collection: "Edit Collection Auth"
            case .workspace: "Edit Workspace Auth"
            case .globals: "Edit Global Auth"
            }
        }
    )
}

extension LevelProperty where Value == RequestSettings {
    /// Globals have none: their defaults are Settings → Network's preferences.
    static let requestSettings = LevelProperty(
        request: \.settings, folder: \.settings, collection: \.settings, workspace: \.settings, globals: nil,
        actionName: { level in
            switch level {
            case .request: "Change Request Settings"
            case .folder: "Edit Folder Settings"
            case .collection: "Edit Collection Settings"
            case .workspace, .globals: "Edit Workspace Settings"
            }
        }
    )
}

extension LevelProperty where Value == ScriptSet {
    static let scripts = LevelProperty(
        request: \.scripts, folder: \.scripts, collection: \.scripts, workspace: nil, globals: nil,
        actionName: { _ in "Edit Scripts" }
    )
}

extension LevelProperty where Value == [KeyValuePair] {
    /// Undo and redo merge by row (`VariableRows.revert`), so values scripts wrote in between
    /// survive.
    static let variables = LevelProperty(
        request: nil, folder: \.variables, collection: \.variables, workspace: \.variables, globals: \.variables,
        actionName: { level in level == .globals ? "Edit Global Variables" : "Edit Variables" },
        revert: { current, applied, original in VariableRows.revert(current: current, applied: applied, original: original) }
    )
}

extension LevelProperty where Value == CertificateSettings {
    static let certificates = LevelProperty(
        request: nil, folder: nil, collection: nil, workspace: \.certificates, globals: \.certificates,
        actionName: { _ in "Edit Certificates" }
    )
}

extension AppState {
    // MARK: - Placement

    /// The workspace, collection and folders above a level, or nil if it doesn't exist. A draft
    /// or unassigned request has no collection or folders; globals have nothing above them.
    func placement(of level: Level) -> LevelPlacement? {
        switch level {
        case .request(let id):
            guard let request = requests[id] else { return nil }
            guard let workspace = workspaces.first(where: { $0.id == request.workspaceId }) else { return LevelPlacement.none }
            let placement = collectionPlacement(of: id, in: workspace)
            return LevelPlacement(workspace: workspace, collection: placement?.collection, folders: placement?.folders ?? [])
        case .folder(let id):
            guard let location = locateItem(id),
                  let workspace = workspaces.first(where: { $0.id == location.workspaceId }),
                  let collection = workspace.collections.first(where: { $0.id == location.collectionId }),
                  let folder = collection.items.item(withId: id)?.folder else { return nil }
            let folders = ((collection.items.folderPath(to: id) ?? []) + [folder]).reversed()
            return LevelPlacement(workspace: workspace, collection: collection, folders: Array(folders))
        case .collection(let id):
            guard let workspace = workspaces.first(where: { $0.collections.contains { $0.id == id } }),
                  let collection = workspace.collections.first(where: { $0.id == id }) else { return nil }
            return LevelPlacement(workspace: workspace, collection: collection, folders: [])
        case .workspace(let id):
            guard let workspace = workspaces.first(where: { $0.id == id }) else { return nil }
            return LevelPlacement(workspace: workspace, collection: nil, folders: [])
        case .globals:
            return LevelPlacement.none
        }
    }

    // MARK: - Reading And Writing

    /// What a level sets for `property`, or nil if the level doesn't exist or can't set it.
    func value<Value>(_ property: LevelProperty<Value>, at level: Level) -> Value? {
        switch level {
        case .request(let id):
            guard let keyPath = property.request else { return nil }
            return requests[id]?[keyPath: keyPath]
        case .folder(let id):
            guard let keyPath = property.folder else { return nil }
            return collectionItem(withId: id)?.folder?[keyPath: keyPath]
        case .collection(let id):
            guard let keyPath = property.collection else { return nil }
            return collection(withId: id)?[keyPath: keyPath]
        case .workspace(let id):
            guard let keyPath = property.workspace else { return nil }
            return workspaces.first { $0.id == id }?[keyPath: keyPath]
        case .globals:
            guard let keyPath = property.globals else { return nil }
            return globals[keyPath: keyPath]
        }
    }

    /// Sets `property` at a level as a single undo step. Nothing happens if the level doesn't exist,
    /// can't set the property, already has this value, or is in a read-only workspace.
    func set<Value>(
        _ property: LevelProperty<Value>,
        at level: Level,
        to value: Value,
        actionName: String? = nil,
        undoWith undo: UndoRegistrar? = nil
    ) {
        guard let oldValue = self.value(property, at: level), oldValue != value, isLevelWritable(level) else { return }
        let actionName = actionName ?? property.actionName(level)
        if case .request(let id) = level, let keyPath = property.request, let request = requests[id] {
            var updated = request
            updated[keyPath: keyPath] = value
            updateRequest(updated, oldValue: request, actionName: actionName, undoWith: undo)
            return
        }
        apply(property, at: level, value)
        undo?.register(actionName, touching: undoScope(of: level), undo: { [weak self] in
            self?.replay(property, at: level, applied: value, original: oldValue)
        }, redo: { [weak self] in
            self?.replay(property, at: level, applied: oldValue, original: value)
        })
    }

    /// Whether edits may be made at a level: not in a read-only or unavailable workspace. Drafts and
    /// globals are always writable.
    func isLevelWritable(_ level: Level) -> Bool {
        switch level {
        case .globals: true
        case .request(let id): !isRequestReadOnly(id)
        case .workspace(let id): !isWorkspaceReadOnly(id)
        case .collection, .folder:
            placement(of: level)?.workspace.map { !isWorkspaceReadOnly($0.id) } ?? true
        }
    }

    /// Undo or redo of `set`: puts back `original` over a level that has `applied`, merged with
    /// anything changed since as the property says.
    private func replay<Value>(_ property: LevelProperty<Value>, at level: Level, applied: Value, original: Value) {
        guard let current = value(property, at: level) else { return }
        apply(property, at: level, property.revert(current, applied, original))
    }

    /// Writes `property` at a level without registering undo, and schedules a save.
    private func apply<Value>(_ property: LevelProperty<Value>, at level: Level, _ value: Value) {
        switch level {
        case .request(let id):
            guard let keyPath = property.request, requests[id] != nil else { return }
            requests[id]?[keyPath: keyPath] = value
        case .folder(let id):
            guard let keyPath = property.folder else { return }
            var found = false
            for wIdx in workspaces.indices where !found {
                for cIdx in workspaces[wIdx].collections.indices
                where workspaces[wIdx].collections[cIdx].items.updateFolder(id, keyPath, to: value) != nil {
                    found = true
                    break
                }
            }
            guard found else { return }
        case .collection(let id):
            guard let keyPath = property.collection,
                  let wIdx = workspaces.firstIndex(where: { $0.collections.contains { $0.id == id } }),
                  let cIdx = workspaces[wIdx].collections.firstIndex(where: { $0.id == id }) else { return }
            workspaces[wIdx].collections[cIdx][keyPath: keyPath] = value
        case .workspace(let id):
            guard let keyPath = property.workspace, let index = workspaces.firstIndex(where: { $0.id == id }) else { return }
            workspaces[index][keyPath: keyPath] = value
        case .globals:
            guard let keyPath = property.globals else { return }
            globals[keyPath: keyPath] = value
        }
        scheduleSave()
    }
}

extension AppState {
    /// The workspaces whose folders a change to a request touches, for tagging its undo step
    /// (`UndoRegistrar.register(_:touching:…)`): none for a draft, which lives outside folders.
    func undoScope(ofRequest id: UUID) -> Set<UUID> {
        guard !draftIds.contains(id), let workspaceId = requests[id]?.workspaceId else { return [] }
        return [workspaceId]
    }

    /// The workspaces whose folders a change at a level touches: none for globals or a draft.
    func undoScope(of level: Level) -> Set<UUID> {
        switch level {
        case .globals: []
        case .request(let id): undoScope(ofRequest: id)
        case .workspace(let id): [id]
        case .collection, .folder: placement(of: level)?.workspace.map { [$0.id] } ?? []
        }
    }
}

extension AppState {
    /// The workspace a tree position is in, for tagging an undo step; none for drafts.
    func undoScope(of destination: ItemDestination) -> Set<UUID> {
        workspaceId(for: destination).map { [$0] } ?? []
    }
}
