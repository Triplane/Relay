import Foundation

// Variables, auth and the shape of collections: the tools that let a client set a workspace up the
// way the user would, without handling a credential. Secret variables and auth credentials are
// never shown, and can only be given variable references, so a value a client knows never becomes a
// secret and a secret never reaches a client.

extension MCPToolHost {
    // MARK: - Variables

    /// Where a variables tool acts: one of environmentId, collectionId or folderId, `global`, or
    /// else the workspace's own variables.
    struct VariableTarget {
        var location: VariableResolver.Location
        /// Nil for globals.
        var workspaceId: UUID?
        var name: String
    }

    func variableTarget(_ arguments: MCPArguments) throws -> VariableTarget {
        let environmentId = try arguments.uuid("environmentId")
        let collectionId = try arguments.uuid("collectionId")
        let folderId = try arguments.uuid("folderId")
        let isGlobal = try arguments.bool("global", default: false)
        let given = [environmentId != nil, collectionId != nil, folderId != nil, isGlobal].count { $0 }
        guard given <= 1 else {
            throw MCPToolInputError("Give at most one of environmentId, collectionId, folderId or global.")
        }

        if let environmentId {
            for workspace in appState.workspaces where isInScope(workspace.id) {
                if let environment = workspace.environments.first(where: { $0.id == environmentId }) {
                    return VariableTarget(location: .environment(workspaceId: workspace.id, environmentId: environmentId), workspaceId: workspace.id, name: environment.name)
                }
            }
            throw MCPToolInputError("No environment with id \(environmentId.uuidString). Call list_variables to find environment ids.")
        }
        if let collectionId {
            let (collection, workspaceId) = try collection(withId: collectionId)
            return VariableTarget(location: .collection(collectionId), workspaceId: workspaceId, name: collection.name)
        }
        if let folderId {
            let (folder, workspaceId) = try folder(withId: folderId)
            return VariableTarget(location: .folder(folderId), workspaceId: workspaceId, name: folder.name)
        }
        if isGlobal {
            return VariableTarget(location: .global, workspaceId: nil, name: "Globals")
        }
        let workspace = try requireWorkspace(arguments.uuid("workspaceId"))
        return VariableTarget(location: .workspace(workspace.id), workspaceId: workspace.id, name: workspace.name)
    }

    func listVariables(_ arguments: MCPArguments) throws -> MCPToolResult {
        if let requestId = try arguments.uuid("requestId") {
            let request = try request(withId: requestId)
            let layers = appState.variableLayers(for: request)
            let redaction = redaction(for: request)
            // Every token written, defined or not; `missing` says which resolve to nothing.
            var used: [String] = []
            for text in requestTexts(request) {
                let string = text as NSString
                for match in VariableResolver.pattern.matches(in: text, range: NSRange(location: 0, length: string.length)) {
                    let name = string.substring(with: match.range(at: 1))
                    if !used.contains(name) { used.append(name) }
                }
            }
            let scopes: [JSONValue] = layers.compactMap { layer in
                layer.location.map { .object(scopeDescription($0, variables: layer.variables, redaction: redaction)) }
            }
            return .success([
                "scopes": .array(scopes),
                "used": .array(used.map { .string($0) }),
                "missing": .array(appState.preparedRequest(for: request).missingVariables.map { .string($0) })
            ])
        }

        let workspace = try requireWorkspace(arguments.uuid("workspaceId"))
        let redaction = redaction(forWorkspace: workspace)
        var scopes: [JSONValue] = workspace.environments.map {
            .object(scopeDescription(.environment(workspaceId: workspace.id, environmentId: $0.id), variables: $0.variables, redaction: redaction))
        }
        scopes.append(.object(scopeDescription(.workspace(workspace.id), variables: workspace.variables, redaction: redaction)))
        for collection in workspace.collections {
            if !collection.variables.isEmpty {
                scopes.append(.object(scopeDescription(.collection(collection.id), variables: collection.variables, redaction: redaction)))
            }
            for folder in Self.folders(in: collection.items) where !folder.variables.isEmpty {
                scopes.append(.object(scopeDescription(.folder(folder.id), variables: folder.variables, redaction: redaction)))
            }
        }
        scopes.append(.object(scopeDescription(.global, variables: appState.globals.variables, redaction: redaction)))
        return .success(["scopes": .array(scopes)])
    }

    func setVariables(_ arguments: MCPArguments) throws -> MCPToolResult {
        let patch = try variablePatch(arguments)
        if let workspaceId = patch.target.workspaceId {
            try requireWritable(workspaceId)
        }
        let changed = patch.rows != patch.previous
        if changed {
            appState.setVariables(at: patch.target.location, to: patch.rows, undoWith: context.undo)
        }
        var result = scopeDescription(patch.target.location, variables: patch.rows, redaction: variableRedaction(for: patch.target))
        result["changed"] = .bool(changed)
        return .success(.object(result))
    }

