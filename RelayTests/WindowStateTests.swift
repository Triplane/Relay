import Foundation
import Testing
@testable import Relay

@MainActor
struct WindowStateTests {
    @Test func requestEditorBottomPanelStateIsWindowLocal() {
        let appState = AppState(persistsChanges: false)
        let firstWindow = WindowState(appState: appState)
        let secondWindow = WindowState(appState: appState)

        #expect(!firstWindow.isRequestEditorBottomPanelExpanded)
        #expect(firstWindow.requestEditorBottomPanelHeight == nil)

        firstWindow.isRequestEditorBottomPanelExpanded = true
        firstWindow.requestEditorBottomPanelHeight = 240

        #expect(firstWindow.isRequestEditorBottomPanelExpanded)
        #expect(firstWindow.requestEditorBottomPanelHeight == 240)
        #expect(!secondWindow.isRequestEditorBottomPanelExpanded)
        #expect(secondWindow.requestEditorBottomPanelHeight == nil)
    }

    @Test func theBottomPanelIsHalfTheEditorUntilResized() {
        func height(_ height: CGFloat?, dragged: CGFloat = 0, in container: CGFloat) -> CGFloat {
            BottomPanelLayout.panelHeight(height, resizeTranslation: dragged, containerHeight: container, statusBarHeight: 40)
        }

        // With its 40-point bar, half of the container.
        #expect(height(nil, in: 800) == 360)
        #expect(height(nil, in: 1000) == 460)
        // Dragging starts from there, and a chosen height no longer follows the container.
        #expect(height(nil, dragged: -100, in: 800) == 460)
        #expect(height(240, in: 1000) == 240)
        // The editor above keeps its minimum, and the panel its own.
        #expect(height(nil, in: 300) == 100)
        #expect(height(nil, dragged: 1000, in: 800) == BottomPanelLayout.minimumPanelHeight)
        #expect(height(5000, in: 800) == 600)
    }

    @Test func sidebarModeStartsOnRequestsAndIsWindowLocal() {
        let appState = AppState(persistsChanges: false)
        let firstWindow = WindowState(appState: appState)
        let secondWindow = WindowState(appState: appState)

        #expect(firstWindow.sidebarMode == .requests)

        firstWindow.sidebarMode = .agent

        #expect(firstWindow.sidebarMode == .agent)
        #expect(secondWindow.sidebarMode == .requests)
    }

    // MARK: - Request toolbar layout

    @Test func requestToolbarCondensesBelowRegularMinimumWidth() {
        let window = WindowState(appState: AppState(persistsChanges: false))
        let regular = RequestToolbarLayout.regularMinimumWidth

        // Waits for both columns before changing layout.
        window.updateRequestToolbarLayout(editorWidth: 300)
        #expect(window.requestToolbarLayout == .regular)

        window.updateRequestToolbarLayout(inspectorWidth: regular - 300)
        #expect(window.requestToolbarLayout == .regular)

        window.updateRequestToolbarLayout(inspectorWidth: regular - 301)
        #expect(window.requestToolbarLayout == .condensed)

        window.updateRequestToolbarLayout(editorWidth: 600, inspectorWidth: 600)
        #expect(window.requestToolbarLayout == .regular)
    }

    // MARK: - Request menu context

    /// Builds an app state with one workspace and one collection.
    private func makeAppState() -> (AppState, Workspace) {
        let (appState, workspace) = TestAppState.make(workspaceName: "Menu Tests")
        appState.createCollection(in: workspace.id, name: "Collection")
        return (appState, appState.workspaces[0])
    }

    @Test func draftCanBeSavedToCollectionButNotConverted() {
        let (appState, workspace) = makeAppState()
        let window = WindowState(appState: appState, workspaceId: workspace.id)
        let draftId = appState.createDraft(in: workspace.id)
        window.selectRequest(draftId)

        #expect(window.canSaveCurrentRequestToCollection)
        #expect(window.collectionsForSavingCurrentRequest.map(\.id) == workspace.collections.map(\.id))
        #expect(!window.canConvertCurrentRequestToDraft)

        window.saveCurrentRequestToCollection(workspace.collections[0].id, workspaceId: workspace.id)

        #expect(!appState.isDraft(draftId))
        #expect(appState.collectionForRequest(draftId)?.id == workspace.collections[0].id)
    }

    @Test func collectionRequestCanBeConvertedButNotSaved() {
        let (appState, workspace) = makeAppState()
        let window = WindowState(appState: appState, workspaceId: workspace.id)
        let draftId = appState.createDraft(in: workspace.id)
        appState.saveDraftToCollection(draftId, collectionId: workspace.collections[0].id, workspaceId: workspace.id)
        window.selectRequest(draftId)

        #expect(!window.canSaveCurrentRequestToCollection)
        #expect(window.collectionsForSavingCurrentRequest.isEmpty)
        #expect(window.canConvertCurrentRequestToDraft)

        window.convertCurrentRequestToDraft()

        #expect(appState.isDraft(draftId))
        #expect(appState.collectionForRequest(draftId) == nil)
    }

    @Test func historyEntryConvertsToDraftAndCannotBeSavedDirectly() {
        let (appState, workspace) = makeAppState()
        let window = WindowState(appState: appState)
        let entry = HistoryEntry(request: HTTPRequestModel(url: "https://example.com", workspaceId: workspace.id))
        window.selectHistoryEntry(entry)

        #expect(!window.canSaveCurrentRequestToCollection)
        #expect(window.canConvertCurrentRequestToDraft)

        window.convertCurrentRequestToDraft()

        #expect(!window.isViewingHistory)
        #expect(window.canSaveCurrentRequestToCollection)
        #expect(window.currentRequestId.map { appState.isDraft($0) } == true)
    }

