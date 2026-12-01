import Foundation
import Testing
@testable import Relay

/// Where sidebar drags may drop and what dropping does. Uses `CollectionFixture`'s tree:
///
///     API: Top, Users/[First, Second, Admin/[Deep]]
///     Other
///     Drafts: Draft A, Draft B
@MainActor
struct SidebarDropResolverTests {
    private let fixture = CollectionFixture()

    private func snapshot(filter: String = "") -> SidebarSnapshot {
        SidebarSnapshotBuilder.build(
            workspace: fixture.appState.workspace(withId: fixture.workspaceId),
            requests: fixture.appState.requests,
            draftIds: fixture.appState.draftIds,
            history: [],
            filter: filter
        )
    }

    private func resolve(
        _ item: SidebarDragItem,
        on parent: SidebarNodeKey?,
        at index: Int = SidebarDropResolver.onItem,
        copy: Bool = false,
        filter: String = ""
    ) -> SidebarDropResolution? {
        SidebarDropResolver.resolve(
            item: item,
            proposedParent: parent,
            proposedIndex: index,
            wantsCopy: copy,
            snapshot: snapshot(filter: filter),
            collections: fixture.appState.workspace(withId: fixture.workspaceId)?.collections ?? [],
            draftIds: fixture.appState.draftIds
        )
    }

    // MARK: - Requests

