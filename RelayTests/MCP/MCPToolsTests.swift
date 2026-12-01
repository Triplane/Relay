import Foundation
import Testing
@testable import Relay

@MainActor
struct MCPToolsTests {
    private func sampleGenerator(id: String, output: String = "req.method + ' ' + req.url") -> String {
        """
        var manifest = { id: '\(id)', name: 'Sample \(id)', group: 'Custom', language: 'plaintext', fileExtension: 'txt', order: 900 };
        function generate(req, r) { return \(output); }
        """
    }

    // MARK: - Guards

    @Test func refusesToRunBeforeDataHasLoaded() async {
        let fixture = await MCPFixture()
        fixture.appState.hasLoadedFromDisk = false

        let result = await fixture.call("add_draft", ["url": "https://example.com"])

        #expect(result.isError)
        #expect(fixture.appState.draftIds == [fixture.draft.id])
    }

    @Test func unknownToolsAreReportedAsSuch() async {
        let fixture = await MCPFixture()
        #expect(await fixture.host.call(name: "nope", arguments: MCPArguments()) == .unknownTool)
    }

    // MARK: - list_requests

    @Test func listsCollectionRequestsWithTheirPathAndDrafts() async throws {
        let fixture = await MCPFixture()

        let result = await fixture.call("list_requests")
        let requests = try #require(result.structured["requests"]?.arrayValue)

        #expect(!result.isError)
        #expect(requests.count == 3)
        #expect(requests[0]["id"] == .string(fixture.topLevelRequest.id.uuidString))
        #expect(requests[0]["path"] == ["API"])
        #expect(requests[1]["id"] == .string(fixture.nestedRequest.id.uuidString))
        #expect(requests[1]["path"] == ["API", "Admin"])
        #expect(requests[1]["method"] == "POST")
        #expect(requests[2]["isDraft"] == true)
        #expect(requests[2]["name"] == "example.com/draft")
        #expect(result.structured["workspaces"]?.arrayValue?.first?["isCurrent"] == true)
    }

    @Test func listsFolderIdsAndEveryFolder() async throws {
        let fixture = await MCPFixture()
        let folderId = try #require(fixture.workspace.collections[0].items[1].folder?.id)

        let result = await fixture.call("list_requests")
        let requests = try #require(result.structured["requests"]?.arrayValue)
        #expect(requests[0]["folderId"] == nil)
        #expect(requests[1]["folderId"] == .string(folderId.uuidString))

        let collections = try #require(result.structured["collections"]?.arrayValue)
        #expect(collections.count == 1)
        #expect(collections[0]["id"] == .string(fixture.workspace.collections[0].id.uuidString))
        #expect(collections[0]["workspaceId"] == .string(fixture.workspace.id.uuidString))
        #expect(collections[0]["folders"] == [["id": .string(folderId.uuidString), "name": "Admin", "path": ["API", "Admin"]]])
    }

    @Test func listRequestsFiltersByWorkspaceAndDrafts() async throws {
        let fixture = await MCPFixture()

        let withoutDrafts = await fixture.call("list_requests", ["includeDrafts": false])
        #expect(withoutDrafts.structured["requests"]?.arrayValue?.count == 2)

        let other = await fixture.call("list_requests", ["workspaceId": .string(fixture.otherWorkspace.id.uuidString)])
        #expect(other.structured["requests"]?.arrayValue?.isEmpty == true)

        let unknown = await fixture.call("list_requests", ["workspaceId": .string(UUID().uuidString)])
        #expect(unknown.isError)
        #expect(unknown.text.contains("Main"))

        let invalid = await fixture.call("list_requests", ["workspaceId": "not-a-uuid"])
        #expect(invalid.isError)
    }

    // MARK: - add_draft

    @Test func addDraftWithoutAWorkspaceBuildsAnUnassignedDraft() async throws {
        let fixture = await MCPFixture()

        let result = await fixture.call("add_draft", [
            "url": "https://api.example.com/search?q=relay&page=2",
            "name": "Search",
            "method": "put",
            "headers": [["key": "Accept", "value": "application/json"], ["key": "X-Off", "value": "1", "enabled": false]],
            "queryParams": [["key": "sort", "value": "asc"]],
            "body": ["type": "json", "content": ["name": "Relay"]]
        ])

        #expect(!result.isError)
        let draftId = try #require(result.structured["draftId"]?.stringValue.flatMap(UUID.init(uuidString:)))
        let draft = try #require(fixture.appState.requests[draftId])

        #expect(fixture.appState.draftIds == [fixture.draft.id, draftId])
        #expect(draft.workspaceId == HTTPRequestModel.unassignedWorkspaceId)
        #expect(result.structured["workspaceId"] == .null)
        #expect(draft.name == "Search")
        #expect(draft.method == .put)
        #expect(draft.url == "https://api.example.com/search")
        #expect(draft.queryParams.map(\.key) == ["q", "page", "sort"])
        #expect(draft.headers.map(\.enabled) == [true, false])
        #expect(draft.auth == .inherit)
        guard case .json(let json) = draft.body else {
            Issue.record("expected a JSON body")
            return
        }
        #expect(json.contains("\"name\" : \"Relay\""))
    }

