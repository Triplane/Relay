import Foundation
import Testing
@testable import Relay

@MainActor
struct RelayTests {

    @Test func managerCreateUndoRedoPreservesWorkspaceIdentityAndSwitchesNoWindow() {
        let appState = AppState(persistsChanges: false)
        let initialWorkspace = Workspace(name: "Initial")
        let undoManager = UndoManager()
        let registrar = UndoRegistrar()
        undoManager.groupsByEvent = false
        registrar.undoManager = undoManager

        appState.workspaces = [initialWorkspace]
        let window = WindowState(appState: appState, workspaceId: initialWorkspace.id)

        let createdWorkspace = withUndoGrouping(using: undoManager) {
            appState.createWorkspace(
                name: "New Workspace",
                selectingIn: nil,
                undoWith: registrar
            )
        }

        #expect(appState.workspaces.map(\.id) == [initialWorkspace.id, createdWorkspace.id])
        #expect(window.workspaceId == initialWorkspace.id)

        undoManager.undo()

        #expect(appState.workspaces.map(\.id) == [initialWorkspace.id])
        #expect(window.workspaceId == initialWorkspace.id)

        undoManager.redo()

        #expect(appState.workspaces.map(\.id) == [initialWorkspace.id, createdWorkspace.id])
        #expect(appState.workspaces.last?.name == "New Workspace")
        #expect(window.workspaceId == initialWorkspace.id)
    }

    @Test func createRenameUndoRedoChainRestoresSameWorkspaceAndFinalName() {
        let appState = AppState(persistsChanges: false)
        let initialWorkspace = Workspace(name: "Initial")
        let undoManager = UndoManager()
        let registrar = UndoRegistrar()
        undoManager.groupsByEvent = false
        registrar.undoManager = undoManager

        appState.workspaces = [initialWorkspace]
        let window = WindowState(appState: appState, workspaceId: initialWorkspace.id)

        let createdWorkspace = withUndoGrouping(using: undoManager) {
            appState.createWorkspace(
                name: "New Workspace",
                selectingIn: window,
                undoWith: registrar
            )
        }
        #expect(window.workspaceId == createdWorkspace.id)
        withUndoGrouping(using: undoManager) {
            appState.renameWorkspace(createdWorkspace, to: "Renamed Workspace", undoWith: registrar)
        }

        undoManager.undo()
        #expect(appState.workspaces.first { $0.id == createdWorkspace.id }?.name == "New Workspace")

        undoManager.undo()
        #expect(!appState.workspaces.contains { $0.id == createdWorkspace.id })
        #expect(window.workspaceId == initialWorkspace.id)

        undoManager.redo()
        #expect(appState.workspaces.first { $0.id == createdWorkspace.id }?.name == "New Workspace")
        #expect(window.workspaceId == createdWorkspace.id)

        undoManager.redo()
        #expect(appState.workspaces.first { $0.id == createdWorkspace.id }?.name == "Renamed Workspace")
        #expect(appState.workspaces.map(\.id) == [initialWorkspace.id, createdWorkspace.id])
    }

    @Test func deleteMovesEveryWindowShowingItAndUndoRestoresOnlyTheDeletingWindow() {
        let appState = AppState(persistsChanges: false)
        let firstWorkspace = Workspace(name: "First")
        let requestId = UUID()
        let collection = Collection(name: "Collection", items: [.request(id: requestId)])
        let deletedWorkspace = Workspace(name: "Delete Me", collections: [collection])
        let lastWorkspace = Workspace(name: "Last")
        let undoManager = UndoManager()
        let registrar = UndoRegistrar()
        undoManager.groupsByEvent = false
        registrar.undoManager = undoManager

        appState.workspaces = [firstWorkspace, deletedWorkspace, lastWorkspace]
        appState.requests[requestId] = HTTPRequestModel(id: requestId, workspaceId: deletedWorkspace.id)
        let deletingWindow = WindowState(appState: appState, workspaceId: deletedWorkspace.id)
        let otherWindow = WindowState(appState: appState, workspaceId: deletedWorkspace.id)
        let bystander = WindowState(appState: appState, workspaceId: lastWorkspace.id)
        otherWindow.selectRequest(requestId)

        withUndoGrouping(using: undoManager) {
            appState.deleteWorkspace(deletedWorkspace, restoringSelectionIn: deletingWindow, undoWith: registrar)
        }

        #expect(appState.workspaces.map(\.id) == [firstWorkspace.id, lastWorkspace.id])
        #expect(deletingWindow.workspaceId == firstWorkspace.id)
        #expect(otherWindow.workspaceId == firstWorkspace.id)
        #expect(otherWindow.currentRequestId == nil)
        #expect(bystander.workspaceId == lastWorkspace.id)

        undoManager.undo()

        #expect(appState.workspaces.map(\.id) == [firstWorkspace.id, deletedWorkspace.id, lastWorkspace.id])
        #expect(appState.workspaces[1].collections == [collection])
        #expect(deletingWindow.workspaceId == deletedWorkspace.id)
        #expect(otherWindow.workspaceId == firstWorkspace.id)
        #expect(bystander.workspaceId == lastWorkspace.id)

        undoManager.redo()

        #expect(appState.workspaces.map(\.id) == [firstWorkspace.id, lastWorkspace.id])
        #expect(deletingWindow.workspaceId == firstWorkspace.id)
    }

