import Foundation
import Testing
@testable import Relay

/// File → Open Workspace…: adding an existing workspace folder, such as a teammate's clone.
@MainActor
@Suite(.serialized)
struct OpenWorkspaceTests {
    @Test func aValidFolderIsAddedSelectedAndRemovedByUndo() async throws {
        let fixture = await AppStateFolderFixture()
        let originalId = fixture.workspaceId
        let (shared, requests) = AppStateFolderFixture.sampleWorkspace()
        let folder = fixture.userFolder("clone")
        try fixture.writeWorkspaceFolder(shared, requests: requests, to: folder)

        let window = WindowState(appState: fixture.appState, workspaceId: originalId)
        let undoManager = makeTestUndoManager(for: window)
        let outcome = await grouped(undoManager) {
            await fixture.appState.openWorkspace(at: folder, selectingIn: window, undoWith: window.undoRegistrar)
        }

        #expect(outcome == .opened(shared.id))
        #expect(fixture.appState.workspaces.map(\.id) == [originalId, shared.id])
        #expect(window.workspaceId == shared.id)
        #expect(fixture.appState.location(of: shared.id) == .folder(path: folder.path))
        #expect(fixture.appState.requests[requests[0].id]?.workspaceId == shared.id)
        #expect(!fixture.appState.isWorkspaceReadOnly(shared.id))
        #expect(undoManager.undoActionName == "Open Workspace")

        undoManager.undo()
        #expect(!fixture.appState.hasWorkspace(shared.id))
        #expect(fixture.appState.workspaceFolders[shared.id] == nil)
        #expect(fixture.appState.requests[requests[0].id] == nil)
        #expect(window.workspaceId == originalId)
        #expect(fixture.exists("relay-workspace.json", in: folder))

        undoManager.redo()
        #expect(await eventually { fixture.appState.hasWorkspace(shared.id) })
        #expect(await eventually { window.workspaceId == shared.id })
    }

    @Test func anOpenedFolderIsThereAfterRelaunch() async throws {
        let fixture = await AppStateFolderFixture()
        let (shared, requests) = AppStateFolderFixture.sampleWorkspace()
        let folder = fixture.userFolder("clone")
        try fixture.writeWorkspaceFolder(shared, requests: requests, to: folder)

        #expect(await fixture.appState.openWorkspace(at: folder, selectingIn: nil) == .opened(shared.id))
        await fixture.appState.saveNow()
        await fixture.relaunch()

        #expect(fixture.appState.hasWorkspace(shared.id))
        #expect(fixture.appState.location(of: shared.id) == .folder(path: folder.path))
        #expect(fixture.appState.requests[requests[0].id]?.name == "Ping")
    }

    private func expectRefused(_ outcome: OpenWorkspaceOutcome, containing text: String, in fixture: AppStateFolderFixture, count: Int = 1) {
        guard case .refused(let message) = outcome else {
            Issue.record("Expected a refusal, got \(outcome)")
            return
        }
        #expect(message.contains(text), "\(message)")
        #expect(fixture.appState.workspaces.count == count)
    }

    @Test func refusalsRegisterNothing() async throws {
        let fixture = await AppStateFolderFixture()

        let empty = fixture.userFolder("empty")
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        expectRefused(await fixture.appState.openWorkspace(at: empty, selectingIn: nil), containing: "isn't a Relay workspace", in: fixture)

        let broken = fixture.userFolder("broken")
        try fixture.write("{ not json", to: "relay-workspace.json", in: broken)
        expectRefused(await fixture.appState.openWorkspace(at: broken, selectingIn: nil), containing: "relay-workspace.json", in: fixture)

        let newer = fixture.userFolder("newer")
        try fixture.writeJSON(["formatVersion": 2, "id": UUID().uuidString, "name": "Future"], to: "relay-workspace.json", in: newer)
        expectRefused(await fixture.appState.openWorkspace(at: newer, selectingIn: nil), containing: "newer version of Relay", in: fixture)

        let (inside, insideRequests) = AppStateFolderFixture.sampleWorkspace()
        let insideStorage = fixture.base.appendingPathComponent("elsewhere", isDirectory: true)
        try fixture.writeWorkspaceFolder(inside, requests: insideRequests, to: insideStorage)
        expectRefused(await fixture.appState.openWorkspace(at: insideStorage, selectingIn: nil), containing: "Relay's own storage", in: fixture)

        #expect(fixture.appState.workspaceFolders.isEmpty)
    }

