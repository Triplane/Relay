import Foundation

extension AppState {
    // MARK: - Export

    /// What exporting `target` reads, copied out so the export can run off the main actor: the
    /// collection or folder, its requests, the levels above it and what its workspace and globals
    /// give it. Nil when it no longer exists.
    func exportSource(for target: ExportTarget) -> ExportSource? {
        switch target {
        case .collection(let id):
            guard let workspace = workspaces.first(where: { $0.collections.contains { $0.id == id } }),
                  let collection = workspace.collections.first(where: { $0.id == id }) else { return nil }
            let root = ExportLevel(
                name: collection.name,
                variables: collection.variables,
                auth: collection.auth,
                scripts: collection.scripts,
                settings: collection.settings
            )
            var source = exportSource(id: id, isFolder: false, root: root, items: collection.items, ancestors: [], workspace: workspace)
            source.hasSpecSource = collection.source != nil
            return source

        case .folder(let id):
            guard let location = locateItem(id),
                  let workspace = workspaces.first(where: { $0.id == location.workspaceId }),
                  let collection = workspace.collections.first(where: { $0.id == location.collectionId }),
                  let folder = collection.items.item(withId: id)?.folder else { return nil }
            let ancestors = [ExportLevel(
                name: collection.name,
                variables: collection.variables,
                auth: collection.auth,
                scripts: collection.scripts,
                settings: collection.settings
            )] + (collection.items.folderPath(to: id) ?? []).map(Self.exportLevel)
            return exportSource(id: id, isFolder: true, root: Self.exportLevel(folder), items: folder.children, ancestors: ancestors, workspace: workspace)
        }
    }

    /// The display name of what `target` exports, or nil when it no longer exists.
    func exportName(for target: ExportTarget) -> String? {
        switch target {
        case .collection(let id):
            workspaces.lazy.flatMap(\.collections).first { $0.id == id }?.name
        case .folder(let id):
            collectionItem(withId: id)?.folder?.name
        }
    }

    /// What File → Export exports for a window: the collection holding its selected request, or
    /// nil for a draft or no selection.
    func exportTarget(containing requestId: UUID?) -> ExportTarget? {
        guard let requestId, let location = locateItem(requestId) else { return nil }
        return .collection(location.collectionId)
    }

    private func exportSource(
        id: UUID,
        isFolder: Bool,
        root: ExportLevel,
        items: [CollectionItem],
        ancestors: [ExportLevel],
        workspace: Workspace
    ) -> ExportSource {
        var subtreeRequests: [UUID: HTTPRequestModel] = [:]
        for requestId in items.requestIds() {
            subtreeRequests[requestId] = requests[requestId]
        }
        return ExportSource(
            id: id,
            isFolder: isFolder,
            root: root,
            items: items,
            requests: subtreeRequests,
            ancestors: ancestors,
            workspaceName: workspace.name,
            workspaceVariables: workspace.variables,
            workspaceAuth: workspace.auth,
            workspaceSettings: workspace.settings,
            environments: workspace.environments,
            activeEnvironmentId: activeEnvironment(in: workspace)?.id,
            globalVariables: globals.variables,
            globalAuth: globals.auth
        )
    }

    private static func exportLevel(_ folder: CollectionFolder) -> ExportLevel {
        ExportLevel(name: folder.name, variables: folder.variables, auth: folder.auth, scripts: folder.scripts, settings: folder.settings)
    }
}
