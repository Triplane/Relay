import Foundation

/// What Import → Relay Workspace… or Relay Collection… did with a folder.
enum RelayImportOutcome: Equatable {
    /// The new workspace's or collection's id.
    case imported(UUID)
    case refused(String)
}

/// Import → Relay Workspace… and Relay Collection…: copies of a workspace folder, or of one
/// collection's directory in one, made once. Unlike Open Workspace…, the folder isn't linked,
/// watched or written; the copy gets fresh ids (`RelayImportCopy`) and lives where any new
/// workspace or collection would. Each is one undo step.
extension AppState {
    static let notAWorkspaceForImportMessage = "This is a Relay collection. Use File → Import → Relay Collection… instead."
    static let notACollectionForImportMessage = "This is a Relay workspace. Use File → Import → Relay Workspace… instead."

    /// Copies the workspace in `url` into Relay as a new workspace and shows it in `window`.
    /// Refused, with nothing added, when the folder isn't a workspace or has files that can't be
    /// read. This Mac's secrets for the original come along.
    @discardableResult
    func importRelayWorkspace(at url: URL, selectingIn window: WorkspaceSelecting?, undoWith undo: UndoRegistrar? = nil) async -> RelayImportOutcome {
        let assembled: WorkspaceDocuments.AssembledWorkspace
        switch await storage.workspaceFolders.readWorkspaceCopy(at: url) {
        case .success(let value): assembled = value
        case .failure(let reason):
            if case .notAWorkspace = reason, Self.hasFile(WorkspaceFileLayout.collectionFile, in: url) {
                return .refused(Self.notAWorkspaceForImportMessage)
            }
            return .refused(reason.message)
        }
        if let message = RelayImportCopy.unreadableFilesMessage(assembled.issues) { return .refused(message) }

        var copy = RelayImportCopy.workspace(assembled.workspace, requests: assembled.requests)
        copy.workspace.name = RelayImportCopy.name(copy.workspace.name, avoiding: workspaces.map(\.name))
        let id = importWorkspace(copy.workspace, requests: copy.requests, selectingIn: window, actionName: "Import Workspace", undoWith: undo)
        return .imported(id)
    }

    /// Copies the collection whose directory is `url` (a workspace folder's `collections/<slug>/`,
    /// with `collection.json` at its top) into a workspace, after its other collections. Refused,
    /// with nothing added, when the folder isn't a collection or has files that can't be read, or
    /// the workspace can't change. When the directory is in a workspace folder, this Mac's secrets
    /// for that workspace come along.
    @discardableResult
    func importRelayCollection(at url: URL, into workspaceId: UUID, undoWith undo: UndoRegistrar? = nil) async -> RelayImportOutcome {
        guard workspace(withId: workspaceId) != nil, !isWorkspaceUnavailable(workspaceId) else {
            return .refused(WorkspaceFolderError.unavailable.message)
        }
        guard !isWorkspaceReadOnly(workspaceId) else { return .refused(WorkspaceFolderError.readOnly.message) }

        let owner = await workspaceOwning(collectionDirectory: url)
        let assembled: WorkspaceDocuments.AssembledCollection
        switch await storage.workspaceFolders.readCollectionCopy(at: url, secretsOf: owner) {
        case .success(let value): assembled = value
        case .failure(let reason):
            if case .notACollection = reason, Self.hasFile(WorkspaceFileLayout.workspaceFile, in: url) {
                return .refused(Self.notACollectionForImportMessage)
            }
            return .refused(reason.message)
        }
        if let message = RelayImportCopy.unreadableFilesMessage(assembled.issues) { return .refused(message) }
        // The workspace may have gone, or turned read-only, while the folder was read.
        guard let workspace = workspace(withId: workspaceId), !isWorkspaceReadOnly(workspaceId) else {
            return .refused(WorkspaceFolderError.unavailable.message)
        }

        var copy = RelayImportCopy.collection(assembled.collection, requests: assembled.requests)
        copy.collection.name = RelayImportCopy.name(copy.collection.name, avoiding: workspace.collections.map(\.name))
        guard let id = importCollection(copy.collection, requests: copy.requests, into: workspaceId, actionName: "Import Collection", undoWith: undo) else {
            return .refused(WorkspaceFolderError.unavailable.message)
        }
        return .imported(id)
    }

    /// The workspace a collection directory belongs to: one in Relay whose folder holds it as
    /// `collections/<slug>/`, else whichever `relay-workspace.json` sits two levels up, if it can be
    /// read. Only used to find the workspace's secrets on this Mac.
    private func workspaceOwning(collectionDirectory url: URL) async -> UUID? {
        let collections = url.standardizedFileURL.deletingLastPathComponent()
        guard collections.lastPathComponent == WorkspaceFileLayout.collectionsDirectory else { return nil }
        let root = collections.deletingLastPathComponent()
        if let match = workspaces.first(where: { workspace in
            folderURL(of: workspace.id).map { root.isSameOrInside($0) && $0.isSameOrInside(root) } ?? false
        }) {
            return match.id
        }
        if case .success(let header) = await storage.workspaceFolders.readHeader(at: root) { return header.id }
        return nil
    }

    private static func hasFile(_ name: String, in folder: URL) -> Bool {
        FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path)
    }
}
