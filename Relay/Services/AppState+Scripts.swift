import Foundation

/// A level whose scripts run around a request's, for the inherited-scripts popover.
struct ScriptLevelSummary: Identifiable, Hashable {
    var owner: ScriptOwner
    var name: String
    var scripts: ScriptSet
    var iconName: String?
    var colorName: String?

    var id: ScriptOwner { owner }
}

extension AppState {
    // MARK: - Chain

    /// The levels whose scripts run around a request, outermost first: its collection, its folders
    /// from the outermost, then the request. Drafts have only their own.
    func scriptLevels(for request: HTTPRequestModel) -> [ScriptLevelSummary] {
        let workspace = workspaces.first(where: { $0.id == request.workspaceId })
        let placement = workspace.flatMap { collectionPlacement(of: request.id, in: $0) }
        var levels: [ScriptLevelSummary] = []
        if let collection = placement?.collection {
            levels.append(ScriptLevelSummary(
                owner: .collection(collection.id),
                name: collection.name,
                scripts: collection.scripts,
                iconName: collection.iconName,
                colorName: collection.colorName
            ))
            for folder in (placement?.folders ?? []).reversed() {
                levels.append(ScriptLevelSummary(
                    owner: .folder(folder.id),
                    name: folder.name,
                    scripts: folder.scripts,
                    colorName: collection.colorName
                ))
            }
        }
        levels.append(ScriptLevelSummary(owner: .request(request.id), name: request.name, scripts: request.scripts))
        return levels
    }

    /// The scripts a send runs: enabled levels' approved phases (`AppState+ScriptApproval`).
    func scriptChain(for request: HTTPRequestModel) -> ScriptChain {
        ScriptChain.build(levels: scriptLevels(for: request).map { level in
            var scripts = level.scripts
            for phase in ScriptPhase.allCases where !isScriptApproved(level.scripts, owner: level.owner, phase: phase) {
                scripts.setSource("", for: phase)
            }
            return (level.owner, level.name, scripts)
        })
    }

    /// The levels above an owner whose scripts also run, outermost first.
    func inheritedScriptLevels(for owner: ScriptOwner) -> [ScriptLevelSummary] {
        switch owner {
        case .request(let id):
            guard let request = requests[id] else { return [] }
            return Array(scriptLevels(for: request).dropLast())
        case .folder(let id):
            guard let placement = placement(of: .folder(id)), let collection = placement.collection else { return [] }
            var levels = [ScriptLevelSummary(
                owner: .collection(collection.id),
                name: collection.name,
                scripts: collection.scripts,
                iconName: collection.iconName,
                colorName: collection.colorName
            )]
            // The folders above this one, outermost first.
            for folder in placement.folders.dropFirst().reversed() {
                levels.append(ScriptLevelSummary(owner: .folder(folder.id), name: folder.name, scripts: folder.scripts, colorName: collection.colorName))
            }
            return levels
        case .collection:
            return []
        }
    }

    /// An owner's own level, named and coloured as it appears in the sidebar.
    func scriptLevel(for owner: ScriptOwner) -> ScriptLevelSummary? {
        switch owner {
        case .request(let id):
            guard let request = requests[id] else { return nil }
            return ScriptLevelSummary(owner: owner, name: request.name, scripts: request.scripts)
        case .folder(let id):
            guard let folder = collectionItem(withId: id)?.folder else { return nil }
            let colorName = locateItem(id).flatMap { collection(withId: $0.collectionId) }?.colorName
            return ScriptLevelSummary(owner: owner, name: folder.name, scripts: folder.scripts, colorName: colorName)
        case .collection(let id):
            guard let collection = collection(withId: id) else { return nil }
            return ScriptLevelSummary(
                owner: owner,
                name: collection.name,
                scripts: collection.scripts,
                iconName: collection.iconName,
                colorName: collection.colorName
            )
        }
    }

    // MARK: - Variables

    /// What scripts read variables from: the request's layers, plus this send's local values.
    func scriptVariableState(for request: HTTPRequestModel, local: [KeyValuePair] = []) -> ScriptVariableState {
        ScriptVariableState(layers: variableLayers(for: request), local: local, dynamicVariables: environment.dynamicVariables)
    }

