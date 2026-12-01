import Foundation

/// A container that new collection items can be created in.
nonisolated enum ItemParent: Hashable, Sendable {
    case collection(UUID)
    case folder(UUID)
}

/// Where a moved or copied item ends up. Indices are final positions: they're counted after the
/// item has been removed from its source, and are clamped to the destination's bounds.
nonisolated enum ItemDestination: Hashable, Sendable {
    case collection(UUID, index: Int)
    case folder(UUID, index: Int)
    case drafts(index: Int)

    var index: Int {
        switch self {
        case .collection(_, let index), .folder(_, let index), .drafts(let index): index
        }
    }

    var isDrafts: Bool {
        if case .drafts = self { return true }
        return false
    }
}

// MARK: - Items

nonisolated extension CollectionItem {
    /// A folder's children; empty for a request.
    var children: [CollectionItem] { folder?.children ?? [] }

    /// The same folder with different children. Requests are returned unchanged.
    func withChildren(_ children: [CollectionItem]) -> CollectionItem {
        guard var folder else { return self }
        folder.children = children
        return .folder(folder)
    }

    /// Whether this item is `itemId` or has it as a descendant.
    func contains(itemId: UUID) -> Bool {
        id == itemId || children.contains { $0.contains(itemId: itemId) }
    }

    /// A copy of this subtree where every folder and request has a new id. `requestIdMap` gains
    /// an `old → new` entry for each request so callers can copy the request models to match.
    func copiedWithFreshIds(requestIdMap: inout [UUID: UUID]) -> CollectionItem {
        switch self {
        case .request(let id):
            let newId = UUID()
            requestIdMap[id] = newId
            return .request(id: newId)
        case .folder(var folder):
            folder.id = UUID()
            folder.children = folder.children.map { $0.copiedWithFreshIds(requestIdMap: &requestIdMap) }
            return .folder(folder)
        }
    }
}

// MARK: - Trees

nonisolated extension Array where Element == CollectionItem {
    /// The item with this id anywhere in the tree.
    func item(withId id: UUID) -> CollectionItem? {
        for item in self {
            if item.id == id { return item }
            if let found = item.children.item(withId: id) { return found }
        }
        return nil
    }

    /// The folder holding the item (nil for the root) and the item's index within it.
    func position(of id: UUID) -> (parentFolderId: UUID?, index: Int)? {
        position(of: id, parentFolderId: nil)
    }

    private func position(of id: UUID, parentFolderId: UUID?) -> (parentFolderId: UUID?, index: Int)? {
        for (index, item) in enumerated() {
            if item.id == id { return (parentFolderId, index) }
            if case .folder(let folder) = item,
               let found = folder.children.position(of: id, parentFolderId: folder.id) {
                return found
            }
        }
        return nil
    }

    /// The children of a folder, or the root items when `folderId` is nil. Nil if the folder
    /// doesn't exist.
    func children(ofFolder folderId: UUID?) -> [CollectionItem]? {
        guard let folderId else { return self }
        guard let folder = item(withId: folderId), folder.isFolder else { return nil }
        return folder.children
    }

    /// Removes the item with this id from wherever it is in the tree.
    @discardableResult
    mutating func removeItem(withId id: UUID) -> (item: CollectionItem, parentFolderId: UUID?, index: Int)? {
        removeItem(withId: id, parentFolderId: nil)
    }

    private mutating func removeItem(withId id: UUID, parentFolderId: UUID?) -> (item: CollectionItem, parentFolderId: UUID?, index: Int)? {
        if let index = firstIndex(where: { $0.id == id }) {
            return (remove(at: index), parentFolderId, index)
        }
        for index in indices {
            guard case .folder(let folder) = self[index] else { continue }
            var children = folder.children
            guard let removed = children.removeItem(withId: id, parentFolderId: folder.id) else { continue }
            self[index] = self[index].withChildren(children)
            return removed
        }
        return nil
    }

    /// Inserts an item into a folder (or the root when `folderId` is nil), clamping the index.
    /// Returns false if the folder doesn't exist.
    @discardableResult
    mutating func insert(_ item: CollectionItem, inFolder folderId: UUID?, at index: Int) -> Bool {
        guard let folderId else {
            insert(item, at: Swift.max(0, Swift.min(index, count)))
            return true
        }
        return updateFolder(folderId) { folder in
            folder.children.insert(item, at: Swift.max(0, Swift.min(index, folder.children.count)))
        }
    }

    /// Renames a folder, returning its previous name, or nil if the folder doesn't exist.
    @discardableResult
    mutating func renameFolder(_ folderId: UUID, to name: String) -> String? {
        var oldName: String?
        _ = updateFolder(folderId) { folder in
            oldName = folder.name
            folder.name = name
        }
        return oldName
    }

    /// Replaces one field of a folder, returning its previous value, or nil if the folder doesn't
    /// exist.
    @discardableResult
    mutating func updateFolder<Value>(_ folderId: UUID, _ keyPath: WritableKeyPath<CollectionFolder, Value>, to value: Value) -> Value? {
        var oldValue: Value?
        updateFolder(folderId) { folder in
            oldValue = folder[keyPath: keyPath]
            folder[keyPath: keyPath] = value
        }
        return oldValue
    }

    /// Whether any folder in the tree has scripts.
    func containsFolderScripts() -> Bool {
        contains { item in
            guard let folder = item.folder else { return false }
            return !folder.scripts.isEmpty || folder.children.containsFolderScripts()
        }
    }

    /// The folders enclosing an item, outermost first. Empty for an item at the root; nil if the
    /// item isn't in the tree.
    func folderPath(to id: UUID) -> [CollectionFolder]? {
        for item in self {
            if item.id == id { return [] }
            if let folder = item.folder, let path = folder.children.folderPath(to: id) {
                return [folder] + path
            }
        }
        return nil
    }

    /// Every request id in the tree, depth first.
    func requestIds() -> [UUID] {
        flatMap { item -> [UUID] in
            switch item {
            case .request(let id): [id]
            case .folder(let folder): folder.children.requestIds()
            }
        }
    }

    /// Every folder id in the tree, depth first.
    func folderIds() -> [UUID] {
        flatMap { item -> [UUID] in
            switch item {
            case .request: []
            case .folder(let folder): [folder.id] + folder.children.folderIds()
            }
        }
    }

    /// Applies `update` to the folder with this id, wherever it is. Returns false if there's none.
    @discardableResult
    mutating func updateFolder(_ folderId: UUID, _ update: (inout CollectionFolder) -> Void) -> Bool {
        for index in indices {
            guard case .folder(var folder) = self[index] else { continue }
            if folder.id == folderId {
                update(&folder)
                self[index] = .folder(folder)
                return true
            }
            if folder.children.updateFolder(folderId, update) {
                self[index] = .folder(folder)
                return true
            }
        }
        return false
    }
}

// MARK: - Index arithmetic

nonisolated enum CollectionTree {
    /// Converts an insertion index counted *before* the moved item is removed (as drag and drop
    /// reports it) into the final index the item should end up at.
    static func finalIndex(proposed: Int, sourceIndex: Int?, sameParent: Bool) -> Int {
        guard sameParent, let sourceIndex, sourceIndex < proposed else { return proposed }
        return proposed - 1
    }
}
