import Foundation

/// Folder editing, and moving and copying items between collections, folders and drafts.
///
/// Every public operation here is a single undo step. Undo and redo replay prebuilt snapshots
/// through the private `apply…`/`insert…`/`remove…` helpers, which never register undo
/// themselves, so redo restores exactly the same ids.
extension AppState {
    /// Where a collection item sits, so undo can put it back.
    struct ItemLocation: Equatable {
        let workspaceId: UUID
        let collectionId: UUID
        let parentFolderId: UUID?
        let index: Int

        var destination: ItemDestination {
            if let parentFolderId { return .folder(parentFolderId, index: index) }
            return .collection(collectionId, index: index)
        }
    }

    // MARK: - Lookup

    /// Finds a request or folder in any workspace's collections.
    func locateItem(_ id: UUID) -> ItemLocation? {
        for workspace in workspaces {
            for collection in workspace.collections {
                if let position = collection.items.position(of: id) {
                    return ItemLocation(
                        workspaceId: workspace.id,
                        collectionId: collection.id,
                        parentFolderId: position.parentFolderId,
                        index: position.index
                    )
                }
            }
        }
        return nil
    }

    /// The collection item (request or folder) with this id, in any workspace.
    func collectionItem(withId id: UUID) -> CollectionItem? {
        for workspace in workspaces {
            for collection in workspace.collections {
                if let item = collection.items.item(withId: id) { return item }
            }
        }
        return nil
    }

    /// Where an item is now, as a destination that would put it back: the draft list for drafts,
    /// otherwise its collection or folder.
    func currentPosition(of id: UUID) -> ItemDestination? {
        if let index = draftIds.firstIndex(of: id) { return .drafts(index: index) }
        return locateItem(id)?.destination
    }

    /// The workspace a tree destination belongs to; nil for drafts or a destination that doesn't exist.
    func workspaceId(for destination: ItemDestination) -> UUID? {
        guard let container = treeContainer(for: destination) else { return nil }
        return workspaces[container.workspaceIndex].id
    }

    /// Workspace and collection indices for a tree destination, plus the folder within it (nil
    /// for the collection root).
    private func treeContainer(for destination: ItemDestination) -> (workspaceIndex: Int, collectionIndex: Int, folderId: UUID?)? {
        switch destination {
        case .drafts:
            return nil
        case .collection(let collectionId, _):
            for wIdx in workspaces.indices {
                if let cIdx = workspaces[wIdx].collections.firstIndex(where: { $0.id == collectionId }) {
                    return (wIdx, cIdx, nil)
                }
            }
        case .folder(let folderId, _):
            for wIdx in workspaces.indices {
                for cIdx in workspaces[wIdx].collections.indices {
                    if let folder = workspaces[wIdx].collections[cIdx].items.item(withId: folderId), folder.isFolder {
                        return (wIdx, cIdx, folderId)
                    }
                }
            }
        }
        return nil
    }

    /// The items currently at a destination.
    private func siblings(at destination: ItemDestination) -> [UUID]? {
        if case .drafts = destination { return draftIds }
        guard let container = treeContainer(for: destination) else { return nil }
        return workspaces[container.workspaceIndex].collections[container.collectionIndex].items
            .children(ofFolder: container.folderId)?.map(\.id)
    }

    private func isSameContainer(_ lhs: ItemDestination, _ rhs: ItemDestination) -> Bool {
        switch (lhs, rhs) {
        case (.drafts, .drafts): true
        case (.collection(let a, _), .collection(let b, _)): a == b
        case (.folder(let a, _), .folder(let b, _)): a == b
        default: false
        }
    }

    private func withIndex(_ destination: ItemDestination, _ index: Int) -> ItemDestination {
        switch destination {
        case .collection(let id, _): .collection(id, index: index)
        case .folder(let id, _): .folder(id, index: index)
        case .drafts: .drafts(index: index)
        }
    }

    // MARK: - Folders

    /// Creates an empty folder in a collection or folder, appended unless an index is given.
    @discardableResult
    func createFolder(in parent: ItemParent, name: String = "New Folder", at index: Int? = nil, undoWith undo: UndoRegistrar? = nil) -> UUID? {
        let destination: ItemDestination = switch parent {
        case .collection(let id): .collection(id, index: index ?? .max)
        case .folder(let id): .folder(id, index: index ?? .max)
        }
        guard !isWorkspaceReadOnly(workspaceId(for: destination)) else { return nil }
        let folder = CollectionItem.folder(name: name)
        guard insertSnapshot(folder, requests: [], at: destination) else { return nil }

        undo?.register("New Folder", touching: undoScope(of: destination), undo: { [weak self] in
            self?.removeSnapshot(folder.id)
        }, redo: { [weak self] in
            self?.insertSnapshot(folder, requests: [], at: destination)
        })
        return folder.id
    }

