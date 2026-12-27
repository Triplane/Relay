import Foundation
import Observation
import SwiftUI

@Observable
final class WindowState: WorkspaceSelecting {
    /// The workspace this window shows. Every main window has its own; switching it here leaves
    /// other windows alone. Nil only until the first load settles it.
    private(set) var workspaceId: UUID?

    /// Whether this is the key window, kept up to date by `ContentView`. The key window's workspace
    /// is the app's last-active one (`AppState.lastActiveWorkspaceId`).
    @ObservationIgnored var isKeyWindow = false {
        didSet {
            if isKeyWindow, !oldValue { appState.noteActiveWorkspace(workspaceId) }
        }
    }

    var currentRequestId: UUID? {
        didSet {
            // What this window showed in place of a stored request goes once anything else is
            // selected, however the selection changed.
            guard currentRequestId != oldValue, let viewed = viewedRequest, viewed.id != currentRequestId else { return }
            viewedRequest = nil
            viewedResponse = nil
            if phantomRequestId == viewed.id { phantomRequestId = nil }
            if viewingHistoryEntryId == viewed.id { viewingHistoryEntryId = nil }
        }
    }
    /// The Agent chat this window shows. The chat itself is `AgentController`'s.
    var agentChatId = UUID()

    /// What the sidebar shows. Not persisted: a new window starts on its requests.
    var sidebarMode: SidebarMode = .requests

    // MARK: Sidebar expansion (in memory only, not persisted)

    /// Which sidebar sections are expanded, by `SidebarSection` raw value.
    var expandedSidebarSections: Set<String> = [
        SidebarSection.workspace.rawValue, SidebarSection.drafts.rawValue, SidebarSection.history.rawValue,
    ]
    /// Which collections and folders are expanded in the sidebar.
    var expandedSidebarNodes: Set<UUID> = []
    /// The sidebar lists every history entry rather than the first
    /// `SidebarSnapshotBuilder.historyLimit`, once its "Show More" row is clicked.
    var showsAllSidebarHistory = false

    /// Window-local presentation state for the collapsible area below the
    /// request editor. The height is nil, for half the editor, until the user
    /// resizes the panel, and is retained while the panel is collapsed.
    var isRequestEditorBottomPanelExpanded = false
    var requestEditorBottomPanelHeight: CGFloat?
    /// The GraphQL variables panel's share of the body editor's height, kept as the window
    /// resizes and across requests.
    var graphQLVariablesFraction: CGFloat = 0.4

    /// The request editor's tab, here so View → Jump to (⌘1–⌘6) can switch it.
    var selectedRequestTab: RequestTab = .params
    /// The response inspector's tab. Events and Tests fall back to Body for a response without them.
    var selectedResponseTab: ResponseTab = .body

    /// Controls the cURL import sheet for this window. Keeping this state here
    /// ensures menu commands are routed to the focused window only.
    var isShowingCurlImport = false

    /// The OpenAPI or Postman import sheet for this window, when it is open.
    var apiImport: APIImportRequest?

    /// The collection or folder export sheet for this window, when it is open.
    var collectionExport: CollectionExportRequest?

    /// The summary of a spec update that kept requests, when it is open. See
    /// `WindowState+SpecUpdates`.
    var specUpdateSummary: SpecUpdate?

    /// Why a spec or collection file dropped on the window couldn't be imported, shown as an alert.
    var droppedFileImportError: String?

    /// Why a workspace folder couldn't be opened, moved or located, shown as an alert.
    var workspaceFolderAlert: WorkspaceFolderAlert?

    /// Controls the onboarding sheet for this window: on the first window of a launch until
    /// onboarding is completed, or from Help → Show Onboarding.
    var isShowingOnboarding = false

    /// When non-nil, the current request was loaded from this history entry.
    /// The editor is read-only; the user must explicitly convert to a draft.
    var viewingHistoryEntryId: UUID?
    /// A script line the Scripts tab should show, set from a Console entry.
    var scriptReveal: ScriptRevealTarget?

