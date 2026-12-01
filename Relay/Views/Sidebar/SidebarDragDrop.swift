import AppKit
import Foundation

/// What a sidebar drag carries: the dragged row's identity, never the row object, since the row
/// may be gone by the time the drop lands.
nonisolated enum SidebarDragItem: Codable, Hashable, Sendable {
    case collection(UUID)
    case folder(UUID)
    case request(UUID)
    case draft(UUID)

    init?(key: SidebarNodeKey) {
        switch key {
        case .collection(let id): self = .collection(id)
        case .folder(let id): self = .folder(id)
        case .request(let id): self = .request(id)
        case .draft(let id): self = .draft(id)
        case .section, .history, .placeholder, .addRow, .showMore: return nil
        }
    }

    var id: UUID {
        switch self {
        case .collection(let id), .folder(let id), .request(let id), .draft(let id): id
        }
    }
}

nonisolated struct SidebarDragPayload: Codable, Sendable {
    let item: SidebarDragItem
    /// Drags only make sense within this app instance, whose state the ids refer to.
    let processId: Int32

    static let pasteboardType = NSPasteboard.PasteboardType("co.triplane.relay.sidebar-item")

    init(item: SidebarDragItem) {
        self.item = item
        self.processId = ProcessInfo.processInfo.processIdentifier
    }

    init?(pasteboard: NSPasteboard) {
        guard let data = pasteboard.data(forType: Self.pasteboardType),
              let payload = try? JSONDecoder().decode(Self.self, from: data),
              payload.processId == ProcessInfo.processInfo.processIdentifier else { return nil }
        self = payload
    }

    var pasteboardItem: NSPasteboardItem {
        let item = NSPasteboardItem()
        if let data = try? JSONEncoder().encode(self) {
            item.setData(data, forType: Self.pasteboardType)
        }
        return item
    }
}

nonisolated enum SidebarDropOperation: Equatable, Sendable {
    case move(UUID, ItemDestination)
    case copy(UUID, ItemDestination)
    case moveCollection(UUID, index: Int)
}

/// Where the outline view should show the drop, and what dropping does.
nonisolated struct SidebarDropResolution: Equatable, Sendable {
    /// The row to drop on or into.
    var targetKey: SidebarNodeKey
    /// The child index in the displayed rows, or `SidebarDropResolver.onItem` to drop on the row.
    var targetIndex: Int
    var operation: SidebarDropOperation
}