    func renameFolder(_ folderId: UUID, to name: String, undoWith undo: UndoRegistrar? = nil) {
        guard isLevelWritable(.folder(folderId)), let oldName = applyFolderRename(folderId, to: name), oldName != name else { return }
        undo?.register("Rename Folder", touching: undoScope(of: .folder(folderId)), undo: { [weak self] in
            self?.applyFolderRename(folderId, to: oldName)
        }, redo: { [weak self] in
            self?.applyFolderRename(folderId, to: name)
        })
    }

    @discardableResult
    private func applyFolderRename(_ folderId: UUID, to name: String) -> String? {
        for wIdx in workspaces.indices {
            for cIdx in workspaces[wIdx].collections.indices {
                if let oldName = workspaces[wIdx].collections[cIdx].items.renameFolder(folderId, to: name) {
                    scheduleSave()
                    return oldName
                }
            }
        }
        return nil
    }

    /// Deletes a folder with everything in it. Undo restores the folder, its requests and their
    /// last responses.
    func deleteFolder(_ folderId: UUID, undoWith undo: UndoRegistrar? = nil) {
        guard let location = locateItem(folderId), !isWorkspaceReadOnly(location.workspaceId),
              let folder = collectionItem(withId: folderId), folder.isFolder else { return }
        let requestSnapshots = folder.children.requestIds().compactMap { requests[$0] }
        let responseSnapshots = folder.children.requestIds().reduce(into: [UUID: HTTPResponseModel]()) { result, id in
            result[id] = responses[id]
        }

        removeSnapshot(folderId)

        undo?.register("Delete Folder", touching: [location.workspaceId], undo: { [weak self] in
            guard let self, self.insertSnapshot(folder, requests: requestSnapshots, at: location.destination, fallbackCollectionId: location.collectionId) else { return }
            for (id, response) in responseSnapshots where self.requests[id] != nil {
                self.responses[id] = response
            }
        }, redo: { [weak self] in
            self?.removeSnapshot(folderId)
        })
    }

    // MARK: - Creating Requests

    /// Creates a request of `kind` at the end of a collection or folder.
    @discardableResult
    func createRequest(in parent: ItemParent, kind: HTTPRequestModel.Kind = .http, undoWith undo: UndoRegistrar? = nil) -> UUID? {
        let destination: ItemDestination = switch parent {
        case .collection(let id): .collection(id, index: .max)
        case .folder(let id): .folder(id, index: .max)
        }
        guard let workspaceId = workspaceId(for: destination), !isWorkspaceReadOnly(workspaceId) else { return nil }
        let request = HTTPRequestModel.new(kind, workspaceId: workspaceId, method: preferences.defaultMethod)
        let item = CollectionItem.request(id: request.id)
        guard insertSnapshot(item, requests: [request], at: destination) else { return nil }

        undo?.register(kind == .webSocket ? "Create WebSocket Request" : "Create Request", touching: [workspaceId], undo: { [weak self] in
            self?.removeSnapshot(request.id)
        }, redo: { [weak self] in
            self?.insertSnapshot(item, requests: [request], at: destination)
        })
        return request.id
    }

    // MARK: - Moving

    /// Moves a request, draft or folder to a collection, folder or the draft list. Folders can't
    /// become drafts or move into themselves. Requests moved into a collection take on its
    /// workspace; requests moved to drafts keep theirs. Returns false if nothing moved.
    @discardableResult
    func moveItem(_ id: UUID, to destination: ItemDestination, actionName: String? = nil, undoWith undo: UndoRegistrar? = nil) -> Bool {
        // A read-only workspace's tree neither gives nor takes items.
        guard locateItem(id).map({ !isWorkspaceReadOnly($0.workspaceId) }) ?? true,
              !isWorkspaceReadOnly(workspaceId(for: destination)) else { return false }
        guard let origin = currentPosition(of: id),
              let destination = validatedMoveDestination(for: id, to: destination),
              destination != origin else { return false }

        let item = isDraft(id) ? CollectionItem.request(id: id) : collectionItem(withId: id)
        let previousWorkspaceIds = (item.map { [$0].requestIds() } ?? []).reduce(into: [UUID: UUID]()) { result, requestId in
            result[requestId] = requests[requestId]?.workspaceId
        }

        guard applyMove(id, to: destination) else { return false }

        let name = actionName ?? (item?.isFolder == true ? "Move Folder" : origin.isDrafts && destination.isDrafts ? "Move Draft" : "Move Request")
        undo?.register(name, touching: undoScope(of: origin).union(undoScope(of: destination)), undo: { [weak self] in
            guard let self, self.applyMove(id, to: origin) else { return }
            for (requestId, workspaceId) in previousWorkspaceIds {
                self.requests[requestId]?.workspaceId = workspaceId
            }
        }, redo: { [weak self] in
            self?.applyMove(id, to: destination)
        })
        return true
    }