    @Test func finalWorkspaceDeleteDoesNotRegisterUndo() {
        let appState = AppState(persistsChanges: false)
        let onlyWorkspace = Workspace(name: "Only")
        let undoManager = UndoManager()
        let registrar = UndoRegistrar()
        undoManager.groupsByEvent = false
        registrar.undoManager = undoManager

        appState.workspaces = [onlyWorkspace]
        let window = WindowState(appState: appState, workspaceId: onlyWorkspace.id)

        appState.deleteWorkspace(onlyWorkspace, restoringSelectionIn: window, undoWith: registrar)

        #expect(appState.workspaces == [onlyWorkspace])
        #expect(window.workspaceId == onlyWorkspace.id)
        #expect(!undoManager.canUndo)
    }

    @Test func clearHistoryRemovesAllEntriesAndCannotBeUndone() {
        let appState = AppState(persistsChanges: false)
        let workspaceId = UUID()
        let undoManager = UndoManager()
        let registrar = UndoRegistrar()
        undoManager.groupsByEvent = false
        registrar.undoManager = undoManager

        let entries = (0..<3).map { index in
            HistoryEntry(request: HTTPRequestModel(url: "https://example.com/\(index)", workspaceId: workspaceId))
        }
        appState.history = entries

        // An earlier single-entry delete must not resurrect that entry after a clear.
        withUndoGrouping(using: undoManager) {
            appState.deleteHistoryEntry(entries[0].id, undoWith: registrar)
        }
        appState.clearHistory()

        #expect(appState.history.isEmpty)

        undoManager.undo()

        #expect(appState.history.isEmpty)
    }

    @Test func deleteAllDraftsRemovesDraftsAndCannotBeUndone() {
        let appState = AppState(persistsChanges: false)
        let undoManager = UndoManager()
        let registrar = UndoRegistrar()
        undoManager.groupsByEvent = false
        registrar.undoManager = undoManager

        let draftIds = (0..<3).map { _ in appState.createDraft(in: HTTPRequestModel.unassignedWorkspaceId) }
        let collectionRequest = HTTPRequestModel(url: "https://example.com/saved", workspaceId: UUID())
        appState.requests[collectionRequest.id] = collectionRequest

        // An earlier single-draft delete must not resurrect that draft after deleting all.
        withUndoGrouping(using: undoManager) {
            appState.deleteDraft(draftIds[0], undoWith: registrar)
        }
        appState.deleteAllDrafts()

        #expect(appState.draftIds.isEmpty)
        #expect(draftIds.allSatisfy { appState.requests[$0] == nil })
        #expect(appState.requests[collectionRequest.id] != nil)

        undoManager.undo()

        #expect(appState.draftIds.isEmpty)
        #expect(appState.requests[draftIds[0]] == nil)
    }

    private func withUndoGrouping<Result>(using undoManager: UndoManager, _ action: () -> Result) -> Result {
        undoManager.beginUndoGrouping()
        let result = action()
        undoManager.endUndoGrouping()
        return result
    }

}

struct DraftDisplayNameTests {

    @Test func emptyDraftNameAndURLDisplayUntitledDraft() {
        let request = HTTPRequestModel(
            name: "",
            url: "",
            workspaceId: UUID()
        )

        #expect(request.sidebarTitle(isDraft: true) == "Untitled Draft")
        #expect(request.draftToolbarTitle == "Untitled Draft")
    }

