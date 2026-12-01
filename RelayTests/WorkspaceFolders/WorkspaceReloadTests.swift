import Foundation
import Testing
@testable import Relay

/// Reloading a workspace after its folder changed outside Relay.
@MainActor
@Suite(.serialized)
struct WorkspaceReloadTests {
    @Test func reloadAddsChangesAndRemovesRequests() async throws {
        let fixture = await AppStateFolderFixture()
        let (collectionId, ids) = await fixture.addCollection("API", requests: ["One", "Two"])
        let root = try #require(fixture.appState.folderURL(of: fixture.workspaceId))
        #expect(fixture.files(in: root) == [
            "collections/api/collection.json", "collections/api/one.json", "collections/api/two.json", "relay-workspace.json"
        ])

        var one = try fixture.readJSON("collections/api/one.json", in: root)
        one["url"] = "https://changed.example"
        try fixture.writeJSON(one, to: "collections/api/one.json", in: root)
        try FileManager.default.removeItem(at: fixture.url("collections/api/two.json", in: root))
        var three = one
        three["id"] = UUID().uuidString
        three["name"] = "Three"
        three["order"] = 9
        try fixture.writeJSON(three, to: "collections/api/three.json", in: root)

        await fixture.appState.reloadWorkspace(fixture.workspaceId)

        #expect(fixture.appState.requests[ids[0]]?.url == "https://changed.example")
        #expect(fixture.appState.requests[ids[1]] == nil)
        let collection = try #require(fixture.appState.workspace(withId: fixture.workspaceId)?.collections.first { $0.id == collectionId })
        #expect(collection.items.map { fixture.appState.requests[$0.id]?.name } == ["One", "Three"])
        #expect(collection.items.allSatisfy { fixture.appState.requests[$0.id]?.workspaceId == fixture.workspaceId })
        #expect(fixture.appState.notice?.message.contains("after changes on disk") == true)
    }

    @Test func reloadingUnchangedFilesChangesNothing() async throws {
        let fixture = await AppStateFolderFixture()
        let (_, ids) = await fixture.addCollection("API", requests: ["One"])
        fixture.appState.requests[ids[0]]?.headers = [KeyValuePair(key: "Accept", value: "application/json")]
        fixture.appState.setVariables(at: .workspace(fixture.workspaceId), to: [KeyValuePair(key: "host", value: "example.com")])
        await fixture.appState.saveNow()
        // Rows get fresh ids on every load, which mustn't count as a change.
        await fixture.appState.reloadWorkspace(fixture.workspaceId)

        let changes = Recorder<Void>()
        withObservationTracking {
            _ = fixture.appState.workspaces
            _ = fixture.appState.requests
        } onChange: {
            changes.add(())
        }
        await fixture.appState.reloadWorkspace(fixture.workspaceId)
        #expect(changes.values.isEmpty)
    }

    @Test func aWindowsSelectionFallsBackAndUndoIsCleared() async throws {
        let fixture = await AppStateFolderFixture()
        let (collectionId, ids) = await fixture.addCollection("API", requests: ["One", "Two"])
        let window = WindowState(appState: fixture.appState, workspaceId: fixture.workspaceId)
        let undoManager = makeTestUndoManager(for: window)
        window.selectRequest(ids[1])
        await grouped(undoManager) {
            fixture.appState.renameCollection(collectionId, in: fixture.workspaceId, to: "Renamed", undoWith: window.undoRegistrar)
        }
        #expect(undoManager.canUndo)
        await fixture.appState.saveNow()

        let root = try #require(fixture.appState.folderURL(of: fixture.workspaceId))
        try FileManager.default.removeItem(at: fixture.url("collections/renamed/two.json", in: root))
        await fixture.appState.reloadWorkspace(fixture.workspaceId)

        #expect(window.currentRequestId == nil)
        #expect(!undoManager.canUndo)
        #expect(fixture.appState.requests[ids[0]] != nil)
    }

    @Test func reloadingOneWorkspaceKeepsOtherWorkspacesAndDraftsUndo() async throws {
        let fixture = await AppStateFolderFixture()
        let (collectionId, _) = await fixture.addCollection("API", requests: ["One"])
        let other = fixture.appState.createWorkspace(name: "Other", selectingIn: nil)
        let draftId = fixture.appState.createDraft(in: fixture.workspaceId)
        let window = WindowState(appState: fixture.appState, workspaceId: fixture.workspaceId)
        let undoManager = makeTestUndoManager(for: window)
        await fixture.appState.saveNow()

        await grouped(undoManager) {
            fixture.appState.renameWorkspace(other, to: "Elsewhere", undoWith: window.undoRegistrar)
        }
        await grouped(undoManager) {
            let old = fixture.appState.requests[draftId]!
            var draft = old
            draft.url = "https://example.com/draft"
            fixture.appState.updateRequest(draft, oldValue: old, actionName: "Edit URL", undoWith: window.undoRegistrar)
        }
        await grouped(undoManager) {
            fixture.appState.renameCollection(collectionId, in: fixture.workspaceId, to: "Renamed", undoWith: window.undoRegistrar)
        }

        await fixture.appState.reloadWorkspace(fixture.workspaceId)

        // The rename in the reloaded workspace is gone; the draft edit and the other workspace's
        // rename can still be undone, newest first.
        #expect(undoManager.undoActionName != "Rename Collection")
        undoManager.undo()
        #expect(fixture.appState.requests[draftId]?.url == "")
        undoManager.undo()
        #expect(fixture.appState.workspace(withId: other.id)?.name == "Other")
    }

    @Test func connectionsCloseForRemovedRequests() async throws {
        let box = FolderDriverBox()
        let fixture = await AppStateFolderFixture(connectionDriver: { _ in
            let driver = FakeConnectionDriver()
            box.lock.withLock { box.drivers.append(driver) }
            return driver
        })
        let collectionId = try #require(fixture.appState.createCollection(in: fixture.workspaceId, name: "API"))
        let id = try #require(fixture.appState.createRequest(in: .collection(collectionId), kind: .webSocket))
        fixture.appState.requests[id]?.name = "Socket"
        fixture.appState.requests[id]?.url = "wss://example.com/socket"
        await fixture.appState.saveNow()

        fixture.appState.connect(id)
        #expect(await eventually { box.last?.isConnecting == true })
        let driver = try #require(box.last)
        driver.open()
        #expect(await eventually { fixture.appState.isConnected(id) })

        let root = try #require(fixture.appState.folderURL(of: fixture.workspaceId))
        try FileManager.default.removeItem(at: fixture.url("collections/api/socket.json", in: root))
        await fixture.appState.reloadWorkspace(fixture.workspaceId)

        #expect(fixture.appState.requests[id] == nil)
        #expect(await eventually { driver.closeRequests.first?.code == 1001 })
    }

    @Test func aFileChangedOnDiskIsReloadedRatherThanOverwritten() async throws {
        let fixture = await AppStateFolderFixture()
        let (_, ids) = await fixture.addCollection("API", requests: ["One"])
        let root = try #require(fixture.appState.folderURL(of: fixture.workspaceId))

        // Edited in Relay and outside it before the save.
        fixture.appState.requests[ids[0]]?.url = "https://memory.example"
        var one = try fixture.readJSON("collections/api/one.json", in: root)
        one["url"] = "https://disk.example"
        try fixture.writeJSON(one, to: "collections/api/one.json", in: root)

        await fixture.appState.saveNow()

        #expect(try fixture.readJSON("collections/api/one.json", in: root)["url"] as? String == "https://disk.example")
        #expect(fixture.appState.requests[ids[0]]?.url == "https://disk.example")
    }

    @Test func anIdAnotherWorkspaceUsesMakesTheSecondReadOnly() async throws {
        let fixture = await AppStateFolderFixture()
        let firstId = fixture.workspaceId
        let (_, firstIds) = await fixture.addCollection("API", requests: ["One"])
        let second = fixture.appState.createWorkspace(name: "Second", selectingIn: nil)
        await fixture.addCollection("Copies", requests: ["Copy"], to: second.id)

        // A request file copied from the first workspace into the second, id and all.
        let secondRoot = fixture.relayRoot(of: second.id)
        var copy = try fixture.readJSON("collections/copies/copy.json", in: secondRoot)
        copy["id"] = firstIds[0].uuidString
        try fixture.writeJSON(copy, to: "collections/copies/copy.json", in: secondRoot)
        let before = try Data(contentsOf: fixture.url("collections/copies/copy.json", in: secondRoot))

        await fixture.relaunch()

        let appState = fixture.appState
        #expect(appState.workspaces.map(\.id) == [firstId, second.id])
        #expect(appState.requests[firstIds[0]]?.workspaceId == firstId)
        #expect(!appState.isWorkspaceReadOnly(firstId))
        #expect(appState.isWorkspaceReadOnly(second.id))
        let issues = try #require(appState.workspaceFileIssues[second.id])
        #expect(issues.map(\.path) == ["collections/copies/copy.json"])
        #expect(issues.first?.message.contains("same id") == true)
        #expect(appState.workspace(withId: second.id)?.collections.first?.items.isEmpty == true)

        // A read-only workspace is never written.
        appState.renameWorkspace(try #require(appState.workspace(withId: second.id)), to: "Changed")
        await appState.saveNow()
        #expect(try Data(contentsOf: fixture.url("collections/copies/copy.json", in: secondRoot)) == before)
        #expect(try fixture.readJSON("relay-workspace.json", in: secondRoot)["name"] as? String == "Second")
    }
}

final class FolderDriverBox: @unchecked Sendable {
    let lock = NSLock()
    var drivers: [FakeConnectionDriver] = []
    var last: FakeConnectionDriver? { lock.withLock { drivers.last } }
}
