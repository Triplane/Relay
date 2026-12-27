import AppKit
import Foundation

/// A message shown at the bottom of the main windows (`AppNoticeView`).
struct AppNotice: Identifiable, Equatable {
    enum Kind: Equatable {
        /// Something Relay did, such as reloading a workspace. Fades out.
        case info
        /// Something that failed, such as a save. Shown with a warning icon.
        case failure
    }

    let id = UUID()
    var message: String
    var kind: Kind = .info
    var systemImage: String = "info.circle"
    /// Stays, with a close button, until dismissed, replaced or resolved (a save failure clears
    /// once a save succeeds), rather than fading out.
    var isPersistent = false
    /// An automatic spec update that kept requests: the notice offers to open its summary.
    var specUpdate: SpecUpdate?

    static func failure(_ message: String, persistent: Bool = false) -> AppNotice {
        AppNotice(message: message, kind: .failure, systemImage: "exclamationmark.triangle.fill", isPersistent: persistent)
    }
}

/// Why a folder can't hold a workspace or be opened as one.
nonisolated struct WorkspaceFolderError: LocalizedError, Equatable {
    var message: String
    var errorDescription: String? { message }

    static let readOnly = WorkspaceFolderError(message: "This workspace has files that can't be read. Fix them, then try again.")
    static let unavailable = WorkspaceFolderError(message: "This workspace isn't available.")
    static let noAccess = WorkspaceFolderError(message: "Relay couldn't keep access to this folder.")
}

/// What Open Workspace… did with a folder.
enum OpenWorkspaceOutcome: Equatable {
    case opened(UUID)
    /// The workspace is already in Relay; the window switched to it.
    case alreadyOpen(UUID)
    case refused(String)

    static let alreadyOpenMessage = "This workspace is already open."
}

/// Workspace folders: where each workspace lives, loading and reloading them, and moving them.
///
/// Every workspace is a folder of documents (`WorkspaceDocuments`), Relay-stored under Application
/// Support or in a folder the user chose (`workspaceFolders`, kept as security-scoped bookmarks).
/// Each folder is watched; a change made outside Relay reloads the workspace, and what's on disk
/// wins. A workspace with files it can't read is read-only, and one that can't be read at all is
/// unavailable but keeps a placeholder so windows can show it.
extension AppState {
    // MARK: - State

    func location(of workspaceId: UUID) -> WorkspaceLocation {
        if let record = workspaceFolders[workspaceId] {
            return .folder(path: folderURLs[workspaceId]?.path ?? record.path)
        }
        return .relay
    }

    /// The folder a workspace is saved in: its own, or its directory in Relay's storage.
    func folderURL(of workspaceId: UUID) -> URL? {
        if workspaceFolders[workspaceId] != nil { return folderURLs[workspaceId] }
        return storage.workspaceFolders.relayStoredRoot(for: workspaceId)
    }

    func isWorkspaceUnavailable(_ workspaceId: UUID?) -> Bool {
        guard let workspaceId else { return false }
        return unavailableWorkspaces[workspaceId] != nil
    }

    /// Whether edits to a workspace are disabled: it has files that can't be read, or can't be
    /// shown at all. Saving skips it.
    func isWorkspaceReadOnly(_ workspaceId: UUID?) -> Bool {
        guard let workspaceId else { return false }
        return workspaceFileIssues[workspaceId] != nil || unavailableWorkspaces[workspaceId] != nil
    }

    /// Whether a request is in a read-only workspace's collections. Drafts never are.
    func isRequestReadOnly(_ requestId: UUID?) -> Bool {
        guard let requestId, !isDraft(requestId), let location = locateItem(requestId) else { return false }
        return isWorkspaceReadOnly(location.workspaceId)
    }

    /// Where a save writes a workspace, or nil when it mustn't be written.
    func saveRoot(for workspaceId: UUID) -> URL? {
        guard !isWorkspaceReadOnly(workspaceId) else { return nil }
        return folderURL(of: workspaceId)
    }