    /// When non-nil, the current request is a phantom (empty placeholder).
    /// Editing will promote it to a real draft in-place.
    private(set) var phantomRequestId: UUID?

    /// The history entry (under its own id) or placeholder request this window shows, and the
    /// entry's response. They're kept here rather than in `AppState.requests`, which holds only
    /// the requests in collections and drafts, each referenced once: neither is one, so MCP, the
    /// Agent and connection reconciliation never see them, and nothing stays behind in memory
    /// once the window shows something else.
    private(set) var viewedRequest: HTTPRequestModel?
    private(set) var viewedResponse: HTTPResponseModel?

    /// How far the request toolbar condenses to fit the window. Only this is observed, not the
    /// column widths it comes from, so resizing re-renders the toolbar only when it changes.
    private(set) var requestToolbarLayout: RequestToolbarLayout = .regular
    @ObservationIgnored private var requestEditorWidth: CGFloat = 0
    @ObservationIgnored private var responseInspectorWidth: CGFloat = 0

    let undoRegistrar = UndoRegistrar()

    let appState: AppState

    init(appState: AppState, workspaceId: UUID? = nil) {
        self.appState = appState
        self.workspaceId = workspaceId
        appState.windows.register(self)
        validateWorkspaceSelection()
    }

    /// The workspace a new window starts on: the one it showed before relaunch, else the one of the
    /// window it was opened from, else the last-active one, else the first; each only if it still
    /// exists. Before the load there's nothing to check against, so the candidate is kept for
    /// `validateWorkspaceSelection()` to check once the load finishes.
    nonisolated static func initialWorkspaceId(restored: UUID?, inherited: UUID?, lastActive: UUID?, existing: [UUID]) -> UUID? {
        let candidates = [restored, inherited, lastActive].compactMap { $0 }
        guard !existing.isEmpty else { return candidates.first }
        return candidates.first(where: existing.contains) ?? existing.first
    }

    /// Records a column's width and condenses or expands the request toolbar to fit.
    /// The toolbar spans the editor and inspector columns, so their combined width is its room.
    func updateRequestToolbarLayout(editorWidth: CGFloat? = nil, inspectorWidth: CGFloat? = nil) {
        if let editorWidth { requestEditorWidth = editorWidth }
        if let inspectorWidth { responseInspectorWidth = inspectorWidth }
        guard requestEditorWidth > 0, responseInspectorWidth > 0 else { return }
        let layout = RequestToolbarLayout(availableWidth: requestEditorWidth + responseInspectorWidth)
        if layout != requestToolbarLayout {
            requestToolbarLayout = layout
        }
    }

    // MARK: - Workspace

    var workspace: Workspace? {
        appState.workspace(withId: workspaceId)
    }

    /// Shows another workspace in this window. A request from another workspace is deselected; an
    /// unassigned draft stays, since it follows the window. So does the empty placeholder request,
    /// which is unassigned, so a switch doesn't touch `AppState.requests` (and re-render every
    /// window that shows a request).
    func selectWorkspace(_ workspaceId: UUID) {
        guard workspaceId != self.workspaceId, appState.hasWorkspace(workspaceId) else { return }
        if let requestId = currentRequestId, let request = request(withId: requestId),
           request.workspaceId != workspaceId, appState.hasWorkspace(request.workspaceId) {
            viewingHistoryEntryId = nil
            currentRequestId = nil
        }
        self.workspaceId = workspaceId
        if isKeyWindow { appState.noteActiveWorkspace(workspaceId) }
    }

    func workspaceWasRemoved(_ workspaceId: UUID) {
        // The removed workspace's requests stay in memory for undo; don't keep showing one.
        if let requestId = currentRequestId,
           request(withId: requestId)?.workspaceId == workspaceId,
           !appState.isDraft(requestId) {
            viewingHistoryEntryId = nil
            currentRequestId = nil
        }
        guard self.workspaceId == workspaceId, let fallback = appState.workspaces.first?.id else { return }
        selectWorkspace(fallback)
    }

