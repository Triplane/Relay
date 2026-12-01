import Foundation
import Testing
@testable import Relay

@MainActor
struct ScriptChainTests {
    @Test func chainRunsCollectionFoldersThenRequest() {
        let fixture = CollectionFixture()
        let appState = fixture.appState
        appState.setScripts(of: .collection(fixture.collectionId), to: ScriptSet(preRequest: "c", postResponse: "c"))
        appState.setScripts(of: .folder(fixture.folderId), to: ScriptSet(preRequest: "f"))
        appState.setScripts(of: .folder(fixture.innerFolderId), to: ScriptSet(preRequest: "i"))
        appState.setScripts(of: .request(fixture.deepId), to: ScriptSet(preRequest: "r"))
        appState.approveAllScripts()

        let chain = appState.scriptChain(for: appState.requests[fixture.deepId]!)

        #expect(chain.preRequest.map(\.source) == ["c", "f", "i", "r"])
        #expect(chain.postResponse.map(\.source) == ["c"])
        #expect(chain.preRequest.map(\.owner) == [.collection(fixture.collectionId), .folder(fixture.folderId), .folder(fixture.innerFolderId), .request(fixture.deepId)])
    }

    @Test func draftsRunOnlyTheirOwnScripts() {
        let fixture = CollectionFixture()
        fixture.appState.setScripts(of: .collection(fixture.collectionId), to: ScriptSet(preRequest: "c"))
        fixture.appState.setScripts(of: .request(fixture.draftAId), to: ScriptSet(preRequest: "d"))
        fixture.appState.approveAllScripts()

        let chain = fixture.appState.scriptChain(for: fixture.appState.requests[fixture.draftAId]!)
        #expect(chain.preRequest.map(\.source) == ["d"])
    }

    @Test func whitespaceOnlyScriptsDontRun() {
        let fixture = CollectionFixture()
        fixture.appState.setScripts(of: .request(fixture.topLevelId), to: ScriptSet(preRequest: "  \n "))
        #expect(fixture.appState.scriptChain(for: fixture.appState.requests[fixture.topLevelId]!).isEmpty)
    }

    @Test func settersAreSingleUndoSteps() {
        let fixture = CollectionFixture()
        fixture.perform {
            fixture.appState.setScripts(of: .folder(fixture.folderId), to: ScriptSet(preRequest: "x"), undoWith: fixture.registrar)
        }
        fixture.perform {
            fixture.appState.setScripts(of: .collection(fixture.collectionId), to: ScriptSet(postResponse: "y"), undoWith: fixture.registrar)
        }
        fixture.undoManager.undo()
        #expect(fixture.appState.scripts(of: .collection(fixture.collectionId)) == ScriptSet())
        #expect(fixture.appState.scripts(of: .folder(fixture.folderId)) == ScriptSet(preRequest: "x"))
        fixture.undoManager.undo()
        #expect(fixture.appState.scripts(of: .folder(fixture.folderId)) == ScriptSet())
        fixture.undoManager.redo()
        #expect(fixture.appState.scripts(of: .folder(fixture.folderId)) == ScriptSet(preRequest: "x"))
    }
}

@MainActor
struct ScriptEnabledTests {
    @Test func switchedOffLevelsDontRun() {
        let fixture = CollectionFixture()
        fixture.appState.setScripts(of: .collection(fixture.collectionId), to: ScriptSet(preRequest: "c", isEnabled: false))
        fixture.appState.setScripts(of: .folder(fixture.folderId), to: ScriptSet(preRequest: "f"))
        fixture.appState.setScripts(of: .request(fixture.firstNestedId), to: ScriptSet(preRequest: "r", isEnabled: false))
        fixture.appState.approveAllScripts()

        let chain = fixture.appState.scriptChain(for: fixture.appState.requests[fixture.firstNestedId]!)
        #expect(chain.preRequest.map(\.source) == ["f"])
        #expect(fixture.appState.inheritedScriptLevels(for: .request(fixture.firstNestedId)).filter { $0.scripts.runs(.preRequest) }.map(\.name) == ["Users"])
    }

    @Test func theSwitchIsOneUndoStep() {
        let fixture = CollectionFixture()
        fixture.appState.setScripts(of: .folder(fixture.folderId), to: ScriptSet(preRequest: "f", isEnabled: false))

        fixture.perform {
            fixture.appState.setScriptsEnabled(of: .folder(fixture.folderId), true, undoWith: fixture.registrar)
        }
        #expect(fixture.appState.scripts(of: .folder(fixture.folderId))?.isEnabled == true)

        fixture.undoManager.undo()
        #expect(fixture.appState.scripts(of: .folder(fixture.folderId)) == ScriptSet(preRequest: "f", isEnabled: false))
    }

    @Test func switchedOffScriptsTravelWithTheirFolder() {
        let fixture = CollectionFixture()
        fixture.appState.setScripts(of: .folder(fixture.folderId), to: ScriptSet(preRequest: "f", isEnabled: false))

        fixture.appState.moveItem(fixture.folderId, to: .collection(fixture.otherCollectionId, index: 0))
        #expect(fixture.appState.scripts(of: .folder(fixture.folderId))?.isEnabled == false)
        #expect(fixture.appState.scriptChain(for: fixture.appState.requests[fixture.firstNestedId]!).isEmpty)
    }
}