    /// What `set_variables` would leave at its target, worked out without changing anything, so
    /// the agent can check it before it runs.
    struct VariablePatch {
        var target: VariableTarget
        var previous: [KeyValuePair]
        var rows: [KeyValuePair]
    }

    func variablePatch(_ arguments: MCPArguments) throws -> VariablePatch {
        let target = try variableTarget(arguments)
        if target.location == .global, context.scopedWorkspaceId != nil {
            throw MCPToolInputError("Global variables reach every workspace, so they can't be changed from this chat.")
        }
        guard let previous = appState.variables(at: target.location) else {
            throw MCPToolInputError("Those variables couldn't be found.")
        }

        let removals = try (arguments.array("remove") ?? []).enumerated().map { index, value -> String in
            guard let key = value.stringValue else { throw MCPToolInputError("“remove[\(index)]” must be a string.") }
            return key
        }
        let sets = try arguments.array("set") ?? []
        guard !sets.isEmpty || !removals.isEmpty else {
            throw MCPToolInputError("Give set, remove or both.")
        }

        var rows = previous.filter { !removals.contains($0.key) }
        for (index, value) in sets.enumerated() {
            guard let object = value.objectValue else {
                throw MCPToolInputError("“set[\(index)]” must be an object with key and value.")
            }
            let item = MCPArguments(object)
            let key: String
            let row: KeyValuePair
            do {
                key = try item.string("key")
                guard !key.isEmpty else { throw MCPToolInputError("“key” must not be empty.") }
                let existing = previous.first { $0.key == key }
                row = try Self.variableRow(key: key, item: item, existing: existing)
            } catch let error as MCPToolInputError {
                throw MCPToolInputError("“set[\(index)]”: \(error.message)")
            }
            if let position = rows.firstIndex(where: { $0.key == key }) {
                rows[position] = row
                rows = rows.enumerated().filter { $0.offset == position || $0.element.key != key }.map(\.element)
            } else {
                rows.append(row)
            }
        }
        return VariablePatch(target: target, previous: previous, rows: rows)
    }

    /// One row of `set_variables`' `set`. Fields left out keep the existing row's. A secret's value
    /// can't be given or revealed: it stays what the user entered, or empty for them to fill in.
    private static func variableRow(key: String, item: MCPArguments, existing: KeyValuePair?) throws -> KeyValuePair {
        let givenValue = try item.optionalString("value")
        let givenSecret = item.value("secret") == nil ? nil : try item.bool("secret", default: false)
        let isSecret = givenSecret ?? existing?.secret ?? false
        if existing?.secret == true, givenSecret == false {
            throw MCPToolInputError("“\(key)” is a secret variable, and only the user can make it visible.")
        }

        var row = existing ?? KeyValuePair(key: key)
        let keepsValue = givenValue == nil || givenValue == MCPRedaction.placeholder || givenValue == MCPRedaction.secretPlaceholder
        if isSecret {
            let clearsEmpty = givenValue == "" && (existing?.value.isEmpty ?? true)
            guard keepsValue || clearsEmpty else {
                throw MCPToolInputError("“\(key)” is secret, so its value can't be set here. Leave value out; the user enters it in Relay.")
            }
        } else if let givenValue, !keepsValue {
            if row.value != givenValue { row.value = givenValue }
        } else if givenValue != nil, existing == nil {
            throw MCPToolInputError("\(MCPRedaction.placeholder) stands for a hidden value, and “\(key)” has none to keep. Give the real value.")
        }
        row.secret = isSecret
        row.enabled = try item.bool("enabled", default: existing?.enabled ?? true)
        if let description = try item.optionalString("description") { row.description = description }
        return row
    }

    /// A scope of variables as tools show it: values hidden where they're secret or look like it.
    func scopeDescription(_ location: VariableResolver.Location, variables: [KeyValuePair], redaction: MCPRedaction) -> [String: JSONValue] {
        var result: [String: JSONValue] = [:]
        switch location {
        case .environment(let workspaceId, let environmentId):
            let environment = appState.environment(environmentId, in: workspaceId)
            result["scope"] = "environment"
            result["id"] = .string(environmentId.uuidString)
            result["name"] = .optionalString(environment?.name)
            result["isActive"] = .bool(appState.activeEnvironment(forWorkspace: workspaceId)?.id == environmentId)
        case .workspace(let id):
            result["scope"] = "workspace"
            result["id"] = .string(id.uuidString)
            result["name"] = .optionalString(appState.workspace(withId: id)?.name)
        case .collection(let id):
            result["scope"] = "collection"
            result["id"] = .string(id.uuidString)
            result["name"] = .optionalString(appState.collection(withId: id)?.name)
        case .folder(let id):
            result["scope"] = "folder"
            result["id"] = .string(id.uuidString)
            result["name"] = .optionalString(appState.collectionItem(withId: id)?.folder?.name)
        case .global:
            result["scope"] = "global"
        }
        result["variables"] = .array(variables.map { row in
            var entry: [String: JSONValue] = ["key": .string(row.key)]
            if row.secret {
                entry["value"] = .string(row.value.isEmpty ? "" : MCPRedaction.placeholder)
                entry["secret"] = true
                if row.isValueMissing { entry["missing"] = true }
            } else {
                entry["value"] = .string(redaction.value(of: row.key, row.value))
            }
            if !row.enabled { entry["enabled"] = false }
            if !row.description.isEmpty { entry["description"] = .string(redaction.scrub(row.description)) }
            return .object(entry)
        })
        return result
    }