    /// Applies script writes to the persisted tables. They autosave but aren't undoable, except a
    /// `clear()`, which wipes a whole table and so registers an undo step with `undo`. Returns
    /// warnings for writes whose table no longer exists.
    @discardableResult
    func applyScriptWrites(_ writes: [ScriptVariableWrite], undoWith undo: UndoRegistrar? = nil) -> [String] {
        var order: [VariableResolver.Location] = []
        var grouped: [VariableResolver.Location: [ScriptVariableWrite.Operation]] = [:]
        for write in writes {
            if grouped[write.location] == nil { order.append(write.location) }
            grouped[write.location, default: []].append(write.operation)
        }

        var warnings: [String] = []
        for location in order {
            guard let operations = grouped[location], var rows = variables(at: location) else {
                warnings.append("A variable table a script wrote to no longer exists, so the change was dropped.")
                continue
            }
            var clears = false
            for operation in operations {
                switch operation {
                case .set(let key, let value):
                    rows = rows.upsertingScriptValue(key: key, value: value)
                case .unset(let key):
                    rows = rows.removingScriptValue(key: key)
                case .clear:
                    rows = []
                    clears = true
                }
            }
            setVariables(at: location, to: rows, actionName: "Clear Variables (Script)", undoWith: clears ? undo : nil)
        }
        return warnings
    }

    /// The rows of a variable table, or nil if it doesn't exist.
    func variables(at location: VariableResolver.Location) -> [KeyValuePair]? {
        switch location {
        case .folder(let id):
            return collectionItem(withId: id)?.folder?.variables
        case .collection(let id):
            return collection(withId: id)?.variables
        case .environment(let workspaceId, let environmentId):
            return environment(environmentId, in: workspaceId)?.variables
        case .workspace(let id):
            return workspaces.first { $0.id == id }?.variables
        case .global:
            return globals.variables
        }
    }

    /// Replaces a variable table as a single undo step. Undo and redo merge by row, so values
    /// scripts wrote in between survive.
    func setVariables(at location: VariableResolver.Location, to rows: [KeyValuePair], actionName: String? = nil, undoWith undo: UndoRegistrar? = nil) {
        switch location {
        case .environment(let workspaceId, let environmentId):
            setEnvironmentVariables(environmentId, in: workspaceId, to: rows, actionName: actionName ?? "Edit Variables", undoWith: undo)
        case .folder(let id):
            set(.variables, at: .folder(id), to: rows, actionName: actionName, undoWith: undo)
        case .collection(let id):
            set(.variables, at: .collection(id), to: rows, actionName: actionName, undoWith: undo)
        case .workspace(let id):
            set(.variables, at: .workspace(id), to: rows, actionName: actionName, undoWith: undo)
        case .global:
            set(.variables, at: .globals, to: rows, actionName: actionName, undoWith: undo)
        }
    }

    // MARK: - Editing Scripts

    func scripts(of owner: ScriptOwner) -> ScriptSet? {
        value(.scripts, at: owner.level)
    }

    /// Replaces a request's, folder's or collection's scripts as a single undo step. A request's
    /// edit also touches its `updatedAt`.
    func setScripts(of owner: ScriptOwner, to scripts: ScriptSet, actionName: String = "Edit Scripts", undoWith undo: UndoRegistrar? = nil) {
        guard case .request(let id) = owner else {
            set(.scripts, at: owner.level, to: scripts, actionName: actionName, undoWith: undo)
            return
        }
        guard let request = requests[id], request.scripts != scripts, isLevelWritable(owner.level) else { return }
        var updated = request
        updated.scripts = scripts
        updated.updatedAt = Date()
        updateRequest(updated, oldValue: request, actionName: actionName, undoWith: undo)
    }

    // MARK: - Enabled

    /// The Scripts tab's Enabled switch, as a single undo step.
    func setScriptsEnabled(of owner: ScriptOwner, _ isEnabled: Bool, undoWith undo: UndoRegistrar? = nil) {
        guard var scripts = scripts(of: owner), scripts.isEnabled != isEnabled else { return }
        scripts.isEnabled = isEnabled
        setScripts(of: owner, to: scripts, actionName: isEnabled ? "Enable Scripts" : "Disable Scripts", undoWith: undo)
    }
}
