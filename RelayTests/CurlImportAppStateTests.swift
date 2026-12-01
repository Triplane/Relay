import Foundation
import Testing
@testable import Relay

@MainActor
struct CurlImportAppStateTests {
    @Test func importCreatesDurableDraftInRequestedWorkspace() {
        let appState = AppState(persistsChanges: false)
        let workspace = Workspace(name: "Import Tests")
        appState.workspaces = [workspace]
        let request = HTTPRequestModel(
            method: .post,
            url: "https://example.com/items",
            body: .json("{\"name\":\"Relay\"}"),
            auth: .none,
            workspaceId: workspace.id
        )

        let importedId = appState.importCurlDraft(request)

        #expect(importedId == request.id)
        #expect(appState.draftIds == [request.id])
        #expect(appState.requests[request.id] == request)
        #expect(appState.requests[request.id]?.auth == AuthPolicy.none)
    }

    @Test func importRejectsRequestForUnknownWorkspace() {
        let appState = AppState(persistsChanges: false)
        let workspace = Workspace(name: "Existing")
        appState.workspaces = [workspace]
        let request = HTTPRequestModel(url: "https://example.com", workspaceId: UUID())

        #expect(appState.importCurlDraft(request) == nil)
        #expect(appState.draftIds.isEmpty)
        #expect(appState.requests.isEmpty)
    }

    @Test func importUndoRedoRestoresIdentityAndDraftPosition() {
        let appState = AppState(persistsChanges: false)
        let workspace = Workspace(name: "Import Tests")
        appState.workspaces = [workspace]
        let existingDraftId = appState.createDraft(in: workspace.id)
        let request = HTTPRequestModel(url: "https://example.com/imported", auth: .none, workspaceId: workspace.id)
        let undoManager = UndoManager()
        let registrar = UndoRegistrar()
        undoManager.groupsByEvent = false
        registrar.undoManager = undoManager

        undoManager.beginUndoGrouping()
        let importedId = appState.importCurlDraft(request, undoWith: registrar)
        undoManager.endUndoGrouping()

        #expect(importedId == request.id)
        #expect(appState.draftIds == [existingDraftId, request.id])

        undoManager.undo()
        #expect(appState.draftIds == [existingDraftId])
        #expect(appState.requests[request.id] == nil)

        undoManager.redo()
        #expect(appState.draftIds == [existingDraftId, request.id])
        #expect(appState.requests[request.id] == request)
    }

    @Test func importReplacesCollidingIdentityWithoutOverwritingExistingRequest() {
        let appState = AppState(persistsChanges: false)
        let workspace = Workspace(name: "Import Tests")
        appState.workspaces = [workspace]
        let existingDraftId = appState.createDraft(in: workspace.id)
        var request = HTTPRequestModel(url: "https://example.com/imported", auth: .none, workspaceId: workspace.id)
        request.id = existingDraftId

        let importedId = appState.importCurlDraft(request)

        #expect(importedId != nil)
        #expect(importedId != existingDraftId)
        #expect(appState.draftIds.count == 2)
        #expect(appState.requests[existingDraftId]?.url.isEmpty == true)
        #expect(importedId.flatMap { appState.requests[$0]?.url } == "https://example.com/imported")
    }
}
