import Foundation

/// One entry in a "Move To" menu: a collection or folder (indented by depth), or Drafts.
nonisolated struct SidebarMoveDestination: Equatable, Sendable {
    enum Kind: Equatable, Sendable { case collection, folder, drafts }

    var title: String
    var kind: Kind
    var depth: Int
    /// Appends to the end of the container.
    var destination: ItemDestination
    /// False for where the item already is, and for a folder's own subtree.
    var isEnabled: Bool
}

nonisolated enum SidebarMoveDestinations {
    /// Every container in the workspace a request, draft or folder could move to, in tree order.
    /// Requests can also move to Drafts; drafts and folders can't.
    static func entries(for item: SidebarDragItem, collections: [Collection], draftCount: Int) -> [SidebarMoveDestination] {
        let movedFolder: CollectionItem? = {
            guard case .folder(let id) = item else { return nil }
            for collection in collections {
                if let folder = collection.items.item(withId: id) { return folder }
            }
            return nil
        }()

        var entries: [SidebarMoveDestination] = []
        for collection in collections {
            let isCurrentParent = collection.items.contains { $0.id == item.id }
            entries.append(SidebarMoveDestination(
                title: collection.name,
                kind: .collection,
                depth: 0,
                destination: .collection(collection.id, index: .max),
                isEnabled: !isCurrentParent
            ))
            appendFolders(in: collection.items, depth: 1, item: item, movedFolder: movedFolder, to: &entries)
        }

        if case .request = item {
            entries.append(SidebarMoveDestination(
                title: "Drafts",
                kind: .drafts,
                depth: 0,
                destination: .drafts(index: draftCount),
                isEnabled: true
            ))
        }
        return entries
    }

    private static func appendFolders(
        in items: [CollectionItem],
        depth: Int,
        item: SidebarDragItem,
        movedFolder: CollectionItem?,
        to entries: inout [SidebarMoveDestination]
    ) {
        for case .folder(let folder) in items {
            let isInsideMovedFolder = movedFolder?.contains(itemId: folder.id) == true
            let isCurrentParent = folder.children.contains { $0.id == item.id }
            entries.append(SidebarMoveDestination(
                title: folder.name,
                kind: .folder,
                depth: depth,
                destination: .folder(folder.id, index: .max),
                isEnabled: !isInsideMovedFolder && !isCurrentParent
            ))
            appendFolders(in: folder.children, depth: depth + 1, item: item, movedFolder: movedFolder, to: &entries)
        }
    }
}