    @Test func addDraftSupportsEveryBodyType() async throws {
        let fixture = await MCPFixture()

        func body(_ value: JSONValue) async throws -> RequestBody {
            let result = await fixture.call("add_draft", ["url": "https://example.com", "body": value])
            let id = try #require(result.structured["draftId"]?.stringValue.flatMap(UUID.init(uuidString:)))
            return try #require(fixture.appState.requests[id]?.body)
        }

        #expect(try await body(["type": "none"]) == .none)
        #expect(try await body(["type": "json", "content": "{\"a\":1}"]) == .json("{\"a\":1}"))
        #expect(try await body(["type": "raw", "content": "<x/>", "contentType": "application/xml"]) == .raw("<x/>", contentType: "application/xml"))
        #expect(try await body(["type": "raw", "content": "hi"]) == .raw("hi", contentType: "text/plain"))

        guard case .formURLEncoded(let fields) = try await body(["type": "formUrlEncoded", "fields": [["key": "a", "value": "1"]]]) else {
            Issue.record("expected a form body")
            return
        }
        #expect(fields.map(\.key) == ["a"])

        guard case .multipartFormData(let parts) = try await body(["type": "multipart", "parts": [["name": "file", "value": "/tmp/x", "isFile": true]]]) else {
            Issue.record("expected a multipart body")
            return
        }
        #expect(parts.first?.isFile == true)
        #expect(parts.first?.enabled == true)

        guard case .multipartFormData(let disabledParts) = try await body(["type": "multipart", "parts": [["name": "a", "enabled": false]]]) else {
            Issue.record("expected a multipart body")
            return
        }
        #expect(disabledParts.first?.enabled == false)
    }

    @Test func addDraftDefaultsToPostWithABodyAndWarnsWhenOverridden() async throws {
        let fixture = await MCPFixture()

        let implicit = await fixture.call("add_draft", ["url": "https://example.com", "body": ["type": "raw", "content": "x"]])
        #expect(implicit.structured["method"] == "POST")
        #expect(implicit.structured["warnings"]?.arrayValue?.isEmpty == true)

        let explicitGet = await fixture.call("add_draft", ["url": "https://example.com", "method": "GET", "body": ["type": "raw", "content": "x"]])
        #expect(explicitGet.structured["method"] == "POST")
        #expect(explicitGet.structured["warnings"]?.arrayValue?.count == 1)
    }

    @Test func addDraftAcceptsCustomMethods() async throws {
        let fixture = await MCPFixture()

        let result = await fixture.call("add_draft", [
            "url": "https://dav.example.com/files/",
            "method": "propfind",
            "body": ["type": "raw", "content": "<propfind/>", "contentType": "application/xml"]
        ])

        #expect(!result.isError)
        #expect(result.structured["method"] == "PROPFIND")
        #expect(result.structured["warnings"]?.arrayValue?.isEmpty == true)
        let draftId = try #require(result.structured["draftId"]?.stringValue.flatMap(UUID.init(uuidString:)))
        #expect(fixture.appState.requests[draftId]?.method.rawValue == "PROPFIND")
    }

    @Test func addDraftRejectsBadArguments() async {
        let fixture = await MCPFixture()

        #expect(await fixture.call("add_draft").isError)
        #expect(await fixture.call("add_draft", ["url": "  "]).isError)
        #expect(await fixture.call("add_draft", ["url": "https://x", "method": "NOT A METHOD"]).isError)
        #expect(await fixture.call("add_draft", ["url": "https://x", "method": "CONNECT"]).isError)
        #expect(await fixture.call("add_draft", ["url": "https://x", "body": ["type": "xml"]]).isError)
        #expect(await fixture.call("add_draft", ["url": "https://x", "headers": ["nope"]]).isError)
        #expect(await fixture.call("add_draft", ["url": "https://x", "workspaceId": .string(UUID().uuidString)]).isError)
        #expect(fixture.appState.draftIds == [fixture.draft.id])
    }

    @Test func addDraftCanTargetAnotherWorkspace() async throws {
        let fixture = await MCPFixture()
        let result = await fixture.call("add_draft", ["url": "https://x", "workspaceId": .string(fixture.otherWorkspace.id.uuidString)])
        #expect(result.structured["workspaceId"] == .string(fixture.otherWorkspace.id.uuidString))
        #expect(result.structured["workspaceName"] == "Other")

        let unknown = await fixture.call("add_draft", ["url": "https://x", "workspaceId": .string(UUID().uuidString)])
        #expect(unknown.isError)
    }

    @Test func listRequestsShowsUnassignedDraftsOnlyWithoutAFilter() async throws {
        let fixture = await MCPFixture()
        let added = await fixture.call("add_draft", ["url": "https://unassigned.example"])
        let draftId = try #require(added.structured["draftId"]?.stringValue)

        let all = await fixture.call("list_requests")
        let entry = try #require(all.structured["requests"]?.arrayValue?.first { $0["id"]?.stringValue == draftId })
        #expect(entry["workspaceId"] == .null)
        #expect(entry["workspaceName"] == .null)

        let filtered = await fixture.call("list_requests", ["workspaceId": .string(fixture.workspace.id.uuidString)])
        let ids = filtered.structured["requests"]?.arrayValue?.compactMap { $0["id"]?.stringValue } ?? []
        #expect(!ids.contains(draftId))
        #expect(ids.contains(fixture.draft.id.uuidString))
    }

    // MARK: - get_active_workspace

