import Foundation
import Testing
@testable import Relay

/// Each main window shows its own workspace.
@MainActor
struct WindowStateWorkspaceTests {
    @MainActor
    private struct Fixture {
        let appState = AppState(persistsChanges: false)
        let first = Workspace(name: "First")
        let second = Workspace(name: "Second")

        init() {
            appState.workspaces = [first, second]
        }

        func window(on workspace: Workspace) -> WindowState {
            WindowState(appState: appState, workspaceId: workspace.id)
        }

        /// A collection request in `workspace`.
        func request(in workspace: Workspace) -> UUID {
            let request = HTTPRequestModel(url: "https://example.com", workspaceId: workspace.id)
            appState.requests[request.id] = request
            return request.id
        }
    }

    @Test func initialWorkspacePrefersRestoredThenInheritedThenLastActiveThenFirst() {
        let a = UUID(), b = UUID(), c = UUID(), missing = UUID()
        let existing = [a, b, c]

        #expect(WindowState.initialWorkspaceId(restored: c, inherited: b, lastActive: a, existing: existing) == c)
        #expect(WindowState.initialWorkspaceId(restored: missing, inherited: b, lastActive: a, existing: existing) == b)
        #expect(WindowState.initialWorkspaceId(restored: nil, inherited: missing, lastActive: c, existing: existing) == c)
        #expect(WindowState.initialWorkspaceId(restored: nil, inherited: nil, lastActive: missing, existing: existing) == a)
        // Before the load there's nothing to check against: keep the candidate for later.
        #expect(WindowState.initialWorkspaceId(restored: missing, inherited: b, lastActive: nil, existing: []) == missing)
        #expect(WindowState.initialWorkspaceId(restored: nil, inherited: nil, lastActive: nil, existing: []) == nil)
    }

    @Test func windowsSwitchIndependently() {
        let fixture = Fixture()
        let one = fixture.window(on: fixture.first)
        let two = fixture.window(on: fixture.first)
        let requestId = fixture.request(in: fixture.first)
        two.selectRequest(requestId)

        one.selectWorkspace(fixture.second.id)

        #expect(one.workspaceId == fixture.second.id)
        #expect(two.workspaceId == fixture.first.id)
        #expect(two.currentRequestId == requestId)
    }

    @Test func switchingDeselectsOtherWorkspacesRequestsButKeepsUnassignedDrafts() {
        let fixture = Fixture()
        let window = fixture.window(on: fixture.first)

        let requestId = fixture.request(in: fixture.first)
        window.selectRequest(requestId)
        window.selectWorkspace(fixture.second.id)
        #expect(window.currentRequestId == nil)

        let unassigned = fixture.appState.createDraft(in: HTTPRequestModel.unassignedWorkspaceId)
        window.selectRequest(unassigned)
        window.selectWorkspace(fixture.first.id)
        #expect(window.currentRequestId == unassigned)
        #expect(fixture.appState.requests[unassigned]?.workspaceId == HTTPRequestModel.unassignedWorkspaceId)
    }

    @Test func thePlaceholderRequestFollowsTheWindowWithoutBeingReplaced() throws {
        let fixture = Fixture()
        let window = fixture.window(on: fixture.first)
        window.showPhantom()
        let phantomId = try #require(window.currentRequestId)
        let requestsBefore = fixture.appState.requests

        window.selectWorkspace(fixture.second.id)

        #expect(window.currentRequestId == phantomId)
        #expect(window.isViewingPhantom)
        // Nothing in the shared requests changes on a switch, so other windows don't re-render.
        #expect(fixture.appState.requests == requestsBefore)
        #expect(fixture.appState.requests[phantomId] == nil)
        let phantom = try #require(window.currentRequest)
        #expect(window.contextualized(phantom).workspaceId == fixture.second.id)
    }

    @Test func selectingAMissingWorkspaceDoesNothing() {
        let fixture = Fixture()
        let window = fixture.window(on: fixture.first)

        window.selectWorkspace(UUID())

        #expect(window.workspaceId == fixture.first.id)
    }