    /// Every value a workspace's variables (and globals) hold that should be hidden.
    func redaction(forWorkspace workspace: Workspace) -> MCPRedaction {
        var rows = workspace.variables + workspace.environments.flatMap(\.variables) + appState.globals.variables
        for collection in workspace.collections {
            rows += collection.variables + Self.folders(in: collection.items).flatMap(\.variables)
        }
        return Self.redaction(hiding: rows)
    }

    private func variableRedaction(for target: VariableTarget) -> MCPRedaction {
        guard let workspace = target.workspaceId.flatMap(appState.workspace(withId:)) else {
            return Self.redaction(hiding: appState.globals.variables)
        }
        return redaction(forWorkspace: workspace)
    }

    /// The values of secret rows, hidden whole however short, and of rows whose names usually hold
    /// a secret.
    private static func redaction(hiding rows: [KeyValuePair]) -> MCPRedaction {
        let rows = rows.filter { !$0.value.isEmpty }
        let secrets = rows.filter { $0.secret || MCPRedaction.isSensitiveName($0.key) }.map(\.value)
        let declared = rows.filter { $0.secret && !WorkspaceSecrets.isReference($0.value) }.map(\.value)
        return MCPRedaction(secrets: secrets, declaredSecrets: declared)
    }

    /// The text of a request that can hold `{{tokens}}`.
    func requestTexts(_ request: HTTPRequestModel) -> [String] {
        var texts = [request.url]
        texts += request.headers.filter(\.enabled).flatMap { [$0.key, $0.value] }
        texts += request.queryParams.filter(\.enabled).flatMap { [$0.key, $0.value] }
        if let body = try? JSONEncoder().encode(request.body) { texts.append(String(decoding: body, as: UTF8.self)) }
        return texts
    }

    static func folders(in items: [CollectionItem]) -> [CollectionFolder] {
        items.flatMap { item -> [CollectionFolder] in
            guard case .folder(let folder) = item else { return [] }
            return [folder] + folders(in: folder.children)
        }
    }

    // MARK: - Auth

    /// The level an auth tool acts on: one of requestId, folderId or collectionId, `global`, or
    /// else the workspace.
    private func authTarget(_ arguments: MCPArguments) throws -> (owner: Level, workspaceId: UUID?, name: String) {
        let requestId = try arguments.uuid("requestId")
        let folderId = try arguments.uuid("folderId")
        let collectionId = try arguments.uuid("collectionId")
        let isGlobal = try arguments.bool("global", default: false)
        guard [requestId != nil, folderId != nil, collectionId != nil, isGlobal].count(where: { $0 }) <= 1 else {
            throw MCPToolInputError("Give at most one of requestId, folderId, collectionId or global.")
        }
        if let requestId {
            let request = try request(withId: requestId)
            let name = request.sidebarTitle(isDraft: appState.isDraft(requestId))
            return (.request(requestId), appState.hasWorkspace(request.workspaceId) ? request.workspaceId : nil, name)
        }
        if let folderId {
            let (folder, workspaceId) = try folder(withId: folderId)
            return (.folder(folderId), workspaceId, folder.name)
        }
        if let collectionId {
            let (collection, workspaceId) = try collection(withId: collectionId)
            return (.collection(collectionId), workspaceId, collection.name)
        }
        if isGlobal {
            return (.globals, nil, "Globals")
        }
        let workspace = try requireWorkspace(arguments.uuid("workspaceId"))
        return (.workspace(workspace.id), workspace.id, workspace.name)
    }

    func getAuth(_ arguments: MCPArguments) throws -> MCPToolResult {
        let target = try authTarget(arguments)
        return .success(.object(authDescription(of: target.owner, name: target.name)))
    }