    /// The workspaces an edit to the request on screen touches, for tagging its undo step.
    var currentRequestUndoScope: Set<UUID> {
        currentRequestId.map { appState.undoScope(ofRequest: $0) } ?? []
    }

    func workspaceDidReload(_ workspaceId: UUID) {
        if viewingHistoryEntryId == nil, let requestId = currentRequestId, request(withId: requestId) == nil {
            currentRequestId = nil
        }
        if let workspace = appState.workspace(withId: workspaceId) {
            // Folders and collections that went away; the rest stay expanded.
            let live = Set(workspace.collections.flatMap { [$0.id] + Array($0.items.allItemIds()) })
            let others = Set(appState.workspaces.filter { $0.id != workspaceId }.flatMap { workspace in
                workspace.collections.flatMap { [$0.id] + Array($0.items.allItemIds()) }
            })
            expandedSidebarNodes = expandedSidebarNodes.filter { live.contains($0) || others.contains($0) }
        }
    }

    func validateWorkspaceSelection() {
        guard !appState.workspaces.isEmpty else { return }
        if let workspaceId, appState.hasWorkspace(workspaceId) { return }
        if let fallback = appState.activeWorkspaceId { selectWorkspace(fallback) }
    }

    /// Creates a workspace and shows it in this window, as one undo step in this window.
    @discardableResult
    func createWorkspace(name: String) -> Workspace {
        appState.createWorkspace(name: name, selectingIn: self, undoWith: undoRegistrar)
    }

    /// Creates a workspace in a folder of the user's and shows it in this window, as one undo step
    /// in this window.
    @discardableResult
    func createWorkspace(name: String, inFolder url: URL) async throws -> Workspace {
        try await appState.createWorkspace(name: name, inFolder: url, selectingIn: self, undoWith: undoRegistrar)
    }

    /// Creates a draft of `kind` in this window's workspace and selects it.
    @discardableResult
    func createDraft(kind: HTTPRequestModel.Kind = .http) -> UUID {
        let draftId = appState.createDraft(in: workspaceId ?? HTTPRequestModel.unassignedWorkspaceId, kind: kind, undoWith: undoRegistrar)
        if kind == .webSocket { selectedRequestTab = .body }
        selectRequest(draftId)
        return draftId
    }

    /// A request as this window shows it: an unassigned draft (whose workspace doesn't exist)
    /// takes the window's workspace, so it resolves this window's variables, environment, auth and
    /// cookies. It's only stored that way once edited or sent (`assignWorkspaceIfNeeded`).
    func contextualized(_ request: HTTPRequestModel) -> HTTPRequestModel {
        appState.request(request, resolvedIn: workspaceId)
    }

    /// A request as this window resolves it for its preview and variable tooltips: `contextualized`,
    /// and for the history entry being viewed, back under the id it was recorded with. The entry is
    /// shown under its own id (`selectHistoryEntry`), which no collection holds, so it would
    /// otherwise lose its collection and folder variables and auth, as a resend doesn't.
    func resolvable(_ request: HTTPRequestModel) -> HTTPRequestModel {
        var request = contextualized(request)
        if let entryId = viewingHistoryEntryId, request.id == entryId,
           let entry = appState.history.first(where: { $0.id == entryId }) {
            request.id = entry.request.id
        }
        return request
    }

    /// Ties an unassigned draft to this window's workspace, before it's sent or its schema is
    /// fetched. Not an undo step, like promoting the placeholder request.
    func assignWorkspaceIfNeeded(_ requestId: UUID) {
        guard let request = appState.requests[requestId] else { return }
        let assigned = contextualized(request)
        guard assigned.workspaceId != request.workspaceId else { return }
        appState.requests[requestId] = assigned
        appState.scheduleSave()
    }