    @Test func historyEntryResolvesWithItsCollectionVariables() throws {
        let (appState, workspace) = makeAppState()
        let collectionId = workspace.collections[0].id
        appState.setVariables(at: .collection(collectionId), to: [KeyValuePair(key: "baseUrl", value: "https://api.example.com")])
        let requestId = appState.createDraft(in: workspace.id)
        appState.saveDraftToCollection(requestId, collectionId: collectionId, workspaceId: workspace.id)
        var request = try #require(appState.requests[requestId])
        request.url = "{{baseUrl}}/graphql"
        appState.updateRequest(request)

        let entry = HistoryEntry(request: request)
        appState.history = [entry]
        let window = WindowState(appState: appState, workspaceId: workspace.id)
        window.selectHistoryEntry(entry)

        // The entry is shown under its own id, but resolves as the request it recorded.
        let shown = try #require(window.currentRequest)
        #expect(shown.id == entry.id)
        let resolvable = window.resolvable(shown)
        #expect(resolvable.id == requestId)
        #expect(appState.exportRequest(for: resolvable)?.url == "https://api.example.com/graphql")
    }

    @Test func phantomAndEmptySelectionDisableBothCommands() {
        let (appState, _) = makeAppState()
        let window = WindowState(appState: appState)

        #expect(!window.canSaveCurrentRequestToCollection)
        #expect(!window.canConvertCurrentRequestToDraft)

        window.showPhantom()

        #expect(!window.canSaveCurrentRequestToCollection)
        #expect(!window.canConvertCurrentRequestToDraft)
    }

    // MARK: - Viewed history and placeholders stay in the window

    private func entry(_ url: String, workspaceId: UUID, status: Int) -> HistoryEntry {
        let request = HTTPRequestModel(url: url, workspaceId: workspaceId)
        return HistoryEntry(request: request, response: HTTPResponseModel(statusCode: status, requestId: request.id))
    }

    @Test func viewingHistoryLeavesNothingInTheSharedModel() throws {
        let (appState, workspace) = makeAppState()
        let draftId = appState.createDraft(in: workspace.id)
        let first = entry("https://example.com/a", workspaceId: workspace.id, status: 201)
        let second = entry("https://example.com/b", workspaceId: workspace.id, status: 202)
        appState.history = [second, first]
        let requestsBefore = appState.requests
        let window = WindowState(appState: appState, workspaceId: workspace.id)

        window.selectHistoryEntry(first)
        #expect(window.currentRequest?.url == "https://example.com/a")
        #expect(window.currentResponse?.statusCode == 201)
        window.selectHistoryEntry(second)
        #expect(window.currentResponse?.statusCode == 202)
        #expect(appState.requests == requestsBefore)
        #expect(appState.responses[first.id] == nil && appState.responses[second.id] == nil)

        window.selectRequest(draftId)
        #expect(!window.isViewingHistory)
        #expect(window.viewedRequest == nil && window.viewedResponse == nil)
        #expect(appState.requests == requestsBefore)
    }

    @Test func clearingTheSelectionDirectlyDropsTheViewedEntry() {
        let (appState, workspace) = makeAppState()
        let window = WindowState(appState: appState, workspaceId: workspace.id)
        window.selectHistoryEntry(entry("https://example.com/a", workspaceId: workspace.id, status: 200))

        // As the sidebar does when the selected row goes away.
        window.currentRequestId = nil

        #expect(window.viewedRequest == nil)
        #expect(!window.isViewingHistory)
    }

    @Test func historyConvertsToADraftWithItsResponse() throws {
        let (appState, workspace) = makeAppState()
        let viewed = entry("https://example.com/a", workspaceId: workspace.id, status: 201)
        appState.history = [viewed]
        let window = WindowState(appState: appState, workspaceId: workspace.id)
        window.selectHistoryEntry(viewed)

        let draftId = try #require(window.convertHistoryToDraft())

        #expect(appState.isDraft(draftId))
        #expect(appState.requests[draftId]?.url == "https://example.com/a")
        #expect(appState.responses[draftId]?.statusCode == 201)
        #expect(appState.requests[viewed.id] == nil)
        #expect(window.currentResponse?.statusCode == 201)
    }

    @Test func thePlaceholderIsHeldByTheWindowUntilEdited() throws {
        let (appState, workspace) = makeAppState()
        let window = WindowState(appState: appState, workspaceId: workspace.id)
        window.showPhantom()
        let phantomId = try #require(window.currentRequestId)

        #expect(appState.requests[phantomId] == nil)
        #expect(window.currentRequest?.id == phantomId)
        window.clearSelectionIfMissing()
        #expect(window.currentRequestId == phantomId)

        window.convertPhantomToDraft()
        #expect(appState.isDraft(phantomId))
        #expect(appState.requests[phantomId] != nil)
        #expect(window.currentRequestId == phantomId)
        #expect(!window.isViewingPhantom)
    }

    @Test func mcpCantReachAViewedHistoryEntry() async throws {
        let fixture = await MCPFixture()
        let viewed = entry("https://api.example.com/old", workspaceId: fixture.workspace.id, status: 200)
        fixture.appState.history = [viewed]
        let window = WindowState(appState: fixture.appState, workspaceId: fixture.workspace.id)
        window.selectHistoryEntry(viewed)

        let result = await fixture.call("get_request", ["requestId": .string(viewed.id.uuidString)])
        #expect(result.isError)
    }
}