    func setAuth(_ arguments: MCPArguments) throws -> MCPToolResult {
        let target = try authTarget(arguments)
        if target.owner == .globals, context.scopedWorkspaceId != nil {
            throw MCPToolInputError("Global auth reaches every workspace, so it can't be changed from this chat.")
        }
        let isDraft = if case .request(let id) = target.owner { appState.isDraft(id) } else { false }
        if let workspaceId = target.workspaceId, !isDraft {
            try requireWritable(workspaceId)
        }
        let previous = appState.authPolicy(of: target.owner) ?? .inherit
        let policy = try Self.authPolicy(from: arguments.value("auth"), keeping: previous)

        let changed = policy != previous
        if changed {
            appState.setAuth(of: target.owner, to: policy, undoWith: context.undo)
        }
        var result = authDescription(of: target.owner, name: target.name)
        result["changed"] = .bool(changed)
        return .success(.object(result))
    }

    /// What a `set_auth` would change, without changing it, so the Agent can judge it first.
    struct AuthPatch {
        var owner: Level
        var name: String
        var previous: AuthPolicy
        var policy: AuthPolicy
    }

    func authPatch(_ arguments: MCPArguments) throws -> AuthPatch {
        let target = try authTarget(arguments)
        let previous = appState.authPolicy(of: target.owner) ?? .inherit
        let policy = try Self.authPolicy(from: arguments.value("auth"), keeping: previous)
        return AuthPatch(owner: target.owner, name: target.name, previous: previous, policy: policy)
    }

    /// `set_auth`'s `auth`: "inherit", "none", or a config as Relay stores it. A credential must be
    /// empty, variable references, or the placeholder for the value already there.
    static func authPolicy(from value: JSONValue?, keeping previous: AuthPolicy) throws -> AuthPolicy {
        switch value {
        case nil:
            throw MCPToolInputError("Missing required argument “auth”.")
        case .string("inherit")?:
            return .inherit
        case .string("none")?:
            return .none
        case .object(let object)? where object.count == 1:
            let config: AuthConfig
            do {
                config = try JSONDecoder().decode(AuthConfig.self, from: JSONValue.object(object).encodedData())
            } catch {
                throw MCPToolInputError("“auth” isn't a valid \(object.keys.first ?? "") config: \(error.localizedDescription)")
            }
            if case .unsupported(let unknown) = config {
                throw MCPToolInputError("“\(unknown.type)” isn't an auth type. Use \(authTypeNames).")
            }
            if config == .none { return .none }

            var kept: [String: String] = [:]
            if case .custom(let old) = previous, old.kind == config.kind {
                old.forEachField { field, value in kept[field.name] = value }
            }
            return .custom(try config.mapFields { field, value in
                guard field.kind == .secret else { return value }
                if value == MCPRedaction.placeholder || value == MCPRedaction.secretPlaceholder {
                    guard let old = kept[field.name] else {
                        throw MCPToolInputError("“\(field.name)” has \(value), but there's no existing value to keep. Use a {{variable}}.")
                    }
                    return old
                }
                guard value.isEmpty || WorkspaceSecrets.isReference(value) else {
                    throw MCPToolInputError("“\(field.name)” is a credential, so it must be a {{variable}} reference or empty. Refer to a secret variable; the user enters its value in Relay.")
                }
                return value
            })
        default:
            throw MCPToolInputError("“auth” must be \"inherit\", \"none\" or an object with one key, the auth type.")
        }
    }

    nonisolated static let authTypeNames = "bearer, basic, \(APIKeyAuth.typeKey), \(JWTAuth.typeKey), \(OAuth2Auth.typeKey), \(OAuth1Auth.typeKey), \(DigestAuth.typeKey), \(NTLMAuth.typeKey), \(AWSSigV4Auth.typeKey) or \(HawkAuth.typeKey)"

    /// A level's own auth as stored, credentials hidden unless they're variable references, and the
    /// auth that applies there after inheritance.
    private func authDescription(of owner: Level, name: String) -> [String: JSONValue] {
        let policy = appState.authPolicy(of: owner) ?? .inherit
        let effective: EffectiveAuth = switch (owner, policy) {
        case (.request(let id), _): appState.effectiveAuth(for: id)
        case (_, .inherit): appState.inheritedAuth(for: owner)
        case (_, .none): EffectiveAuth(auth: .none, source: .none, owner: owner)
        case (_, .custom(let config)): EffectiveAuth(auth: config, source: owner.source, owner: owner)
        }

        let auth: JSONValue
        switch policy {
        case .inherit:
            auth = "inherit"
        case .none:
            auth = "none"
        case .custom(let config):
            let hidden = config.mapSecrets { $0.isEmpty || WorkspaceSecrets.isReference($0) ? $0 : MCPRedaction.secretPlaceholder }
            auth = (try? JSONEncoder().encode(hidden)).flatMap { try? JSONValue.decode($0) } ?? .null
        }
        var result: [String: JSONValue] = [
            "level": .string(owner.source.rawValue.lowercased()),
            "name": .string(name),
            "auth": auth,
            "effective": .string(effective.auth.displayName)
        ]
        if policy == .inherit, effective.auth != .none {
            result["effectiveFrom"] = .string(effective.source.rawValue.lowercased())
        }
        if let id = owner.id {
            result["id"] = .string(id.uuidString)
        }
        return result
    }

