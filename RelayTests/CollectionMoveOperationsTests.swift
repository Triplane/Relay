import Foundation
import Testing
@testable import Relay

/// Moving and copying requests, drafts, folders and collections.
@MainActor
struct CollectionMoveOperationsTests {
    // MARK: - Moving within and across folders

    @Test func moveRequestDownWithinFolder() {
        let fixture = CollectionFixture()
        let original = fixture.items

        // Final index 1: after Second, before Admin.
        fixture.perform { #expect(fixture.appState.moveItem(fixture.firstNestedId, to: .folder(fixture.folderId, index: 1), undoWith: fixture.registrar)) }
        #expect(fixture.children(of: fixture.folderId)?.map(\.id) == [fixture.secondNestedId, fixture.firstNestedId, fixture.innerFolderId])
        fixture.expectConsistent()

        fixture.undoManager.undo()
        #expect(fixture.items == original)

        fixture.undoManager.redo()
        #expect(fixture.children(of: fixture.folderId)?.map(\.id) == [fixture.secondNestedId, fixture.firstNestedId, fixture.innerFolderId])
    }

    @Test func moveRequestUpWithinFolder() {
        let fixture = CollectionFixture()

        fixture.perform { fixture.appState.moveItem(fixture.secondNestedId, to: .folder(fixture.folderId, index: 0), undoWith: fixture.registrar) }
        #expect(fixture.children(of: fixture.folderId)?.map(\.id) == [fixture.secondNestedId, fixture.firstNestedId, fixture.innerFolderId])
    }

    @Test func moveToCurrentPositionIsANoOp() {
        let fixture = CollectionFixture()

        #expect(!fixture.appState.moveItem(fixture.firstNestedId, to: .folder(fixture.folderId, index: 0), undoWith: fixture.registrar))
        // Past the end clamps to the last slot, which is still a move for the first item…
        #expect(fixture.appState.moveItem(fixture.firstNestedId, to: .folder(fixture.folderId, index: 99)))
        // …and a no-op once it's there.
        #expect(!fixture.appState.moveItem(fixture.firstNestedId, to: .folder(fixture.folderId, index: 99)))
        #expect(!fixture.undoManager.canUndo)
    }

    @Test func moveRequestAcrossFoldersAndCollections() {
        let fixture = CollectionFixture()
        let original = fixture.items

        fixture.perform { fixture.appState.moveItem(fixture.topLevelId, to: .folder(fixture.innerFolderId, index: 1), undoWith: fixture.registrar) }
        #expect(fixture.children(of: fixture.innerFolderId)?.map(\.id) == [fixture.deepId, fixture.topLevelId])

        fixture.perform { fixture.appState.moveItem(fixture.deepId, to: .collection(fixture.otherCollectionId, index: 0), undoWith: fixture.registrar) }
        #expect(fixture.otherItems.map(\.id) == [fixture.deepId])
        fixture.expectConsistent()

        fixture.undoManager.undo()
        fixture.undoManager.undo()
        #expect(fixture.items == original)
        #expect(fixture.otherItems.isEmpty)
    }

    @Test func moveFolderAcrossCollectionsKeepsIds() {
        let fixture = CollectionFixture()
        let folder = fixture.items.item(withId: fixture.folderId)

        fixture.perform { fixture.appState.moveItem(fixture.folderId, to: .collection(fixture.otherCollectionId, index: 0), undoWith: fixture.registrar) }
        #expect(fixture.otherItems == [folder])
        #expect(fixture.items.map(\.id) == [fixture.topLevelId])
        fixture.expectConsistent()

        fixture.undoManager.undo()
        #expect(fixture.items.item(withId: fixture.folderId) == folder)
    }

    @Test func folderCannotMoveIntoItselfOrADescendantOrDrafts() {
        let fixture = CollectionFixture()
        let original = fixture.items

        #expect(!fixture.appState.moveItem(fixture.folderId, to: .folder(fixture.folderId, index: 0)))
        #expect(!fixture.appState.moveItem(fixture.folderId, to: .folder(fixture.innerFolderId, index: 0)))
        #expect(!fixture.appState.moveItem(fixture.folderId, to: .drafts(index: 0)))
        #expect(!fixture.appState.moveItem(fixture.topLevelId, to: .folder(UUID(), index: 0)))
        #expect(fixture.items == original)
    }

    // MARK: - Drafts

    @Test func moveDraftIntoFolderAdoptsWorkspaceAndUndoRestoresIt() {
        let fixture = CollectionFixture()
        let draftWorkspaceId = fixture.appState.requests[fixture.draftBId]?.workspaceId

        fixture.perform { fixture.appState.moveItem(fixture.draftBId, to: .folder(fixture.folderId, index: 1), undoWith: fixture.registrar) }
        #expect(fixture.appState.draftIds == [fixture.draftAId])
        #expect(fixture.children(of: fixture.folderId)?.map(\.id)[1] == fixture.draftBId)
        #expect(fixture.appState.requests[fixture.draftBId]?.workspaceId == fixture.workspaceId)
        fixture.expectConsistent()

        fixture.undoManager.undo()
        #expect(fixture.appState.draftIds == [fixture.draftAId, fixture.draftBId])
        #expect(fixture.appState.requests[fixture.draftBId]?.workspaceId == draftWorkspaceId)
        fixture.expectConsistent()
    }

    @Test func moveRequestIntoDraftsAtPosition() {
        let fixture = CollectionFixture()

        fixture.perform { fixture.appState.moveItem(fixture.deepId, to: .drafts(index: 0), undoWith: fixture.registrar) }
        #expect(fixture.appState.draftIds == [fixture.deepId, fixture.draftAId, fixture.draftBId])
        #expect(fixture.appState.requests[fixture.deepId]?.workspaceId == fixture.workspaceId)
        fixture.expectConsistent()

        fixture.undoManager.undo()
        #expect(fixture.children(of: fixture.innerFolderId)?.map(\.id) == [fixture.deepId])
        fixture.expectConsistent()
    }

    @Test func reorderDrafts() {
        let fixture = CollectionFixture()

        fixture.perform { fixture.appState.moveItem(fixture.draftAId, to: .drafts(index: 1), undoWith: fixture.registrar) }
        #expect(fixture.appState.draftIds == [fixture.draftBId, fixture.draftAId])

        fixture.undoManager.undo()
        #expect(fixture.appState.draftIds == [fixture.draftAId, fixture.draftBId])
    }

    @Test func saveDraftToCollectionAppendsAtRoot() {
        let fixture = CollectionFixture()

        fixture.perform {
            fixture.appState.saveDraftToCollection(fixture.draftAId, collectionId: fixture.collectionId, workspaceId: fixture.workspaceId, undoWith: fixture.registrar)
        }
        #expect(fixture.items.last?.id == fixture.draftAId)
        #expect(!fixture.appState.isDraft(fixture.draftAId))

        fixture.undoManager.undo()
        #expect(fixture.appState.draftIds == [fixture.draftAId, fixture.draftBId])

        fixture.undoManager.redo()
        #expect(fixture.items.last?.id == fixture.draftAId)
        fixture.expectConsistent()
    }

    // MARK: - Collections

    @Test func moveCollectionReordersAndUndoes() {
        let fixture = CollectionFixture()

        fixture.perform { #expect(fixture.appState.moveCollection(fixture.otherCollectionId, to: 0, undoWith: fixture.registrar)) }
        #expect(fixture.appState.workspaces[0].collections.map(\.id) == [fixture.otherCollectionId, fixture.collectionId])
        #expect(!fixture.appState.moveCollection(fixture.otherCollectionId, to: -3))

        fixture.undoManager.undo()
        #expect(fixture.appState.workspaces[0].collections.map(\.id) == [fixture.collectionId, fixture.otherCollectionId])

        fixture.undoManager.redo()
        #expect(fixture.appState.workspaces[0].collections.first?.id == fixture.otherCollectionId)
    }

    // MARK: - Copying

    @Test func copyRequestToAnotherCollectionKeepsName() throws {
        let fixture = CollectionFixture()

        var copied: UUID?
        fixture.perform { copied = fixture.appState.copyItem(fixture.firstNestedId, to: .collection(fixture.otherCollectionId, index: 0), undoWith: fixture.registrar) }
        let copyId = try #require(copied)
        #expect(copyId != fixture.firstNestedId)
        #expect(fixture.otherItems.map(\.id) == [copyId])
        #expect(fixture.appState.requests[copyId]?.name == "First")
        #expect(fixture.children(of: fixture.folderId)?.first?.id == fixture.firstNestedId)
        fixture.expectConsistent()
    }

    @Test func copyFolderCreatesFreshIdsAndRedoRestoresTheSameOnes() throws {
        let fixture = CollectionFixture()
        let original = fixture.items
        let requestCount = fixture.appState.requests.count

        var copied: UUID?
        fixture.perform { copied = fixture.appState.copyItem(fixture.folderId, to: .collection(fixture.collectionId, index: 99), undoWith: fixture.registrar) }
        let copyId = try #require(copied)
        let copy = try #require(fixture.items.last)
        #expect(copy.id == copyId)
        #expect(copy.name == "Users (Copy)")
        #expect(copy.children.count == 3)
        #expect(Set([copy].requestIds()).isDisjoint(with: original.requestIds()))
        #expect(fixture.appState.requests.count == requestCount + 3)
        fixture.expectConsistent()

        fixture.undoManager.undo()
        #expect(fixture.items == original)
        #expect(fixture.appState.requests.count == requestCount)
        fixture.expectConsistent()

        fixture.undoManager.redo()
        #expect(fixture.items.last == copy)
        fixture.expectConsistent()
    }

    @Test func copyDraftIntoFolderAndRequestIntoDrafts() throws {
        let fixture = CollectionFixture()

        let draftCopy = try #require(fixture.appState.copyItem(fixture.draftAId, to: .folder(fixture.innerFolderId, index: 0)))
        #expect(fixture.children(of: fixture.innerFolderId)?.map(\.id) == [draftCopy, fixture.deepId])
        #expect(fixture.appState.requests[draftCopy]?.workspaceId == fixture.workspaceId)
        #expect(fixture.appState.draftIds == [fixture.draftAId, fixture.draftBId])

        let requestCopy = try #require(fixture.appState.copyItem(fixture.topLevelId, to: .drafts(index: 1)))
        #expect(fixture.appState.draftIds == [fixture.draftAId, requestCopy, fixture.draftBId])
        #expect(fixture.items.first?.id == fixture.topLevelId)
        fixture.expectConsistent()

        #expect(fixture.appState.copyItem(fixture.folderId, to: .drafts(index: 0)) == nil)
    }
}