    func isSidebarNodeExpanded(_ id: UUID) -> Bool {
        expandedSidebarNodes.contains(id)
    }

    func setSidebarNodeExpanded(_ id: UUID, expanded: Bool) {
        if expanded {
            expandedSidebarNodes.insert(id)
        } else {
            expandedSidebarNodes.remove(id)
        }
    }

    // MARK: - Computed helpers

    /// Whether the currently selected request is a draft.
    var isEditingDraft: Bool {
        guard let id = currentRequestId else { return false }
        return appState.isDraft(id)
    }

    /// Whether the currently selected request is a history entry (read-only).
    var isViewingHistory: Bool {
        viewingHistoryEntryId != nil
    }

    /// Whether the currently selected request is a phantom (empty placeholder).
    var isViewingPhantom: Bool {
        phantomRequestId != nil
    }

    /// The request on screen: a stored one, or the history entry or placeholder this window holds.
    var currentRequest: HTTPRequestModel? {
        currentRequestId.flatMap(request(withId:))
    }

    /// A request by id as this window sees it: the history entry or placeholder it holds, or else
    /// the stored request.
    func request(withId id: UUID) -> HTTPRequestModel? {
        if let viewedRequest, viewedRequest.id == id { return viewedRequest }
        return appState.requests[id]
    }

    /// The current request's response, or while it streams or is connected, the messages so far.
    var currentResponse: HTTPResponseModel? {
        guard let id = currentRequestId else { return nil }
        if let connection = appState.connections[id], connection.state != .connecting {
            return connection.provisionalResponse(requestId: id)
        }
        if let live = appState.liveStreams[id] {
            return live.provisionalResponse(requestId: id)
        }
        if let viewedRequest, viewedRequest.id == id { return viewedResponse }
        return appState.responses[id]
    }

    var isCurrentRequestLoading: Bool {
        guard let id = currentRequestId else { return false }
        return appState.loadingRequests.contains(id)
    }

    /// The current request's connection, while it's opening or open.
    var currentConnection: ConnectionSession? {
        guard !isViewingHistory else { return nil }
        return currentRequestId.flatMap { appState.connections[$0] }
    }

    /// Whether the current request is a WebSocket (or another connection type).
    var isCurrentRequestConnection: Bool {
        currentRequest?.isConnection == true
    }

    /// The current request's response stream, while it's open.
    var currentLiveStream: LiveStream? {
        currentRequestId.flatMap { appState.liveStreams[$0] }
    }

    /// Whether the current request is a draft that can be filed into a collection.
    /// Phantoms and history entries are not persisted drafts, so they are excluded.
    var canSaveCurrentRequestToCollection: Bool {
        guard let id = currentRequestId, !isViewingHistory, !isViewingPhantom else { return false }
        return appState.isDraft(id)
    }

    /// Collections in this window's workspace that the current draft can be saved into.
    var collectionsForSavingCurrentRequest: [Collection] {
        guard canSaveCurrentRequestToCollection, !appState.isWorkspaceReadOnly(workspaceId) else { return [] }
        return workspace?.collections ?? []
    }

    /// Whether the current request can become a draft: either a history entry
    /// being viewed, or a request that currently lives in a collection.
    var canConvertCurrentRequestToDraft: Bool {
        guard let id = currentRequestId, !isViewingPhantom else { return false }
        if isViewingHistory { return true }
        return appState.collectionForRequest(id) != nil
    }

    /// Move the current draft into a collection.
    func saveCurrentRequestToCollection(_ collectionId: UUID, workspaceId: UUID) {
        guard canSaveCurrentRequestToCollection, let id = currentRequestId else { return }
        appState.saveDraftToCollection(id, collectionId: collectionId, workspaceId: workspaceId, undoWith: undoRegistrar)
    }