    @Test func emptyDraftNameWithURLUsesURLOnlyInSidebar() {
        let request = HTTPRequestModel(
            name: "",
            url: "https://www.example.com/123",
            workspaceId: UUID()
        )

        #expect(request.sidebarTitle(isDraft: true) == "example.com/123")
        #expect(request.draftToolbarTitle == "Untitled Draft")
    }

    @Test func emptyDraftNameWithIncompleteWwwURLKeepsOriginalSidebarURL() {
        let request = HTTPRequestModel(
            name: "",
            url: "http://www.",
            workspaceId: UUID()
        )

        #expect(request.sidebarTitle(isDraft: true) == "http://www.")
        #expect(request.draftToolbarTitle == "Untitled Draft")
    }

    @Test func namedDraftUsesNameForSidebarAndToolbar() {
        let request = HTTPRequestModel(
            name: "API Smoke Test",
            url: "https://example.com",
            workspaceId: UUID()
        )

        #expect(request.sidebarTitle(isDraft: true) == "API Smoke Test")
        #expect(request.draftToolbarTitle == "API Smoke Test")
    }

}

struct RequestDisplayNameTests {

    @Test func emptyRequestNameAndURLDisplayUntitledRequest() {
        let request = HTTPRequestModel(
            name: "",
            url: "",
            workspaceId: UUID()
        )

        #expect(request.sidebarTitle(isDraft: false) == "Untitled Request")
        #expect(request.requestToolbarTitle == "Untitled Request")
    }

    @Test func emptyRequestNameWithURLUsesURLOnlyInSidebar() {
        let request = HTTPRequestModel(
            name: "",
            url: "https://app.example.com/123",
            workspaceId: UUID()
        )

        #expect(request.sidebarTitle(isDraft: false) == "app.example.com/123")
        #expect(request.requestToolbarTitle == "Untitled Request")
    }

    @Test func emptyRequestNameWithBareProtocolKeepsOriginalSidebarURL() {
        let request = HTTPRequestModel(
            name: "",
            url: "http://",
            workspaceId: UUID()
        )

        #expect(request.sidebarTitle(isDraft: false) == "http://")
        #expect(request.requestToolbarTitle == "Untitled Request")
    }

    @Test func emptyRequestNameWithBareWwwKeepsOriginalSidebarURL() {
        let request = HTTPRequestModel(
            name: "",
            url: "http://www",
            workspaceId: UUID()
        )

        #expect(request.sidebarTitle(isDraft: false) == "http://www")
        #expect(request.requestToolbarTitle == "Untitled Request")
    }

    @Test func emptyRequestNameWithPartialWwwKeepsOriginalSidebarURL() {
        let singleWRequest = HTTPRequestModel(
            name: "",
            url: "http://w",
            workspaceId: UUID()
        )
        let doubleWRequest = HTTPRequestModel(
            name: "",
            url: "http://ww",
            workspaceId: UUID()
        )

        #expect(singleWRequest.sidebarTitle(isDraft: false) == "http://w")
        #expect(doubleWRequest.sidebarTitle(isDraft: false) == "http://ww")
    }

    @Test func emptyRequestNameWithWwwURLRemovesWwwSubdomainInSidebar() {
        let request = HTTPRequestModel(
            name: "",
            url: "https://www.example.com",
            workspaceId: UUID()
        )

        #expect(request.sidebarTitle(isDraft: false) == "example.com")
        #expect(request.requestToolbarTitle == "Untitled Request")
    }

    @Test func emptyRequestNameWithSingleCharacterWwwHostRemovesProtocolAndWwwSubdomain() {
        let request = HTTPRequestModel(
            name: "",
            url: "http://www.e",
            workspaceId: UUID()
        )

        #expect(request.sidebarTitle(isDraft: false) == "e")
        #expect(request.requestToolbarTitle == "Untitled Request")
    }

    @Test func sidebarTitleKeepsVariableTokensAsWritten() {
        let request = HTTPRequestModel(
            name: "",
            url: "https://www.example.com/{{var1}}/a%20b?token={{secret}}#frag",
            workspaceId: UUID()
        )

        #expect(request.sidebarTitle(isDraft: false) == "example.com/{{var1}}/a%20b")
    }

    @Test func sidebarTitleDropsCredentialsQueryAndFragment() {
        let request = HTTPRequestModel(
            name: "",
            url: "https://user:{{password}}@{{host}}/items?key=1#top",
            workspaceId: UUID()
        )

        #expect(request.sidebarTitle(isDraft: false) == "{{host}}/items")
    }