    /// The folder records to persist, with each workspace's current name.
    var persistedWorkspaceFolders: [String: WorkspaceFolderRecord] {
        var result: [String: WorkspaceFolderRecord] = [:]
        for (id, record) in workspaceFolders {
            var record = record
            if !isWorkspaceUnavailable(id), let workspace = workspace(withId: id) { record.name = workspace.name }
            if let url = folderURLs[id] { record.path = url.path }
            result[id.uuidString] = record
        }
        return result
    }

    // MARK: - Loading

    /// Loads every workspace: those in folders of the user's (`folders`) and those in Relay's
    /// storage, in the saved order, then the rest by name.
    func loadWorkspaces(order: [UUID]?, folders: [String: WorkspaceFolderRecord]?) async {
        let store = storage.workspaceFolders
        var records: [UUID: WorkspaceFolderRecord] = [:]
        for (key, record) in folders ?? [:] {
            if let id = UUID(uuidString: key) { records[id] = record }
        }
        workspaceFolders = records

        var loads: [(id: UUID, load: WorkspaceFolderStore.Load, name: String)] = []
        for (id, record) in records.sorted(by: { $0.key.uuidString < $1.key.uuidString }) {
            if let url = resolveFolder(id, record: record) {
                loads.append((id, await store.load(id: id, root: url, isRelayStored: false), record.name))
            } else {
                loads.append((id, WorkspaceFolderStore.Load(outcome: .unavailable(.folderMissing(path: record.path)), generation: 0), record.name))
            }
        }
        for id in await store.relayStoredWorkspaceIds() where records[id] == nil {
            loads.append((id, await store.load(id: id, root: store.relayStoredRoot(for: id), isRelayStored: true), "Workspace"))
        }

        let position = Dictionary((order ?? []).enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        func name(_ entry: (id: UUID, load: WorkspaceFolderStore.Load, name: String)) -> String {
            if case .loaded(let assembled) = entry.load.outcome { return assembled.workspace.name }
            return entry.name
        }
        let sorted = loads.sorted { lhs, rhs in
            let left = position[lhs.id] ?? .max, right = position[rhs.id] ?? .max
            if left != right { return left < right }
            return (name(lhs), lhs.id.uuidString) < (name(rhs), rhs.id.uuidString)
        }
        for entry in sorted {
            install(entry.load, for: entry.id, name: entry.name)
        }
    }

    /// Resolves a folder workspace's bookmark and starts accessing it, refreshing a stale bookmark.
    /// Nil when the folder can't be found.
    @discardableResult
    func resolveFolder(_ id: UUID, record: WorkspaceFolderRecord) -> URL? {
        guard let resolved = try? bookmarks.resolve(record.bookmark) else { return nil }
        if let previous = folderURLs[id], previous != resolved.url { bookmarks.stopAccessing(previous) }
        if folderURLs[id] != resolved.url { _ = bookmarks.startAccessing(resolved.url) }
        folderURLs[id] = resolved.url
        var record = record
        record.path = resolved.url.path
        if resolved.isStale, let fresh = try? bookmarks.bookmark(for: resolved.url) {
            record.bookmark = fresh
        }
        workspaceFolders[id] = record
        return resolved.url
    }

    /// Puts what a load read in place of the workspace (or adds it): its requests replace the old
    /// tree's, and its file issues and availability are updated. Ids another workspace or a draft
    /// already uses are left out and reported, so every id stays in one place.
    func install(_ load: WorkspaceFolderStore.Load, for id: UUID, name fallbackName: String) {
        loadedGenerations[id] = load.generation
        let old = workspace(withId: id)
        let oldRequestIds = Set(old?.collections.flatMap { $0.items.requestIds() } ?? [])
        var updatedRequests = requests

        let workspace: Workspace
        switch load.outcome {
        case .loaded(var assembled):
            assembled = assembled.removing(takenEntityIds(excluding: id), reason: "has the same id as an item in another workspace or a draft")
            let newIds = Set(assembled.requests.map(\.id))
            for requestId in oldRequestIds.subtracting(newIds) {
                updatedRequests.removeValue(forKey: requestId)
                responses.removeValue(forKey: requestId)
            }
            for request in assembled.requests { updatedRequests[request.id] = request }
            workspaceFileIssues[id] = assembled.issues.isEmpty ? nil : assembled.issues
            unavailableWorkspaces[id] = nil
            if !assembled.issues.isEmpty {
                Task { await storage.workspaceFolders.markReadOnly(id) }
            }
            workspace = assembled.workspace
        case .unavailable(let reason):
            for requestId in oldRequestIds {
                updatedRequests.removeValue(forKey: requestId)
                responses.removeValue(forKey: requestId)
            }
            workspaceFileIssues[id] = nil
            unavailableWorkspaces[id] = reason
            workspace = Workspace(id: id, name: old?.name ?? fallbackName)
        }
        if updatedRequests != requests { requests = updatedRequests }
        if let index = workspaces.firstIndex(where: { $0.id == id }) {
            if workspaces[index] != workspace { workspaces[index] = workspace }
        } else {
            workspaces.append(workspace)
        }
    }

    /// The ids every other workspace's entities and the drafts already use.
    private func takenEntityIds(excluding workspaceId: UUID) -> Set<UUID> {
        var ids = Set(draftIds)
        for workspace in workspaces where workspace.id != workspaceId {
            ids.formUnion(workspace.environments.map(\.id))
            for collection in workspace.collections {
                ids.insert(collection.id)
                ids.formUnion(collection.items.allItemIds())
            }
        }
        return ids
    }

    // MARK: - Reloading

    /// Reads a workspace's folder again and puts what's there in place of what's in memory. Windows
    /// drop selections that are gone and, with `clearingUndo`, every undo stack, since steps from
    /// before the reload no longer match the files.
    func reloadWorkspace(_ id: UUID, clearingUndo: Bool = true, announcing: Bool = true) async {
        guard hasWorkspace(id), let root = folderURL(of: id) else { return }
        let isRelayStored = workspaceFolders[id] == nil
        let load = await storage.workspaceFolders.load(id: id, root: root, isRelayStored: isRelayStored)
        // Removed, or moved elsewhere, while the folder was read.
        guard hasWorkspace(id), folderURL(of: id) == root else { return }
        install(load, for: id, name: workspace(withId: id)?.name ?? "")

        windows.forEach { $0.workspaceDidReload(id) }
        // A teammate may have linked, moved or detached a spec file.
        restartSpecFileWatching()
        if clearingUndo {
            UndoRegistrar.removeSteps(touching: id)
        }
        if announcing, let workspace = workspace(withId: id) {
            notice = AppNotice(message: "Reloaded \(workspace.name) after changes on disk.", systemImage: "arrow.clockwise")
        }
    }

    // MARK: - Watching

    func startWatchingFolders() {
        guard watchesFolders else { return }
        if folderWatcher == nil {
            folderWatcher = WorkspaceFolderWatcher { [weak self] id in
                Task { await self?.folderDidChange(id) }
            }
        }
        for workspace in workspaces {
            watchFolder(of: workspace.id)
        }
    }

    func watchFolder(of id: UUID) {
        guard let folderWatcher, let root = folderURL(of: id) else { return }
        // A new Relay-stored workspace's directory may not exist until its first save. A folder of
        // the user's is never created: one that's gone stays gone.
        if workspaceFolders[id] == nil {
            try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        }
        folderWatcher.watch(id, root: root)
    }

    /// A watched folder reported changes: reload the workspace if anything differs from what Relay
    /// last read or wrote, which its own saves never do.
    func folderDidChange(_ id: UUID) async {
        folderChecksStarted += 1
        let check = folderChecksStarted
        defer { latestFinishedFolderCheck = max(latestFinishedFolderCheck, check) }
        guard hasWorkspace(id), await storage.workspaceFolders.hasChangesOnDisk(id) else { return }
        await reloadWorkspace(id)
    }

    // MARK: - Folder Placement

    /// Why `url` can't hold a workspace, if it can't: it's inside Relay's own storage, or inside or
    /// around another workspace's folder, so a file would belong to two workspaces.
    func folderPlacementProblem(_ url: URL, excluding workspaceId: UUID?) -> String? {
        if url.isSameOrInside(storage.baseURL) || storage.baseURL.isSameOrInside(url) {
            return "This folder is inside Relay's own storage. Choose a folder of your own."
        }
        for (id, record) in workspaceFolders where id != workspaceId {
            let other = folderURLs[id] ?? URL(fileURLWithPath: record.path, isDirectory: true)
            if url.isSameOrInside(other) { return "This folder is inside another workspace's folder." }
            if other.isSameOrInside(url) { return "This folder contains another workspace's folder." }
        }
        return nil
    }

    // MARK: - Creating

    /// Creates a workspace in `url`, a folder to create (or an empty one), and shows it in `window`.
    /// Refused, with nothing created or registered, for a folder `folderPlacementProblem` rejects or
    /// one with files in it. One undo step removes it from Relay, leaving the folder alone, as undoing
    /// Open Workspace… does; redo opens it from the folder again.
    @discardableResult
    func createWorkspace(name: String, inFolder url: URL, selectingIn window: WorkspaceSelecting?, undoWith undo: UndoRegistrar? = nil) async throws -> Workspace {
        let workspace = Workspace(name: name)
        if let problem = folderPlacementProblem(url, excluding: nil) { throw WorkspaceFolderError(message: problem) }

        // Usually a new folder, named in the save panel: create it, since a security-scoped bookmark
        // needs it to exist, and remove it again if creating the workspace fails.
        let createdFolder = !FileManager.default.fileExists(atPath: url.path)
        if createdFolder {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }
        func removeCreatedFolder() {
            guard createdFolder, (try? FileManager.default.contentsOfDirectory(atPath: url.path))?.isEmpty == true else { return }
            try? FileManager.default.removeItem(at: url)
        }

        guard let bookmarkData = try? bookmarks.bookmark(for: url) else {
            removeCreatedFolder()
            throw WorkspaceFolderError.noAccess
        }
        let accessing = bookmarks.startAccessing(url)
        do {
            // The workspace isn't in `workspaces` yet, so no save can write it to Relay's storage.
            _ = try await storage.workspaceFolders.relocate(workspace, requests: requests, to: url, isRelayStored: false)
        } catch {
            removeCreatedFolder()
            if accessing { bookmarks.stopAccessing(url) }
            throw error
        }

        let record = WorkspaceFolderRecord(bookmark: bookmarkData, path: url.path, name: workspace.name)
        workspaceFolders[workspace.id] = record
        lastFolderRecords[workspace.id] = record
        folderURLs[workspace.id] = url
        insertWorkspaceSnapshot(workspace, at: workspaces.count)
        let selection = WindowWorkspaceSelection(window: window, workspaceId: workspace.id)
        selection.select()
        saveAppStateOnly()

        undo?.register("Create Workspace", touching: [workspace.id], undo: { [weak self] in
            selection.restorePrevious()
            self?.closeOpenedWorkspace(workspace.id)
        }, redo: { [weak self] in
            Task { [weak self] in
                guard let self, let record = self.lastFolderRecords[workspace.id] else { return }
                if case .opened = await self.openWorkspace(at: nil, bookmark: record.bookmark, selectingIn: nil) {
                    selection.select()
                }
            }
        })
        return workspace
    }

    // MARK: - Moving

    /// Moves a Relay-stored workspace to `url`, a folder to create (or an empty one), then deletes the
    /// copy in Relay's storage. The id stays, so history, cookies, tokens, the active environment and
    /// secrets carry over. One undo step: Move Back into Relay.
    func moveWorkspaceToFolder(_ id: UUID, url: URL, undoWith undo: UndoRegistrar? = nil) async throws {
        try await moveWorkspaceToFolder(id, url: url, bookmark: nil, allowingSameWorkspace: false)
        undo?.register("Move to Folder", touching: [id], undo: { [weak self] in
            Task { try? await self?.moveWorkspaceIntoRelay(id, allowingSameWorkspace: true) }
        }, redo: { [weak self] in
            Task { [weak self] in
                guard let self, let record = self.lastFolderRecords[id] else { return }
                try? await self.moveWorkspaceToFolder(id, url: nil, bookmark: record.bookmark, allowingSameWorkspace: true)
            }
        })
    }

    /// `url` is a folder the user just picked; undo and redo pass the bookmark they kept instead.
    private func moveWorkspaceToFolder(_ id: UUID, url pickedURL: URL?, bookmark: Data?, allowingSameWorkspace: Bool) async throws {
        guard let workspace = workspace(withId: id), workspaceFolders[id] == nil else { return }
        guard !isWorkspaceUnavailable(id) else { throw WorkspaceFolderError.unavailable }
        guard !isWorkspaceReadOnly(id) else { throw WorkspaceFolderError.readOnly }

        let url: URL
        var keptBookmark: Data?
        if let pickedURL {
            url = pickedURL
        } else if let bookmark, let resolved = try? bookmarks.resolve(bookmark) {
            url = resolved.url
            keptBookmark = bookmark
        } else {
            throw WorkspaceFolderError.noAccess
        }
        if let problem = folderPlacementProblem(url, excluding: id) { throw WorkspaceFolderError(message: problem) }

        // A picked folder is usually a new one, named in Move to Folder…'s save panel: create it,
        // since a security-scoped bookmark needs it to exist, and remove it again if the move fails.
        let createdFolder = pickedURL != nil && !FileManager.default.fileExists(atPath: url.path)
        if createdFolder {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }
        func removeCreatedFolder() {
            guard createdFolder, (try? FileManager.default.contentsOfDirectory(atPath: url.path))?.isEmpty == true else { return }
            try? FileManager.default.removeItem(at: url)
        }

        let bookmarkData: Data
        if let keptBookmark {
            bookmarkData = keptBookmark
        } else if let data = try? bookmarks.bookmark(for: url) {
            bookmarkData = data
        } else {
            removeCreatedFolder()
            throw WorkspaceFolderError.noAccess
        }

        let accessing = bookmarks.startAccessing(url)
        let leftover: WorkspaceFolderStore.Leftover?
        do {
            leftover = try await storage.workspaceFolders.relocate(
                workspace, requests: requests, to: url, isRelayStored: false, allowingSameWorkspace: allowingSameWorkspace
            )
        } catch {
            removeCreatedFolder()
            if accessing { bookmarks.stopAccessing(url) }
            throw error
        }

        let record = WorkspaceFolderRecord(bookmark: bookmarkData, path: url.path, name: workspace.name)
        workspaceFolders[id] = record
        lastFolderRecords[id] = record
        folderURLs[id] = url
        folderWatcher?.unwatch(id)
        watchFolder(of: id)
        // The new location is on disk before the old copy goes, so the workspace is never lost:
        // if the app state can't be saved, the old copy stays.
        if persistsChanges {
            do {
                try await storage.saveAppState(persistedAppState)
            } catch {
                reportSaveFailure("Couldn't save: \(error.localizedDescription)")
                return
            }
        }
        if let leftover { await storage.workspaceFolders.removeLeftover(leftover) }
    }

    /// Copies a folder workspace back into Relay's storage and forgets its folder, which is left as
    /// it is. One undo step: Move to Folder, back to the same folder.
    func moveWorkspaceIntoRelay(_ id: UUID, undoWith undo: UndoRegistrar? = nil) async throws {
        try await moveWorkspaceIntoRelay(id, allowingSameWorkspace: false)
        undo?.register("Move Back into Relay", touching: [id], undo: { [weak self] in
            Task { [weak self] in
                guard let self, let record = self.lastFolderRecords[id] else { return }
                try? await self.moveWorkspaceToFolder(id, url: nil, bookmark: record.bookmark, allowingSameWorkspace: true)
            }
        }, redo: { [weak self] in
            Task { try? await self?.moveWorkspaceIntoRelay(id, allowingSameWorkspace: true) }
        })
    }

    private func moveWorkspaceIntoRelay(_ id: UUID, allowingSameWorkspace: Bool) async throws {
        guard let workspace = workspace(withId: id), let record = workspaceFolders[id] else { return }
        guard !isWorkspaceUnavailable(id) else { throw WorkspaceFolderError.unavailable }
        guard !isWorkspaceReadOnly(id) else { throw WorkspaceFolderError.readOnly }
        let root = storage.workspaceFolders.relayStoredRoot(for: id)
        try await storage.workspaceFolders.relocate(
            workspace, requests: requests, to: root, isRelayStored: true, allowingSameWorkspace: allowingSameWorkspace
        )
        lastFolderRecords[id] = record
        folderWatcher?.unwatch(id)
        if let url = folderURLs.removeValue(forKey: id) { bookmarks.stopAccessing(url) }
        workspaceFolders[id] = nil
        watchFolder(of: id)
        if persistsChanges {
            do {
                try await storage.saveAppState(persistedAppState)
            } catch {
                reportSaveFailure("Couldn't save: \(error.localizedDescription)")
            }
        }
    }

    // MARK: - Opening

    /// Adds a workspace folder, such as a teammate's clone, to Relay's workspaces and shows it in
    /// `window`. Refused, with nothing registered, unless it has a readable `relay-workspace.json`
    /// of a format this build reads, for a workspace that isn't already in Relay, in a folder that
    /// isn't inside Relay's storage or inside or around another workspace's. A folder whose other
    /// files can't all be read is still added, read-only. One undo step removes it again, leaving
    /// the folder alone.
    @discardableResult
    func openWorkspace(at url: URL, selectingIn window: WorkspaceSelecting?, undoWith undo: UndoRegistrar? = nil) async -> OpenWorkspaceOutcome {
        let outcome = await openWorkspace(at: url, bookmark: nil, selectingIn: window)
        guard case .opened(let id) = outcome else { return outcome }
        let selection = WindowWorkspaceSelection(window: window, workspaceId: id)
        undo?.register("Open Workspace", touching: [id], undo: { [weak self] in
            selection.restorePrevious()
            self?.closeOpenedWorkspace(id)
        }, redo: { [weak self] in
            Task { [weak self] in
                guard let self, let record = self.lastFolderRecords[id] else { return }
                if case .opened = await self.openWorkspace(at: nil, bookmark: record.bookmark, selectingIn: nil) {
                    selection.select()
                }
            }
        })
        return outcome
    }

    private func openWorkspace(at pickedURL: URL?, bookmark: Data?, selectingIn window: WorkspaceSelecting?) async -> OpenWorkspaceOutcome {
        guard let url = pickedURL ?? bookmark.flatMap({ try? bookmarks.resolve($0).url }) else {
            return .refused(WorkspaceFolderError.noAccess.message)
        }
        let accessing = bookmarks.startAccessing(url)
        func refuse(_ message: String) -> OpenWorkspaceOutcome {
            if accessing { bookmarks.stopAccessing(url) }
            return .refused(message)
        }

        let header: WorkspaceDocumentHeader
        switch await storage.workspaceFolders.readHeader(at: url) {
        case .success(let value): header = value
        case .failure(let reason): return refuse(reason.message)
        }
        if hasWorkspace(header.id) {
            if accessing { bookmarks.stopAccessing(url) }
            window?.selectWorkspace(header.id)
            return .alreadyOpen(header.id)
        }
        if let problem = folderPlacementProblem(url, excluding: nil) { return refuse(problem) }
        guard let bookmarkData = bookmark ?? (try? bookmarks.bookmark(for: url)) else {
            return refuse(WorkspaceFolderError.noAccess.message)
        }

        let load = await storage.workspaceFolders.load(id: header.id, root: url, isRelayStored: false)
        if case .unavailable(let reason) = load.outcome {
            await storage.workspaceFolders.forget(header.id)
            return refuse(reason.message)
        }
        // Opened from elsewhere while the folder was read.
        guard !hasWorkspace(header.id) else {
            if accessing { bookmarks.stopAccessing(url) }
            window?.selectWorkspace(header.id)
            return .alreadyOpen(header.id)
        }

        let record = WorkspaceFolderRecord(bookmark: bookmarkData, path: url.path, name: header.name)
        workspaceFolders[header.id] = record
        lastFolderRecords[header.id] = record
        folderURLs[header.id] = url
        install(load, for: header.id, name: header.name)
        watchFolder(of: header.id)
        window?.selectWorkspace(header.id)
        saveAppStateOnly()
        return .opened(header.id)
    }

    /// Undoes Open Workspace…: removes the workspace and its requests, leaving the folder alone.
    private func closeOpenedWorkspace(_ id: UUID) {
        guard let workspace = workspace(withId: id) else { return }
        forgetWorkspaceFolder(id)
        removeWorkspace(id)
        for collection in workspace.collections {
            for requestId in collection.items.requestIds() {
                requests.removeValue(forKey: requestId)
                responses.removeValue(forKey: requestId)
            }
        }
    }

    // MARK: - Removing

    /// Stops using a folder workspace's folder: no bookmark, access, watching or tracking. The folder
    /// and its secrets on this Mac are left alone.
    func forgetWorkspaceFolder(_ id: UUID) {
        folderWatcher?.unwatch(id)
        if let url = folderURLs.removeValue(forKey: id) { bookmarks.stopAccessing(url) }
        if let record = workspaceFolders.removeValue(forKey: id) { lastFolderRecords[id] = record }
        workspaceFileIssues[id] = nil
        unavailableWorkspaces[id] = nil
        Task { await storage.workspaceFolders.forget(id) }
        saveAppStateOnly()
    }

    /// Registers a removed folder workspace's folder again (undoing Remove from Relay) and reads it,
    /// so what's in memory matches the folder.
    func restoreWorkspaceFolder(_ id: UUID, record: WorkspaceFolderRecord) {
        workspaceFolders[id] = record
        guard resolveFolder(id, record: record) != nil else {
            unavailableWorkspaces[id] = .folderMissing(path: record.path)
            return
        }
        watchFolder(of: id)
        saveAppStateOnly()
        Task { await reloadWorkspace(id, clearingUndo: false, announcing: false) }
    }

    /// Points an unavailable folder workspace at the folder it's in now. The folder must hold the
    /// same workspace. Returns why it can't, if it can't.
    func locateWorkspace(_ id: UUID, at url: URL) async -> String? {
        guard hasWorkspace(id), workspaceFolders[id] != nil else { return nil }
        let accessing = bookmarks.startAccessing(url)
        func refuse(_ message: String) -> String {
            if accessing { bookmarks.stopAccessing(url) }
            return message
        }
        switch await storage.workspaceFolders.readHeader(at: url) {
        case .failure(let reason): return refuse(reason.message)
        case .success(let header) where header.id != id:
            return refuse(WorkspaceUnavailability.differentWorkspace.message)
        case .success: break
        }
        if let problem = folderPlacementProblem(url, excluding: id) { return refuse(problem) }
        guard let bookmark = try? bookmarks.bookmark(for: url) else { return refuse(WorkspaceFolderError.noAccess.message) }

        folderWatcher?.unwatch(id)
        if let previous = folderURLs[id], previous != url { bookmarks.stopAccessing(previous) }
        folderURLs[id] = url
        workspaceFolders[id] = WorkspaceFolderRecord(bookmark: bookmark, path: url.path, name: workspace(withId: id)?.name ?? "")
        await reloadWorkspace(id, clearingUndo: false, announcing: false)
        watchFolder(of: id)
        saveAppStateOnly()
        return nil
    }

    /// Removes a workspace that can't be read at all, which the normal delete can't save over: a
    /// folder workspace is only forgotten, and a Relay-stored one's folder goes to the Trash. Not
    /// undoable. Keeps the final-workspace guard.
    func removeUnavailableWorkspace(_ id: UUID) async throws {
        guard isWorkspaceUnavailable(id), workspaces.count > 1 else { return }
        if workspaceFolders[id] != nil {
            forgetWorkspaceFolder(id)
        } else {
            folderWatcher?.unwatch(id)
            try await storage.workspaceFolders.trashRelayStored(id)
            unavailableWorkspaces[id] = nil
        }
        removeWorkspace(id)
    }
}

extension [CollectionItem] {
    /// The ids of every folder and request in the tree.
    func allItemIds() -> Set<UUID> {
        var ids = Set<UUID>()
        for item in self {
            ids.insert(item.id)
            if case .folder(let folder) = item { ids.formUnion(folder.children.allItemIds()) }
        }
        return ids
    }
}
