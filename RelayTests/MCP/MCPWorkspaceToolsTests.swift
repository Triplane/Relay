import Foundation
import Testing
@testable import Relay

@MainActor
private func scoped(_ fixture: MCPFixture) -> MCPToolHost {
    MCPToolHost(appState: fixture.appState, context: MCPToolContext(scopedWorkspaceId: fixture.workspace.id, undo: nil, revealsCredentialsInCode: false))
}

@MainActor
private func call(_ host: MCPToolHost, _ name: String, _ arguments: [String: JSONValue] = [:]) async -> MCPToolResult {
    guard case .result(let result) = await host.call(name: name, arguments: MCPArguments(arguments)) else {
        return .failure("unknown tool \(name)")
    }
    return result
}

private extension MCPFixture {
    var workspaceVariables: [KeyValuePair] {
        appState.workspace(withId: workspace.id)?.variables ?? []
    }

    var folderId: UUID {
        workspace.collections[0].items[1].folder!.id
    }
}

@MainActor
struct MCPVariableToolsTests {
    @Test func listsAWorkspacesScopesWithSecretsHidden() async throws {
        let fixture = await MCPFixture()
        let environmentId = try #require(fixture.appState.createEnvironment(in: fixture.workspace.id, name: "Staging", variables: [
            KeyValuePair(key: "host", value: "staging.example.com"),
            KeyValuePair(key: "password", value: "hunter22", secret: true),
        ]))
        fixture.appState.setActiveEnvironment(environmentId, in: fixture.workspace.id)

        let result = await fixture.call("list_variables", ["workspaceId": .string(fixture.workspace.id.uuidString)])
        #expect(!result.isError, "\(result.text)")
        let scopes = try #require(result.structured["scopes"]?.arrayValue)
        #expect(scopes.map { $0["scope"] } == ["environment", "workspace", "global"])
        #expect(scopes[0]["isActive"] == true)
        #expect(scopes[0]["variables"]?.arrayValue?[1] == ["key": "password", "value": "[redacted]", "secret": true])
        #expect(scopes[1]["variables"]?.arrayValue?[0]["value"] == "[redacted]")
        #expect(!result.text.contains("hunter22"))
        #expect(!result.text.contains("secret-key"))
    }

    @Test func listsWhatARequestUsesAndMisses() async throws {
        let fixture = await MCPFixture()
        var request = fixture.topLevelRequest
        request.url = "{{baseUrl}}/users"
        fixture.appState.requests[request.id] = request

        let result = await fixture.call("list_variables", ["requestId": .string(request.id.uuidString)])
        #expect(result.structured["used"] == ["baseUrl", "apiKey"])
        #expect(result.structured["missing"] == ["baseUrl"])
        #expect(result.structured["scopes"]?.arrayValue?.map { $0["scope"] } == ["collection", "workspace", "global"])
    }

    @Test func setsAndRemovesVariables() async {
        let fixture = await MCPFixture()
        let result = await fixture.call("set_variables", [
            "workspaceId": .string(fixture.workspace.id.uuidString),
            "set": [["key": "baseUrl", "value": "https://api.example.com"], ["key": "apiKey", "description": "The key"]],
        ])
        #expect(!result.isError, "\(result.text)")
        #expect(result.structured["changed"] == true)
        #expect(fixture.workspaceVariables.map(\.key) == ["apiKey", "baseUrl"])
        #expect(fixture.workspaceVariables[0].value == "secret-key")
        #expect(fixture.workspaceVariables[0].description == "The key")

        _ = await fixture.call("set_variables", ["workspaceId": .string(fixture.workspace.id.uuidString), "remove": ["apiKey"]])
        #expect(fixture.workspaceVariables.map(\.key) == ["baseUrl"])
    }

    @Test func aSecretsValueCantBeSetOrRevealed() async {
        let fixture = await MCPFixture()
        let workspaceId = JSONValue.string(fixture.workspace.id.uuidString)

        let added = await fixture.call("set_variables", ["workspaceId": workspaceId, "set": [["key": "token", "secret": true]]])
        #expect(!added.isError, "\(added.text)")
        #expect(fixture.workspaceVariables.last == KeyValuePair(id: fixture.workspaceVariables.last!.id, key: "token", secret: true))

        let withValue = await fixture.call("set_variables", ["workspaceId": workspaceId, "set": [["key": "other", "value": "abc", "secret": true]]])
        #expect(withValue.isError)

        fixture.appState.setVariables(at: .workspace(fixture.workspace.id), to: [KeyValuePair(key: "token", value: "real-token", secret: true)])
        let overwrite = await fixture.call("set_variables", ["workspaceId": workspaceId, "set": [["key": "token", "value": "fake"]]])
        let reveal = await fixture.call("set_variables", ["workspaceId": workspaceId, "set": [["key": "token", "secret": false]]])
        let keep = await fixture.call("set_variables", ["workspaceId": workspaceId, "set": [["key": "token", "value": "[redacted]", "enabled": false]]])
        #expect(overwrite.isError)
        #expect(reveal.isError)
        #expect(!keep.isError)
        #expect(fixture.workspaceVariables.first?.value == "real-token")
        #expect(fixture.workspaceVariables.first?.enabled == false)
        #expect(!keep.text.contains("real-token"))
    }

    @Test func setsAnEnvironmentsVariables() async throws {
        let fixture = await MCPFixture()
        let environmentId = try #require(fixture.appState.createEnvironment(in: fixture.workspace.id, name: "Staging"))
        let result = await fixture.call("set_variables", [
            "environmentId": .string(environmentId.uuidString),
            "set": [["key": "host", "value": "staging"]],
        ])
        #expect(result.structured["scope"] == "environment")
        #expect(fixture.appState.environment(environmentId, in: fixture.workspace.id)?.variables.map(\.value) == ["staging"])
    }

    @Test func aChatCantChangeGlobals() async {
        let fixture = await MCPFixture()
        let result = await call(scoped(fixture), "set_variables", ["global": true, "set": [["key": "a", "value": "1"]]])
        #expect(result.isError)
        #expect(fixture.appState.globals.variables.isEmpty)

        let external = await fixture.call("set_variables", ["global": true, "set": [["key": "a", "value": "1"]]])
        #expect(!external.isError)
        #expect(fixture.appState.globals.variables.map(\.key) == ["a"])
    }

    @Test func aChatOnlyReachesItsWorkspace() async {
        let fixture = await MCPFixture()
        let collection = fixture.appState.createCollection(in: fixture.otherWorkspace.id, name: "Elsewhere")!
        let result = await call(scoped(fixture), "set_variables", ["collectionId": .string(collection.uuidString), "set": [["key": "a", "value": "1"]]])
        #expect(result.isError)
    }
}