    /// The destination with its index clamped to where the item can actually go, or nil if the
    /// move isn't allowed.
    private func validatedMoveDestination(for id: UUID, to destination: ItemDestination) -> ItemDestination? {
        let isFolder = collectionItem(withId: id)?.isFolder == true
        if case .drafts = destination, isFolder { return nil }
        if case .folder(let folderId, _) = destination,
           let item = collectionItem(withId: id), item.contains(itemId: folderId) { return nil }
        guard let siblings = siblings(at: destination) else { return nil }

        let available = siblings.count - (siblings.contains(id) ? 1 : 0)
        return withIndex(destination, max(0, min(destination.index, available)))
    }

    /// Moves an item without registering undo. Returns false if the item or destination is gone.
    @discardableResult
    private func applyMove(_ id: UUID, to destination: ItemDestination) -> Bool {
        guard let destination = validatedMoveDestination(for: id, to: destination) else { return false }

        // Take the item out of wherever it is now.
        let item: CollectionItem
        if let draftIndex = draftIds.firstIndex(of: id) {
            draftIds.remove(at: draftIndex)
            item = .request(id: id)
        } else if let removed = removeFromTrees(id) {
            item = removed
        } else {
            return false
        }

        if case .drafts(let index) = destination {
            draftIds.insert(id, at: min(index, draftIds.count))
        } else if let container = treeContainer(for: destination) {
            workspaces[container.workspaceIndex].collections[container.collectionIndex].items
                .insert(item, inFolder: container.folderId, at: destination.index)
            let workspaceId = workspaces[container.workspaceIndex].id
            for requestId in [item].requestIds() where requests[requestId]?.workspaceId != workspaceId {
                requests[requestId]?.workspaceId = workspaceId
            }
        }
        scheduleSave()
        return true
    }

    /// Reorders a collection within its workspace. `index` is the collection's final position.
    @discardableResult
    func moveCollection(_ collectionId: UUID, to index: Int, undoWith undo: UndoRegistrar? = nil) -> Bool {
        guard let wIdx = workspaces.firstIndex(where: { $0.collections.contains { $0.id == collectionId } }),
              !isWorkspaceReadOnly(workspaces[wIdx].id),
              let origin = workspaces[wIdx].collections.firstIndex(where: { $0.id == collectionId }) else { return false }
        let target = max(0, min(index, workspaces[wIdx].collections.count - 1))
        guard target != origin else { return false }

        applyCollectionMove(collectionId, to: target)
        undo?.register("Move Collection", touching: [workspaces[wIdx].id], undo: { [weak self] in
            self?.applyCollectionMove(collectionId, to: origin)
        }, redo: { [weak self] in
            self?.applyCollectionMove(collectionId, to: target)
        })
        return true
    }

    private func applyCollectionMove(_ collectionId: UUID, to index: Int) {
        guard let wIdx = workspaces.firstIndex(where: { $0.collections.contains { $0.id == collectionId } }),
              let cIdx = workspaces[wIdx].collections.firstIndex(where: { $0.id == collectionId }) else { return }
        let collection = workspaces[wIdx].collections.remove(at: cIdx)
        workspaces[wIdx].collections.insert(collection, at: min(index, workspaces[wIdx].collections.count))
        scheduleSave()
    }

    // MARK: - Copying

    /// Copies a request, draft or folder to a destination, giving every copied folder and request
    /// a new id. Copies placed next to their original get " (Copy)" added to their name. Returns
    /// the copy's id.
    @discardableResult
    func copyItem(_ id: UUID, to destination: ItemDestination, actionName: String? = nil, undoWith undo: UndoRegistrar? = nil) -> UUID? {
        guard !isWorkspaceReadOnly(workspaceId(for: destination)) else { return nil }
        guard let origin = currentPosition(of: id),
              let source = isDraft(id) ? CollectionItem.request(id: id) : collectionItem(withId: id) else { return nil }
        if case .drafts = destination, source.isFolder { return nil }
        guard let siblings = siblings(at: destination) else { return nil }
        let destination = withIndex(destination, max(0, min(destination.index, siblings.count)))

        var requestIdMap: [UUID: UUID] = [:]
        var copy = source.copiedWithFreshIds(requestIdMap: &requestIdMap)
        let isNextToOriginal = isSameContainer(origin, destination)
        if isNextToOriginal, case .folder(var folder) = copy {
            folder.name += " (Copy)"
            copy = .folder(folder)
        }

        let destinationWorkspaceId = workspaceId(for: destination)
        let now = Date()
        let copiedRequests: [HTTPRequestModel] = requestIdMap.compactMap { oldId, newId in
            guard var request = requests[oldId] else { return nil }
            request.id = newId
            // Two requests mustn't claim one operation, so only the original follows the spec.
            request.origin = nil
            request.createdAt = now
            request.updatedAt = now
            if let destinationWorkspaceId { request.workspaceId = destinationWorkspaceId }
            if isNextToOriginal, oldId == id, !request.name.isEmpty {
                request.name = "\(request.name) (Copy)"
            }
            return request
        }

        guard insertSnapshot(copy, requests: copiedRequests, at: destination) else { return nil }
        carryScriptApprovals(from: source, to: copy)

        let name = actionName ?? (source.isFolder ? "Copy Folder" : "Copy Request")
        undo?.register(name, touching: undoScope(of: destination), undo: { [weak self] in
            self?.removeSnapshot(copy.id)
        }, redo: { [weak self] in
            self?.insertSnapshot(copy, requests: copiedRequests, at: destination)
        })
        return copy.id
    }