    @Test func anIdAlreadyOpenSwitchesTheWindowToIt() async throws {
        let fixture = await AppStateFolderFixture()
        let firstId = fixture.workspaceId
        let second = fixture.appState.createWorkspace(name: "Second", selectingIn: nil)
        await fixture.appState.saveNow()

        // A second clone of the first workspace.
        let folder = fixture.userFolder("second-clone")
        try fixture.writeWorkspaceFolder(Workspace(id: firstId, name: "Clone"), to: folder)
        let window = WindowState(appState: fixture.appState, workspaceId: second.id)

        let outcome = await fixture.appState.openWorkspace(at: folder, selectingIn: window)

        #expect(outcome == .alreadyOpen(firstId))
        #expect(window.workspaceId == firstId)
        #expect(fixture.appState.workspaces.count == 2)
        #expect(fixture.appState.workspaceFolders.isEmpty)
    }

    @Test func foldersInsideOrAroundAnotherWorkspaceFolderAreRefused() async throws {
        let fixture = await AppStateFolderFixture()
        let (outer, outerRequests) = AppStateFolderFixture.sampleWorkspace(name: "Outer")
        let outerFolder = fixture.userFolder("outer")
        try fixture.writeWorkspaceFolder(outer, requests: outerRequests, to: outerFolder)
        #expect(await fixture.appState.openWorkspace(at: outerFolder, selectingIn: nil) == .opened(outer.id))

        let (nested, nestedRequests) = AppStateFolderFixture.sampleWorkspace(name: "Nested")
        let nestedFolder = outerFolder.appendingPathComponent("nested", isDirectory: true)
        try fixture.writeWorkspaceFolder(nested, requests: nestedRequests, to: nestedFolder)
        expectRefused(await fixture.appState.openWorkspace(at: nestedFolder, selectingIn: nil), containing: "inside another workspace", in: fixture, count: 2)

        let (around, aroundRequests) = AppStateFolderFixture.sampleWorkspace(name: "Around")
        try fixture.writeWorkspaceFolder(around, requests: aroundRequests, to: fixture.userFolders)
        expectRefused(await fixture.appState.openWorkspace(at: fixture.userFolders, selectingIn: nil), containing: "contains another workspace", in: fixture, count: 2)

        #expect(fixture.appState.workspaceFolders.keys.sorted { $0.uuidString < $1.uuidString } == [outer.id])
    }

    @Test func aFolderWithUnreadableFilesIsAddedReadOnly() async throws {
        let fixture = await AppStateFolderFixture()
        let (shared, requests) = AppStateFolderFixture.sampleWorkspace()
        let folder = fixture.userFolder("conflicted")
        try fixture.writeWorkspaceFolder(shared, requests: requests, to: folder)
        try fixture.write("<<<<<<< HEAD\n{\"id\": \"a\"}\n=======\n{\"id\": \"b\"}\n>>>>>>> main\n", to: "collections/api/merge.json", in: folder)

        let outcome = await fixture.appState.openWorkspace(at: folder, selectingIn: nil)

        #expect(outcome == .opened(shared.id))
        #expect(fixture.appState.isWorkspaceReadOnly(shared.id))
        let issues = try #require(fixture.appState.workspaceFileIssues[shared.id])
        #expect(issues.map(\.path) == ["collections/api/merge.json"])
        #expect(issues.first?.message == "has unresolved merge conflicts")
        // What could be read is there.
        #expect(fixture.appState.requests[requests[0].id] != nil)
    }
}