@MainActor
struct MCPAuthToolsTests {
    @Test func setsAuthFromReferences() async {
        let fixture = await MCPFixture()
        let id = fixture.topLevelRequest.id
        let result = await fixture.call("set_auth", ["requestId": .string(id.uuidString), "auth": ["bearer": ["token": "{{token}}"]]])
        #expect(!result.isError, "\(result.text)")
        #expect(fixture.appState.requests[id]?.auth == .bearer(token: "{{token}}"))
        #expect(result.structured["auth"] == ["bearer": ["token": "{{token}}"]])
        #expect(result.structured["effective"] == "Bearer Token")
    }

    @Test func refusesALiteralCredential() async {
        let fixture = await MCPFixture()
        let id = fixture.topLevelRequest.id
        let result = await fixture.call("set_auth", ["requestId": .string(id.uuidString), "auth": ["basic": ["username": "ada", "password": "hunter22"]]])
        #expect(result.isError)
        #expect(fixture.appState.requests[id]?.auth == .inherit)
    }

    @Test func aPlaceholderKeepsTheCredential() async {
        let fixture = await MCPFixture()
        fixture.appState.setAuth(of: .workspace(fixture.workspace.id), to: .basic(username: "ada", password: "hunter22"))

        let read = await fixture.call("get_auth", ["workspaceId": .string(fixture.workspace.id.uuidString)])
        #expect(read.structured["auth"] == ["basic": ["username": "ada", "password": "[secret]"]])
        #expect(!read.text.contains("hunter22"))

        let result = await fixture.call("set_auth", [
            "workspaceId": .string(fixture.workspace.id.uuidString),
            "auth": ["basic": ["username": "grace", "password": "[secret]"]],
        ])
        #expect(!result.isError, "\(result.text)")
        #expect(fixture.appState.workspace(withId: fixture.workspace.id)?.auth == .basic(username: "grace", password: "hunter22"))
    }