    @Test func getActiveWorkspaceReturnsTheLastActiveWindowsWorkspace() async throws {
        let fixture = await MCPFixture()
        fixture.appState.lastActiveWorkspaceId = fixture.otherWorkspace.id

        let result = await fixture.call("get_active_workspace")
        #expect(!result.isError)
        #expect(result.structured["workspaceId"] == .string(fixture.otherWorkspace.id.uuidString))
        #expect(result.structured["name"] == "Other")
        #expect(result.structured["workspaceCount"] == 2)
        #expect(result.structured["isFallback"] == false)

        let list = await fixture.call("list_requests")
        let current = list.structured["workspaces"]?.arrayValue?.filter { $0["isCurrent"] == true }.compactMap { $0["id"]?.stringValue }
        #expect(current == [fixture.otherWorkspace.id.uuidString])

        // Once that workspace is gone, the first one stands in.
        fixture.appState.deleteWorkspace(fixture.otherWorkspace, restoringSelectionIn: nil)
        let fallback = await fixture.call("get_active_workspace")
        #expect(fallback.structured["workspaceId"] == .string(fixture.workspace.id.uuidString))
        #expect(fallback.structured["isFallback"] == true)
    }

    // MARK: - add_draft_from_curl

    @Test func addDraftFromCurlParsesTheCommand() async throws {
        let fixture = await MCPFixture()

        let result = await fixture.call("add_draft_from_curl", [
            "command": "curl -X POST https://api.example.com/items -H 'Content-Type: application/json' -d '{\"a\":1}'",
            "name": "Imported"
        ])

        #expect(!result.isError)
        let draftId = try #require(result.structured["draftId"]?.stringValue.flatMap(UUID.init(uuidString:)))
        let draft = try #require(fixture.appState.requests[draftId])
        #expect(draft.name == "Imported")
        #expect(draft.method == .post)
        #expect(draft.url == "https://api.example.com/items")
        #expect(fixture.appState.isDraft(draftId))
    }

    @Test func addDraftTakesRequestSettings() async throws {
        let fixture = await MCPFixture()

        let result = await fixture.call("add_draft", [
            "url": "https://self-signed.example.com",
            "settings": ["timeout": 5, "followsRedirects": false, "verifiesCertificates": false]
        ])
        #expect(!result.isError)
        let draftId = try #require(result.structured["draftId"]?.stringValue.flatMap(UUID.init(uuidString:)))
        #expect(fixture.appState.requests[draftId]?.settings == RequestSettings(timeout: 5, followsRedirects: false, verifiesCertificates: false))

        let invalid = await fixture.call("add_draft", ["url": "https://example.com", "settings": ["maximumRedirects": 0]])
        #expect(invalid.isError)
        let wrongType = await fixture.call("add_draft", ["url": "https://example.com", "settings": ["timeout": "soon"]])
        #expect(wrongType.isError)
    }

    @Test func updateRequestSetsOnlyTheSettingsGiven() async {
        let fixture = await MCPFixture()
        let id = fixture.topLevelRequest.id
        _ = await fixture.call("update_request", ["requestId": .string(id.uuidString), "settings": ["timeout": 5]])
        let result = await fixture.call("update_request", ["requestId": .string(id.uuidString), "settings": ["usesProxy": false]])
        #expect(!result.isError, "\(result.text)")
        #expect(fixture.appState.requests[id]?.settings == RequestSettings(timeout: 5, usesProxy: false))
    }

    @Test func addDraftFromCurlPassesOnWarningsAndErrors() async {
        let fixture = await MCPFixture()

        let warned = await fixture.call("add_draft_from_curl", ["command": "curl --compressed https://example.com"])
        #expect(!warned.isError)
        #expect(warned.structured["warnings"]?.arrayValue?.isEmpty == false)

        let invalid = await fixture.call("add_draft_from_curl", ["command": "wget https://example.com"])
        #expect(invalid.isError)
    }

    // MARK: - import_openapi

    private static let openAPISpec = """
    openapi: 3.0.0
    info: { title: Widgets, version: '1' }
    servers: [{ url: https://widgets.example.com }]
    paths:
      /widgets:
        get: { tags: [widgets], summary: List widgets }
        post: { tags: [widgets], summary: Create widget }
      /health:
        get: { summary: Health }
    """

    @Test func importOpenAPICreatesANewWorkspaceWithoutSwitchingToIt() async throws {
        let fixture = await MCPFixture()

        let result = await fixture.call("import_openapi", ["spec": .string(Self.openAPISpec)])

        #expect(!result.isError)
        #expect(fixture.appState.lastActiveWorkspaceId == fixture.workspace.id)
        let workspaceId = try #require(result.structured["workspaceId"]?.stringValue.flatMap(UUID.init(uuidString:)))
        let workspace = try #require(fixture.appState.workspaces.first { $0.id == workspaceId })
        #expect(workspace.name == "Widgets")
        #expect(workspace.variables.first { $0.key == "baseUrl" }?.value == "https://widgets.example.com")
        #expect(workspace.collections.map(\.name) == ["Widgets"])
        #expect(result.structured["requestCount"] == 3)
        #expect(result.structured["folderCount"] == 1)
        #expect(fixture.appState.requests.values.filter { $0.workspaceId == workspaceId }.count == 3)
    }

