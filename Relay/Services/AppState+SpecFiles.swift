import Foundation

/// This Mac's access to a collection's linked spec file outside its workspace folder: a
/// security-scoped bookmark, plus the path it last resolved to. Per Mac, in `app-state.json`
/// (`AppState.specFileRecords`), like `WorkspaceFolderRecord`.
nonisolated struct SpecFileRecord: Codable, Hashable, Sendable {
    var bookmark: Data
    var path: String
}

/// Watches linked spec files: a `WorkspaceFolderWatcher` stream per file, on its directory and
/// filtered to it, keyed by collection id.
typealias SpecFileWatcher = WorkspaceFolderWatcher

/// Collections that keep themselves updated from a spec file (`SpecSource.path`, relative to a
/// folder workspace's folder): linking, this Mac's access to files outside the workspace folder,
/// watching, and applying changes automatically.
///
/// An automatic update has no undo step, since no window asked for it; the rules never overwrite
/// the user's edits, and in a Git workspace `git diff` shows what changed. Specs at a URL are never
/// applied automatically (see `AppState+OpenAPISync`).
extension AppState {
    // MARK: - Paths

    /// `file`'s path relative to `folder`, climbing out with `..` where it's outside it.
    nonisolated static func relativePath(of file: URL, from folder: URL) -> String {
        let fileParts = file.standardizedFileURL.resolvingSymlinksInPath().pathComponents
        let folderParts = folder.standardizedFileURL.resolvingSymlinksInPath().pathComponents
        var common = 0
        while common < min(fileParts.count, folderParts.count), fileParts[common] == folderParts[common] {
            common += 1
        }
        let up = Array(repeating: "..", count: folderParts.count - common)
        return (up + fileParts[common...]).joined(separator: "/")
    }

    /// Whether a collection's spec file can be linked: only in a workspace kept in a folder the
    /// user chose, since the path is relative to it.
    func canLinkSpecFile(in workspaceId: UUID?) -> Bool {
        guard let workspaceId else { return false }
        return workspaceFolders[workspaceId] != nil && folderURLs[workspaceId] != nil && !isWorkspaceReadOnly(workspaceId)
    }

    /// Where `source.path` points for a collection: resolved against its workspace's folder.
    func specFileLocation(of collectionId: UUID) -> URL? {
        guard let (workspace, collection) = collectionPlacement(collectionId), let path = collection.source?.path,
              workspaceFolders[workspace.id] != nil, let folder = folderURLs[workspace.id] else { return nil }
        return folder.appendingPathComponent(path).standardizedFileURL
    }

    /// The linked spec file this Mac can read: inside the workspace folder (covered by its access),
    /// or reached through the collection's own bookmark. Nil without access.
    func specFileURL(of collectionId: UUID) -> URL? {
        guard let location = specFileLocation(of: collectionId),
              let workspaceId = collectionPlacement(collectionId)?.workspace.id,
              let folder = folderURLs[workspaceId] else { return nil }
        if location.isSameOrInside(folder) { return location }
        if let accessed = specFileURLs[collectionId] { return accessed }
        guard let record = specFileRecords[collectionId],
              let resolved = try? bookmarks.resolve(record.bookmark) else { return nil }
        let url = URL(fileURLWithPath: resolved.url.path)
        // A bookmark for another file than the one the collection now names (a teammate changed
        // the path) doesn't count.
        guard url.standardizedFileURL.resolvingSymlinksInPath().path == location.resolvingSymlinksInPath().path else { return nil }
        _ = bookmarks.startAccessing(resolved.url)
        specFileURLs[collectionId] = url
        return url
    }

    /// Whether the collection names a spec file this Mac can't read yet: the menu offers Allow
    /// Access….
    func specFileNeedsAccess(_ collectionId: UUID) -> Bool {
        specFileLocation(of: collectionId) != nil && specFileURL(of: collectionId) == nil
    }

    // MARK: - Linking

    /// `file`'s path as `source.path` stores it: relative to the workspace's folder. Nil when the
    /// workspace isn't kept in a folder.
    func specFilePath(for file: URL, in workspaceId: UUID) -> String? {
        guard canLinkSpecFile(in: workspaceId), let folder = folderURLs[workspaceId] else { return nil }
        return Self.relativePath(of: file, from: folder)
    }

    /// Keeps a collection updated from `file` (Keep Updated from This File): returns the link to
    /// pass to `updateCollection`, keeping a bookmark when the file is outside the workspace
    /// folder. Nil when the workspace isn't kept in a folder.
    func specFileLink(for file: URL, in workspaceId: UUID, collectionId: UUID) -> OpenAPISync.SpecLink? {
        guard let path = specFilePath(for: file, in: workspaceId) else { return nil }
        grantAccessIfOutsideFolder(file, to: collectionId, in: workspaceId)
        return .path(path)
    }

    /// After importing a collection whose `source.path` names `file`: keeps a bookmark when the
    /// file is outside the workspace folder, and starts watching it.
    func didImportLinkedSpecFile(_ file: URL, to collectionId: UUID, in workspaceId: UUID) {
        grantAccessIfOutsideFolder(file, to: collectionId, in: workspaceId)
        restartSpecFileWatching()
    }

    private func grantAccessIfOutsideFolder(_ file: URL, to collectionId: UUID, in workspaceId: UUID) {
        guard let folder = folderURLs[workspaceId], !file.isSameOrInside(folder) else { return }
        grantSpecFileAccess(file, to: collectionId)
    }