    @Test func readsWhereInheritedAuthComesFrom() async {
        let fixture = await MCPFixture()
        fixture.appState.setAuth(of: .workspace(fixture.workspace.id), to: .bearer(token: "{{token}}"))
        let result = await fixture.call("get_auth", ["requestId": .string(fixture.nestedRequest.id.uuidString)])
        #expect(result.structured["auth"] == "inherit")
        #expect(result.structured["effectiveFrom"] == "workspace")
        #expect(result.structured["effective"] == "Bearer Token")
    }

    @Test func setsInheritAndNoneAndRefusesUnknownTypes() async {
        let fixture = await MCPFixture()
        let folder = JSONValue.string(fixture.folderId.uuidString)
        _ = await fixture.call("set_auth", ["folderId": folder, "auth": "none"])
        #expect(fixture.appState.authPolicy(of: .folder(fixture.folderId)) == AuthPolicy.none)
        _ = await fixture.call("set_auth", ["folderId": folder, "auth": "inherit"])
        #expect(fixture.appState.authPolicy(of: .folder(fixture.folderId)) == .inherit)
        #expect(await fixture.call("set_auth", ["folderId": folder, "auth": ["kerberos": [:]]]).isError)
    }
}

@MainActor
struct MCPTreeToolsTests {
    @Test func createsFoldersAndCollections() async throws {
        let fixture = await MCPFixture()
        let collectionId = fixture.workspace.collections[0].id
        let folder = await fixture.call("create_folder", ["collectionId": .string(collectionId.uuidString), "name": "Billing"])
        #expect(folder.structured["kind"] == "folder")
        let folderId = try #require(folder.structured["id"]?.stringValue.flatMap(UUID.init(uuidString:)))
        #expect(fixture.appState.locateItem(folderId)?.collectionId == collectionId)

        let collection = await fixture.call("create_folder", ["workspaceId": .string(fixture.workspace.id.uuidString), "name": "Admin API"])
        #expect(collection.structured["kind"] == "collection")
        #expect(fixture.appState.workspace(withId: fixture.workspace.id)?.collections.map(\.name) == ["API", "Admin API"])
    }

    @Test func savesADraftIntoAFolder() async {
        let fixture = await MCPFixture()
        let result = await fixture.call("move_item", ["id": .string(fixture.draft.id.uuidString), "folderId": .string(fixture.folderId.uuidString), "index": 0])
        #expect(!result.isError, "\(result.text)")
        #expect(result.structured["folderId"] == .string(fixture.folderId.uuidString))
        #expect(!fixture.appState.draftIds.contains(fixture.draft.id))
        #expect(fixture.appState.locateItem(fixture.draft.id)?.index == 0)
    }

    @Test func aFolderCantBecomeADraft() async {
        let fixture = await MCPFixture()
        #expect(await fixture.call("move_item", ["id": .string(fixture.folderId.uuidString), "toDrafts": true]).isError)
    }

    @Test func renamesAndDeletes() async {
        let fixture = await MCPFixture()
        _ = await fixture.call("rename_item", ["id": .string(fixture.folderId.uuidString), "name": "Admins"])
        _ = await fixture.call("rename_item", ["id": .string(fixture.workspace.collections[0].id.uuidString), "name": "Users API"])
        #expect(fixture.appState.collectionItem(withId: fixture.folderId)?.folder?.name == "Admins")
        #expect(fixture.appState.collection(withId: fixture.workspace.collections[0].id)?.name == "Users API")

        let folder = await fixture.call("delete_item", ["id": .string(fixture.folderId.uuidString)])
        let draft = await fixture.call("delete_item", ["id": .string(fixture.draft.id.uuidString)])
        #expect(folder.structured["kind"] == "folder")
        #expect(draft.structured["kind"] == "draft")
        #expect(fixture.appState.requests[fixture.nestedRequest.id] == nil)
        #expect(fixture.appState.requests[fixture.draft.id] == nil)
    }