/// Decides where a drag may drop, independently of AppKit so the rules can be tested.
///
/// - Collections reorder within the workspace section and always move.
/// - Folders go into collections and folders, but never into themselves or Drafts.
/// - Requests and drafts go into collections, folders and Drafts. Dropping onto a request or
///   draft row places the item just after it.
/// - The workspace and Drafts sections end with an add row: drops land before it, and dropping
///   onto it goes to the end of its section.
/// - History rows and the History section never accept drops, and nothing drops while filtering.
nonisolated enum SidebarDropResolver {
    /// NSOutlineView's index for dropping onto a row rather than between its children.
    static let onItem = -1

    static func resolve(
        item: SidebarDragItem,
        proposedParent: SidebarNodeKey?,
        proposedIndex: Int,
        wantsCopy: Bool,
        snapshot: SidebarSnapshot,
        collections: [Collection],
        draftIds: [UUID]
    ) -> SidebarDropResolution? {
        guard !snapshot.isFiltering, let proposedParent else { return nil }
        let model = Model(collections: collections, draftIds: draftIds)

        if case .collection(let id) = item {
            return resolveCollection(id, proposedParent: proposedParent, proposedIndex: proposedIndex, snapshot: snapshot, model: model)
        }
        return resolveItem(item, proposedParent: proposedParent, proposedIndex: proposedIndex, wantsCopy: wantsCopy, snapshot: snapshot, model: model)
    }

    // MARK: - Collections

    private static func resolveCollection(
        _ id: UUID,
        proposedParent: SidebarNodeKey,
        proposedIndex: Int,
        snapshot: SidebarSnapshot,
        model: Model
    ) -> SidebarDropResolution? {
        let displayed = displayedChildren(of: .section(.workspace), in: snapshot)
        guard let sourceIndex = model.collections.firstIndex(where: { $0.id == id }) else { return nil }

        let outlineIndex: Int
        switch proposedParent {
        case .section(.workspace) where proposedIndex != onItem:
            outlineIndex = min(proposedIndex, displayed.count)
        case .addRow(.workspace) where proposedIndex == onItem:
            outlineIndex = displayed.count
        case .collection(let targetId) where proposedIndex == onItem && targetId != id:
            // Dropping onto another collection takes its place: after it when moving down,
            // before it when moving up.
            guard let targetIndex = displayed.firstIndex(of: .collection(targetId)) else { return nil }
            let targetModelIndex = model.collections.firstIndex { $0.id == targetId } ?? targetIndex
            outlineIndex = sourceIndex < targetModelIndex ? targetIndex + 1 : targetIndex
        default:
            return nil
        }

        let modelIds = model.collections.map(\.id)
        let modelIndex = anchoredModelIndex(outlineIndex, displayed: displayed, modelIds: modelIds)
        let finalIndex = CollectionTree.finalIndex(proposed: modelIndex, sourceIndex: sourceIndex, sameParent: true)
        guard finalIndex != sourceIndex else { return nil }

        return SidebarDropResolution(
            targetKey: .section(.workspace),
            targetIndex: outlineIndex,
            operation: .moveCollection(id, index: finalIndex)
        )
    }

    // MARK: - Requests, drafts and folders

    private static func resolveItem(
        _ item: SidebarDragItem,
        proposedParent: SidebarNodeKey,
        proposedIndex: Int,
        wantsCopy: Bool,
        snapshot: SidebarSnapshot,
        model: Model
    ) -> SidebarDropResolution? {
        // Work out which displayed container the drop goes into, and where among its rows.
        let targetKey: SidebarNodeKey
        var outlineIndex: Int
        switch proposedParent {
        case .collection, .folder, .section(.drafts):
            targetKey = proposedParent
            outlineIndex = proposedIndex
        case .addRow(.drafts):
            targetKey = .section(.drafts)
            outlineIndex = onItem
        case .request, .draft:
            // Onto a request: just after it, in its container.
            guard proposedIndex == onItem,
                  let found = snapshot.find(proposedParent), let parent = found.parent,
                  let index = snapshot.find(parent)?.value.children.firstIndex(where: { $0.key == proposedParent }) else { return nil }
            targetKey = parent
            outlineIndex = index + 1
        default:
            return nil
        }

        guard let container = Container(key: targetKey),
              let modelIds = model.children(of: container) else { return nil }

        if case .folder(let folderId) = item {
            if container == .drafts { return nil }
            if case .folder(let targetFolderId) = container,
               model.item(withId: folderId)?.contains(itemId: targetFolderId) == true { return nil }
        }

        let displayed = displayedChildren(of: targetKey, in: snapshot)
        // A drop past the section's add row lands just before it.
        if outlineIndex != onItem { outlineIndex = min(outlineIndex, displayed.count) }
        let modelIndex: Int
        if outlineIndex == onItem {
            modelIndex = modelIds.count
        } else {
            modelIndex = anchoredModelIndex(outlineIndex, displayed: displayed, modelIds: modelIds)
        }

        if wantsCopy {
            return SidebarDropResolution(
                targetKey: targetKey,
                targetIndex: outlineIndex,
                operation: .copy(item.id, container.destination(index: modelIndex))
            )
        }

        guard let source = model.position(of: item.id) else { return nil }
        let isSameContainer = source.container == container
        let finalIndex = CollectionTree.finalIndex(proposed: modelIndex, sourceIndex: source.index, sameParent: isSameContainer)
        if isSameContainer && finalIndex == source.index { return nil }

        return SidebarDropResolution(
            targetKey: targetKey,
            targetIndex: outlineIndex,
            operation: .move(item.id, container.destination(index: finalIndex))
        )
    }

    /// A container's displayed rows, without the add row that ends the workspace and Drafts
    /// sections: drops land before it.
    private static func displayedChildren(of key: SidebarNodeKey, in snapshot: SidebarSnapshot) -> [SidebarNodeKey] {
        (snapshot.find(key)?.value.children ?? []).map(\.key).filter {
            if case .addRow = $0 { false } else { true }
        }
    }

    /// Converts an index among the displayed rows to one among the model's items. The displayed
    /// rows can skip items (requests whose model is missing), so this inserts before the model
    /// position of the row at the index, or after the last displayed row.
    private static func anchoredModelIndex(_ outlineIndex: Int, displayed: [SidebarNodeKey], modelIds: [UUID]) -> Int {
        if outlineIndex < displayed.count,
           let anchorId = displayed[max(0, outlineIndex)].id,
           let anchorIndex = modelIds.firstIndex(of: anchorId) {
            return anchorIndex
        }
        if let lastId = displayed.last?.id, let lastIndex = modelIds.firstIndex(of: lastId) {
            return lastIndex + 1
        }
        return outlineIndex <= 0 ? 0 : modelIds.count
    }

    // MARK: - Model lookups

    private enum Container: Equatable {
        case collection(UUID)
        case folder(UUID)
        case drafts

        init?(key: SidebarNodeKey) {
            switch key {
            case .collection(let id): self = .collection(id)
            case .folder(let id): self = .folder(id)
            case .section(.drafts): self = .drafts
            default: return nil
            }
        }

        func destination(index: Int) -> ItemDestination {
            switch self {
            case .collection(let id): .collection(id, index: index)
            case .folder(let id): .folder(id, index: index)
            case .drafts: .drafts(index: index)
            }
        }
    }

    private struct Model {
        let collections: [Collection]
        let draftIds: [UUID]

        func children(of container: Container) -> [UUID]? {
            switch container {
            case .drafts:
                return draftIds
            case .collection(let id):
                return collections.first { $0.id == id }?.items.map(\.id)
            case .folder(let id):
                for collection in collections {
                    if let children = collection.items.children(ofFolder: id) { return children.map(\.id) }
                }
                return nil
            }
        }

        func position(of id: UUID) -> (container: Container, index: Int)? {
            if let index = draftIds.firstIndex(of: id) { return (.drafts, index) }
            for collection in collections {
                guard let position = collection.items.position(of: id) else { continue }
                let container: Container = position.parentFolderId.map { .folder($0) } ?? .collection(collection.id)
                return (container, position.index)
            }
            return nil
        }

        func item(withId id: UUID) -> CollectionItem? {
            for collection in collections {
                if let item = collection.items.item(withId: id) { return item }
            }
            return nil
        }
    }
}