    // MARK: - Collections and Folders

    func collection(withId id: UUID) throws -> (Collection, UUID) {
        guard let workspace = appState.workspaces.first(where: { $0.collections.contains { $0.id == id } }),
              isInScope(workspace.id), let collection = workspace.collections.first(where: { $0.id == id }) else {
            throw MCPToolInputError("No collection with id \(id.uuidString). Call list_requests to find collection ids.")
        }
        return (collection, workspace.id)
    }

    func folder(withId id: UUID) throws -> (CollectionFolder, UUID) {
        guard let location = appState.locateItem(id), isInScope(location.workspaceId),
              let folder = appState.collectionItem(withId: id)?.folder else {
            throw MCPToolInputError("No folder with id \(id.uuidString). Call list_requests to find folder ids.")
        }
        return (folder, location.workspaceId)
    }

    /// A collection or folder to put something in, from collectionId or folderId.
    private func parent(_ arguments: MCPArguments) throws -> (parent: ItemParent, workspaceId: UUID)? {
        let collectionId = try arguments.uuid("collectionId")
        let folderId = try arguments.uuid("folderId")
        switch (collectionId, folderId) {
        case (let id?, nil): return (.collection(id), try collection(withId: id).1)
        case (nil, let id?): return (.folder(id), try folder(withId: id).1)
        case (nil, nil): return nil
        default: throw MCPToolInputError("Give collectionId or folderId, not both.")
        }
    }

    func createFolder(_ arguments: MCPArguments) throws -> MCPToolResult {
        let name = try arguments.string("name").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw MCPToolInputError("Argument “name” must not be empty.") }

        guard let target = try parent(arguments) else {
            let workspace = try requireWorkspace(arguments.uuid("workspaceId"))
            try requireWritable(workspace.id)
            guard let id = appState.createCollection(in: workspace.id, name: name, undoWith: context.undo) else {
                throw MCPToolInputError("The collection couldn't be created.")
            }
            return .success(["kind": "collection", "id": .string(id.uuidString), "name": .string(name), "workspaceId": .string(workspace.id.uuidString)])
        }
        try requireWritable(target.workspaceId)
        guard let id = appState.createFolder(in: target.parent, name: name, undoWith: context.undo) else {
            throw MCPToolInputError("The folder couldn't be created.")
        }
        return .success(["kind": "folder", "id": .string(id.uuidString), "name": .string(name), "workspaceId": .string(target.workspaceId.uuidString)])
    }

    /// A request, draft, folder or collection, by id, with the workspace it's in.
    private enum Item {
        case request(HTTPRequestModel)
        case folder(CollectionFolder, workspaceId: UUID)
        case collection(Collection, workspaceId: UUID)
    }

    private func item(withId id: UUID) throws -> Item {
        if appState.requests[id] != nil {
            return .request(try request(withId: id))
        }
        if appState.collectionItem(withId: id)?.folder != nil {
            let (folder, workspaceId) = try folder(withId: id)
            return .folder(folder, workspaceId: workspaceId)
        }
        if appState.collection(withId: id) != nil {
            let (collection, workspaceId) = try collection(withId: id)
            return .collection(collection, workspaceId: workspaceId)
        }
        throw MCPToolInputError("No request, folder or collection with id \(id.uuidString). Call list_requests to find ids.")
    }

    /// Throws unless a request's or folder's place in a collection may change. Drafts always may.
    private func requireMovable(_ id: UUID) throws {
        if let location = appState.locateItem(id) {
            try requireWritable(location.workspaceId)
        }
    }

    func moveItem(_ arguments: MCPArguments) throws -> MCPToolResult {
        let id = try arguments.requiredUUID("id")
        let item = try item(withId: id)
        if case .collection = item {
            throw MCPToolInputError("Collections can't be moved here; move their requests and folders instead.")
        }
        try requireMovable(id)

        let index = try arguments.value("index").map { value -> Int in
            guard let index = value.intValue, index >= 0 else { throw MCPToolInputError("Argument “index” must be a whole number of at least 0.") }
            return index
        } ?? .max
        let toDrafts = try arguments.bool("toDrafts", default: false)
        let destination: ItemDestination
        if toDrafts {
            guard try parent(arguments) == nil else { throw MCPToolInputError("Give toDrafts, collectionId or folderId, only one.") }
            destination = .drafts(index: index)
        } else {
            guard let target = try parent(arguments) else {
                throw MCPToolInputError("Give collectionId or folderId to move into, or toDrafts.")
            }
            try requireWritable(target.workspaceId)
            destination = switch target.parent {
            case .collection(let id): .collection(id, index: index)
            case .folder(let id): .folder(id, index: index)
            }
        }

        let actionName = appState.isDraft(id) && !toDrafts ? "Save Draft" : "Move"
        guard appState.moveItem(id, to: destination, actionName: actionName, undoWith: context.undo) else {
            if case .folder = item, toDrafts { throw MCPToolInputError("A folder can't become a draft.") }
            throw MCPToolInputError("Nothing moved: it's already there, or a folder can't go inside itself.")
        }
        var result: [String: JSONValue] = ["id": .string(id.uuidString), "moved": true, "isDraft": .bool(appState.isDraft(id))]
        if let location = appState.locateItem(id) {
            result["collectionId"] = .string(location.collectionId.uuidString)
            result["folderId"] = .optionalString(location.parentFolderId?.uuidString)
        }
        return .success(.object(result))
    }

    func renameItem(_ arguments: MCPArguments) throws -> MCPToolResult {
        let id = try arguments.requiredUUID("id")
        let name = try arguments.string("name").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw MCPToolInputError("Argument “name” must not be empty.") }

        switch try item(withId: id) {
        case .request(let request):
            if !appState.isDraft(id) { try requireMovable(id) }
            var renamed = request
            renamed.name = name
            if renamed != request {
                appState.updateRequest(renamed, oldValue: request, actionName: "Rename Request", undoWith: context.undo)
            }
        case .folder(_, let workspaceId):
            try requireWritable(workspaceId)
            appState.renameFolder(id, to: name, undoWith: context.undo)
        case .collection(_, let workspaceId):
            try requireWritable(workspaceId)
            appState.renameCollection(id, in: workspaceId, to: name, undoWith: context.undo)
        }
        return .success(["id": .string(id.uuidString), "name": .string(name)])
    }

    func deleteItem(_ arguments: MCPArguments) throws -> MCPToolResult {
        let id = try arguments.requiredUUID("id")
        let kind: String
        switch try item(withId: id) {
        case .request:
            if appState.isDraft(id) {
                appState.deleteDraft(id, undoWith: context.undo)
                kind = "draft"
            } else {
                try requireMovable(id)
                appState.deleteRequest(id, undoWith: context.undo)
                kind = "request"
            }
        case .folder(_, let workspaceId):
            try requireWritable(workspaceId)
            appState.deleteFolder(id, undoWith: context.undo)
            kind = "folder"
        case .collection(_, let workspaceId):
            try requireWritable(workspaceId)
            appState.deleteCollection(id, in: workspaceId, undoWith: context.undo)
            kind = "collection"
        }
        return .success(["id": .string(id.uuidString), "kind": .string(kind), "deleted": true])
    }
}