@MainActor
struct MCPScriptToolsTests {
    @Test func setAndGetScripts() async throws {
        let fixture = await MCPFixture()
        let id = fixture.topLevelRequest.id.uuidString

        let set = await fixture.call("set_scripts", ["requestId": .string(id), "postResponse": "test('ok', () => {});"])
        #expect(!set.isError)
        #expect(fixture.appState.requests[fixture.topLevelRequest.id]?.scripts.postResponse == "test('ok', () => {});")
        // Left enabled, but not approved: the note says so.
        #expect(set.structured["enabled"]?.boolValue == true)
        #expect(set.structured["note"] != nil)

        let get = await fixture.call("get_scripts", ["requestId": .string(id)])
        #expect(get.structured["postResponse"]?.stringValue == "test('ok', () => {});")
        #expect(get.structured["enabled"]?.boolValue == true)
        #expect(get.structured["inherited"]?.arrayValue?.count == 1)

        let list = await fixture.call("list_requests")
        let entry = list.structured["requests"]?.arrayValue?.first { $0["id"]?.stringValue == id }
        #expect(entry?["hasScripts"]?.boolValue == true)
    }

    @Test func partialUpdatesKeepTheOtherScript() async {
        let fixture = await MCPFixture()
        let id = fixture.draft.id
        fixture.appState.setScripts(of: .request(id), to: ScriptSet(preRequest: "a", postResponse: "b"))

        _ = await fixture.call("set_scripts", ["requestId": .string(id.uuidString), "preRequest": ""])
        #expect(fixture.appState.requests[id]?.scripts.preRequest == "")
        #expect(fixture.appState.requests[id]?.scripts.postResponse == "b")
    }

    @Test func syntaxErrorsAreRejectedWithTheirLine() async {
        let fixture = await MCPFixture()
        let result = await fixture.call("set_scripts", ["requestId": .string(fixture.draft.id.uuidString), "preRequest": "let x = 1;\nlet = = 2;"])
        #expect(result.isError)
        #expect(result.text.contains("line 2"))
        #expect(fixture.appState.requests[fixture.draft.id]?.scripts.isEmpty == true)
    }

    @Test func needsExactlyOneTarget() async {
        let fixture = await MCPFixture()
        let none = await fixture.call("get_scripts")
        #expect(none.isError)
        let collectionId = fixture.workspace.collections[0].id.uuidString
        let both = await fixture.call("get_scripts", ["requestId": .string(fixture.draft.id.uuidString), "collectionId": .string(collectionId)])
        #expect(both.isError)
    }

    @Test func agentWrittenScriptsDontRunUntilAllowed() async {
        let fixture = await MCPFixture()
        let request = fixture.topLevelRequest

        _ = await fixture.call("set_scripts", ["requestId": .string(request.id.uuidString), "preRequest": "console.log(1)"])
        #expect(fixture.appState.requests[request.id]?.scripts.isEnabled == true)
        #expect(fixture.appState.scriptChain(for: fixture.appState.requests[request.id]!).isEmpty)

        fixture.appState.approveScripts(of: .request(request.id))
        #expect(fixture.appState.scriptChain(for: fixture.appState.requests[request.id]!).preRequest.count == 1)

        // Rewriting the same script keeps it allowed; changing it needs allowing again.
        _ = await fixture.call("set_scripts", ["requestId": .string(request.id.uuidString), "preRequest": "console.log(1)"])
        #expect(fixture.appState.scriptChain(for: fixture.appState.requests[request.id]!).preRequest.count == 1)
        _ = await fixture.call("set_scripts", ["requestId": .string(request.id.uuidString), "preRequest": "console.log(2)"])
        #expect(fixture.appState.scriptChain(for: fixture.appState.requests[request.id]!).isEmpty)
    }

    @Test func onlyTheWrittenLevelNeedsAllowing() async throws {
        let fixture = await MCPFixture()
        let collection = fixture.workspace.collections[0]
        let folderId = try #require(collection.items.first { $0.isFolder }?.id)
        fixture.appState.setScripts(of: .collection(collection.id), to: ScriptSet(preRequest: "c"))
        fixture.appState.approveScripts(of: .collection(collection.id))

        _ = await fixture.call("set_scripts", ["folderId": .string(folderId.uuidString), "postResponse": "test('t', () => {})"])
        #expect(fixture.appState.unapprovedPhases(of: .folder(folderId)) == [.postResponse])
        #expect(fixture.appState.unapprovedPhases(of: .collection(collection.id)).isEmpty)
    }

    @Test func clearingScriptsDoesntTurnThemOff() async {
        let fixture = await MCPFixture()
        let id = fixture.draft.id
        fixture.appState.setScripts(of: .request(id), to: ScriptSet(preRequest: "a"))

        _ = await fixture.call("set_scripts", ["requestId": .string(id.uuidString), "preRequest": ""])
        #expect(fixture.appState.requests[id]?.scripts.isEnabled == true)
    }
}
