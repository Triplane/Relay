import Foundation
import Testing
@testable import Relay

/// The pure tree helpers on `[CollectionItem]`.
struct CollectionTreeTests {
    private let a = UUID(), b = UUID(), c = UUID(), d = UUID()
    private let folder = UUID(), inner = UUID()

    /// a, folder[b, inner[c]], d
    private var tree: [CollectionItem] {
        [
            .request(id: a),
            .folder(id: folder, name: "Folder", children: [
                .request(id: b),
                .folder(id: inner, name: "Inner", children: [.request(id: c)])
            ]),
            .request(id: d)
        ]
    }

    @Test func positionFindsRootAndNestedItems() {
        #expect(tree.position(of: a)! == (nil, 0))
        #expect(tree.position(of: d)! == (nil, 2))
        #expect(tree.position(of: b)! == (folder, 0))
        #expect(tree.position(of: inner)! == (folder, 1))
        #expect(tree.position(of: c)! == (inner, 0))
        #expect(tree.position(of: UUID()) == nil)
    }

    @Test func itemAndChildrenLookups() {
        #expect(tree.item(withId: inner)?.name == "Inner")
        #expect(tree.children(ofFolder: nil)?.map(\.id) == [a, folder, d])
        #expect(tree.children(ofFolder: inner)?.map(\.id) == [c])
        #expect(tree.children(ofFolder: b) == nil)
        #expect(tree.children(ofFolder: UUID()) == nil)
    }

    @Test func removeItemReportsParentAndIndexAndRebuildsFolders() {
        var items = tree
        let removed = items.removeItem(withId: c)
        #expect(removed?.item == .request(id: c))
        #expect(removed?.parentFolderId == inner)
        #expect(removed?.index == 0)
        #expect(items.children(ofFolder: inner)?.isEmpty == true)
        #expect(items.removeItem(withId: c) == nil)
    }

    @Test func insertClampsAndRejectsMissingFolders() {
        var items = tree
        let appended = UUID(), prepended = UUID()
        let insertedNested = items.insert(.request(id: appended), inFolder: inner, at: 99)
        let insertedAtRoot = items.insert(.request(id: prepended), inFolder: nil, at: -4)
        let insertedIntoMissing = items.insert(.request(id: UUID()), inFolder: UUID(), at: 0)

        #expect(insertedNested)
        #expect(items.children(ofFolder: inner)?.map(\.id) == [c, appended])
        #expect(insertedAtRoot)
        #expect(items.first?.id == prepended)
        #expect(!insertedIntoMissing)
    }

    @Test func renameFolderReturnsOldName() {
        var items = tree
        #expect(items.renameFolder(inner, to: "Admin") == "Inner")
        #expect(items.item(withId: inner)?.name == "Admin")
        #expect(items.renameFolder(a, to: "Nope") == nil)
    }

    @Test func containsCoversSelfAndDescendants() {
        let folderItem = tree.item(withId: folder)!
        #expect(folderItem.contains(itemId: folder))
        #expect(folderItem.contains(itemId: c))
        #expect(!folderItem.contains(itemId: a))
    }

    @Test func copiedWithFreshIdsKeepsShapeAndReplacesEveryId() {
        var map: [UUID: UUID] = [:]
        let copy = tree.item(withId: folder)!.copiedWithFreshIds(requestIdMap: &map)

        #expect(copy.name == "Folder")
        #expect(Set(map.keys) == [b, c])
        let oldIds = Set([folder, inner, b, c])
        let newIds = Set([copy].requestIds() + [copy].folderIds())
        #expect(newIds.count == 4)
        #expect(newIds.isDisjoint(with: oldIds))
        #expect([copy].requestIds() == [map[b], map[c]])
    }

    @Test func requestAndFolderIdsAreDepthFirst() {
        #expect(tree.requestIds() == [a, b, c, d])
        #expect(tree.folderIds() == [folder, inner])
    }

    @Test func finalIndexAccountsForRemovalWithinTheSameParent() {
        // Moving down past yourself in the same list lands one earlier.
        #expect(CollectionTree.finalIndex(proposed: 3, sourceIndex: 0, sameParent: true) == 2)
        // Moving up is unaffected.
        #expect(CollectionTree.finalIndex(proposed: 0, sourceIndex: 2, sameParent: true) == 0)
        // Moving between lists is unaffected.
        #expect(CollectionTree.finalIndex(proposed: 3, sourceIndex: 0, sameParent: false) == 3)
        #expect(CollectionTree.finalIndex(proposed: 3, sourceIndex: nil, sameParent: true) == 3)
    }
}
