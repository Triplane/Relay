import Foundation
import Testing
@testable import Relay

/// Moving workspaces between Relay's storage and folders of the user's, and removing them.
@MainActor
@Suite(.serialized)
struct WorkspaceLocationTests {
    @Test func movingToAFolderAndBackKeepsTheIdAndSecrets() async throws {
        let fixture = await AppStateFolderFixture()
        let id = fixture.workspaceId
        fixture.appState.setVariables(at: .workspace(id), to: [
            KeyValuePair(key: "token", value: "s3cret-value", secret: true),
            KeyValuePair(key: "host", value: "api.example")
        ])
        let (_, ids) = await fixture.addCollection("API", requests: ["One"])
        fixture.appState.requests[ids[0]]?.auth = .custom(.bearer(token: "literal-credential"))
        await fixture.appState.saveNow()

        // Move to Folder… names a new folder, which the move creates.
        let folder = fixture.userFolder("repo/relay")
        #expect(!FileManager.default.fileExists(atPath: folder.path))
        try await fixture.appState.moveWorkspaceToFolder(id, url: folder)

        #expect(fixture.appState.location(of: id) == .folder(path: folder.path))
        #expect(fixture.exists("relay-workspace.json", in: folder))
        #expect(fixture.exists("collections/api/one.json", in: folder))
        #expect(!FileManager.default.fileExists(atPath: fixture.relayRoot(of: id).path))
        let text = try fixture.allText(in: folder)
        #expect(!text.contains("s3cret-value"))
        #expect(!text.contains("literal-credential"))
        #expect(text.contains("\"token\""))
        #expect(text.contains("api.example"))

        await fixture.relaunch()
        #expect(fixture.appState.workspaces.map(\.id) == [id])
        #expect(fixture.appState.location(of: id) == .folder(path: folder.path))
        #expect(fixture.appState.workspace(withId: id)?.variables.first { $0.key == "token" }?.value == "s3cret-value")
        #expect(fixture.appState.requests[ids[0]]?.auth == .custom(.bearer(token: "literal-credential")))

        try await fixture.appState.moveWorkspaceIntoRelay(id)
        #expect(fixture.appState.location(of: id) == .relay)
        #expect(FileManager.default.fileExists(atPath: fixture.relayRoot(of: id).appendingPathComponent("relay-workspace.json").path))
        // The user's folder is left as it was.
        #expect(fixture.exists("collections/api/one.json", in: folder))

        await fixture.relaunch()
        #expect(fixture.appState.location(of: id) == .relay)
        #expect(fixture.appState.workspace(withId: id)?.variables.first { $0.key == "token" }?.value == "s3cret-value")
    }

