import Foundation
import Testing
@testable import Relay

/// The parts of JSON Schema the output schemas use: type (one or several), properties,
/// required, items and enum. Returns where `value` breaks `schema`.
private func violations(of value: JSONValue, against schema: JSONValue, at path: String = "$") -> [String] {
    var problems: [String] = []
    let types = schema["type"].map { $0.arrayValue?.compactMap(\.stringValue) ?? [$0.stringValue].compactMap { $0 } } ?? []
    if !types.isEmpty, !types.contains(where: { matches(value, type: $0) }) {
        return ["\(path) is \(value.encodedString()), not \(types.joined(separator: " or "))"]
    }
    if let allowed = schema["enum"]?.arrayValue, !allowed.contains(value) {
        problems.append("\(path) is \(value.encodedString()), not one of \(JSONValue.array(allowed).encodedString())")
    }
    if case .object(let object) = value {
        for key in schema["required"]?.arrayValue?.compactMap(\.stringValue) ?? [] where object[key] == nil {
            problems.append("\(path) has no \(key)")
        }
        for (key, property) in schema["properties"]?.objectValue ?? [:] {
            if let item = object[key] { problems += violations(of: item, against: property, at: "\(path).\(key)") }
        }
    }
    if case .array(let items) = value, let itemSchema = schema["items"] {
        for (index, item) in items.enumerated() {
            problems += violations(of: item, against: itemSchema, at: "\(path)[\(index)]")
        }
    }
    return problems
}

private func matches(_ value: JSONValue, type: String) -> Bool {
    switch (type, value) {
    case ("object", .object), ("array", .array), ("string", .string), ("integer", .integer),
         ("number", .integer), ("number", .double), ("boolean", .bool), ("null", .null):
        true
    default:
        false
    }
}

private func respond(body: String) -> AppState.RequestSender {
    { request, _ in
        NetworkService.SendOutcome.received(NetworkService.SendResult(
            response: HTTPResponseModel(statusCode: 201, statusText: "Created", headers: [KeyValuePair(key: "Content-Type", value: "application/json")], bodyData: Data(body.utf8), mimeType: "application/json", requestId: request.id),
            setCookies: []
        ))
    }
}

@MainActor
struct MCPOutputSchemaTests {
    @Test func everyToolDeclaresAnObjectOutputSchema() {
        for tool in MCPToolCatalog.all {
            #expect(tool.outputSchema?["type"] == "object", "\(tool.name)")
            #expect(tool.jsonValue["outputSchema"] == tool.outputSchema, "\(tool.name)")
        }
    }