    /// Convert the current request into a draft, from either history or a collection.
    func convertCurrentRequestToDraft() {
        guard canConvertCurrentRequestToDraft, let id = currentRequestId else { return }
        if isViewingHistory {
            convertHistoryToDraft()
        } else {
            appState.convertRequestToDraft(id, undoWith: undoRegistrar)
        }
    }

    /// Clears the selection when the selected request no longer exists, e.g. after its folder or
    /// collection was deleted.
    func clearSelectionIfMissing() {
        guard viewingHistoryEntryId == nil, let id = currentRequestId, request(withId: id) == nil else { return }
        currentRequestId = nil
    }

    func selectRequest(_ requestId: UUID) {
        cleanUpPhantom()
        viewingHistoryEntryId = nil
        currentRequestId = requestId
    }

    /// Select a history entry for viewing. The window holds its request (under the entry's id) and
    /// response for the editor and inspector to show (`viewedRequest`).
    func selectHistoryEntry(_ entry: HistoryEntry) {
        cleanUpPhantom()
        var historyRequest = entry.request
        historyRequest.id = entry.id
        viewedRequest = historyRequest
        viewedResponse = entry.response
        viewingHistoryEntryId = entry.id
        currentRequestId = historyRequest.id
    }

    /// Convert the currently viewed history entry into a new persisted draft.
    /// Returns the new draft's ID so the caller can select it.
    @discardableResult
    func convertHistoryToDraft() -> UUID? {
        guard viewingHistoryEntryId != nil,
              let request = currentRequest, request.id == viewedRequest?.id else { return nil }
        let historyResponse = viewedResponse

        let draftId = appState.createDraft(from: request)
        if let historyResponse {
            appState.responses[draftId] = historyResponse
        }

        viewingHistoryEntryId = nil
        currentRequestId = draftId
        return draftId
    }

    /// Shows a phantom (empty placeholder) request, held by this window, which the editor can
    /// display and bind to like any other. Called when no request is selected (e.g. from
    /// RequestEditorView). It's unassigned, so it follows the window's workspace, and takes it
    /// when first edited.
    func showPhantom() {
        cleanUpPhantom()
        let request = HTTPRequestModel(
            method: RequestPreferences.configuredDefaultMethod(),
            workspaceId: HTTPRequestModel.unassignedWorkspaceId
        )
        viewedRequest = request
        viewedResponse = nil
        phantomRequestId = request.id
        currentRequestId = request.id
    }

    /// Promote the phantom request to a real persisted draft in-place. Its id becomes a stored
    /// draft's and currentRequestId doesn't change, so the view tree is stable and focus is
    /// preserved.
    func convertPhantomToDraft() {
        guard let id = phantomRequestId, var request = viewedRequest, request.id == id else { return }
        request.name = request.url.isEmpty ? "Draft" : request.url
        appState.requests[id] = request
        appState.draftIds.append(id)
        appState.scheduleSave()
        phantomRequestId = nil
        viewedRequest = nil
    }

    /// Drops the phantom request without promoting it.
    private func cleanUpPhantom() {
        guard let id = phantomRequestId else { return }
        if viewedRequest?.id == id { viewedRequest = nil }
        phantomRequestId = nil
    }

    /// Ensure a draft exists and is selected. Called when no request is selected
    /// (e.g. on app launch or when the selected item is deleted).
    func ensureDraftSelected() {
        // If something is already selected, do nothing
        if currentRequestId != nil { return }

        // If there are existing drafts, select the last one
        if let lastDraftId = appState.draftIds.last {
            currentRequestId = lastDraftId
            return
        }

        // Otherwise, create a new draft and select it
        let newDraftId = appState.createDraft(in: workspaceId ?? HTTPRequestModel.unassignedWorkspaceId)
        currentRequestId = newDraftId
    }

    // MARK: - Sending

    func showCurlImport() {
        isShowingCurlImport = true
    }

    func showAPIImport(_ format: ImportFormat) {
        apiImport = APIImportRequest(format: format)
    }