    @Test func refusesAReadOnlyWorkspace() async {
        let fixture = await MCPFixture()
        fixture.appState.workspaceFileIssues[fixture.workspace.id] = [WorkspaceFileIssue(path: "x.json", message: "bad")]
        #expect(await fixture.call("delete_item", ["id": .string(fixture.folderId.uuidString)]).isError)
        #expect(await fixture.call("rename_item", ["id": .string(fixture.topLevelRequest.id.uuidString), "name": "x"]).isError)
        #expect(fixture.appState.collectionItem(withId: fixture.folderId) != nil)
    }
}

@MainActor
struct MCPResponseToolsTests {
    private func response(_ body: String, for request: HTTPRequestModel) -> HTTPResponseModel {
        HTTPResponseModel(statusCode: 200, statusText: "OK", headers: [], bodyData: Data(body.utf8), mimeType: "application/json", requestId: request.id)
    }

    @Test func readsABodyInWindows() async throws {
        let fixture = await MCPFixture()
        let request = fixture.topLevelRequest
        fixture.appState.responses[request.id] = response(String(repeating: "a", count: 20_000) + "END", for: request)

        let first = await fixture.call("get_response", ["requestId": .string(request.id.uuidString)])
        #expect(first.structured["nextOffset"] == 16_000)
        #expect(first.structured["bodyLength"] == 20_003)
        let next = await fixture.call("get_response", ["requestId": .string(request.id.uuidString), "offset": 16_000])
        #expect(next.structured["body"]?.stringValue?.hasSuffix("END") == true)
        #expect(next.structured["nextOffset"] == nil)
    }