    @Test func movingToAFolderThatIsntEmptyIsRefused() async throws {
        let fixture = await AppStateFolderFixture()
        let folder = fixture.userFolder("busy")
        try fixture.write("hello", to: "README.md", in: folder)

        await #expect(throws: (any Error).self) {
            try await fixture.appState.moveWorkspaceToFolder(fixture.workspaceId, url: folder)
        }
        #expect(fixture.appState.location(of: fixture.workspaceId) == .relay)
        #expect(!fixture.exists("relay-workspace.json", in: folder))
    }

    @Test func movingToAnExistingEmptyFolderUsesIt() async throws {
        let fixture = await AppStateFolderFixture()
        let folder = fixture.userFolder("empty")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        try await fixture.appState.moveWorkspaceToFolder(fixture.workspaceId, url: folder)

        #expect(fixture.appState.location(of: fixture.workspaceId) == .folder(path: folder.path))
        #expect(fixture.exists("relay-workspace.json", in: folder))
    }

    @Test func aRefusedMoveDoesntCreateTheFolder() async throws {
        let fixture = await AppStateFolderFixture()
        let folder = fixture.storage.baseURL.appendingPathComponent("inside", isDirectory: true)

        await #expect(throws: WorkspaceFolderError.self) {
            try await fixture.appState.moveWorkspaceToFolder(fixture.workspaceId, url: folder)
        }
        #expect(fixture.appState.location(of: fixture.workspaceId) == .relay)
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }

    @Test func removingAFolderWorkspaceLeavesItsFilesAndUndoBringsItBack() async throws {
        let fixture = await AppStateFolderFixture()
        let second = fixture.appState.createWorkspace(name: "Second", selectingIn: nil)
        await fixture.addCollection("API", requests: ["One"], to: second.id)
        let folder = fixture.userFolder("second")
        try await fixture.appState.moveWorkspaceToFolder(second.id, url: folder)

        let window = WindowState(appState: fixture.appState, workspaceId: second.id)
        let undoManager = makeTestUndoManager(for: window)
        let workspace = try #require(fixture.appState.workspace(withId: second.id))
        await grouped(undoManager) {
            fixture.appState.deleteWorkspace(workspace, restoringSelectionIn: window, undoWith: window.undoRegistrar)
        }
        #expect(!fixture.appState.hasWorkspace(second.id))
        #expect(fixture.appState.workspaceFolders[second.id] == nil)
        #expect(undoManager.undoActionName == "Remove from Relay")
        await fixture.appState.saveNow()
        #expect(fixture.exists("relay-workspace.json", in: folder))
        #expect(fixture.exists("collections/api/one.json", in: folder))

        undoManager.undo()
        #expect(fixture.appState.hasWorkspace(second.id))
        #expect(fixture.appState.workspaceFolders[second.id] != nil)
        #expect(window.workspaceId == second.id)
        #expect(await eventually { fixture.appState.workspace(withId: second.id)?.collections.first?.items.count == 1 })
        await fixture.appState.saveNow()
        #expect(fixture.exists("collections/api/one.json", in: folder))

        undoManager.redo()
        #expect(!fixture.appState.hasWorkspace(second.id))
        await fixture.appState.saveNow()
        await fixture.relaunch()
        #expect(!fixture.appState.hasWorkspace(second.id))
        #expect(fixture.exists("collections/api/one.json", in: folder))
    }

    @Test func theFinalWorkspaceIsNeverRemoved() async throws {
        let fixture = await AppStateFolderFixture()
        let id = fixture.workspaceId
        let folder = fixture.userFolder("only")
        try await fixture.appState.moveWorkspaceToFolder(id, url: folder)

        fixture.appState.deleteWorkspace(try #require(fixture.appState.workspace(withId: id)), restoringSelectionIn: nil)

        #expect(fixture.appState.hasWorkspace(id))
        #expect(fixture.appState.workspaceFolders[id] != nil)
    }

    @Test func deletingARelayStoredWorkspaceRemovesItsDirectoryOnSave() async throws {
        let fixture = await AppStateFolderFixture()
        let second = fixture.appState.createWorkspace(name: "Second", selectingIn: nil)
        await fixture.addCollection("API", requests: ["One"], to: second.id)
        let root = fixture.relayRoot(of: second.id)
        #expect(fixture.exists("collections/api/one.json", in: root))

        let window = WindowState(appState: fixture.appState, workspaceId: fixture.workspaceId)
        let undoManager = makeTestUndoManager(for: window)
        let workspace = try #require(fixture.appState.workspace(withId: second.id))
        await grouped(undoManager) {
            fixture.appState.deleteWorkspace(workspace, restoringSelectionIn: window, undoWith: window.undoRegistrar)
        }
        await fixture.appState.saveNow()
        #expect(!FileManager.default.fileExists(atPath: root.path))

        undoManager.undo()
        await fixture.appState.saveNow()
        #expect(fixture.exists("collections/api/one.json", in: root))
    }

    @Test func undoAndRedoMoveToFolder() async throws {
        let fixture = await AppStateFolderFixture()
        let id = fixture.workspaceId
        await fixture.addCollection("API", requests: ["One"])
        let window = WindowState(appState: fixture.appState, workspaceId: id)
        let undoManager = makeTestUndoManager(for: window)
        let folder = fixture.userFolder("moved")

        try await grouped(undoManager) {
            try await fixture.appState.moveWorkspaceToFolder(id, url: folder, undoWith: window.undoRegistrar)
        }
        #expect(undoManager.undoActionName == "Move to Folder")

        undoManager.undo()
        #expect(await eventually { fixture.appState.location(of: id) == .relay })
        #expect(FileManager.default.fileExists(atPath: fixture.relayRoot(of: id).appendingPathComponent("relay-workspace.json").path))
        #expect(fixture.exists("collections/api/one.json", in: folder))

        // Redo moves it back to the same folder, which still holds it.
        undoManager.redo()
        #expect(await eventually { fixture.appState.location(of: id) == .folder(path: folder.path) })
        #expect(await eventually { !FileManager.default.fileExists(atPath: fixture.relayRoot(of: id).path) })
        #expect(fixture.exists("collections/api/one.json", in: folder))
    }

    @Test func creatingInAFolderWritesItThereAndShowsItInTheWindow() async throws {
        let fixture = await AppStateFolderFixture()
        let window = WindowState(appState: fixture.appState, workspaceId: fixture.workspaceId)
        let folder = fixture.userFolder("repo/relay")

        let workspace = try await window.createWorkspace(name: "Team API", inFolder: folder)

        #expect(window.workspaceId == workspace.id)
        #expect(fixture.appState.location(of: workspace.id) == .folder(path: folder.path))
        #expect(fixture.exists("relay-workspace.json", in: folder))
        #expect(try fixture.allText(in: folder).contains("Team API"))
        #expect(!FileManager.default.fileExists(atPath: fixture.relayRoot(of: workspace.id).path))

        await fixture.addCollection("API", requests: ["One"], to: workspace.id)
        #expect(fixture.exists("collections/api/one.json", in: folder))

        await fixture.relaunch()
        #expect(fixture.appState.location(of: workspace.id) == .folder(path: folder.path))
        #expect(fixture.appState.workspace(withId: workspace.id)?.name == "Team API")
    }

    @Test func creatingInAFolderThatIsntEmptyIsRefused() async throws {
        let fixture = await AppStateFolderFixture()
        let folder = fixture.userFolder("busy")
        try fixture.write("hello", to: "README.md", in: folder)

        await #expect(throws: (any Error).self) {
            try await fixture.appState.createWorkspace(name: "Busy", inFolder: folder, selectingIn: nil)
        }
        #expect(fixture.appState.workspaces.count == 1)
        #expect(!fixture.exists("relay-workspace.json", in: folder))
    }

    @Test func aRefusedCreateDoesntCreateTheFolder() async throws {
        let fixture = await AppStateFolderFixture()
        let folder = fixture.storage.baseURL.appendingPathComponent("inside", isDirectory: true)

        await #expect(throws: WorkspaceFolderError.self) {
            try await fixture.appState.createWorkspace(name: "Inside", inFolder: folder, selectingIn: nil)
        }
        #expect(fixture.appState.workspaces.count == 1)
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }

    @Test func undoAndRedoCreateInFolder() async throws {
        let fixture = await AppStateFolderFixture()
        let firstId = fixture.workspaceId
        let window = WindowState(appState: fixture.appState, workspaceId: firstId)
        let undoManager = makeTestUndoManager(for: window)
        let folder = fixture.userFolder("created")

        var created: Workspace?
        try await grouped(undoManager) {
            created = try await window.createWorkspace(name: "Created", inFolder: folder)
        }
        let id = try #require(created?.id)
        #expect(undoManager.undoActionName == "Create Workspace")

        // Undo removes it from Relay and leaves the folder.
        undoManager.undo()
        #expect(!fixture.appState.hasWorkspace(id))
        #expect(window.workspaceId == firstId)
        #expect(fixture.exists("relay-workspace.json", in: folder))

        // Redo opens it from the folder again.
        undoManager.redo()
        #expect(await eventually { fixture.appState.location(of: id) == .folder(path: folder.path) })
        #expect(window.workspaceId == id)
    }
}