nonisolated private extension Level {
    var id: UUID? {
        switch self {
        case .request(let id), .folder(let id), .collection(let id), .workspace(let id): id
        case .globals: nil
        }
    }
}

// MARK: - Registration

nonisolated extension MCPToolCatalog {
    static let workspaceTools: [MCPTool] = [
        MCPTool(
            name: listVariables,
            title: "List Variables",
            description: """
            Lists variables by scope. With requestId, the scopes that request resolves {{tokens}} \
            from, highest precedence first (its folders innermost first, the active environment, its \
            collection, the workspace, then globals), plus used (the variables it refers to) and \
            missing (those that resolve to nothing). Without, every scope in the workspace: each \
            environment (isActive marks the active one), the workspace's own variables, the \
            collections and folders that have any, and globals. A secret variable's value is never \
            shown: it's [redacted], or empty when there's none, and missing is true when it has no \
            value on this Mac. Values that look like credentials are [redacted] too.
            """,
            input: objectSchema([
                "requestId": uuidProperty("A request or draft, from list_requests."),
                "workspaceId": uuidProperty("The workspace to list, when there's no requestId. Required when Relay has more than one.")
            ]),
            output: MCPToolOutputSchemas.listVariables,
            kind: .read,
            agent: MCPTool.Agent(presentation: .init(.read, "Read Variables", chip: .target(or: "Workspace"))),
            handler: { host, arguments in try host.listVariables(arguments) }
        ),
        MCPTool(
            name: setVariables,
            title: "Set Variables",
            description: """
            Adds, changes or removes variables in one scope: an environment (environmentId), a \
            collection (collectionId), a folder (folderId), or by default the workspace's own. Each \
            set row replaces the variable with its key, or is added at the end; fields it leaves out \
            keep their values. remove deletes variables by key. Keys are case-sensitive. A secret \
            variable's value can't be set here: add one with secret true and no value, then ask the \
            user to enter it in Relay; leave value out (or give [redacted]) to keep an existing \
            one's. Refer to variables as {{name}} in requests and auth. A read-only workspace's \
            variables can't be changed. Returns the scope's variables as list_variables shows them.
            """,
            input: objectSchema([
                "environmentId": uuidProperty("An environment, from list_variables."),
                "collectionId": uuidProperty("A collection, from list_requests."),
                "folderId": uuidProperty("A folder, from list_requests."),
                "global": ["type": "boolean", "description": "Change the global variables, which every workspace sees."],
                "workspaceId": uuidProperty("The workspace whose own variables to change. Required when Relay has more than one."),
                "set": [
                    "type": "array",
                    "description": "Variables to add or change.",
                    "items": [
                        "type": "object",
                        "properties": [
                            "key": ["type": "string"],
                            "value": ["type": "string", "description": "Leave out for a secret."],
                            "secret": ["type": "boolean", "description": "Keep the value on this Mac and hide it from tools. Can't be turned off here."],
                            "enabled": ["type": "boolean", "description": "Disabled variables are kept but don't resolve. Defaults to true."],
                            "description": ["type": "string"]
                        ],
                        "required": ["key"]
                    ]
                ],
                "remove": stringArray("Keys of variables to delete.")
            ]),
            output: MCPToolOutputSchemas.setVariables,
            kind: .edit,
            annotations: ["readOnlyHint": false, "destructiveHint": true, "idempotentHint": true, "openWorldHint": false],
            agent: MCPTool.Agent(presentation: .init(.write, "Edit Variables", chip: .target(or: "Workspace")), approval: .setVariables),
            handler: { host, arguments in try host.setVariables(arguments) }
        ),
        MCPTool(
            name: getAuth,
            title: "Get Auth",
            description: """
            Reads the auth one level sets, and the auth that applies there after inheritance. Give \
            requestId, folderId or collectionId, or none for the workspace's own. auth is "inherit", \
            "none", or the config as Relay stores it: an object keyed by its type, as set_auth \
            takes. Credentials appear only as {{variable}} references, and are [secret] otherwise. \
            effective names the auth that applies, and effectiveFrom the level it comes from when \
            this one inherits.
            """,
            input: objectSchema([
                "requestId": uuidProperty("A request or draft, from list_requests."),
                "folderId": uuidProperty("A folder, from list_requests."),
                "collectionId": uuidProperty("A collection, from list_requests."),
                "global": ["type": "boolean", "description": "Read the global auth, which every workspace inherits last."],
                "workspaceId": uuidProperty("The workspace whose own auth to read. Required when Relay has more than one.")
            ]),
            output: MCPToolOutputSchemas.getAuth,
            kind: .read,
            agent: MCPTool.Agent(presentation: .init(.read, "Read Auth", chip: .target(or: "Workspace"))),
            handler: { host, arguments in try host.getAuth(arguments) }
        ),
        MCPTool(
            name: setAuth,
            title: "Set Auth",
            description: """
            Sets the auth of a request (requestId), folder (folderId), collection (collectionId) or, \
            by default, the workspace. auth is "inherit" (use the level above), "none" (turn auth \
            off here and below), or one config keyed by its type, such as \
            {"bearer": {"token": "{{token}}"}}, {"basic": {"username": "{{user}}", "password": \
            "{{password}}"}} or {"apiKey": {"key": "X-API-Key", "value": "{{apiKey}}", "in": \
            "header"}} (in is header or query). The types are \(MCPToolHost.authTypeNames); call \
            get_auth on a level that uses one to see its fields. Credentials must be {{variable}} \
            references, ideally to a secret variable (see set_variables), or empty; [secret] keeps \
            the value already there. A request uses the first level that doesn't inherit: its own, \
            its folders' (innermost first), its collection's, the workspace's, then the global \
            auth. A read-only workspace's auth can't be changed.
            """,
            input: objectSchema([
                "requestId": uuidProperty("A request or draft, from list_requests."),
                "folderId": uuidProperty("A folder, from list_requests."),
                "collectionId": uuidProperty("A collection, from list_requests."),
                "global": ["type": "boolean", "description": "Set the global auth, which every workspace inherits last."],
                "workspaceId": uuidProperty("The workspace whose own auth to set. Required when Relay has more than one."),
                "auth": ["description": "\"inherit\", \"none\", or an object with one key, the auth type, holding its fields."]
            ], required: ["auth"]),
            output: MCPToolOutputSchemas.setAuth,
            kind: .edit,
            annotations: ["readOnlyHint": false, "destructiveHint": true, "idempotentHint": true, "openWorldHint": false],
            agent: MCPTool.Agent(presentation: .init(.write, "Change Auth", chip: .target(or: "Workspace")), approval: .setAuth),
            handler: { host, arguments in try host.setAuth(arguments) }
        ),
        MCPTool(
            name: createFolder,
            title: "Create Folder",
            description: """
            Creates a folder at the end of a collection (collectionId) or folder (folderId), or with \
            neither, a new collection in the workspace. Returns its id; move requests into it with \
            move_item. A read-only workspace can't be changed.
            """,
            input: objectSchema([
                "name": ["type": "string"],
                "collectionId": uuidProperty("The collection to add the folder to, from list_requests."),
                "folderId": uuidProperty("The folder to add the folder to, from list_requests."),
                "workspaceId": uuidProperty("Where a new collection goes. Required when Relay has more than one workspace.")
            ], required: ["name"]),
            output: MCPToolOutputSchemas.createFolder,
            kind: .edit,
            annotations: ["readOnlyHint": false, "destructiveHint": false, "idempotentHint": false, "openWorldHint": false],
            agent: MCPTool.Agent(presentation: .init(
                .write,
                label: { arguments in arguments["collectionId"] == nil && arguments["folderId"] == nil ? "New Collection" : "New Folder" },
                chip: .argument("name")
            )),
            handler: { host, arguments in try host.createFolder(arguments) }
        ),
        MCPTool(
            name: moveItem,
            title: "Move Item",
            description: """
            Moves a request, draft or folder into a collection (collectionId) or folder (folderId), \
            or a request to the drafts (toDrafts). Moving a draft into a collection saves it there. \
            index is its position among the items it moves in with, counted from 0 once it has \
            left where it was; by default it goes at the end. A folder can't move inside itself. A \
            request moved into a collection of another workspace joins that workspace.
            """,
            input: objectSchema([
                "id": uuidProperty("The request, draft or folder, from list_requests."),
                "collectionId": uuidProperty("The collection to move into."),
                "folderId": uuidProperty("The folder to move into."),
                "toDrafts": ["type": "boolean", "description": "Make a request a draft."],
                "index": ["type": "integer", "description": "The position to move to, from 0. Defaults to the end."]
            ], required: ["id"]),
            output: MCPToolOutputSchemas.moveItem,
            kind: .edit,
            annotations: ["readOnlyHint": false, "destructiveHint": false, "idempotentHint": true, "openWorldHint": false],
            agent: MCPTool.Agent(presentation: .init(.write, "Move")),
            handler: { host, arguments in try host.moveItem(arguments) }
        ),
        MCPTool(
            name: renameItem,
            title: "Rename Item",
            description: "Renames a request, draft, folder or collection.",
            input: objectSchema([
                "id": uuidProperty("The request, draft, folder or collection, from list_requests."),
                "name": ["type": "string"]
            ], required: ["id", "name"]),
            output: MCPToolOutputSchemas.renameItem,
            kind: .edit,
            annotations: ["readOnlyHint": false, "destructiveHint": false, "idempotentHint": true, "openWorldHint": false],
            agent: MCPTool.Agent(presentation: .init(.write, "Rename", chip: .argument("name", orTarget: true))),
            handler: { host, arguments in try host.renameItem(arguments) }
        ),
        MCPTool(
            name: deleteItem,
            title: "Delete Item",
            description: """
            Deletes a request, draft, folder or collection. Deleting a folder or collection deletes \
            everything in it. A read-only workspace's items can't be deleted.
            """,
            input: objectSchema([
                "id": uuidProperty("The request, draft, folder or collection, from list_requests.")
            ], required: ["id"]),
            output: MCPToolOutputSchemas.deleteItem,
            kind: .edit,
            annotations: ["readOnlyHint": false, "destructiveHint": true, "idempotentHint": true, "openWorldHint": false],
            agent: MCPTool.Agent(presentation: .init(.write, "Delete")),
            handler: { host, arguments in try host.deleteItem(arguments) }
        )
    ]
}

nonisolated extension MCPToolOutputSchemas {
    static let listVariables = object([
        "scopes": array(variableScope),
        "used": strings,
        "missing": strings
    ], required: ["scopes"])
    static let setVariables = object(variableScopeProperties.merging(["changed": boolean]) { $1 }, required: ["scope", "variables", "changed"])
    static let getAuth = object(authProperties, required: authRequired)
    static let setAuth = object(authProperties.merging(["changed": boolean]) { $1 }, required: authRequired + ["changed"])
    static let createFolder = object([
        "kind": ["type": "string", "enum": ["folder", "collection"]], "id": string, "name": string, "workspaceId": string
    ], required: ["kind", "id", "name", "workspaceId"])
    static let moveItem = object([
        "id": string, "moved": boolean, "isDraft": boolean, "collectionId": string, "folderId": nullableString
    ], required: ["id", "moved", "isDraft"])
    static let renameItem = object(["id": string, "name": string], required: ["id", "name"])
    static let deleteItem = object([
        "id": string, "kind": ["type": "string", "enum": ["request", "draft", "folder", "collection"]], "deleted": boolean
    ], required: ["id", "kind", "deleted"])
}