    @Test func namedRequestUsesNameForSidebarAndToolbar() {
        let request = HTTPRequestModel(
            name: "Production Health",
            url: "https://example.com",
            workspaceId: UUID()
        )

        #expect(request.sidebarTitle(isDraft: false) == "Production Health")
        #expect(request.requestToolbarTitle == "Production Health")
    }

}

struct NetworkServiceRequestHeaderTests {

    @Test func requestHeadersIncludeAuthHeader() {
        let request = HTTPRequestModel(
            url: "https://example.com",
            auth: .bearer(token: "secret"),
            workspaceId: UUID()
        )

        let headers = NetworkService.shared.requestHeaders(for: request, defaults: .standard)

        #expect(headerValue("Authorization", in: headers) == "Bearer secret")
    }

    @Test func customAuthorizationHeaderOverridesAuthHeader() {
        let request = HTTPRequestModel(
            url: "https://example.com",
            headers: [
                KeyValuePair(key: "Authorization", value: "ApiKey custom")
            ],
            auth: .bearer(token: "secret"),
            workspaceId: UUID()
        )

        let headers = NetworkService.shared.requestHeaders(for: request, defaults: .standard)

        #expect(headerValue("Authorization", in: headers) == "ApiKey custom")
    }

    @Test func requestHeadersIncludeBodyContentTypeHeader() {
        let request = HTTPRequestModel(
            url: "https://example.com",
            body: .json("{}"),
            workspaceId: UUID()
        )

        let headers = NetworkService.shared.requestHeaders(for: request, defaults: .standard)

        #expect(headerValue("Content-Type", in: headers) == "application/json")
    }

    @Test func formBodyPercentEncodesReservedCharacters() {
        let request = HTTPRequestModel(
            url: "https://example.com",
            body: .formURLEncoded([
                KeyValuePair(key: "redirect", value: "a&b=c + d")
            ]),
            workspaceId: UUID()
        )

        let body = NetworkService.shared.requestBody(for: request)

        #expect(body.flatMap { String(data: $0, encoding: .utf8) } == "redirect=a%26b%3Dc+%2B+d")
    }

    @Test func rawRequestPreviewRendersJSONRequest() {
        let request = HTTPRequestModel(
            method: .post,
            url: "https://example.com/hello",
            body: .json(#"{"hello": "world"}"#),
            auth: .basic(username: "", password: ""),
            workspaceId: UUID()
        )

        let preview = NetworkService.shared.rawRequestPreview(
            for: request,
            defaultUserAgent: "Relay"
        )

        #expect(preview == """
        POST /hello HTTP/1.1
        Authorization: Basic Og==
        Content-Length: 18
        Content-Type: application/json
        Host: example.com
        User-Agent: Relay

        {"hello": "world"}
        """)
    }

    @Test func rawRequestPreviewIncludesEncodedQueryFormBodyAndCustomUserAgent() {
        let request = HTTPRequestModel(
            method: .post,
            url: "https://example.com:8443/submit?existing=yes",
            headers: [KeyValuePair(key: "User-Agent", value: "HTTPie")],
            queryParams: [KeyValuePair(key: "hello world", value: "a&b")],
            body: .formURLEncoded([
                KeyValuePair(key: "myparam", value: "123"),
                KeyValuePair(key: "myotherparam", value: "456")
            ]),
            workspaceId: UUID()
        )

        let preview = NetworkService.shared.rawRequestPreview(
            for: request,
            defaultUserAgent: "Relay"
        )

        #expect(preview == """
        POST /submit?existing=yes&hello%20world=a%26b HTTP/1.1
        Content-Length: 28
        Content-Type: application/x-www-form-urlencoded
        Host: example.com:8443
        User-Agent: HTTPie

        myparam=123&myotherparam=456
        """)
    }

    @Test func rawRequestPreviewOmitsDisabledDefaultUserAgent() {
        let request = HTTPRequestModel(
            url: "https://example.com/hello",
            workspaceId: UUID()
        )

        let preview = NetworkService.shared.rawRequestPreview(
            for: request,
            defaultUserAgent: nil
        )

        #expect(!preview.contains("User-Agent:"))
    }

    private func headerValue(_ name: String, in headers: [KeyValuePair]) -> String? {
        headers.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
    }

}