    /// Opens the export sheet for a collection or folder, with `format` chosen.
    func showExport(_ target: ExportTarget, format: ExportFormat = .postman) {
        collectionExport = CollectionExportRequest(target: target, format: format)
    }

    /// What File → Export exports: the collection holding the selected request.
    var exportTargetForMenu: ExportTarget? {
        appState.exportTarget(containing: currentRequestId)
    }

    var isPresentingSheet: Bool {
        isShowingCurlImport || apiImport != nil || collectionExport != nil || specUpdateSummary != nil || isShowingOnboarding
    }

    /// Handles files dropped on the window or sidebar: a spec, Postman collection or OpenCollection
    /// (a file, or a Bruno collection folder) opens the matching importer with it. Returns false if
    /// there's nothing to import.
    @discardableResult
    func handleDroppedFiles(_ urls: [URL]) -> Bool {
        guard !isPresentingSheet, let url = urls.first else { return false }
        // A workspace folder is opened, with the same checks as Open Workspace….
        if WorkspaceFolderPanels.isWorkspaceFolder(url) {
            openWorkspace(at: url)
            return true
        }
        // A collection's directory from a workspace folder is copied in, as Import → Relay
        // Collection… does.
        if WorkspaceFolderPanels.isCollectionFolder(url) {
            importRelayCollection(at: url)
            return true
        }
        guard ImportLoader.isSupportedFile(url) else { return false }
        importDroppedFile(url)
        return true
    }

    // MARK: - Workspace Folders

    /// File → Open Workspace…: picks a workspace folder and adds it, showing it in this window.
    func showOpenWorkspace() {
        guard let url = WorkspaceFolderPanels.chooseWorkspaceToOpen() else { return }
        openWorkspace(at: url)
    }

    func openWorkspace(at url: URL) {
        Task {
            switch await appState.openWorkspace(at: url, selectingIn: self, undoWith: undoRegistrar) {
            case .opened:
                break
            case .alreadyOpen:
                workspaceFolderAlert = WorkspaceFolderAlert(title: "Couldn't Open Workspace", message: OpenWorkspaceOutcome.alreadyOpenMessage)
            case .refused(let message):
                workspaceFolderAlert = WorkspaceFolderAlert(title: "Couldn't Open Workspace", message: message)
            }
        }
    }

    /// File → Import → Relay Workspace…: copies a workspace folder into Relay and shows the copy
    /// in this window.
    func showImportRelayWorkspace() {
        guard let url = WorkspaceFolderPanels.chooseWorkspaceToImport() else { return }
        Task {
            if case .refused(let message) = await appState.importRelayWorkspace(at: url, selectingIn: self, undoWith: undoRegistrar) {
                workspaceFolderAlert = WorkspaceFolderAlert(title: "Couldn't Import Workspace", message: message)
            }
        }
    }

    /// File → Import → Relay Collection…: copies a collection's folder into this window's workspace.
    func showImportRelayCollection() {
        guard workspaceId != nil, let url = WorkspaceFolderPanels.chooseCollectionToImport() else { return }
        importRelayCollection(at: url)
    }

    func importRelayCollection(at url: URL) {
        guard let workspaceId else { return }
        Task {
            switch await appState.importRelayCollection(at: url, into: workspaceId, undoWith: undoRegistrar) {
            case .imported(let id):
                expandedSidebarNodes.insert(id)
            case .refused(let message):
                workspaceFolderAlert = WorkspaceFolderAlert(title: "Couldn't Import Collection", message: message)
            }
        }
    }

    /// Imports a file dropped on the window, then opens the importer for whichever format it turns
    /// out to be, already showing the result.
    func importDroppedFile(_ url: URL) {
        Task {
            do {
                let document = try await ImportLoader.importDocument(.local(url))
                guard !isPresentingSheet else { return }
                apiImport = APIImportRequest(format: document.format, file: url, document: document)
            } catch is CancellationError {
                return
            } catch {
                guard !isPresentingSheet else { return }
                droppedFileImportError = error.localizedDescription
            }
        }
    }

