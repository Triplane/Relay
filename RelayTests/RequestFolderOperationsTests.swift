import Foundation
import Testing
@testable import Relay

/// Request operations on requests nested inside collection folders.
@MainActor
struct RequestFolderOperationsTests {
    @Test func deletingNestedRequestRemovesItFromItsFolder() {
        let fixture = CollectionFixture()

        fixture.appState.deleteRequest(fixture.firstNestedId)

        #expect(fixture.appState.requests[fixture.firstNestedId] == nil)
        #expect(!fixture.referencedIds().contains(fixture.firstNestedId))
        #expect(fixture.children(of: fixture.folderId)?.map(\.id).first == fixture.secondNestedId)
    }

    @Test func deletingNestedRequestUndoRestoresSameFolderAndIndex() {
        let fixture = CollectionFixture()
        let original = fixture.items

        fixture.perform { fixture.appState.deleteRequest(fixture.secondNestedId, undoWith: fixture.registrar) }
        #expect(!fixture.referencedIds().contains(fixture.secondNestedId))

        fixture.undoManager.undo()
        #expect(fixture.items == original)
        #expect(fixture.appState.requests[fixture.secondNestedId] != nil)

        fixture.undoManager.redo()
        #expect(!fixture.referencedIds().contains(fixture.secondNestedId))
    }

    @Test func deletingDeeplyNestedRequestUndoRestoresIntoInnerFolder() {
        let fixture = CollectionFixture()
        let original = fixture.items

        fixture.perform { fixture.appState.deleteRequest(fixture.deepId, undoWith: fixture.registrar) }
        #expect(fixture.children(of: fixture.innerFolderId)?.isEmpty == true)

        fixture.undoManager.undo()
        #expect(fixture.items == original)
    }

    @Test func convertingNestedRequestToDraftUndoRestoresSameFolderAndIndex() {
        let fixture = CollectionFixture()
        let original = fixture.items

        fixture.perform { fixture.appState.convertRequestToDraft(fixture.firstNestedId, undoWith: fixture.registrar) }
        #expect(fixture.appState.draftIds == [fixture.draftAId, fixture.draftBId, fixture.firstNestedId])
        #expect(!fixture.referencedIds().contains(fixture.firstNestedId))

        fixture.undoManager.undo()
        #expect(fixture.appState.draftIds == [fixture.draftAId, fixture.draftBId])
        #expect(fixture.items == original)
        #expect(fixture.appState.requests[fixture.firstNestedId] != nil)
    }

    @Test func topLevelDeleteUndoStillRestoresPosition() {
        let fixture = CollectionFixture()
        let original = fixture.items

        fixture.perform { fixture.appState.deleteRequest(fixture.topLevelId, undoWith: fixture.registrar) }
        fixture.undoManager.undo()

        #expect(fixture.items == original)
    }

    @Test func duplicatingNestedRequestInsertsCopyAfterOriginal() throws {
        let fixture = CollectionFixture()

        var copyId: UUID?
        fixture.perform { copyId = fixture.appState.duplicateRequest(fixture.firstNestedId, undoWith: fixture.registrar) }

        let copy = try #require(copyId)
        #expect(fixture.children(of: fixture.folderId)?.map(\.id) == [fixture.firstNestedId, copy, fixture.secondNestedId, fixture.innerFolderId])
        #expect(fixture.appState.requests[copy]?.name == "First (Copy)")
        fixture.expectConsistent()

        fixture.undoManager.undo()
        #expect(fixture.appState.requests[copy] == nil)
        fixture.expectConsistent()

        fixture.undoManager.redo()
        #expect(fixture.children(of: fixture.folderId)?.map(\.id).dropFirst().first == copy)
        fixture.expectConsistent()
    }
}
