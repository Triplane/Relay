import Foundation
import Testing
@testable import Relay

/// GraphQL bodies as requests: coding with the JSON fallback, the wire payload, variables, and
/// every importer, bridge and exporter that handles bodies.
struct GraphQLRequestTests {
    private static let workspaceId = UUID()

    private func request(_ graphQL: GraphQLBody, url: String = "https://api.example.com/graphql", headers: [KeyValuePair] = []) -> HTTPRequestModel {
        HTTPRequestModel(name: "Query", method: .post, url: url, headers: headers, body: .graphQL(graphQL), workspaceId: Self.workspaceId)
    }

    private func encoded(_ request: HTTPRequestModel) throws -> [String: Any] {
        let data = try JSONEncoder().encode(request)
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    // MARK: - Coding

    @Test func roundTripsThroughJSON() throws {
        let original = request(GraphQLBody(query: "query Q($id: ID!) { user(id: $id) { name } }", variables: #"{ "id": {{userId}} }"#, operationName: "Q"))
        let decoded = try JSONDecoder().decode(HTTPRequestModel.self, from: JSONEncoder().encode(original))

        #expect(decoded.body == original.body)
        #expect(decoded == original)
    }

    @Test func isWrittenOnceAsAGraphQLBody() throws {
        let graphQL = GraphQLBody(query: "{ me { id } }", variables: #"{"a": 1}"#, operationName: "Me")
        let object = try encoded(request(graphQL))

        let body = try #require(object["body"] as? [String: Any])
        let structured = try #require((body["graphQL"] as? [String: Any])?["_0"] as? [String: Any])
        #expect(structured["query"] as? String == "{ me { id } }")
        #expect(structured["operationName"] as? String == "Me")
        #expect(body["json"] == nil)
        #expect(object["graphQL"] == nil)
    }

    @Test func missingAndUnknownGraphQLFieldsAreTolerated() throws {
        var object = try encoded(request(GraphQLBody(query: "{ a }")))
        object["body"] = ["graphQL": ["_0": ["query": "{ b }", "extensions": ["persisted": true]]]]
        let decoded = try JSONDecoder().decode(HTTPRequestModel.self, from: JSONSerialization.data(withJSONObject: object))

        #expect(decoded.body == .graphQL(GraphQLBody(query: "{ b }")))
    }

    @Test func historyEntriesKeepTheGraphQLBody() throws {
        let entry = HistoryEntry(request: request(GraphQLBody(query: "{ a }", variables: "{}", operationName: "")))
        let decoded = try JSONDecoder().decode(HistoryEntry.self, from: JSONEncoder().encode(entry))

        #expect(decoded.request.body == entry.request.body)
    }

    @Test func graphQLForcesPost() {
        let request = HTTPRequestModel(method: .get, url: "https://e.com", body: .graphQL(GraphQLBody(query: "{ a }")), workspaceId: Self.workspaceId)
        #expect(request.method == .post)
    }

    // MARK: - Payload

    @Test func payloadLeavesOutAnEmptyOperationNameAndBlankVariables() {
        #expect(GraphQLBody(query: "{ a }", variables: "  \n", operationName: "").payload == #"{"query":"{ a }"}"#)
        #expect(GraphQLBody(query: "q", variables: #"{"a":1}"#, operationName: "Op").payload == #"{"query":"q","operationName":"Op","variables":{"a":1}}"#)
    }

    @Test func payloadEscapesTheQuery() throws {
        let body = GraphQLBody(query: "query {\n  user(name: \"Ada\") { id }\n}")
        let object = try JSONSerialization.jsonObject(with: Data(body.payload.utf8)) as? [String: Any]
        #expect(object?["query"] as? String == body.query)
    }

    @Test func formattedPayloadIsTheSameJSON() throws {
        let body = GraphQLBody(query: "{ a }", variables: "{\n  \"x\": 1\n}", operationName: "A")
        let compact = try JSONSerialization.jsonObject(with: Data(body.payload.utf8)) as? NSDictionary
        let formatted = try JSONSerialization.jsonObject(with: Data(body.formattedPayload.utf8)) as? NSDictionary
        #expect(compact == formatted)
        #expect(body.formattedPayload.hasPrefix("{\n  \"query\": "))
    }

    @Test func liftsAGraphQLPayloadOutOfJSON() {
        let text = """
        {
          "query": "query Q { a }",
          "operationName": "Q",
          "variables": { "id": {{id}} },
          "extensions": {}
        }
        """
        #expect(GraphQLBody(payload: text) == GraphQLBody(query: "query Q { a }", variables: #"{ "id": {{id}} }"#, operationName: "Q"))
        #expect(GraphQLBody(payload: #"{"query":"{ a }","variables":null,"operationName":null}"#) == GraphQLBody(query: "{ a }"))
    }

    @Test func doesNotLiftOtherJSON() {
        #expect(GraphQLBody(payload: #"{"name":"Ada"}"#) == nil)
        #expect(GraphQLBody(payload: #"{"query":"{ a }","name":"Ada"}"#) == nil)
        #expect(GraphQLBody(payload: #"{"query":42}"#) == nil)
        #expect(GraphQLBody(payload: #"{"variables":{}}"#) == nil)
        #expect(GraphQLBody(payload: #"{"query":"{ a }","extensions":{"persistedQuery":{"sha256Hash":"x"}}}"#) == nil)
        #expect(GraphQLBody(payload: #"[{"query":"{ a }"}]"#) == nil)
        #expect(GraphQLBody(payload: #"{"query":"{ a }"} trailing"#) == nil)
        #expect(GraphQLBody(payload: "") == nil)
    }

    // MARK: - Wire encoding

    @Test func sendsTheAssembledPayloadWithDefaultHeaders() throws {
        let urlRequest = try NetworkService.shared.buildRequest(
            from: request(GraphQLBody(query: "{ a }", variables: #"{"x":1}"#, operationName: "")),
            defaults: .standard,
            fileBodies: .read
        ).urlRequest

        #expect(urlRequest.httpMethod == "POST")
        #expect(String(decoding: try #require(urlRequest.httpBody), as: UTF8.self) == #"{"query":"{ a }","variables":{"x":1}}"#)
        #expect(urlRequest.value(forHTTPHeaderField: "Content-Type") == "application/json")
        #expect(urlRequest.value(forHTTPHeaderField: "Accept") == "application/graphql-response+json, application/json")
    }

    @Test func defaultHeadersDontOverrideTheUsers() throws {
        let urlRequest = try NetworkService.shared.buildRequest(
            from: request(GraphQLBody(query: "{ a }"), headers: [
                KeyValuePair(key: "accept", value: "application/json"),
                KeyValuePair(key: "Content-Type", value: "application/json; charset=utf-8")
            ]),
            defaults: .standard,
            fileBodies: .read
        ).urlRequest

        #expect(urlRequest.value(forHTTPHeaderField: "Accept") == "application/json")
        #expect(urlRequest.value(forHTTPHeaderField: "Content-Type") == "application/json; charset=utf-8")
    }

    @Test func invalidVariablesAreABuildError() async {
        let notJSON = request(GraphQLBody(query: "{ a }", variables: "{ id: 1 }"))
        #expect(throws: NetworkService.RequestBuildError.graphQLVariables("The GraphQL variables aren't valid JSON.")) {
            try NetworkService.shared.buildRequest(from: notJSON, defaults: .standard, fileBodies: .read).urlRequest
        }
        #expect(throws: NetworkService.RequestBuildError.graphQLVariables("The GraphQL variables must be a JSON object.")) {
            try NetworkService.shared.buildRequest(from: request(GraphQLBody(query: "{ a }", variables: "[1]")), defaults: .standard, fileBodies: .read).urlRequest
        }

        let response = await NetworkService.shared.send(notJSON)
        #expect(response.statusCode == 0)
        #expect(response.statusText == "The GraphQL variables aren't valid JSON.")
    }

    @Test func tokensInVariablesAreResolvedBeforeTheyreChecked() throws {
        let resolver = VariableResolver(
            workspaceVariables: [KeyValuePair(key: "id", value: "42"), KeyValuePair(key: "name", value: "Ada"), KeyValuePair(key: "op", value: "Find")],
            globalVariables: []
        )
        let result = resolver.resolveRequest(request(GraphQLBody(
            query: #"query Find { user(name: "{{name}}") { id } }"#,
            variables: #"{ "id": {{id}} }"#,
            operationName: "{{op}}"
        )))

        #expect(result.missing.isEmpty)
        #expect(result.request.body == .graphQL(GraphQLBody(query: #"query Find { user(name: "Ada") { id } }"#, variables: #"{ "id": 42 }"#, operationName: "Find")))
        let body = try NetworkService.shared.buildRequest(from: result.request, defaults: .standard, fileBodies: .read).urlRequest.httpBody
        #expect(String(decoding: try #require(body), as: UTF8.self) == #"{"query":"query Find { user(name: \"Ada\") { id } }","operationName":"Find","variables":{ "id": 42 }}"#)
    }

    @Test func missingTokensInEveryFieldAreReported() {
        let resolver = VariableResolver(workspaceVariables: [], globalVariables: [])
        let result = resolver.resolveRequest(request(GraphQLBody(query: "{{q}}", variables: "{{v}}", operationName: "{{o}}")))
        #expect(result.missing == ["q", "v", "o"])
    }

    // MARK: - Export

    @Test func exportsAJSONBodyMatchingTheWireWithTheGraphQLParts() throws {
        let graphQL = request(GraphQLBody(query: "query A { a }", variables: #"{"x":1}"#, operationName: "A"))
        let export = try CodeGenFixtures.exportRequest(for: graphQL)
        let wire = try NetworkService.shared.buildRequest(from: graphQL, defaults: .standard, fileBodies: .read).urlRequest.httpBody

        #expect(export.body.type == .json)
        #expect(export.body.text.map { Data($0.utf8) } == wire)
        #expect(export.body.graphQL == ExportRequest.GraphQL(query: "query A { a }", variables: #"{"x":1}"#, operationName: "A"))
        #expect(export.headers.contains(ExportRequest.Header(name: "Accept", value: RequestEncoding.graphQLAccept)))
        #expect(export.headers.contains(ExportRequest.Header(name: "Content-Type", value: "application/json")))
    }

    @Test func exportLeavesOutEmptyParts() throws {
        let export = try CodeGenFixtures.exportRequest(for: request(GraphQLBody(query: "{ a }")))
        #expect(export.body.graphQL == ExportRequest.GraphQL(query: "{ a }", variables: nil, operationName: nil))
    }

    // MARK: - Importers

    @Test func curlGraphQLPayloadsBecomeGraphQLBodies() throws {
        let command = #"curl https://api.example.com/graphql -H 'Content-Type: application/json' --data '{"query":"query Me { me { id } }","variables":{"a":1},"operationName":"Me"}'"#
        let result = try CurlCommandParser.parse(command, workspaceId: Self.workspaceId)
        #expect(result.request.body == .graphQL(GraphQLBody(query: "query Me { me { id } }", variables: #"{"a":1}"#, operationName: "Me")))
    }

    @Test func curlOtherJSONStaysJSON() throws {
        let command = #"curl https://e.com --json '{"query":"x","limit":5}'"#
        let result = try CurlCommandParser.parse(command, workspaceId: Self.workspaceId)
        #expect(result.request.body == .json(#"{"query":"x","limit":5}"#))
    }

    @Test func importRenamesReachEveryGraphQLField() {
        let renames = [ImportPlan.VariableRename(from: "api key", to: "api_key")]
        let rewritten = ImportPlan.rewrite(request(GraphQLBody(query: "{{api key}}", variables: "{{api key}}", operationName: "{{api key}}")), renames: renames)
        #expect(rewritten.body == .graphQL(GraphQLBody(query: "{{api_key}}", variables: "{{api_key}}", operationName: "{{api_key}}")))
    }

    // MARK: - Response errors

    @Test func parsesResponseErrorsWithTheirPaths() {
        let body = #"{"data":null,"errors":[{"message":"Not found","path":["user",0,"name"]},{"message":"Bad","locations":[{"line":1,"column":2}]}]}"#
        #expect(GraphQLResponseErrors.parse(Data(body.utf8)) == [
            GraphQLResponseErrors.Entry(message: "Not found", path: "user[0].name"),
            GraphQLResponseErrors.Entry(message: "Bad", path: nil)
        ])
    }

    @Test func responsesWithoutErrorsHaveNone() {
        #expect(GraphQLResponseErrors.parse(Data(#"{"data":{"a":1}}"#.utf8)).isEmpty)
        #expect(GraphQLResponseErrors.parse(Data(#"{"errors":[]}"#.utf8)).isEmpty)
        #expect(GraphQLResponseErrors.parse(Data("<html>".utf8)).isEmpty)
        #expect(GraphQLResponseErrors.parse(Data()).isEmpty)
    }
}

/// GraphQL bodies through the script API.
struct GraphQLScriptTests {
    @Test func preRequestScriptsReadAndUpdateGraphQLBodies() async throws {
        let request = ScriptTestSupport.request(method: .post, body: .graphQL(GraphQLBody(query: "{ a }", variables: #"{"x":1}"#)))
        let outcome = await ScriptTestSupport.runPre("""
        console.log(pm.request.body.mode, pm.request.body.graphql.query, JSON.parse(pm.request.body.graphql.variables).x);
        pm.request.body.update({ mode: 'graphql', graphql: { query: '{ b }', variables: { y: 2 } } });
        """, request: request)

        #expect(outcome.logMessages == ["graphql { a } 1"])
        let updated = try #require(outcome.request)
        guard case .graphQL(let graphQL) = updated.body else {
            Issue.record("Expected a GraphQL body, got \(updated.body)")
            return
        }
        #expect(graphQL.query == "{ b }")
        #expect(try JSONSerialization.jsonObject(with: Data(graphQL.variables.utf8)) as? [String: Int] == ["y": 2])
    }

    @Test func brunoReadsGraphQLBodiesAsQueryAndVariables() async {
        let request = ScriptTestSupport.request(method: .post, body: .graphQL(GraphQLBody(query: "{ a }", variables: #"{"x":1}"#)))
        let outcome = await ScriptTestSupport.runPre("console.log(JSON.stringify(req.getBody()));", request: request)
        #expect(outcome.logMessages == [#"{"query":"{ a }","variables":{"x":1}}"#])
    }
}

/// `add_draft` with a GraphQL body.
@MainActor
struct GraphQLMCPTests {
    @Test func addDraftTakesAGraphQLBody() async throws {
        let fixture = await MCPFixture()

        func body(_ value: JSONValue) async throws -> RequestBody {
            let result = await fixture.call("add_draft", ["url": "https://example.com/graphql", "body": value])
            #expect(!result.isError)
            let id = try #require(result.structured["draftId"]?.stringValue.flatMap(UUID.init(uuidString:)))
            return try #require(fixture.appState.requests[id]?.body)
        }

        #expect(try await body(["type": "graphql", "query": "query A { a }", "variables": #"{"id": {{id}}}"#, "operationName": "A"])
            == .graphQL(GraphQLBody(query: "query A { a }", variables: #"{"id": {{id}}}"#, operationName: "A")))

        guard case .graphQL(let graphQL) = try await body(["type": "graphql", "query": "{ a }", "variables": ["id": 7]]) else {
            Issue.record("Expected a GraphQL body")
            return
        }
        #expect(try JSONSerialization.jsonObject(with: Data(graphQL.variables.utf8)) as? [String: Int] == ["id": 7])
        #expect(graphQL.operationName.isEmpty)
    }
}