    @Test func dropOnFolderAppends() {
        let resolution = resolve(.request(fixture.topLevelId), on: .folder(fixture.innerFolderId))
        #expect(resolution == SidebarDropResolution(
            targetKey: .folder(fixture.innerFolderId),
            targetIndex: SidebarDropResolver.onItem,
            operation: .move(fixture.topLevelId, .folder(fixture.innerFolderId, index: 1))
        ))
    }

    @Test func dropBetweenRowsInSameFolderAdjustsForRemoval() {
        // First (index 0) dropped before Admin (outline index 2) ends up at index 1.
        let resolution = resolve(.request(fixture.firstNestedId), on: .folder(fixture.folderId), at: 2)
        #expect(resolution?.operation == .move(fixture.firstNestedId, .folder(fixture.folderId, index: 1)))
        #expect(resolution?.targetIndex == 2)
    }

    @Test func dropAtOwnPositionIsRejected() {
        #expect(resolve(.request(fixture.firstNestedId), on: .folder(fixture.folderId), at: 0) == nil)
        #expect(resolve(.request(fixture.firstNestedId), on: .folder(fixture.folderId), at: 1) == nil)
        #expect(resolve(.request(fixture.firstNestedId), on: .request(fixture.firstNestedId)) == nil)
    }

    @Test func dropOnRequestRowPlacesAfterIt() {
        let resolution = resolve(.request(fixture.deepId), on: .request(fixture.firstNestedId))
        #expect(resolution == SidebarDropResolution(
            targetKey: .folder(fixture.folderId),
            targetIndex: 1,
            operation: .move(fixture.deepId, .folder(fixture.folderId, index: 1))
        ))
    }

    @Test func requestIntoDraftsAtPosition() {
        let resolution = resolve(.request(fixture.topLevelId), on: .section(.drafts), at: 1)
        #expect(resolution?.operation == .move(fixture.topLevelId, .drafts(index: 1)))

        let appended = resolve(.request(fixture.topLevelId), on: .section(.drafts))
        #expect(appended?.operation == .move(fixture.topLevelId, .drafts(index: 2)))
    }

    @Test func dropsLandBeforeTheDraftsAddRow() {
        // Drafts shows Draft A, Draft B, then New Draft: index 3 is past the add row.
        let past = resolve(.request(fixture.topLevelId), on: .section(.drafts), at: 3)
        #expect(past?.targetIndex == 2)
        #expect(past?.operation == .move(fixture.topLevelId, .drafts(index: 2)))

        let onAddRow = resolve(.request(fixture.topLevelId), on: .addRow(.drafts))
        #expect(onAddRow?.targetKey == .section(.drafts))
        #expect(onAddRow?.operation == .move(fixture.topLevelId, .drafts(index: 2)))

        #expect(resolve(.folder(fixture.folderId), on: .addRow(.drafts)) == nil)
        #expect(resolve(.request(fixture.topLevelId), on: .addRow(.workspace)) == nil)
    }

    @Test func draftOnDraftRowReorders() {
        let resolution = resolve(.draft(fixture.draftAId), on: .draft(fixture.draftBId))
        #expect(resolution?.targetKey == .section(.drafts))
        #expect(resolution?.operation == .move(fixture.draftAId, .drafts(index: 1)))
    }

    @Test func draftIntoCollectionBetweenRows() {
        let resolution = resolve(.draft(fixture.draftAId), on: .collection(fixture.collectionId), at: 1)
        #expect(resolution?.operation == .move(fixture.draftAId, .collection(fixture.collectionId, index: 1)))
    }

    @Test func copyDoesNotAdjustForRemovalAndAllowsSamePosition() {
        let resolution = resolve(.request(fixture.firstNestedId), on: .folder(fixture.folderId), at: 1, copy: true)
        #expect(resolution?.operation == .copy(fixture.firstNestedId, .folder(fixture.folderId, index: 1)))
    }

    // MARK: - Folders

    @Test func folderCannotDropIntoItselfDescendantsOrDrafts() {
        #expect(resolve(.folder(fixture.folderId), on: .folder(fixture.folderId)) == nil)
        #expect(resolve(.folder(fixture.folderId), on: .folder(fixture.innerFolderId)) == nil)
        #expect(resolve(.folder(fixture.folderId), on: .request(fixture.deepId)) == nil)
        #expect(resolve(.folder(fixture.folderId), on: .section(.drafts), at: 0) == nil)
        #expect(resolve(.folder(fixture.folderId), on: .draft(fixture.draftAId)) == nil)
    }

    @Test func folderMovesToAnotherCollection() {
        let resolution = resolve(.folder(fixture.innerFolderId), on: .collection(fixture.otherCollectionId))
        #expect(resolution?.operation == .move(fixture.innerFolderId, .collection(fixture.otherCollectionId, index: 0)))
    }

    // MARK: - Collections

    @Test func collectionsReorderBetweenRowsAndIgnoreCopy() {
        let resolution = resolve(.collection(fixture.collectionId), on: .section(.workspace), at: 2, copy: true)
        #expect(resolution == SidebarDropResolution(
            targetKey: .section(.workspace),
            targetIndex: 2,
            operation: .moveCollection(fixture.collectionId, index: 1)
        ))
        #expect(resolve(.collection(fixture.collectionId), on: .section(.workspace), at: 1) == nil)
    }

    @Test func collectionsLandBeforeTheWorkspaceAddRow() {
        // API, Other, then New Collection: index 3 is past the add row.
        let past = resolve(.collection(fixture.collectionId), on: .section(.workspace), at: 3)
        #expect(past?.targetIndex == 2)
        #expect(past?.operation == .moveCollection(fixture.collectionId, index: 1))

        let onAddRow = resolve(.collection(fixture.collectionId), on: .addRow(.workspace))
        #expect(onAddRow?.targetKey == .section(.workspace))
        #expect(onAddRow?.operation == .moveCollection(fixture.collectionId, index: 1))
        #expect(resolve(.collection(fixture.otherCollectionId), on: .addRow(.workspace)) == nil)
    }

    @Test func collectionDroppedOnAnotherCollectionTakesItsPlace() {
        let down = resolve(.collection(fixture.collectionId), on: .collection(fixture.otherCollectionId))
        #expect(down?.operation == .moveCollection(fixture.collectionId, index: 1))

        let up = resolve(.collection(fixture.otherCollectionId), on: .collection(fixture.collectionId))
        #expect(up?.operation == .moveCollection(fixture.otherCollectionId, index: 0))
    }

    @Test func collectionCannotDropIntoAFolderOrDrafts() {
        #expect(resolve(.collection(fixture.otherCollectionId), on: .folder(fixture.folderId)) == nil)
        #expect(resolve(.collection(fixture.otherCollectionId), on: .section(.drafts), at: 0) == nil)
    }

    // MARK: - Rejections

    @Test func historyAndFilteringRejectDrops() {
        #expect(resolve(.request(fixture.topLevelId), on: .section(.history), at: 0) == nil)
        #expect(resolve(.request(fixture.topLevelId), on: .history(UUID())) == nil)
        #expect(resolve(.request(fixture.topLevelId), on: nil, at: 0) == nil)
        #expect(resolve(.request(fixture.topLevelId), on: .folder(fixture.innerFolderId), filter: "e") == nil)
    }

    @Test func indexesMapPastRequestsWithoutModels() {
        // A request in the tree with no model isn't shown, so outline index 1 in Users (before
        // Second) is model index 2 once an orphan sits at index 1.
        let orphan = UUID()
        fixture.appState.workspaces[0].collections[0].items.insert(.request(id: orphan), inFolder: fixture.folderId, at: 1)

        let resolution = resolve(.request(fixture.topLevelId), on: .folder(fixture.folderId), at: 1)
        #expect(resolution?.operation == .move(fixture.topLevelId, .folder(fixture.folderId, index: 2)))
    }
}
