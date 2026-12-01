import Foundation
import Testing
@testable import Relay

/// Creating, renaming and deleting folders, and creating requests inside them.
@MainActor
struct CollectionFolderEditingTests {
    @Test func createFolderAtRootAndNestedWithStableRedo() throws {
        let fixture = CollectionFixture()

        var rootFolder: UUID?
        fixture.perform { rootFolder = fixture.appState.createFolder(in: .collection(fixture.collectionId), name: "Root", undoWith: fixture.registrar) }
        let rootId = try #require(rootFolder)
        #expect(fixture.items.last == .folder(id: rootId, name: "Root", children: []))

        var nestedFolder: UUID?
        fixture.perform { nestedFolder = fixture.appState.createFolder(in: .folder(fixture.innerFolderId), name: "Nested", at: 0, undoWith: fixture.registrar) }
        let nestedId = try #require(nestedFolder)
        #expect(fixture.children(of: fixture.innerFolderId)?.map(\.id) == [nestedId, fixture.deepId])

        fixture.undoManager.undo()
        fixture.undoManager.undo()
        #expect(fixture.items.item(withId: rootId) == nil)
        #expect(fixture.items.item(withId: nestedId) == nil)

        fixture.undoManager.redo()
        fixture.undoManager.redo()
        #expect(fixture.items.item(withId: rootId) != nil)
        #expect(fixture.children(of: fixture.innerFolderId)?.first?.id == nestedId)
        fixture.expectConsistent()
    }

    @Test func createFolderInMissingParentFails() {
        let fixture = CollectionFixture()
        #expect(fixture.appState.createFolder(in: .folder(UUID())) == nil)
        #expect(fixture.appState.createFolder(in: .folder(fixture.topLevelId)) == nil)
    }

    @Test func renameFolderUndoAndRedo() {
        let fixture = CollectionFixture()

        fixture.perform { fixture.appState.renameFolder(fixture.innerFolderId, to: "Admins", undoWith: fixture.registrar) }
        #expect(fixture.items.item(withId: fixture.innerFolderId)?.name == "Admins")

        fixture.undoManager.undo()
        #expect(fixture.items.item(withId: fixture.innerFolderId)?.name == "Admin")

        fixture.undoManager.redo()
        #expect(fixture.items.item(withId: fixture.innerFolderId)?.name == "Admins")
    }

    @Test func deleteFolderRemovesItsRequestsAndUndoRestoresThemExactly() {
        let fixture = CollectionFixture()
        let original = fixture.items
        let response = HTTPResponseModel(statusCode: 200, requestId: fixture.deepId)
        fixture.appState.responses[fixture.deepId] = response

        fixture.perform { fixture.appState.deleteFolder(fixture.folderId, undoWith: fixture.registrar) }
        #expect(fixture.items.map(\.id) == [fixture.topLevelId])
        for id in [fixture.firstNestedId, fixture.secondNestedId, fixture.deepId] {
            #expect(fixture.appState.requests[id] == nil)
        }
        #expect(fixture.appState.responses[fixture.deepId] == nil)
        fixture.expectConsistent()

        fixture.undoManager.undo()
        #expect(fixture.items == original)
        #expect(fixture.appState.requests[fixture.deepId]?.name == "Deep")
        #expect(fixture.appState.responses[fixture.deepId] != nil)
        fixture.expectConsistent()

        fixture.undoManager.redo()
        #expect(fixture.items.map(\.id) == [fixture.topLevelId])
        fixture.expectConsistent()
    }

    @Test func deleteNestedFolderUndoRestoresIntoItsParent() {
        let fixture = CollectionFixture()
        let original = fixture.items

        fixture.perform { fixture.appState.deleteFolder(fixture.innerFolderId, undoWith: fixture.registrar) }
        #expect(fixture.children(of: fixture.folderId)?.map(\.id) == [fixture.firstNestedId, fixture.secondNestedId])

        fixture.undoManager.undo()
        #expect(fixture.items == original)
    }

    @Test func createRequestInFolderAppendsWithStableRedo() throws {
        let fixture = CollectionFixture()

        var created: UUID?
        fixture.perform { created = fixture.appState.createRequest(in: .folder(fixture.folderId), undoWith: fixture.registrar) }
        let requestId = try #require(created)
        #expect(fixture.children(of: fixture.folderId)?.last?.id == requestId)
        #expect(fixture.appState.requests[requestId]?.workspaceId == fixture.workspaceId)

        fixture.undoManager.undo()
        #expect(fixture.appState.requests[requestId] == nil)
        fixture.expectConsistent()

        fixture.undoManager.redo()
        #expect(fixture.children(of: fixture.folderId)?.last?.id == requestId)
        fixture.expectConsistent()
    }

    @Test func createCollectionRedoKeepsTheSameCollection() throws {
        let fixture = CollectionFixture()

        var created: UUID?
        fixture.perform { created = fixture.appState.createCollection(in: fixture.workspaceId, name: "New", undoWith: fixture.registrar) }
        let collectionId = try #require(created)

        fixture.undoManager.undo()
        #expect(!fixture.appState.workspaces[0].collections.contains { $0.id == collectionId })

        fixture.undoManager.redo()
        #expect(fixture.appState.workspaces[0].collections.last?.id == collectionId)
        #expect(fixture.appState.workspaces[0].collections.count == 3)
    }
}