    func showOnboarding() {
        isShowingOnboarding = true
    }

    func sendCurrentRequest() {
        guard let id = currentRequestId else { return }

        // History entries are read-only, so sending one records a new entry rather than
        // replacing this one. Follow the result if this window is still on the original. A
        // recorded connection can't be replayed: its conversation isn't something to resend.
        if let historyEntryId = viewingHistoryEntryId {
            guard request(withId: id)?.isConnection != true else { return }
            appState.resendHistoryEntry(historyEntryId, resolvingIn: workspaceId, undoWith: undoRegistrar) { [weak self] newEntry in
                guard let self, self.viewingHistoryEntryId == historyEntryId else { return }
                self.selectHistoryEntry(newEntry)
            }
            return
        }

        // If viewing phantom, promote to draft first
        if phantomRequestId != nil {
            convertPhantomToDraft()
        }
        assignWorkspaceIfNeeded(id)

        if appState.requests[id]?.isConnection == true {
            appState.connect(id, undoWith: undoRegistrar)
            return
        }
        appState.sendRequest(id, undoWith: undoRegistrar)
    }

    /// ⌘↩: sends the current request; for a WebSocket, connects it, and once it's open sends the
    /// selected saved message.
    func performPrimaryAction() {
        guard let request = currentRequest else { return }
        guard request.isConnection else {
            sendCurrentRequest()
            return
        }
        guard canPerformPrimaryAction else { return }
        if let connection = currentConnection {
            if connection.isOpen, let message = request.webSocket?.selectedMessage {
                sendMessage(message)
            }
            return
        }
        sendCurrentRequest()
    }

    /// Whether ⌘↩ does anything: a WebSocket can't be replayed from history, does nothing while it
    /// opens, and needs a message to send once open.
    var canPerformPrimaryAction: Bool {
        guard let request = currentRequest else { return false }
        guard request.isConnection else { return true }
        guard request.kind == .webSocket, !isViewingHistory else { return false }
        guard let connection = currentConnection else { return true }
        return connection.isOpen && request.webSocket?.selectedMessage != nil
    }

    /// Connects a WebSocket request, such as one chosen in the sidebar, or disconnects it when it's
    /// already open or opening. An unassigned draft joins this window's workspace first, as it does
    /// when sent.
    func toggleConnection(_ requestId: UUID) {
        guard appState.requests[requestId]?.kind == .webSocket else { return }
        if appState.connections[requestId] != nil {
            appState.disconnect(requestId)
        } else {
            assignWorkspaceIfNeeded(requestId)
            appState.connect(requestId, undoWith: undoRegistrar)
        }
    }

    /// Sends a saved message over the current request's connection.
    func sendMessage(_ message: SavedMessage) {
        guard let id = currentRequestId else { return }
        appState.sendMessage(message, on: id)
    }

    func cancelCurrentRequest() {
        guard let id = currentRequestId else { return }
        if appState.connections[id] != nil {
            appState.disconnect(id)
            return
        }
        appState.cancelRequest(id)
    }

    /// Stops the current request's stream and keeps its events, or closes its connection; before
    /// either opens, a cancel.
    func stopCurrentRequest() {
        guard let id = currentRequestId else { return }
        if appState.connections[id] != nil {
            appState.disconnect(id)
            return
        }
        appState.stopStream(id)
    }
}

// MARK: - FocusedValue for menu command routing

struct FocusedWindowStateKey: FocusedValueKey {
    typealias Value = WindowState
}

extension FocusedValues {
    var windowState: WindowState? {
        get { self[FocusedWindowStateKey.self] }
        set { self[FocusedWindowStateKey.self] = newValue }
    }
}

/// An alert about a workspace folder: one that couldn't be opened, moved or located.
struct WorkspaceFolderAlert: Identifiable, Equatable {
    let id = UUID()
    var title: String
    var message: String
}