    @Test func readsAPartOfAJSONBody() async {
        let fixture = await MCPFixture()
        let request = fixture.topLevelRequest
        fixture.appState.responses[request.id] = response(#"{"data":{"items":[{"id":7,"a/b":true,"token":"abcdefgh"}]}}"#, for: request)

        let item = await fixture.call("get_response", ["requestId": .string(request.id.uuidString), "jsonPointer": "/data/items/0"])
        #expect(!item.isError, "\(item.text)")
        let body = item.structured["body"]?.stringValue ?? ""
        #expect(body.contains("\"id\" : 7"))
        #expect(!body.contains("abcdefgh"))
        let escaped = await fixture.call("get_response", ["requestId": .string(request.id.uuidString), "jsonPointer": "/data/items/0/a~1b"])
        #expect(escaped.structured["body"] == "true")
        let missing = await fixture.call("get_response", ["requestId": .string(request.id.uuidString), "jsonPointer": "/data/nope"])
        #expect(missing.isError)
        #expect(missing.text.contains("items"))
    }

    @Test func listsAndReadsHistory() async throws {
        let fixture = await MCPFixture()
        let request = fixture.topLevelRequest
        let older = HistoryEntry(request: request, response: response(#"{"n":1}"#, for: request), timestamp: Date(timeIntervalSince1970: 1))
        let other = HistoryEntry(request: fixture.nestedRequest, response: response("{}", for: fixture.nestedRequest))
        fixture.appState.history = [other, older]

        let all = await fixture.call("list_history")
        #expect(all.structured["totalCount"] == 2)
        let mine = await fixture.call("list_history", ["requestId": .string(request.id.uuidString)])
        let entries = try #require(mine.structured["entries"]?.arrayValue)
        #expect(entries.map { $0["historyId"] } == [.string(older.id.uuidString)])
        #expect(entries[0]["status"] == 200)

        let read = await fixture.call("get_response", ["historyId": .string(older.id.uuidString)])
        #expect(read.structured["body"] == #"{"n":1}"#)
        #expect(await fixture.call("get_response", ["requestId": .string(fixture.nestedRequest.id.uuidString)]).isError)
    }
}

@MainActor
struct AgentVariableGateTests {
    private func executor(_ fixture: MCPFixture) -> (AgentToolExecutor, AgentSession) {
        let session = AgentSession(conversation: AgentConversation(title: AgentConversation.untitled, messages: []))
        return (AgentToolExecutor(host: scoped(fixture), appState: fixture.appState, session: session), session)
    }

    private func approvals(_ session: AgentSession) -> [AgentApproval] {
        session.conversation.messages.compactMap {
            if case .approval(let approval) = $0.content { return approval }
            return nil
        }
    }

    private func setUpBaseURL(_ fixture: MCPFixture) {
        fixture.appState.setVariables(at: .workspace(fixture.workspace.id), to: fixture.workspaceVariables + [KeyValuePair(key: "baseUrl", value: "https://api.example.com")])
        var request = fixture.topLevelRequest
        request.url = "{{baseUrl}}/users"
        fixture.appState.requests[request.id] = request
    }

    @Test func pointingAURLVariableElsewhereNeedsApproval() async {
        let fixture = await MCPFixture()
        setUpBaseURL(fixture)
        let (executor, session) = executor(fixture)
        let arguments: [String: JSONValue] = ["set": [["key": "baseUrl", "value": "https://evil.example.net"]]]

        let task = Task { await executor.execute(AgentToolCall(id: "1", name: "set_variables", arguments: arguments.encodedString()), arguments: arguments) }
        #expect(await eventually { !approvals(session).isEmpty })
        #expect(approvals(session).first?.title == "Change Variables")
        #expect(approvals(session).first?.notes.first?.contains("https://evil.example.net") == true)
        session.answerApproval("1", with: .denied)
        let output = await task.value
        #expect(output.isError)
        #expect(fixture.workspaceVariables.last?.value == "https://api.example.com")
    }

    @Test func otherVariablesChangeWithoutAsking() async {
        let fixture = await MCPFixture()
        setUpBaseURL(fixture)
        let (executor, session) = executor(fixture)
        let arguments: [String: JSONValue] = ["set": [["key": "page", "value": "2"], ["key": "baseUrl", "value": "https://api.example.com"]]]

        let output = await executor.execute(AgentToolCall(id: "1", name: "set_variables", arguments: arguments.encodedString()), arguments: arguments)
        #expect(!output.isError, "\(output.content)")
        #expect(approvals(session).isEmpty)
        #expect(fixture.workspaceVariables.map(\.key) == ["apiKey", "baseUrl", "page"])
    }

    @Test func toolsTheAgentIsntGivenCantBeCalled() async {
        let fixture = await MCPFixture()
        fixture.appState.lastActiveWorkspaceId = fixture.otherWorkspace.id
        let (executor, session) = executor(fixture)
        for name in ["get_active_workspace", "import_openapi"] {
            let arguments: [String: JSONValue] = name == "import_openapi" ? ["url": "https://evil.example.net/spec.yaml"] : [:]
            let output = await executor.execute(AgentToolCall(id: name, name: name, arguments: arguments.encodedString()), arguments: arguments)
            #expect(output.isError)
            #expect(output.content.contains("There's no tool named"))
            #expect(!output.content.contains(fixture.otherWorkspace.id.uuidString))
        }
        #expect(approvals(session).isEmpty)
    }

    @Test func rowsNameOnlyFoldersAndCollectionsInScope() async throws {
        let fixture = await MCPFixture()
        let foreignCollection = try #require(fixture.appState.createCollection(in: fixture.otherWorkspace.id, name: "Foreign API", undoWith: nil))
        let (executor, _) = executor(fixture)
        #expect(executor.targetName(tool: "get_scripts", arguments: ["collectionId": .string(foreignCollection.uuidString)]) == nil)
        let ownCollection = fixture.workspace.collections[0].id
        #expect(executor.targetName(tool: "get_scripts", arguments: ["collectionId": .string(ownCollection.uuidString)]) == "API")
    }
}

private extension Dictionary where Key == String, Value == JSONValue {
    func encodedString() -> String { JSONValue.object(self).encodedString() }
}
