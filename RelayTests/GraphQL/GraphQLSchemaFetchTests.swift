import Foundation
import Testing
@testable import Relay

/// Introspection through `AppState`: what's sent, how the cache is keyed, and failures.
@MainActor
struct GraphQLSchemaFetchTests {
    /// Records what was sent and answers with `body`.
    private final class Recorder: @unchecked Sendable {
        private let lock = NSLock()
        private var _sent: [HTTPRequestModel] = []
        var sent: [HTTPRequestModel] { lock.withLock { _sent } }
        func record(_ request: HTTPRequestModel) { lock.withLock { _sent.append(request) } }
    }

    private func makeAppState(status: Int = 200, body: String = GraphQLFixtures.starWarsIntrospection, recorder: Recorder = Recorder()) -> (AppState, UUID) {
        let (appState, draftId, _) = TestAppState.withDraft(url: "https://{{host}}/graphql?debug=1", workspaceName: "GraphQL", sender: { request, _ in
            recorder.record(request)
            return NetworkService.SendOutcome.received(NetworkService.SendResult(
                response: HTTPResponseModel(statusCode: status, statusText: "", bodyData: Data(body.utf8), requestId: request.id),
                setCookies: []
            ))
        })
        appState.workspaces[0].variables = [KeyValuePair(key: "host", value: "api.example.com"), KeyValuePair(key: "token", value: "secret")]
        appState.requests[draftId]?.headers = [KeyValuePair(key: "Authorization", value: "Bearer {{token}}")]
        appState.requests[draftId]?.body = .graphQL(GraphQLBody(query: "{ hero { name } }", variables: "{ broken"))
        return (appState, draftId)
    }

    private func settled(_ appState: AppState, _ id: UUID) async -> GraphQLSchemaState {
        let request = appState.requests[id]!
        for _ in 0..<200 {
            switch appState.graphQLSchemaState(for: request) {
            case .loading, .idle: try? await Task.sleep(for: .milliseconds(10))
            case let state: return state
            }
        }
        return appState.graphQLSchemaState(for: request)
    }

    @Test func fetchSendsTheIntrospectionQueryWithTheRequestsResolvedHeaders() async throws {
        let recorder = Recorder()
        let (appState, id) = makeAppState(recorder: recorder)

        appState.fetchGraphQLSchema(for: id)
        let state = await settled(appState, id)

        let schema = try #require(state.schema)
        #expect(schema.queryType == GraphQLFixtures.starWars.queryType)
        let sent = try #require(recorder.sent.first)
        #expect(recorder.sent.count == 1)
        #expect(sent.url == "https://api.example.com/graphql?debug=1")
        #expect(sent.headers.first?.value == "Bearer secret")
        #expect(sent.body == .graphQL(GraphQLBody(query: GraphQLSchema.introspectionQuery, operationName: "IntrospectionQuery")))
        // No history, and the request itself is untouched.
        #expect(appState.history.isEmpty)
        #expect(appState.requests[id]?.body == .graphQL(GraphQLBody(query: "{ hero { name } }", variables: "{ broken")))
    }

    @Test func theCacheIsKeyedByWorkspaceAndEndpointWithoutTheQuery() {
        let (appState, id) = makeAppState()
        var request = appState.requests[id]!

        #expect(appState.graphQLSchemaKey(for: request) == GraphQLSchemaKey(workspaceId: request.workspaceId, endpoint: "https://api.example.com/graphql"))
        request.url = "  "
        #expect(appState.graphQLSchemaKey(for: request) == nil)
    }

    @Test func requestsToTheSameEndpointShareASchema() async throws {
        let (appState, id) = makeAppState()
        appState.fetchGraphQLSchema(for: id)
        _ = await settled(appState, id)

        var other = appState.requests[id]!
        other.id = UUID()
        other.url = "https://api.example.com/graphql#frag"
        #expect(appState.graphQLSchemaState(for: other).schema != nil)
        other.url = "https://other.example.com/graphql"
        guard case .idle = appState.graphQLSchemaState(for: other) else {
            Issue.record("A different endpoint shouldn't share the schema")
            return
        }
    }

    @Test func serverErrorsAreReported() async {
        let (appState, id) = makeAppState(body: #"{"errors":[{"message":"Introspection is disabled"}]}"#)
        appState.fetchGraphQLSchema(for: id)

        guard case .failed(let message) = await settled(appState, id) else {
            Issue.record("Expected a failure")
            return
        }
        #expect(message.contains("Introspection is disabled"))
    }

    @Test func httpFailuresMentionTheStatus() async {
        let (appState, id) = makeAppState(status: 401, body: "Unauthorized")
        appState.fetchGraphQLSchema(for: id)

        guard case .failed(let message) = await settled(appState, id) else {
            Issue.record("Expected a failure")
            return
        }
        #expect(message.hasPrefix("The server answered 401."))
    }

    @Test func loadsAnIntrospectionResultFromAFileAndForgetsIt() async throws {
        let (appState, id) = makeAppState()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("schema-\(UUID().uuidString).json")
        try Data(GraphQLFixtures.starWarsIntrospection.utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        appState.loadGraphQLSchema(from: url, for: id)
        #expect(await settled(appState, id).schema != nil)

        appState.forgetGraphQLSchema(for: id)
        guard case .idle = appState.graphQLSchemaState(for: appState.requests[id]!) else {
            Issue.record("Expected the schema to be forgotten")
            return
        }
    }
}