    @Test func everyToolsResultsMatchItsSchema() async throws {
        let fixture = await MCPFixture(sender: respond(body: #"{"id":7,"items":[1,2]}"#))
        let workspaceId = JSONValue.string(fixture.workspace.id.uuidString)
        let requestId = JSONValue.string(fixture.topLevelRequest.id.uuidString)
        let collectionId = JSONValue.string(fixture.workspace.collections[0].id.uuidString)
        let folderId = JSONValue.string(fixture.workspace.collections[0].items[1].folder!.id.uuidString)
        let environmentId = try #require(fixture.appState.createEnvironment(in: fixture.workspace.id, name: "Staging", variables: [KeyValuePair(key: "token", secret: true, isValueMissing: true)]))
        fixture.appState.setActiveEnvironment(environmentId, in: fixture.workspace.id)
        let generatorId = try #require(fixture.appState.codeGenerators.generators(for: .http).first?.id)
        let petsPlan = ImportPlan.existingWorkspace(try SpecFixtures.spec(SpecFixtures.v1), workspace: fixture.workspace)
        let petsId = try #require(fixture.appState.importCollection(petsPlan.collection, requests: petsPlan.requests, into: fixture.workspace.id, actionName: "Import"))

        let calls: [(String, [String: JSONValue])] = [
            ("list_requests", [:]),
            ("get_active_workspace", [:]),
            ("add_draft", ["url": "https://example.com/a?x=1", "workspaceId": workspaceId]),
            ("add_draft_from_curl", ["command": "curl -X POST https://example.com -d '{}'"]),
            ("import_openapi", ["spec": "openapi: 3.0.0\ninfo: { title: Widgets, version: '1' }\npaths:\n  /w:\n    get: { summary: List }\n"]),
            ("import_collection", ["content": #"{"name":"Env","values":[{"key":"a","value":"1","type":"secret","enabled":true}],"_postman_variable_scope":"environment"}"#, "workspaceId": workspaceId]),
            ("import_collection", ["content": .string(SpecFixtures.v2), "collectionId": .string(petsId.uuidString)]),
            ("export_collection", ["collectionId": collectionId, "format": "postman"]),
            ("list_generators", [:]),
            ("get_generator", ["id": .string(generatorId)]),
            ("generate_code", ["requestId": requestId, "generatorId": .string(generatorId)]),
            ("test_generator", ["source": "var manifest = { id: 'schema-test', name: 'Test' };\nfunction generate(req, r) { return req.method + ' ' + req.url + ' ' + req.body.text; }"]),
            ("create_generator", ["source": "var manifest = { id: 'schema-check', name: 'Check', group: 'Custom', language: 'plaintext', fileExtension: 'txt', order: 900 };\nfunction generate(req, r) { return req.url; }"]),
            ("get_scripts", ["requestId": .string(fixture.nestedRequest.id.uuidString)]),
            ("set_scripts", ["folderId": folderId, "preRequest": "pm.variables.set('a', 1);"]),
            ("get_request", ["requestId": requestId, "includeLastResponse": true]),
            ("update_request", ["requestId": requestId, "setHeaders": [["key": "Accept", "value": "application/json"]]]),
            ("send_request", ["requestId": requestId]),
            ("get_request", ["requestId": requestId, "includeLastResponse": true]),
            ("get_response", ["requestId": requestId, "jsonPointer": "/items"]),
            ("list_history", [:]),
            ("list_variables", ["workspaceId": workspaceId]),
            ("list_variables", ["requestId": requestId]),
            ("set_variables", ["environmentId": .string(environmentId.uuidString), "set": [["key": "host", "value": "h"]]]),
            ("set_variables", ["workspaceId": workspaceId, "set": [["key": "baseUrl", "value": "https://api.example.com"]]]),
            ("get_auth", ["requestId": requestId]),
            ("set_auth", ["collectionId": collectionId, "auth": ["bearer": ["token": "{{token}}"]]]),
            ("get_auth", ["workspaceId": workspaceId]),
            ("create_folder", ["collectionId": collectionId, "name": "New"]),
            ("create_folder", ["workspaceId": workspaceId, "name": "Another API"]),
            ("move_item", ["id": .string(fixture.draft.id.uuidString), "collectionId": collectionId]),
            ("move_item", ["id": requestId, "folderId": folderId]),
            ("rename_item", ["id": folderId, "name": "Admins"]),
            ("delete_item", ["id": .string(fixture.nestedRequest.id.uuidString)]),
        ]
        #expect(Set(calls.map(\.0)) == Set(MCPToolCatalog.all.map(\.name)))

        for (name, arguments) in calls {
            let result = await fixture.call(name, arguments)
            #expect(!result.isError, "\(name): \(result.text)")
            let schema = try #require(MCPToolCatalog.all.first { $0.name == name }?.outputSchema)
            let structured = try #require(result.structuredContent, "\(name) returned no structured content")
            let problems = violations(of: structured, against: schema)
            #expect(problems.isEmpty, "\(name): \(problems.joined(separator: "; "))")
        }
    }

    @Test func theCheckerCatchesAMismatch() {
        let schema: JSONValue = ["type": "object", "properties": ["a": ["type": ["string", "null"]], "b": ["type": "array", "items": ["type": "integer"]]], "required": ["a"]]
        #expect(violations(of: ["a": .null, "b": [1, 2]], against: schema).isEmpty)
        #expect(violations(of: ["b": [1]], against: schema) == ["$ has no a"])
        #expect(violations(of: ["a": 1, "b": ["x"]], against: schema).count == 2)
    }
}