    /// Allow Access…: keeps a bookmark for the file the user chose for a collection.
    @discardableResult
    func grantSpecFileAccess(_ file: URL, to collectionId: UUID) -> Bool {
        let didAccess = file.startAccessingSecurityScopedResource()
        defer { if didAccess { file.stopAccessingSecurityScopedResource() } }
        guard let bookmark = try? bookmarks.bookmark(for: file) else {
            report(WorkspaceFolderError.noAccess.message)
            return false
        }
        stopAccessingSpecFile(of: collectionId)
        specFileRecords[collectionId] = SpecFileRecord(bookmark: bookmark, path: file.standardizedFileURL.path)
        saveAppStateOnly()
        restartSpecFileWatching()
        return true
    }

    /// Drops this Mac's access to a collection's spec file and stops watching it.
    func forgetSpecFile(of collectionId: UUID) {
        stopAccessingSpecFile(of: collectionId)
        if specFileRecords.removeValue(forKey: collectionId) != nil {
            saveAppStateOnly()
        }
        specFileWatcher?.unwatch(collectionId)
    }

    private func stopAccessingSpecFile(of collectionId: UUID) {
        if let url = specFileURLs.removeValue(forKey: collectionId) {
            bookmarks.stopAccessing(url)
        }
    }

    // MARK: - Watching

    /// Starts watching every linked spec file this Mac can read, and checks each once (at launch).
    func startWatchingSpecFiles() {
        restartSpecFileWatching(checking: true)
    }

    /// Watches exactly the linked spec files this Mac can read, after a link, a reload or a
    /// detach. `checking` also compares each with what was last applied.
    func restartSpecFileWatching(checking: Bool = false) {
        guard watchesFolders else { return }
        if specFileWatcher == nil {
            specFileWatcher = SpecFileWatcher(latency: 0.3, debounce: 0.3) { [weak self] id in
                Task { await self?.specFileDidChange(id) }
            }
        }
        var wanted: [UUID: URL] = [:]
        for workspace in workspaces where workspaceFolders[workspace.id] != nil {
            for collection in workspace.collections where collection.source?.path != nil {
                if let url = specFileURL(of: collection.id) { wanted[collection.id] = url }
            }
        }
        for id in specFileWatcher?.watchedIds ?? [] where wanted[id] == nil {
            specFileWatcher?.unwatch(id)
        }
        for (id, url) in wanted {
            let isNew = specFileWatcher?.watchedIds.contains(id) != true
            specFileWatcher?.watch(id, root: url.deletingLastPathComponent(), file: url.lastPathComponent)
            if checking || isNew {
                Task { await self.specFileDidChange(id) }
            }
        }
        // Accessed files no collection links to any more.
        for id in Array(specFileURLs.keys) where wanted[id] == nil {
            stopAccessingSpecFile(of: id)
        }
    }

    /// Checks every linked spec file again, for changes a watcher missed (when Relay becomes
    /// active).
    func checkLinkedSpecFiles() {
        for id in specFileWatcher?.watchedIds ?? [] {
            Task { await self.specFileDidChange(id) }
        }
    }

    /// A linked spec file changed (or Relay launched): reads it, and when its digest isn't the one
    /// last applied, updates the collection without an undo step and says so. A spec that fails to
    /// parse is reported once per digest. Any reload of the workspace waiting on disk runs first,
    /// so a teammate's committed update (carrying the new digest) wins and nothing is applied twice.
    func specFileDidChange(_ collectionId: UUID) async {
        guard let workspaceId = collectionPlacement(collectionId)?.workspace.id else { return }
        if await storage.workspaceFolders.hasChangesOnDisk(workspaceId) {
            await reloadWorkspace(workspaceId)
        }
        guard let (workspace, collection) = collectionPlacement(collectionId), collection.source?.path != nil,
              !isWorkspaceReadOnly(workspace.id), let url = specFileURL(of: collectionId),
              let text = try? await Task.detached(operation: { try ImportLoader.readFile(url) }).value else { return }
        let digest = SpecSource.digest(ofSpecText: text)
        guard digest != collection.source?.digest, failedSpecDigests[collectionId] != digest else { return }

        switch await applySpecText(text, sourceURL: url, digest: digest, to: collectionId, link: nil, undoWith: nil) {
        case .updated(let update):
            failedSpecDigests.removeValue(forKey: collectionId)
            announceAutomaticUpdate(update)
        case .upToDate:
            break
        case .failed(let message):
            failedSpecDigests[collectionId] = digest
            report(message)
        }
    }

    /// The notice for an update nobody asked for: a persistent one with a button opening the summary
    /// when requests were kept.
    private func announceAutomaticUpdate(_ update: SpecUpdate) {
        guard update.report.hasChanges || update.report.hasKeptRequests else { return }
        var notice = AppNotice(message: update.report.noticeMessage, systemImage: "arrow.triangle.2.circlepath")
        if update.report.hasKeptRequests {
            notice.isPersistent = true
            notice.specUpdate = update
        }
        self.notice = notice
    }

    /// Reads a collection's linked spec file and updates the collection from it, as one undo step
    /// (Update > From OpenAPI Spec… and Reset to Spec for a linked file).
    func readLinkedSpecFile(_ collectionId: UUID) async -> Result<(text: String, url: URL), Error> {
        guard let url = specFileURL(of: collectionId) else {
            return .failure(WorkspaceFolderError.noAccess)
        }
        do {
            let text = try await Task.detached { try ImportLoader.readFile(url) }.value
            return .success((text, url))
        } catch {
            return .failure(error)
        }
    }
}