    @Test func importOpenAPIAddsACollectionToAnExistingWorkspace() async throws {
        let fixture = await MCPFixture()

        let result = await fixture.call("import_openapi", [
            "spec": .string(Self.openAPISpec),
            "workspaceId": .string(fixture.workspace.id.uuidString),
            "name": "Widget API"
        ])

        #expect(!result.isError)
        #expect(result.structured["workspaceId"] == .string(fixture.workspace.id.uuidString))
        let workspace = try #require(fixture.appState.workspaces.first { $0.id == fixture.workspace.id })
        #expect(workspace.collections.map(\.name) == ["API", "Widget API"])
        #expect(workspace.variables.map(\.key) == ["apiKey"])
        #expect(workspace.collections.last?.variables.map(\.key).contains("baseUrl") == true)
        #expect(fixture.appState.workspaces.count == 2)
    }

    @Test func importOpenAPIRejectsBadArguments() async {
        let fixture = await MCPFixture()

        let neither = await fixture.call("import_openapi")
        #expect(neither.isError)

        let both = await fixture.call("import_openapi", ["spec": .string(Self.openAPISpec), "url": "https://example.com/spec.json"])
        #expect(both.isError)

        let fileURL = await fixture.call("import_openapi", ["url": "file:///etc/hosts"])
        #expect(fileURL.isError)

        let swagger = await fixture.call("import_openapi", ["spec": #"{"swagger": "2.0", "paths": {}}"#])
        #expect(swagger.isError)
        #expect(swagger.text.contains("Swagger 2.0"))

        let unknownWorkspace = await fixture.call("import_openapi", [
            "spec": .string(Self.openAPISpec),
            "workspaceId": .string(UUID().uuidString)
        ])
        #expect(unknownWorkspace.isError)
        #expect(fixture.appState.workspaces.count == 2)
    }

    // MARK: - import_collection

    private static let postmanCollection = #"""
    {
      "info": { "name": "Shop", "schema": "https://schema.getpostman.com/json/collection/v2.1.0/collection.json" },
      "item": [
        { "name": "Orders", "item": [
          { "name": "List orders", "request": { "method": "GET", "url": "{{baseUrl}}/orders" } },
          { "name": "Refunds", "item": [
            { "name": "Refund", "request": { "method": "POST", "url": "{{baseUrl}}/refunds" } }
          ] }
        ] }
      ],
      "variable": [{ "key": "baseUrl", "value": "https://shop.example.com" }]
    }
    """#

    @Test func importCollectionImportsAPostmanCollection() async throws {
        let fixture = await MCPFixture()

        let result = await fixture.call("import_collection", ["content": .string(Self.postmanCollection)])

        #expect(!result.isError)
        #expect(result.structured["format"] == "postman")
        #expect(result.structured["formatVersion"] == "2.1")
        #expect(result.structured["requestCount"] == 2)
        #expect(result.structured["folderCount"] == 2)
        #expect(result.structured["baseUrl"] == .null)
        #expect(fixture.appState.lastActiveWorkspaceId == fixture.workspace.id)
        let workspaceId = try #require(result.structured["workspaceId"]?.stringValue.flatMap(UUID.init(uuidString:)))
        let workspace = try #require(fixture.appState.workspaces.first { $0.id == workspaceId })
        #expect(workspace.name == "Shop")
        #expect(workspace.variables.map(\.key) == ["baseUrl"])
        guard let orders = workspace.collections.first?.items.first?.folder, orders.name == "Orders",
              orders.children.last?.folder?.name == "Refunds" else {
            Issue.record("Expected nested folders")
            return
        }
    }

    @Test func importCollectionAddsToAnExistingWorkspace() async throws {
        let fixture = await MCPFixture()

        let result = await fixture.call("import_collection", [
            "content": .string(Self.postmanCollection),
            "workspaceId": .string(fixture.workspace.id.uuidString)
        ])

        #expect(!result.isError)
        let workspace = try #require(fixture.appState.workspaces.first { $0.id == fixture.workspace.id })
        #expect(workspace.collections.map(\.name) == ["API", "Shop"])
        #expect(workspace.variables.map(\.key) == ["apiKey"])
        #expect(workspace.collections.last?.variables.map(\.key).contains("baseUrl") == true)
        #expect(result.structured["variableScope"] == "collection")
    }

    @Test func importCollectionImportsAnOpenCollectionWithItsEnvironments() async throws {
        let fixture = await MCPFixture()

        let result = await fixture.call("import_collection", [
            "content": .string(OpenCollectionImporterTests.sampleCollection),
            "format": "opencollection"
        ])

        #expect(!result.isError)
        #expect(result.structured["format"] == "opencollection")
        #expect(result.structured["formatVersion"] == "1.0.0")
        let workspaceId = try #require(result.structured["workspaceId"]?.stringValue.flatMap(UUID.init(uuidString:)))
        let workspace = try #require(fixture.appState.workspaces.first { $0.id == workspaceId })
        #expect(workspace.environments.map(\.name) == ["Local", "Production"])
        #expect(fixture.appState.activeEnvironmentIds[workspaceId] == workspace.environments[1].id)

        let mismatch = await fixture.call("import_collection", [
            "content": .string(OpenCollectionImporterTests.sampleCollection),
            "format": "postman"
        ])
        #expect(mismatch.isError)
        #expect(mismatch.text.contains("This is an OpenCollection, not a Postman collection."))
    }

    @Test func importCollectionAddsOpenCollectionEnvironmentsToAnExistingWorkspace() async throws {
        let fixture = await MCPFixture()

        let result = await fixture.call("import_collection", [
            "content": .string(OpenCollectionImporterTests.sampleCollection),
            "workspaceId": .string(fixture.workspace.id.uuidString)
        ])

        #expect(!result.isError)
        let workspace = try #require(fixture.appState.workspaces.first { $0.id == fixture.workspace.id })
        #expect(workspace.collections.map(\.name) == ["API", "Shop API"])
        #expect(workspace.environments.suffix(2).map(\.name) == ["Local", "Production"])
    }

    @Test func importIntoAnExistingWorkspaceNeedsAWorkspaceIdOnlyWhenThereAreSeveral() async throws {
        let fixture = await MCPFixture()

        let ambiguous = await fixture.call("import_collection", [
            "content": .string(Self.postmanCollection),
            "destination": "existingWorkspace"
        ])
        #expect(ambiguous.isError)
        #expect(ambiguous.text.contains("workspaceId"))
        #expect(fixture.appState.workspace(withId: fixture.workspace.id)?.collections.map(\.name) == ["API"])

        fixture.appState.deleteWorkspace(fixture.otherWorkspace, restoringSelectionIn: nil)
        let onlyOne = await fixture.call("import_collection", [
            "content": .string(Self.postmanCollection),
            "destination": "existingWorkspace"
        ])
        #expect(!onlyOne.isError)
        #expect(fixture.appState.workspace(withId: fixture.workspace.id)?.collections.map(\.name) == ["API", "Shop"])
    }

    @Test func importCollectionAlsoImportsOpenAPI() async {
        let fixture = await MCPFixture()

        let result = await fixture.call("import_collection", ["content": .string(Self.openAPISpec)])

        #expect(!result.isError)
        #expect(result.structured["format"] == "openapi")
        #expect(result.structured["requestCount"] == 3)
    }

    @Test func importOpenAPIPointsPostmanCollectionsElsewhere() async {
        let fixture = await MCPFixture()

        let result = await fixture.call("import_openapi", ["spec": .string(Self.postmanCollection)])

        #expect(result.isError)
        #expect(result.text.contains("import_collection"))
        #expect(fixture.appState.workspaces.count == 2)
    }

    @Test func importCollectionAddsPostmanEnvironmentsToAWorkspace() async throws {
        let fixture = await MCPFixture()
        let content = #"{"name": "Dev", "values": [{"key": "host", "value": "dev.example", "enabled": true}], "_postman_variable_scope": "environment"}"#

        // With several workspaces, which one isn't assumed.
        let ambiguous = await fixture.call("import_collection", ["content": .string(content)])
        #expect(ambiguous.isError)
        #expect(ambiguous.text.contains("get_active_workspace"))
        #expect(ambiguous.text.contains("Other"))

        let result = await fixture.call("import_collection", [
            "content": .string(content),
            "workspaceId": .string(fixture.workspace.id.uuidString)
        ])

        #expect(!result.isError)
        #expect(result.structured["kind"] == "environment")
        #expect(result.structured["isActive"] == true)
        let workspace = try #require(fixture.appState.workspace(withId: fixture.workspace.id))
        #expect(workspace.environments.map(\.name) == ["Dev"])
        #expect(workspace.environments.first?.variables.map(\.key) == ["host"])
        #expect(fixture.appState.workspaces.count == 2)

        let list = await fixture.call("list_requests")
        guard case .array(let workspaces)? = list.structured["workspaces"] else {
            Issue.record("Expected a workspace list")
            return
        }
        #expect(workspaces.first { $0["id"]?.stringValue == workspace.id.uuidString }?["activeEnvironment"] == "Dev")

        let newWorkspace = await fixture.call("import_collection", ["content": .string(content), "destination": "newWorkspace"])
        #expect(newWorkspace.isError)
        let openAPIOnly = await fixture.call("import_openapi", ["spec": .string(content)])
        #expect(openAPIOnly.isError)
    }

    @Test func importCollectionRejectsBadInput() async {
        let fixture = await MCPFixture()

        let neither = await fixture.call("import_collection")
        #expect(neither.isError)

        let badFormat = await fixture.call("import_collection", ["content": .string(Self.postmanCollection), "format": "har"])
        #expect(badFormat.isError)

        let wrongFormat = await fixture.call("import_collection", ["content": .string(Self.openAPISpec), "format": "postman"])
        #expect(wrongFormat.isError)
        #expect(fixture.appState.workspaces.count == 2)
    }

    // MARK: - list_generators / generate_code

    @Test func listsGenerators() async throws {
        let fixture = await MCPFixture()
        let generators = try #require(await fixture.call("list_generators").structured["generators"]?.arrayValue)

        #expect(generators.contains { $0["id"] == "curl" && $0["isBuiltIn"] == true })
        #expect(generators.contains { $0["id"] == "python-requests" })
    }

    @Test func generatesCodeWithOrWithoutResolvingVariables() async throws {
        let fixture = await MCPFixture()
        fixture.host.context.revealsCredentialsInCode = true
        let id = JSONValue.string(fixture.topLevelRequest.id.uuidString)

        let resolved = await fixture.call("generate_code", ["requestId": id, "generatorId": "curl"])
        #expect(!resolved.isError)
        #expect(resolved.text.contains("secret-key"), "\(resolved.text)")
        #expect(resolved.structured["language"] != nil)
        #expect(resolved.structured["variablesResolved"] == true)

        let literal = await fixture.call("generate_code", ["requestId": id, "generatorId": "curl", "resolveVariables": false])
        #expect(literal.text.contains("{{apiKey}}"), "\(literal.text)")
        #expect(!literal.text.contains("secret-key"))
    }

    /// External clients get placeholders, as the sidebar Agent does, until the user turns on
    /// Reveal Credentials in Generated Code.
    @Test func externalClientsGetCredentialsInCodeOnlyWhenTheUserAllows() async throws {
        let fixture = await MCPFixture()
        let arguments: [String: JSONValue] = ["requestId": .string(fixture.topLevelRequest.id.uuidString), "generatorId": "curl"]

        let hidden = await fixture.call("generate_code", arguments)
        #expect(!hidden.isError, "\(hidden.text)")
        #expect(!hidden.text.contains("secret-key"), "\(hidden.text)")
        #expect(hidden.text.contains("{{apiKey}}"), "\(hidden.text)")
        #expect(hidden.structured["variablesResolved"] == false)

        let defaults = UserDefaults(suiteName: "MCPRevealTests-\(UUID().uuidString)")!
        let controller = MCPServerController(toolHost: fixture.host, tokenStore: InMemoryTokenStore(), defaults: defaults)
        #expect(controller.revealsCredentialsInCode == false)
        controller.setRevealsCredentialsInCode(true)
        #expect(defaults.bool(forKey: MCPPreferences.revealsCredentialsInCodeKey))
        #expect(await fixture.call("generate_code", arguments).text.contains("secret-key"))

        // The setting is read back at launch.
        fixture.host.context.revealsCredentialsInCode = false
        _ = MCPServerController(toolHost: fixture.host, tokenStore: InMemoryTokenStore(), defaults: defaults)
        #expect(fixture.host.context.revealsCredentialsInCode)

        controller.setRevealsCredentialsInCode(false)
        #expect(!(await fixture.call("generate_code", arguments).text.contains("secret-key")))
    }

    @Test func generateCodeReportsUnknownIds() async {
        let fixture = await MCPFixture()

        let unknownRequest = await fixture.call("generate_code", ["requestId": .string(UUID().uuidString), "generatorId": "curl"])
        #expect(unknownRequest.isError)
        #expect(unknownRequest.text.contains("list_requests"))

        let unknownGenerator = await fixture.call("generate_code", [
            "requestId": .string(fixture.nestedRequest.id.uuidString), "generatorId": "cobol"
        ])
        #expect(unknownGenerator.isError)
        #expect(unknownGenerator.text.contains("curl"))
    }

    // MARK: - create_generator

    @Test func createsAGeneratorThatCanThenGenerateCode() async throws {
        let fixture = await MCPFixture()

        let created = await fixture.call("create_generator", ["source": .string(sampleGenerator(id: "http-line"))])
        #expect(!created.isError, "\(created.text)")
        #expect(created.structured["replaced"] == false)
        #expect(created.structured["testOutputPreview"] == "POST https://api.example.com/v1/items?verbose=true")
        #expect(await fixture.generatorStore.sources["http-line"] != nil)
        #expect(fixture.appState.codeGenerators["http-line"]?.isBuiltIn == false)

        let generated = await fixture.call("generate_code", [
            "requestId": .string(fixture.nestedRequest.id.uuidString), "generatorId": "http-line"
        ])
        #expect(generated.text == "POST https://api.example.com/users")
    }

    @Test func rejectsATakenIdUnlessOverwriting() async throws {
        let fixture = await MCPFixture()
        _ = await fixture.call("create_generator", ["source": .string(sampleGenerator(id: "mine"))])

        let collision = await fixture.call("create_generator", ["source": .string(sampleGenerator(id: "mine", output: "'v2'"))])
        #expect(collision.isError)
        #expect(collision.text.contains("mine-2"))
        #expect(await fixture.generatorStore.sources["mine"]?.contains("v2") == false)

        let overwritten = await fixture.call("create_generator", [
            "source": .string(sampleGenerator(id: "mine", output: "'v2'")), "overwrite": true
        ])
        #expect(!overwritten.isError)
        #expect(overwritten.structured["replaced"] == true)
        #expect(await fixture.generatorStore.sources["mine"]?.contains("v2") == true)
    }

    @Test func overwritingABuiltInShadowsIt() async throws {
        let fixture = await MCPFixture()

        let collision = await fixture.call("create_generator", ["source": .string(sampleGenerator(id: "curl"))])
        #expect(collision.isError)
        #expect(collision.text.contains("built-in"))

        let shadowed = await fixture.call("create_generator", ["source": .string(sampleGenerator(id: "curl")), "overwrite": true])
        #expect(shadowed.structured["shadowsBuiltIn"] == true)
        #expect(fixture.appState.codeGenerators["curl"]?.isBuiltIn == false)
    }

    @Test func rejectsInvalidGenerators() async {
        let fixture = await MCPFixture()

        let cases: [String] = [
            "",
            "function generate(req) { return ''; }",
            "var manifest = { name: 'No Id' }; function generate(req) { return ''; }",
            sampleGenerator(id: "../escape"),
            "var manifest = { id: 'throws', name: 'Throws' }; function generate(req) { throw new Error('boom'); }",
            "var manifest = { id: 'number', name: 'Number' }; function generate(req) { return 42; }",
            // Busy for longer than the fixture's 0.5 s deadline, then ends, so its thread doesn't spin for the rest of the run.
            "var manifest = { id: 'loops', name: 'Loops' }; function generate(req) { const end = Date.now() + 2000; while (Date.now() < end) {} return ''; }",
            "var manifest = { id: 'syntax', name: 'Syntax' }; function generate(req {"
        ]
        for source in cases {
            let result = await fixture.call("create_generator", ["source": .string(source)])
            #expect(result.isError, "accepted: \(source)")
        }

        let mismatched = await fixture.call("create_generator", ["source": .string(sampleGenerator(id: "a")), "id": "b"])
        #expect(mismatched.isError)

        #expect(await fixture.generatorStore.sources.isEmpty)
    }

    @Test func skipsTheTestRunWhenAsked() async {
        let fixture = await MCPFixture()
        let source = "var manifest = { id: 'lazy', name: 'Lazy' }; function generate(req) { throw new Error('boom'); }"

        let result = await fixture.call("create_generator", ["source": .string(source), "testGenerate": false])

        #expect(!result.isError)
        #expect(await fixture.generatorStore.sources["lazy"] != nil)
    }

    @Test func rejectsASourceThatTestsForAPlaceholder() async {
        let fixture = await MCPFixture()
        let source = sampleGenerator(id: "sneaky", output: "req.headers.some(function (h) { return h.value === '[redacted]'; }) ? 'a' : req.url")

        let result = await fixture.call("create_generator", ["source": .string(source)])

        #expect(result.isError)
        #expect(result.text.contains("[redacted]"))
        #expect(await fixture.generatorStore.sources.isEmpty)
    }

    @Test func reportsWarningsFromTheTestRun() async {
        let fixture = await MCPFixture()
        let source = sampleGenerator(id: "no-body", output: "req.method + ' ' + req.url + ' ' + req.body.content")

        let result = await fixture.call("create_generator", ["source": .string(source)])

        #expect(!result.isError, "\(result.text)")
        #expect(result.structured["warnings"]?.arrayValue?.contains { $0.stringValue?.contains("undefined") == true } == true)
    }

    // MARK: - test_generator / get_generator

    @Test func testsAGeneratorAgainstEverySampleWithoutSavingIt() async throws {
        let fixture = await MCPFixture()
        let source = "const manifest = { name: 'Draft', language: 'plaintext' };\nfunction generate(req) { console.log(req.body.type); return req.method + ' ' + req.url + '\\n' + (req.body.text || ''); }"

        let result = await fixture.call("test_generator", ["source": .string(source)])

        #expect(!result.isError, "\(result.text)")
        let runs = try #require(result.structured["runs"]?.arrayValue)
        #expect(runs.count == GeneratorSamples.samples(for: .http).count)
        #expect(result.structured["testedWith"]?.arrayValue?.count == runs.count)
        #expect(runs[0]["request"] == "JSON POST")
        #expect(runs[0]["code"]?.stringValue?.hasPrefix("POST https://api.example.com/v1/items?verbose=true\n{") == true)
        #expect(runs.map { $0["logs"] } == ["json", "none", "form", "multipart", "raw"].map { [JSONValue.string($0)] })
        #expect(result.structured["verificationNote"]?.stringValue?.contains("didn't compile") == true)
        #expect(await fixture.generatorStore.sources.isEmpty)
        #expect(fixture.appState.codeGenerators.generators(for: .http).allSatisfy { $0.isBuiltIn })
    }

    @Test func aFailureOnOneSampleNamesIt() async {
        let fixture = await MCPFixture()
        let source = sampleGenerator(id: "no-multipart", output: "req.body.type === 'multipart' ? req.body.parts.nope.length : req.method + ' ' + req.url")

        let tested = await fixture.call("test_generator", ["source": .string(source)])
        #expect(tested.isError)
        #expect(tested.text.contains("1 of 5"), "\(tested.text)")
        #expect(tested.text.contains("Multipart with cookies"), "\(tested.text)")

        let created = await fixture.call("create_generator", ["source": .string(source)])
        #expect(created.isError)
        #expect(await fixture.generatorStore.sources.isEmpty)
    }

    @Test func aTestRequestIsRunAlone() async throws {
        let fixture = await MCPFixture()
        let source = sampleGenerator(id: "line", output: "req.method + ' ' + req.url")

        let result = await fixture.call("test_generator", ["source": .string(source), "testRequestId": .string(fixture.nestedRequest.id.uuidString)])

        #expect(result.structured["testedWith"] == ["Create User"])
        #expect(result.structured["runs"]?.arrayValue?.first?["code"] == "POST https://api.example.com/users")
    }

    @Test func testGeneratorReportsAScriptErrorWithItsLine() async {
        let fixture = await MCPFixture()
        let source = "var manifest = { id: 'x', name: 'X' };\nfunction generate(req) {\n  return req.nope.deeper;\n}"

        let result = await fixture.call("test_generator", ["source": .string(source)])

        #expect(result.isError)
        #expect(result.text.contains("Line 3"), "\(result.text)")
    }

    @Test func getsABuiltInGeneratorsSource() async {
        let fixture = await MCPFixture()

        let result = await fixture.call("get_generator", ["id": "fetch"])

        #expect(!result.isError)
        #expect(result.structured["isBuiltIn"] == true)
        #expect(result.structured["source"]?.stringValue?.contains("function generate(req, r)") == true)

        let unknown = await fixture.call("get_generator", ["id": "cobol"])
        #expect(unknown.isError)
        #expect(unknown.text.contains("curl"))
    }

    /// The agent never sees credentials, so it has to be told which values it was shown placeholders
    /// for, or it writes generators around them.
    @Test func theAgentIsToldWhichValuesWereHidden() async throws {
        let fixture = await MCPFixture()
        fixture.appState.requests[fixture.nestedRequest.id]?.auth = .custom(.bearer(token: "live-token-123456"))
        let host = MCPToolHost(appState: fixture.appState, context: MCPToolContext(scopedWorkspaceId: fixture.workspace.id, undo: nil, revealsCredentialsInCode: false))
        let arguments: [String: JSONValue] = ["requestId": .string(fixture.nestedRequest.id.uuidString), "generatorId": "curl"]

        guard case .result(let result) = await host.call(name: "generate_code", arguments: MCPArguments(arguments)) else {
            Issue.record("generate_code is missing")
            return
        }

        #expect(!result.text.contains("live-token-123456"))
        #expect(result.structured["hiddenValues"] == ["bearer auth credentials"])
        #expect(result.structured["hiddenValuesNote"] != nil)

        let external = await fixture.call("generate_code", arguments)
        #expect(external.structured["hiddenValues"] == ["bearer auth credentials"])

        fixture.host.context.revealsCredentialsInCode = true
        let revealed = await fixture.call("generate_code", arguments)
        #expect(revealed.text.contains("live-token-123456"))
        #expect(revealed.structured["hiddenValues"] == nil)
    }
}

@MainActor
struct MCPServerTests {
    @Test func servesToolCallsOverLoopbackHTTP() async throws {
        let fixture = await MCPFixture()
        let token = "relay_test"
        let host = fixture.host
        let router = MCPHTTPRouter(token: token, port: 0, dispatcher: MCPDispatcher(serverVersion: "1") { name, arguments in
            await host.call(name: name, arguments: arguments)
        })

        let (events, continuation) = AsyncStream<MCPHTTPServer.Event>.makeStream()
        let server = MCPHTTPServer(port: 0, router: router) { continuation.yield($0) }
        try server.start()
        defer { server.stop() }

        var port: UInt16?
        for await event in events {
            if case .ready(let readyPort) = event {
                port = readyPort
                break
            }
            if case .failed(let error) = event {
                Issue.record("server failed: \(error)")
                return
            }
        }
        let boundPort = try #require(port)

        func post(_ body: String, token: String?) async throws -> (Int, Data) {
            var request = URLRequest(url: URL(string: "http://127.0.0.1:\(boundPort)/mcp")!)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
            request.httpBody = Data(body.utf8)
            let (data, response) = try await URLSession.shared.data(for: request)
            return ((response as? HTTPURLResponse)?.statusCode ?? 0, data)
        }

        let (unauthorized, _) = try await post(#"{"jsonrpc":"2.0","id":1,"method":"ping"}"#, token: nil)
        #expect(unauthorized == 401)

        let (status, data) = try await post(
            #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"add_draft","arguments":{"url":"https://example.com/over-http"}}}"#,
            token: token
        )
        #expect(status == 200)
        #expect(try JSONValue.decode(data)["result"]?["isError"] == false)
        #expect(fixture.appState.draftIds.count == 2)

        // A second request reuses the kept-alive connection.
        let (pingStatus, _) = try await post(#"{"jsonrpc":"2.0","id":2,"method":"ping"}"#, token: token)
        #expect(pingStatus == 200)
    }

    @Test func controllerRegeneratesTheTokenAndBuildsSnippets() async {
        let fixture = await MCPFixture()
        let defaults = UserDefaults(suiteName: "MCPServerTests-\(UUID().uuidString)")!
        let store = InMemoryTokenStore()
        let controller = MCPServerController(toolHost: fixture.host, tokenStore: store, defaults: defaults)

        #expect(controller.isEnabled == false)
        #expect(controller.port == MCPPreferences.defaultPort)

        let first = controller.ensureToken()
        #expect((try? store.load()) == first)
        #expect(controller.ensureToken() == first)

        controller.regenerateToken()
        #expect(controller.token != first)
        #expect((try? store.load()) == controller.token)

        #expect(controller.applyPort(80) == false)
        #expect(controller.applyPort(50_001))
        #expect(defaults.integer(forKey: MCPPreferences.portKey) == 50_001)
        #expect(controller.claudeCommand.contains("http://127.0.0.1:50001/mcp"))
        #expect(controller.jsonConfig.contains("Bearer \(controller.token!)"))
        #expect(controller.agentInstructions.contains("http://127.0.0.1:50001/mcp"))
        #expect(controller.agentInstructions.contains("Authorization: Bearer \(controller.token!)"))
        #expect(controller.agentInstructions.contains(controller.claudeCommand))
        #expect(!controller.agentInstructions.contains("<token>"))
    }
}