    /// Copies run the scripts their originals were allowed to run. `copy` has `source`'s shape.
    private func carryScriptApprovals(from source: CollectionItem, to copy: CollectionItem) {
        switch (source, copy) {
        case (.request(let sourceId), .request(let copyId)):
            if let scripts = requests[copyId]?.scripts {
                carryScriptApproval(from: .request(sourceId), to: .request(copyId), scripts: scripts)
            }
        case (.folder(let sourceFolder), .folder(let copyFolder)):
            carryScriptApproval(from: .folder(sourceFolder.id), to: .folder(copyFolder.id), scripts: copyFolder.scripts)
            for (child, copiedChild) in zip(sourceFolder.children, copyFolder.children) {
                carryScriptApprovals(from: child, to: copiedChild)
            }
        default:
            break
        }
    }

    // MARK: - Snapshots

    /// Inserts a prebuilt item and its request models. A request item may go to drafts. When the
    /// destination folder no longer exists, `fallbackCollectionId` puts the item at that
    /// collection's root instead.
    @discardableResult
    private func insertSnapshot(
        _ item: CollectionItem,
        requests snapshotRequests: [HTTPRequestModel],
        at destination: ItemDestination,
        fallbackCollectionId: UUID? = nil
    ) -> Bool {
        guard currentPosition(of: item.id) == nil else { return false }

        if case .drafts(let index) = destination {
            guard case .request(let id) = item, let request = snapshotRequests.first(where: { $0.id == id }) else { return false }
            requests[id] = request
            draftIds.insert(id, at: min(index, draftIds.count))
            scheduleSave()
            return true
        }

        var destination = destination
        if treeContainer(for: destination) == nil, let fallbackCollectionId {
            destination = .collection(fallbackCollectionId, index: .max)
        }
        guard let container = treeContainer(for: destination) else { return false }

        for request in snapshotRequests {
            requests[request.id] = request
        }
        workspaces[container.workspaceIndex].collections[container.collectionIndex].items
            .insert(item, inFolder: container.folderId, at: destination.index)
        scheduleSave()
        return true
    }

    /// Removes an item from the trees or drafts, along with the request models and responses it holds.
    private func removeSnapshot(_ id: UUID) {
        let removedIds: [UUID]
        if let draftIndex = draftIds.firstIndex(of: id) {
            draftIds.remove(at: draftIndex)
            removedIds = [id]
        } else if let removed = removeFromTrees(id) {
            removedIds = [removed].requestIds()
        } else {
            return
        }
        for requestId in removedIds {
            requests.removeValue(forKey: requestId)
            responses.removeValue(forKey: requestId)
        }
        scheduleSave()
    }

    /// Removes an item from whichever collection holds it, without touching request models.
    private func removeFromTrees(_ id: UUID) -> CollectionItem? {
        for wIdx in workspaces.indices {
            for cIdx in workspaces[wIdx].collections.indices {
                if let removed = workspaces[wIdx].collections[cIdx].items.removeItem(withId: id) {
                    return removed.item
                }
            }
        }
        return nil
    }

    /// Re-inserts a request at a recorded location. If its folder no longer exists, the request
    /// is appended to the collection root instead so it is never lost.
    func restoreRequest(_ requestId: UUID, at location: ItemLocation) {
        guard currentPosition(of: requestId) == nil else { return }
        var destination = location.destination
        if treeContainer(for: destination) == nil {
            destination = .collection(location.collectionId, index: .max)
        }
        guard let container = treeContainer(for: destination) else { return }
        workspaces[container.workspaceIndex].collections[container.collectionIndex].items
            .insert(.request(id: requestId), inFolder: container.folderId, at: destination.index)
    }
}
