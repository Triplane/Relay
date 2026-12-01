import Foundation

/// A variable scope as scripts name it.
nonisolated enum ScriptVariableScope: String, Sendable, CaseIterable {
    /// `pm.variables`: this send's local values first, then the whole chain for reads.
    case variables
    case environment
    case collectionVariables
    case globals
    case workspaceVariables
    /// The innermost folder that defines a name (Bruno's `getFolderVar`). Read-only.
    case folder

    var displayName: String {
        switch self {
        case .variables: "local variables"
        case .environment: "the environment"
        case .collectionVariables: "collection variables"
        case .globals: "globals"
        case .workspaceVariables: "workspace variables"
        case .folder: "folder variables"
        }
    }
}

/// A change a script made to a persisted variable table, applied by `AppState` between phases.
nonisolated struct ScriptVariableWrite: Hashable, Sendable {
    enum Operation: Hashable, Sendable {
        case set(key: String, value: String)
        case unset(key: String)
        case clear
    }

    var location: VariableResolver.Location
    var operation: Operation
}

/// What a script sees of variables during a send: a snapshot of the persisted layers taken when the
/// phase starts, the send's local layer, and the writes made so far, which later reads see.
nonisolated struct ScriptVariableState: Sendable {
    enum Lookup: Equatable, Sendable {
        case value(String)
        /// Defined, but still sealed by another Mac. Scripts read it as undefined.
        case locked
        case missing

        var value: String? {
            if case .value(let value) = self { return value }
            return nil
        }
    }

    /// Persisted layers, highest priority first, as `AppState.variableLayers(for:)` builds them.
    private(set) var layers: [VariableResolver.Layer]
    /// `pm.variables.set` values: this send only, above every other layer.
    private(set) var local: [KeyValuePair]
    /// Persisted changes, in the order they were made.
    private(set) var writes: [ScriptVariableWrite] = []
    /// Name of the active environment, or nil.
    let environmentName: String?
    /// What `replaceIn` generates dynamic variables (`{{$guid}}`) with.
    let dynamicVariables: DynamicVariableEnvironment

    init(layers: [VariableResolver.Layer], local: [KeyValuePair] = [], dynamicVariables: DynamicVariableEnvironment = .system) {
        self.layers = layers
        self.local = local
        self.dynamicVariables = dynamicVariables
        self.environmentName = layers.lazy.compactMap { layer -> String? in
            if case .environment(let name, _) = layer.scope { return name }
            return nil
        }.first
    }

    /// Starts a new phase on fresh layers, keeping the local values but not the writes, which
    /// `AppState` has applied by then.
    func refreshed(layers: [VariableResolver.Layer]) -> ScriptVariableState {
        ScriptVariableState(layers: layers, local: local, dynamicVariables: dynamicVariables)
    }

    var localLayer: VariableResolver.Layer {
        VariableResolver.Layer(scope: .scriptLocal, variables: local, location: nil)
    }

    // MARK: - Reads

    func get(_ key: String, in scope: ScriptVariableScope) -> Lookup {
        switch scope {
        case .variables:
            let local = Self.lookup(key, in: self.local)
            if local != .missing { return local }
            for layer in layers {
                let found = Self.lookup(key, in: layer.variables)
                if found != .missing { return found }
            }
            return .missing
        case .folder:
            for layer in layers where Self.isFolder(layer) {
                let found = Self.lookup(key, in: layer.variables)
                if found != .missing { return found }
            }
            return .missing
        default:
            guard let index = layerIndex(for: scope) else { return .missing }
            return Self.lookup(key, in: layers[index].variables)
        }
    }

    /// Enabled, unlocked values by name. For `.variables`, the whole chain with higher layers winning.
    func toObject(_ scope: ScriptVariableScope) -> [String: String] {
        var result: [String: String] = [:]
        func add(_ rows: [KeyValuePair]) {
            for row in rows where row.enabled {
                let key = row.key.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !key.isEmpty, result[key] == nil else { continue }
                // Within one table the last row wins, as in resolution.
                if let value = Self.lookup(key, in: rows).value { result[key] = value }
            }
        }
        switch scope {
        case .variables:
            add(local)
            layers.forEach { add($0.variables) }
        case .folder:
            layers.filter(Self.isFolder).forEach { add($0.variables) }
        default:
            if let index = layerIndex(for: scope) { add(layers[index].variables) }
        }
        return result
    }

    /// Expands `{{tokens}}` the way the request will be resolved, local values included. Dynamic
    /// variables get a fresh value each time, as in Postman.
    func replaceIn(_ text: String) -> String {
        VariableResolver(layers: [localLayer] + layers, dynamicValues: .generated(dynamicVariables)).resolve(text).output
    }

    /// Whether the scope exists for this send (no environment may be active, for example).
    func isAvailable(_ scope: ScriptVariableScope) -> Bool {
        switch scope {
        case .variables, .folder: true
        default: layerIndex(for: scope).flatMap { layers[$0].location } != nil
        }
    }

    // MARK: - Writes

    /// Sets a value, returning a warning for the Console when the scope can't take it.
    mutating func set(_ key: String, _ value: String, in scope: ScriptVariableScope) -> String? {
        guard !key.isEmpty else { return "A variable name can't be empty." }
        if scope == .variables {
            local = local.upsertingScriptValue(key: key, value: value)
            return nil
        }
        switch writableLayer(for: scope) {
        case .failure(let warning):
            return warning
        case .success(let (index, location)):
            layers[index].variables = layers[index].variables.upsertingScriptValue(key: key, value: value)
            writes.append(ScriptVariableWrite(location: location, operation: .set(key: key, value: value)))
            return nil
        }
    }

    mutating func unset(_ key: String, in scope: ScriptVariableScope) -> String? {
        if scope == .variables {
            local = local.removingScriptValue(key: key)
            return nil
        }
        switch writableLayer(for: scope) {
        case .failure(let warning):
            return warning
        case .success(let (index, location)):
            let rows = layers[index].variables.removingScriptValue(key: key)
            guard rows != layers[index].variables else { return nil }
            layers[index].variables = rows
            writes.append(ScriptVariableWrite(location: location, operation: .unset(key: key)))
            return nil
        }
    }

    mutating func clear(_ scope: ScriptVariableScope) -> String? {
        if scope == .variables {
            local = []
            return nil
        }
        switch writableLayer(for: scope) {
        case .failure(let warning):
            return warning
        case .success(let (index, location)):
            guard !layers[index].variables.isEmpty else { return nil }
            layers[index].variables = []
            writes.append(ScriptVariableWrite(location: location, operation: .clear))
            return nil
        }
    }

    // MARK: - Helpers

    private enum WritableLayer {
        case success((Int, VariableResolver.Location))
        case failure(String)
    }

    private func writableLayer(for scope: ScriptVariableScope) -> WritableLayer {
        switch scope {
        case .folder:
            return .failure("Folder variables can't be set from scripts.")
        case .environment:
            guard let index = layerIndex(for: scope), let location = layers[index].location else {
                return .failure("No environment is active, so the environment variable wasn't set.")
            }
            return .success((index, location))
        case .collectionVariables:
            guard let index = layerIndex(for: scope), let location = layers[index].location else {
                return .failure("This request isn't in a collection, so the collection variable wasn't set.")
            }
            return .success((index, location))
        default:
            guard let index = layerIndex(for: scope), let location = layers[index].location else {
                return .failure("There's no \(scope.displayName) for this request, so the variable wasn't set.")
            }
            return .success((index, location))
        }
    }

    private func layerIndex(for scope: ScriptVariableScope) -> Int? {
        layers.firstIndex { layer in
            switch (scope, layer.scope) {
            case (.environment, .environment), (.collectionVariables, .collection),
                 (.workspaceVariables, .workspace), (.globals, .global):
                true
            default:
                false
            }
        }
    }

    private static func isFolder(_ layer: VariableResolver.Layer) -> Bool {
        if case .folder = layer.scope { return true }
        return false
    }

    private static func lookup(_ key: String, in rows: [KeyValuePair]) -> Lookup {
        guard let index = rows.scriptRowIndex(forKey: key) else { return .missing }
        return rows[index].isValueMissing ? .locked : .value(rows[index].value)
    }
}
