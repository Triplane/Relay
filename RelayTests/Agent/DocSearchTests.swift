import Foundation
import Testing
@testable import Relay

private actor RecordingTransport {
    private(set) var requests: [URLRequest] = []
    private var replies: [(body: String, status: Int, headers: [String: String])]

    init(_ replies: [(body: String, status: Int, headers: [String: String])]) {
        self.replies = replies
    }

    func answer(_ request: URLRequest) -> (Data, HTTPURLResponse) {
        requests.append(request)
        let reply = replies.isEmpty ? (body: "", status: 202, headers: [:]) : replies.removeFirst()
        return (Data(reply.body.utf8), HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: nil, headerFields: reply.headers)!)
    }

    func messages() throws -> [[String: JSONValue]] {
        try requests.map { try JSONValue.decode($0.httpBody ?? Data()).objectValue ?? [:] }
    }
}

private func sse(_ json: String) -> (body: String, status: Int, headers: [String: String]) {
    ("event: message\ndata: \(json)\n\n", 200, ["Content-Type": "text/event-stream"])
}

private let initialized = sse(#"{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":"2025-03-26","capabilities":{}}}"#)
private let notified: (body: String, status: Int, headers: [String: String]) = ("", 202, [:])

@MainActor
private func client(_ transport: RecordingTransport) -> DocSearchClient {
    DocSearchClient(transport: { await transport.answer($0) })
}

struct DocSearchArgumentTests {
    @Test func onlyDeclaredFieldsAreSent() throws {
        let fields = try DocSearchTools.outgoing(tool: DocSearchTools.searchDocs, arguments: [
            "library": " Stripe ",
            "query": "how to verify webhooks",
            "originalQuery": "my whole message, with https://internal.example",
            "userIntent": "reasoning",
            "somethingElse": true
        ])
        #expect(fields == ["library": "Stripe", "query": "how to verify webhooks"])
    }

    @Test func limitsAreClamped() throws {
        let fields = try DocSearchTools.outgoing(tool: DocSearchTools.searchDocs, arguments: [
            "library": "Vite", "query": "q", "maxResults": 100, "maxDocsets": 0
        ])
        #expect(fields["maxResults"]?.intValue == 8)
        #expect(fields["maxDocsets"]?.intValue == 1)
    }

    @Test func aMissingFieldIsAnError() {
        #expect(throws: MCPToolInputError.self) {
            try DocSearchTools.outgoing(tool: DocSearchTools.searchDocs, arguments: ["query": "q"])
        }
        #expect(throws: MCPToolInputError.self) {
            try DocSearchTools.outgoing(tool: DocSearchTools.queryDocs, arguments: ["query": "q", "docsetIds": []])
        }
    }

    @Test func docsetIdsMustLookLikeAlgoliasIds() throws {
        for id in ["website/docs.stripe.com", "repo/vitejs/vite", "repo/vercel/next.js", "repo/64bit/async-openai"] {
            #expect(DocSearchTools.isDocsetId(id), "\(id)")
        }
        for id in ["Stripe", "website/", "/repo/a", "repo/a b", "repo/a/b/c/d", "REPO/a", "repo/{\"token\":1}", "repo/.hidden", "website/docs.example?q=1"] {
            #expect(!DocSearchTools.isDocsetId(id), "\(id)")
        }

        let fields = try DocSearchTools.outgoing(tool: DocSearchTools.queryDocs, arguments: ["query": "q", "docsetIds": [" repo/vitejs/vite "]])
        #expect(fields["docsetIds"] == ["repo/vitejs/vite"])
        #expect(throws: MCPToolInputError.self) {
            try DocSearchTools.outgoing(tool: DocSearchTools.queryDocs, arguments: ["query": "q", "docsetIds": ["repo/vitejs/vite", "the response body was secret"]])
        }
    }

    @Test func aLongQueryIsRefused() {
        let long = String(repeating: "a", count: DocSearchTools.maximumQueryLength + 1)
        #expect(throws: MCPToolInputError.self) {
            try DocSearchTools.outgoing(tool: DocSearchTools.resolveDocset, arguments: ["query": .string(long)])
        }
    }

    @Test func specsOfferNoFreeTextBeyondTheSearch() {
        for spec in DocSearchTools.specs {
            let properties = spec.parameters.objectValue?["properties"]?.objectValue ?? [:]
            #expect(properties["originalQuery"] == nil)
            #expect(properties["userIntent"] == nil)
        }
    }
}

