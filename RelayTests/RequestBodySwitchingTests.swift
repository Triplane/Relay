import Foundation
import Testing
@testable import Relay

/// Changing a request's body type keeps the body it leaves, so switching back restores it.
struct RequestBodySwitchingTests {
    private static let workspaceId = UUID()

    private func request(_ body: RequestBody) -> HTTPRequestModel {
        HTTPRequestModel(method: .post, url: "https://api.example.com", body: body, workspaceId: Self.workspaceId)
    }

    @Test func jsonSurvivesARoundTripThroughGraphQL() {
        var model = request(.json(#"{"name": "Relay"}"#))

        model.switchBody(to: .graphQL)
        #expect(model.body == .graphQL(GraphQLBody()))
        model.body = .graphQL(GraphQLBody(query: "{ me { id } }"))

        model.switchBody(to: .json)
        #expect(model.body == .json(#"{"name": "Relay"}"#))

        model.switchBody(to: .graphQL)
        #expect(model.body == .graphQL(GraphQLBody(query: "{ me { id } }")))
        #expect(model.inactiveBodies == [.json(#"{"name": "Relay"}"#)])
    }

    @Test func graphQLSurvivesARoundTripThroughJSON() {
        let graphQL = GraphQLBody(query: "query Q { a }", variables: #"{"x": 1}"#, operationName: "Q")
        var model = request(.graphQL(graphQL))

        model.switchBody(to: .json)
        #expect(model.body == .json(graphQL.formattedPayload))
        model.body = .json(#"{"edited": true}"#)

        model.switchBody(to: .graphQL)
        #expect(model.body == .graphQL(graphQL))
        model.switchBody(to: .json)
        #expect(model.body == .json(#"{"edited": true}"#))
    }

    @Test func convertsBetweenJSONAndGraphQLWhenNothingIsKept() {
        var model = request(.json(#"{"query": "{ a }"}"#))
        model.switchBody(to: .graphQL)
        #expect(model.body == .graphQL(GraphQLBody(query: "{ a }")))

        var fromGraphQL = request(.graphQL(GraphQLBody(query: "{ b }")))
        fromGraphQL.switchBody(to: .json)
        #expect(fromGraphQL.body == .json(GraphQLBody(query: "{ b }").formattedPayload))
    }

    @Test func everyTypeIsKeptThroughNone() {
        var model = request(.formURLEncoded([KeyValuePair(key: "a", value: "1")]))
        let form = model.body

        model.switchBody(to: .raw)
        model.body = .raw("hello", contentType: "text/csv")
        model.switchBody(to: .none)
        model.switchBody(to: .formURLEncoded)
        #expect(model.body == form)
        model.switchBody(to: .raw)
        #expect(model.body == .raw("hello", contentType: "text/csv"))
    }

    @Test func emptyBodiesAreNotKept() {
        var model = request(.json("  \n"))
        model.switchBody(to: .formURLEncoded)
        model.switchBody(to: .raw)
        model.switchBody(to: .graphQL)

        #expect(model.inactiveBodies.isEmpty)
    }

    @Test func keepsOneBodyPerTypeAndNeverTheActiveOne() {
        var model = request(.json("1"))
        model.switchBody(to: .raw)
        model.body = .raw("text", contentType: "text/plain")
        model.switchBody(to: .json)
        model.body = .json("2")
        model.switchBody(to: .raw)

        #expect(model.inactiveBodies == [.json("2")])
        #expect(!model.inactiveBodies.contains { $0.bodyType == model.body.bodyType })
    }

    @Test func switchingToTheSameTypeChangesNothing() {
        var model = request(.json("1"))
        model.switchBody(to: .json)
        #expect(model.body == .json("1"))
        #expect(model.inactiveBodies.isEmpty)
    }

    // MARK: - Coding

    @Test func inactiveBodiesRoundTripAndAreLeftOutWhileEmpty() throws {
        var model = request(.graphQL(GraphQLBody(query: "{ a }")))
        let plain = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(model)) as? [String: Any])
        #expect(plain["inactiveBodies"] == nil)

        model.inactiveBodies = [.json(#"{"a": 1}"#), .formURLEncoded([KeyValuePair(key: "k", value: "v")])]
        let decoded = try JSONDecoder().decode(HTTPRequestModel.self, from: JSONEncoder().encode(model))
        #expect(encodesTheSame(decoded, model))
        #expect(decoded.inactiveBodies.count == 2)
    }

    @Test func unreadableInactiveBodiesAreDroppedWithoutFailingTheRequest() throws {
        let model = request(.json("{}"))
        var object = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(model)) as? [String: Any])
        object["inactiveBodies"] = [["someFutureType": ["_0": "x"]]]

        let decoded = try JSONDecoder().decode(HTTPRequestModel.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(decoded.body == .json("{}"))
        #expect(decoded.inactiveBodies.isEmpty)
    }

    @MainActor
    @Test func historyLeavesOutInactiveBodies() async throws {
        let appState = AppState(persistsChanges: false, environment: .test(sender: { request, _ in
            NetworkService.SendOutcome.received(NetworkService.SendResult(response: HTTPResponseModel(statusCode: 200, statusText: "OK", requestId: request.id), setCookies: []))
        }))
        let workspace = Workspace(name: "Body Switching")
        appState.workspaces = [workspace]
        let draftId = appState.createDraft(in: workspace.id)
        appState.requests[draftId]?.url = "https://example.com"
        appState.requests[draftId]?.body = .graphQL(GraphQLBody(query: "{ a }"))
        appState.requests[draftId]?.inactiveBodies = [.json(#"{"kept": true}"#)]

        appState.sendRequest(draftId)
        for _ in 0..<100 where appState.history.isEmpty {
            try await Task.sleep(for: .milliseconds(10))
        }

        let entry = try #require(appState.history.first)
        #expect(entry.request.body == .graphQL(GraphQLBody(query: "{ a }")))
        #expect(entry.request.inactiveBodies.isEmpty)
        #expect(appState.requests[draftId]?.inactiveBodies == [.json(#"{"kept": true}"#)])
    }
}