    @Test func creatingAWorkspaceFromAWindowSelectsItThereOnly() {
        let fixture = Fixture()
        let undoManager = UndoManager()
        undoManager.groupsByEvent = false
        let window = fixture.window(on: fixture.first)
        window.undoRegistrar.undoManager = undoManager
        let other = fixture.window(on: fixture.second)

        let created = withUndoGrouping(using: undoManager) { window.createWorkspace(name: "Third") }

        #expect(window.workspaceId == created.id)
        #expect(other.workspaceId == fixture.second.id)

        // Another window that moved to it falls back to the first workspace when undo removes it.
        other.selectWorkspace(created.id)
        undoManager.undo()

        #expect(!fixture.appState.hasWorkspace(created.id))
        #expect(window.workspaceId == fixture.first.id)
        #expect(other.workspaceId == fixture.first.id)

        undoManager.redo()
        #expect(window.workspaceId == created.id)
        #expect(other.workspaceId == fixture.first.id)
    }

    @Test func windowsOpenedBeforeTheLoadSettleOnceItFinishes() {
        let appState = AppState(persistsChanges: false)
        let restored = Workspace(name: "Restored")
        let lastActive = Workspace(name: "Last Active")
        let keepsItsOwn = WindowState(appState: appState, workspaceId: restored.id)
        let hasNone = WindowState(appState: appState)
        let restoredGone = WindowState(appState: appState, workspaceId: UUID())

        // Nothing loaded yet: nothing to validate against, so nothing changes.
        keepsItsOwn.validateWorkspaceSelection()
        #expect(keepsItsOwn.workspaceId == restored.id)

        appState.workspaces = [lastActive, restored]
        appState.lastActiveWorkspaceId = lastActive.id
        for window in [keepsItsOwn, hasNone, restoredGone] {
            window.validateWorkspaceSelection()
        }

        #expect(keepsItsOwn.workspaceId == restored.id)
        #expect(hasNone.workspaceId == lastActive.id)
        #expect(restoredGone.workspaceId == lastActive.id)
    }

    @Test func onlyTheKeyWindowRecordsTheLastActiveWorkspace() {
        let fixture = Fixture()
        let key = fixture.window(on: fixture.first)
        let background = fixture.window(on: fixture.first)

        key.isKeyWindow = true
        #expect(fixture.appState.lastActiveWorkspaceId == fixture.first.id)

        background.selectWorkspace(fixture.second.id)
        #expect(fixture.appState.lastActiveWorkspaceId == fixture.first.id)

        key.selectWorkspace(fixture.second.id)
        #expect(fixture.appState.lastActiveWorkspaceId == fixture.second.id)

        key.isKeyWindow = false
        background.selectWorkspace(fixture.first.id)
        background.isKeyWindow = true
        #expect(fixture.appState.lastActiveWorkspaceId == fixture.first.id)
        #expect(fixture.appState.activeWorkspaceId == fixture.first.id)
    }

    @Test func newDraftsGoInTheWindowsWorkspace() {
        let fixture = Fixture()
        let window = fixture.window(on: fixture.second)

        let draftId = window.createDraft()

        #expect(window.currentRequestId == draftId)
        #expect(fixture.appState.requests[draftId]?.workspaceId == fixture.second.id)
    }

    @Test func sidebarExpansionIsPerWindow() {
        let fixture = Fixture()
        let one = fixture.window(on: fixture.first)
        let two = fixture.window(on: fixture.first)
        let folderId = UUID()

        one.setSidebarNodeExpanded(folderId, expanded: true)
        one.expandedSidebarSections.remove(SidebarSection.history.rawValue)

        #expect(one.isSidebarNodeExpanded(folderId))
        #expect(!two.isSidebarNodeExpanded(folderId))
        #expect(two.expandedSidebarSections.contains(SidebarSection.history.rawValue))
    }

    @Test func collectionLookupFindsRequestsInAnyWorkspace() {
        let fixture = Fixture()
        let requestId = fixture.request(in: fixture.second)
        let collection = Collection(name: "Second's", items: [.request(id: requestId)])
        fixture.appState.workspaces[1].collections = [collection]

        #expect(fixture.appState.collectionForRequest(requestId)?.id == collection.id)
    }

    private func withUndoGrouping<Result>(using undoManager: UndoManager, _ action: () -> Result) -> Result {
        undoManager.beginUndoGrouping()
        defer { undoManager.endUndoGrouping() }
        return action()
    }
}
