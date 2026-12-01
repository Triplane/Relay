import Foundation

// Auth is set at five levels. A request uses, highest first: its own auth, its folders' (innermost
// first), its collection's, its workspace's, then the global auth. The first level that doesn't
// inherit decides, and a level set to No Auth turns auth off for everything below it. Drafts skip
// the folder and collection levels, as they do for variables.
extension AppState {
    // MARK: - Editing

    /// The policy an owner sets, or nil if it doesn't exist.
    func authPolicy(of owner: Level) -> AuthPolicy? {
        value(.auth, at: owner)
    }

    /// Sets an owner's auth as a single undo step.
    func setAuth(of owner: Level, to auth: AuthPolicy, undoWith undo: UndoRegistrar? = nil) {
        set(.auth, at: owner, to: auth, undoWith: undo)
    }

    // MARK: - Inheritance

    /// The levels a request inherits auth through, outermost (globals) first and ending with the
    /// request itself.
    func authLevels(for request: HTTPRequestModel) -> [AuthInheritanceLevel] {
        guard let workspace = workspaces.first(where: { $0.id == request.workspaceId }) else {
            return [globalAuthLevel, AuthInheritanceLevel(owner: .request(request.id), name: "", policy: request.auth)]
        }
        let placement = collectionPlacement(of: request.id, in: workspace)
        return authLevels(workspace: workspace, collection: placement?.collection, folders: placement?.folders ?? [])
            + [AuthInheritanceLevel(owner: .request(request.id), name: "", policy: request.auth)]
    }

    /// The levels an owner inherits auth through, outermost first and ending with the owner
    /// itself. Empty if it doesn't exist.
    func authLevels(for owner: Level) -> [AuthInheritanceLevel] {
        switch owner {
        case .request(let id):
            return requests[id].map(authLevels(for:)) ?? []
        case .globals:
            return [globalAuthLevel]
        case .folder, .collection, .workspace:
            guard let placement = placement(of: owner), let workspace = placement.workspace else { return [] }
            return authLevels(workspace: workspace, collection: placement.collection, folders: placement.folders)
        }
    }

    /// The auth an owner inherits from the levels above it.
    func inheritedAuth(for owner: Level) -> EffectiveAuth {
        Array(authLevels(for: owner).dropLast()).effectiveAuth
    }

    /// The inheritance view's levels for an owner, or nil when it has nothing to inherit from.
    func authInheritanceContext(for owner: Level) -> AuthInheritanceContext? {
        let levels = authLevels(for: owner)
        return levels.count > 1 ? AuthInheritanceContext(levels: levels) : nil
    }

    func authInheritanceContext(for request: HTTPRequestModel) -> AuthInheritanceContext {
        AuthInheritanceContext(levels: authLevels(for: request))
    }

    func effectiveAuth(for requestId: UUID) -> EffectiveAuth {
        guard let request = requests[requestId] else {
            return EffectiveAuth(auth: .none, source: .none)
        }
        return effectiveAuth(for: request)
    }

    func effectiveAuth(for request: HTTPRequestModel) -> EffectiveAuth {
        authLevels(for: request).effectiveAuth
    }

    /// The effective auth as the request carries it on the wire. A credential still sealed from
    /// another Mac is never sent, not even as ciphertext, and nor is auth from a newer Relay.
    func appliedAuth(for request: HTTPRequestModel) -> AuthPolicy {
        let effective = effectiveAuth(for: request).auth
        return effective == .none || effective.isLocked || effective.isUnsupported ? .none : .custom(effective)
    }

    private var globalAuthLevel: AuthInheritanceLevel {
        AuthInheritanceLevel(owner: .globals, name: "", policy: globals.auth)
    }

    /// Globals, the workspace, the collection and its folders (given innermost first), outermost first.
    private func authLevels(workspace: Workspace, collection: Collection?, folders: [CollectionFolder]) -> [AuthInheritanceLevel] {
        var levels = [globalAuthLevel, AuthInheritanceLevel(owner: .workspace(workspace.id), name: workspace.name, policy: workspace.auth)]
        if let collection {
            levels.append(AuthInheritanceLevel(
                owner: .collection(collection.id),
                name: collection.name,
                policy: collection.auth,
                iconName: collection.iconName,
                colorName: collection.colorName
            ))
        }
        for folder in folders.reversed() {
            levels.append(AuthInheritanceLevel(owner: .folder(folder.id), name: folder.name, policy: folder.auth, colorName: collection?.colorName))
        }
        return levels
    }
}