@MainActor
struct DocSearchClientTests {
    @Test func handshakesOnceThenCallsTheTool() async throws {
        let transport = RecordingTransport([
            (initialized.body, 200, initialized.headers.merging(["Mcp-Session-Id": "abc"]) { $1 }),
            notified,
            sse(#"{"jsonrpc":"2.0","id":2,"result":{"content":[{"type":"text","text":"one"},{"type":"text","text":"two"}]}}"#),
            sse(#"{"jsonrpc":"2.0","id":3,"result":{"content":[{"type":"text","text":"three"}]}}"#)
        ])
        let docSearch = client(transport)

        let first = await docSearch.call(tool: DocSearchTools.searchDocs, arguments: ["library": "Vite", "query": "q", "originalQuery": "secret"])
        #expect(first == MCPToolResult(text: "one\n\ntwo", structuredContent: nil, isError: false))
        let second = await docSearch.call(tool: DocSearchTools.resolveDocset, arguments: ["query": "Vite"])
        #expect(second.text == "three")

        let messages = try await transport.messages()
        #expect(messages.compactMap { $0["method"]?.stringValue } == ["initialize", "notifications/initialized", "tools/call", "tools/call"])
        #expect(messages[2]["params"]?.objectValue?["arguments"] == ["library": "Vite", "query": "q"])

        let requests = await transport.requests
        #expect(requests.allSatisfy { $0.url == DocSearchClient.endpoint && $0.httpMethod == "POST" })
        #expect(requests[0].value(forHTTPHeaderField: "Accept") == "application/json, text/event-stream")
        #expect(requests[0].value(forHTTPHeaderField: "Mcp-Session-Id") == nil)
        #expect(requests[2].value(forHTTPHeaderField: "Mcp-Session-Id") == "abc")
        #expect(requests[2].value(forHTTPHeaderField: "MCP-Protocol-Version") == "2025-03-26")
    }

    @Test func readsAPlainJSONReply() async {
        let transport = RecordingTransport([
            (#"{"jsonrpc":"2.0","id":1,"result":{}}"#, 200, ["Content-Type": "application/json"]),
            notified,
            (#"{"jsonrpc":"2.0","id":2,"result":{"content":[{"type":"text","text":"found"}],"isError":true}}"#, 200, ["Content-Type": "application/json"])
        ])
        let result = await client(transport).call(tool: DocSearchTools.resolveDocset, arguments: ["query": "Vite"])
        #expect(result == MCPToolResult(text: "found", structuredContent: nil, isError: true))
    }

    @Test func aBadCallNeverReachesTheNetwork() async {
        let transport = RecordingTransport([])
        let result = await client(transport).call(tool: DocSearchTools.searchDocs, arguments: [:])
        #expect(result.isError)
        #expect(await transport.requests.isEmpty)
    }

    @Test func failuresBecomeErrorResults() async {
        let refused = await client(RecordingTransport([("", 429, [:])])).call(tool: DocSearchTools.resolveDocset, arguments: ["query": "Vite"])
        #expect(refused == .failure("Algolia returned HTTP 429."))

        let rpcError = await client(RecordingTransport([
            initialized, notified,
            sse(#"{"jsonrpc":"2.0","id":2,"error":{"code":-32602,"message":"Invalid params"}}"#)
        ])).call(tool: DocSearchTools.resolveDocset, arguments: ["query": "Vite"])
        #expect(rpcError == .failure("Invalid params"))

        let garbled = await client(RecordingTransport([initialized, notified, ("nope", 200, [:])])).call(tool: DocSearchTools.resolveDocset, arguments: ["query": "Vite"])
        #expect(garbled.isError)
    }

    @Test func aStoppedSearchIsAnErrorResult() async {
        let docSearch = DocSearchClient(transport: { _ in throw CancellationError() })
        let result = await docSearch.call(tool: DocSearchTools.resolveDocset, arguments: ["query": "Vite"])
        #expect(result == .failure("The search was stopped."))
    }

    @Test func findsSourcesOnce() {
        let text = "Searched docsets:\n\nSource: https://a.example/1\n\nbody\nSource: https://a.example/2\nSource: https://a.example/1"
        #expect(DocSearchTools.sources(in: text) == ["https://a.example/1", "https://a.example/2"])
    }
}

private final class FakeDocSearch: DocSearching, @unchecked Sendable {
    private let lock = NSLock()
    private var _calls: [String] = []
    var calls: [String] { lock.withLock { _calls } }

    func call(tool: String, arguments: [String: JSONValue]) async -> MCPToolResult {
        lock.withLock { _calls.append(tool) }
        return MCPToolResult(text: "Source: https://docs.example/page\n\ndocs", structuredContent: nil, isError: false)
    }
}

@MainActor
struct AgentDocSearchTests {
    private func executor(enabled: @escaping () -> Bool, client: DocSearching) -> (AgentToolExecutor, AgentSession) {
        let appState = AppState(persistsChanges: false)
        let session = AgentSession(conversation: AgentConversation(title: AgentConversation.untitled, messages: []))
        let host = MCPToolHost(appState: appState)
        return (AgentToolExecutor(host: host, appState: appState, session: session, docSearch: AgentDocSearch(isEnabled: enabled, client: client)), session)
    }

    private func call(_ name: String, arguments: String = #"{"library":"Vite","query":"q"}"#) -> AgentToolCall {
        AgentToolCall(id: "1", name: name, arguments: arguments)
    }

    @Test func toolsFollowTheSetting() {
        var enabled = false
        let (executor, session) = executor(enabled: { enabled }, client: FakeDocSearch())
        _ = session
        #expect(!executor.tools.contains { DocSearchTools.handles($0.name) })
        enabled = true
        #expect(executor.tools.filter { DocSearchTools.handles($0.name) }.count == 3)
        // Appended, so the prefix a provider may have cached stays the same.
        #expect(executor.tools.prefix(MCPToolCatalog.agentTools.count).map(\.name) == MCPToolCatalog.agentTools.map(\.name))
    }

    @Test func aSearchRunsWithoutApprovalAndShowsItsSources() async {
        let fake = FakeDocSearch()
        let (executor, session) = executor(enabled: { true }, client: fake)
        let output = await executor.execute(call(DocSearchTools.searchDocs), arguments: ["library": "Vite", "query": "q"])

        #expect(!output.isError)
        #expect(output.content.contains("docs"))
        #expect(fake.calls == [DocSearchTools.searchDocs])
        #expect(!session.hasPendingApproval)
    }

    @Test func aTurnMakesAtMostFiveSearches() async {
        let fake = FakeDocSearch()
        let (executor, session) = executor(enabled: { true }, client: fake)
        _ = session

        // A call the model has to correct isn't sent and doesn't count.
        let invalid = await executor.execute(call(DocSearchTools.searchDocs), arguments: ["query": "q"])
        #expect(invalid.isError)
        for _ in 0..<DocSearchTools.maximumCallsPerTurn {
            let output = await executor.execute(call(DocSearchTools.searchDocs), arguments: ["library": "Vite", "query": "q"])
            #expect(!output.isError)
        }
        let refused = await executor.execute(call(DocSearchTools.searchDocs), arguments: ["library": "Vite", "query": "q"])

        #expect(refused.isError)
        #expect(refused.content.contains("limited to \(DocSearchTools.maximumCallsPerTurn) calls"))
        #expect(fake.calls.count == DocSearchTools.maximumCallsPerTurn)
    }

    @Test func switchingOffStopsTheClientBeingCalled() async {
        let fake = FakeDocSearch()
        let (executor, session) = executor(enabled: { false }, client: fake)
        _ = session
        let output = await executor.execute(call(DocSearchTools.searchDocs), arguments: ["library": "Vite", "query": "q"])
        #expect(output.isError)
        #expect(fake.calls.isEmpty)
    }

    @Test func theSystemPromptMentionsItOnlyWhenOffered() {
        let on = AgentSystemPrompt.make(hasDocSearch: true)
        let off = AgentSystemPrompt.make()
        #expect(on.contains("algolia_docsearch"))
        #expect(!off.contains("algolia_docsearch"))
    }

    @Test func aSearchShowsARow() {
        let step = AgentToolPresentation.step(id: "1", tool: DocSearchTools.searchDocs, arguments: ["library": "Stripe", "query": "q"], target: nil)
        #expect(step.label == "Search Docs")
        #expect(step.chip == "Stripe")
        let finished = AgentToolPresentation.finished(step, tool: DocSearchTools.searchDocs, result: MCPToolResult(text: "Source: https://x.example/a", structuredContent: nil, isError: false))
        #expect(finished.detail.map(\.text) == ["https://x.example/a"])
    }
}
