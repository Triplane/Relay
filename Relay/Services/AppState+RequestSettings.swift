import Foundation

// Request settings (timeout, redirects, certificate verification, proxy) are set at four levels
// over Settings → Network's defaults. Each field is decided on its own by the innermost level that
// sets it: the request, its folders (innermost first), its collection, then its workspace. Drafts
// skip the folder and collection levels, and a request without a workspace gets the defaults.
extension AppState {
    // MARK: - Editing

    /// The settings an owner sets, or nil if it doesn't exist or can't set any (globals).
    func requestSettings(of owner: Level) -> RequestSettings? {
        value(.requestSettings, at: owner)
    }

    /// Sets an owner's settings as a single undo step. Globals have none; their defaults are
    /// preferences in Settings → Network.
    func setRequestSettings(of owner: Level, to settings: RequestSettings, undoWith undo: UndoRegistrar? = nil) {
        set(.requestSettings, at: owner, to: settings, undoWith: undo)
    }

    // MARK: - Inheritance

    /// The levels a request inherits settings through, outermost (workspace) first and ending
    /// with the request itself.
    func requestSettingsLevels(for request: HTTPRequestModel) -> [RequestSettingsLevel] {
        let own = RequestSettingsLevel(owner: .request(request.id), name: "", settings: request.settings)
        guard let workspace = workspaces.first(where: { $0.id == request.workspaceId }) else { return [own] }
        let placement = collectionPlacement(of: request.id, in: workspace)
        return requestSettingsLevels(workspace: workspace, collection: placement?.collection, folders: placement?.folders ?? []) + [own]
    }

    /// The levels an owner inherits settings through, outermost first and ending with the owner
    /// itself. Empty if it doesn't exist, and for globals.
    func requestSettingsLevels(for owner: Level) -> [RequestSettingsLevel] {
        switch owner {
        case .request(let id):
            return requests[id].map(requestSettingsLevels(for:)) ?? []
        case .globals:
            return []
        case .folder, .collection, .workspace:
            guard let placement = placement(of: owner), let workspace = placement.workspace else { return [] }
            return requestSettingsLevels(workspace: workspace, collection: placement.collection, folders: placement.folders)
        }
    }

    /// The settings a request is sent with.
    func resolvedRequestSettings(for request: HTTPRequestModel) -> ResolvedRequestSettings {
        requestSettingsLevels(for: request).resolved(over: requestSettingsDefaults())
    }

    /// Settings → Network's defaults, read now. Tests replace them through
    /// `environment.requestSettingsDefaults`.
    func requestSettingsDefaults() -> ResolvedRequestSettings {
        environment.requestSettingsDefaults ?? .defaults()
    }

    /// How a request is sent: its resolved settings, Settings → Network's proxy, and the client
    /// and CA certificates of its workspace and globals.
    func transportOptions(for request: HTTPRequestModel) -> TransportOptions {
        transportOptions(for: resolvedRequestSettings(for: request), workspaceId: request.workspaceId)
    }

    /// How requests an owner sends for itself, such as an OAuth 2 token request for its auth, are
    /// sent: the settings seen from that level.
    func transportOptions(forOwner owner: Level) -> TransportOptions {
        let workspaceId: UUID? = switch owner {
        case .request(let id): requests[id]?.workspaceId
        case .folder(let id): locateItem(id)?.workspaceId
        case .collection(let id): workspaces.first { $0.collections.contains { $0.id == id } }?.id
        case .workspace(let id): id
        case .globals: nil
        }
        return transportOptions(for: requestSettingsLevels(for: owner).resolved(over: requestSettingsDefaults()), workspaceId: workspaceId)
    }

    /// The certificates a request in a workspace can use: the workspace's, then the globals'.
    func certificateSelection(forWorkspace workspaceId: UUID?) -> CertificateSelection {
        let workspace = workspaces.first { $0.id == workspaceId }?.certificates ?? CertificateSettings()
        return CertificateSelection(
            clientLevels: [workspace.clientCertificates, globals.certificates.clientCertificates],
            trustedLevels: [workspace.trustedCertificates, globals.certificates.trustedCertificates]
        )
    }

    private func transportOptions(for settings: ResolvedRequestSettings, workspaceId: UUID?) -> TransportOptions {
        let passwords = environment.proxyPasswords
        let proxy = environment.proxyRoute?(settings.usesProxy)
            ?? ProxyPreferences.route(usesProxy: settings.usesProxy, password: { passwords.load() })
        return TransportOptions(settings, proxy: proxy, certificates: certificateSelection(forWorkspace: workspaceId))
    }

    /// The workspace, the collection and its folders (given innermost first), outermost first.
    private func requestSettingsLevels(workspace: Workspace, collection: Collection?, folders: [CollectionFolder]) -> [RequestSettingsLevel] {
        var levels = [RequestSettingsLevel(owner: .workspace(workspace.id), name: workspace.name, settings: workspace.settings)]
        if let collection {
            levels.append(RequestSettingsLevel(owner: .collection(collection.id), name: collection.name, settings: collection.settings))
        }
        for folder in folders.reversed() {
            levels.append(RequestSettingsLevel(owner: .folder(folder.id), name: folder.name, settings: folder.settings))
        }
        return levels
    }
}
