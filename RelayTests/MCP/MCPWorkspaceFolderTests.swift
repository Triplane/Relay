import Foundation
import Testing
@testable import Relay

/// MCP and workspace folders: where each workspace lives, read-only workspaces refusing changes,
/// and secret variables.
@MainActor
struct MCPWorkspaceFolderTests {
    private func workspaceEntry(_ result: MCPToolResult, id: UUID) -> JSONValue? {
        guard case .array(let workspaces)? = result.structured["workspaces"] else { return nil }
        return workspaces.first { $0["id"] == .string(id.uuidString) }
    }

    @Test func reportsLocationAndReadOnly() async throws {
        let fixture = await MCPFixture()
        fixture.appState.workspaceFolders[fixture.otherWorkspace.id] = WorkspaceFolderRecord(bookmark: Data(), path: "/tmp/repo/relay", name: "Other")
        fixture.appState.workspaceFileIssues[fixture.otherWorkspace.id] = [WorkspaceFileIssue(path: "collections/a/b.json", message: "has unresolved merge conflicts")]

        let list = await fixture.call("list_requests")
        let main = try #require(workspaceEntry(list, id: fixture.workspace.id))
        #expect(main["location"] == "relay")
        #expect(main["readOnly"] == false)
        #expect(main["unavailable"] == nil)
        let other = try #require(workspaceEntry(list, id: fixture.otherWorkspace.id))
        #expect(other["location"] == "/tmp/repo/relay")
        #expect(other["readOnly"] == true)

        let active = await fixture.call("get_active_workspace")
        #expect(active.structured["location"] == "relay")
        #expect(active.structured["readOnly"] == false)
    }

    @Test func reportsUnavailableWorkspaces() async throws {
        let fixture = await MCPFixture()
        fixture.appState.unavailableWorkspaces[fixture.otherWorkspace.id] = .newerFormat

        let list = await fixture.call("list_requests")
        let other = try #require(workspaceEntry(list, id: fixture.otherWorkspace.id))
        #expect(other["readOnly"] == true)
        #expect(other["unavailable"] == .string(WorkspaceUnavailability.newerFormat.message))
    }

    @Test func readOnlyWorkspacesRefuseChanges() async throws {
        let fixture = await MCPFixture()
        let id = fixture.workspace.id
        fixture.appState.workspaceFileIssues[id] = [WorkspaceFileIssue(path: "collections/api/collection.json", message: "isn't valid JSON")]
        let collectionId = try #require(fixture.workspace.collections.first?.id)

        let scripts = await fixture.call("set_scripts", [
            "requestId": .string(fixture.topLevelRequest.id.uuidString),
            "preRequest": "pm.variables.set('a', '1')"
        ])
        #expect(scripts.isError)
        #expect(scripts.text.contains("read-only"))
        #expect(fixture.appState.requests[fixture.topLevelRequest.id]?.scripts.preRequest == "")

        let collectionScripts = await fixture.call("set_scripts", [
            "collectionId": .string(collectionId.uuidString),
            "preRequest": "console.log(1)"
        ])
        #expect(collectionScripts.isError)

        let environment = #"{"name": "Dev", "values": [{"key": "host", "value": "dev", "enabled": true}], "_postman_variable_scope": "environment"}"#
        let imported = await fixture.call("import_collection", ["content": .string(environment), "workspaceId": .string(id.uuidString)])
        #expect(imported.isError)
        #expect(fixture.appState.workspace(withId: id)?.environments.isEmpty == true)

        let spec = #"{"openapi": "3.0.0", "info": {"title": "T", "version": "1"}, "paths": {"/a": {"get": {}}}}"#
        let collection = await fixture.call("import_collection", [
            "content": .string(spec), "workspaceId": .string(id.uuidString), "destination": "existingWorkspace"
        ])
        #expect(collection.isError)
        #expect(fixture.appState.workspace(withId: id)?.collections.count == 1)

        // Drafts are never read-only, whichever workspace they're tied to.
        let draftScripts = await fixture.call("set_scripts", [
            "requestId": .string(fixture.draft.id.uuidString),
            "preRequest": "console.log(1)"
        ])
        #expect(!draftScripts.isError)
        let draft = await fixture.call("add_draft", ["url": "https://example.com", "workspaceId": .string(id.uuidString)])
        #expect(!draft.isError)
    }

    @Test func scriptsWrittenHereAreNotApproved() async {
        let fixture = await MCPFixture()

        let result = await fixture.call("set_scripts", [
            "requestId": .string(fixture.topLevelRequest.id.uuidString),
            "preRequest": "console.log('hi')"
        ])

        #expect(!result.isError)
        #expect(result.structured["enabled"] == true)
        #expect(result.structured["approved"] == false)
        #expect(result.text.contains("Allow"))
        #expect(fixture.appState.requests[fixture.topLevelRequest.id]?.scripts.isEnabled == true)
        #expect(fixture.appState.scriptChain(for: fixture.appState.requests[fixture.topLevelRequest.id]!).isEmpty)
    }

    @Test func postmanSecretEnvironmentVariablesStaySecret() async throws {
        let fixture = await MCPFixture()
        let content = #"{"name": "Dev", "values": [{"key": "token", "value": "abc", "type": "secret", "enabled": true}, {"key": "host", "value": "dev", "enabled": true}], "_postman_variable_scope": "environment"}"#

        let result = await fixture.call("import_collection", ["content": .string(content), "workspaceId": .string(fixture.workspace.id.uuidString)])

        #expect(!result.isError)
        #expect(result.structured["secretVariables"] == ["token"])
        let environment = try #require(fixture.appState.workspace(withId: fixture.workspace.id)?.environments.first)
        let token = try #require(environment.variables.first { $0.key == "token" })
        #expect(token.secret)
        // MCP still sees the value through AppState.
        #expect(token.value == "abc")
        #expect(environment.variables.first { $0.key == "host" }?.secret == false)
    }
}
