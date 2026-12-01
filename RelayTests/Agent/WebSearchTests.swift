import Foundation
import Testing
@testable import Relay

private func sse(_ events: [String]) -> String {
    events.map { "data: \($0)\n\n" }.joined()
}

private final class RecordingTransport: @unchecked Sendable {
    private let lock = NSLock()
    private var replies: [(body: String, status: Int)]
    private var _bodies: [JSONValue] = []
    private var _paths: [String] = []
    var bodies: [JSONValue] { lock.withLock { _bodies } }
    var paths: [String] { lock.withLock { _paths } }

    init(_ replies: [(body: String, status: Int)]) {
        self.replies = replies
    }

    func transport() -> AgentModelStreaming.Transport {
        { [self] request in
            let reply = lock.withLock {
                _bodies.append((try? JSONValue.decode(request.httpBody ?? Data())) ?? .null)
                _paths.append(request.url?.path ?? "")
                return replies.removeFirst()
            }
            let response = HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: nil, headerFields: ["Content-Type": reply.status == 200 ? "text/event-stream" : "application/json"])!
            let stream = AsyncThrowingStream<Data, Error> { continuation in
                continuation.yield(Data(reply.body.utf8))
                continuation.finish()
            }
            return (stream, response)
        }
    }
}

private actor Collected {
    private(set) var deltas: [AgentModelDelta] = []
    func add(_ delta: AgentModelDelta) { deltas.append(delta) }
}

private let tool = AgentToolSpec(name: "get_request", description: "d", parameters: ["type": "object"])

private func completed(_ output: String = "[]", status: String = "completed", details: String = "null") -> String {
    #"{"type":"response.\#(status)","response":{"status":"\#(status)","output":\#(output),"incomplete_details":\#(details),"usage":{"input_tokens":3,"output_tokens":5}}}"#
}

struct OpenAIWebSearchTests {
    private func client(_ transport: RecordingTransport) -> ModelTurnDriver {
        ModelTurnDriver(
            provider: IntelligenceProvider.Preset.openAI.makeProvider(),
            apiKey: "key",
            adapter: OpenAIChatAdapter(model: "m"),
            transport: transport.transport(),
            sleep: { _ in }
        )
    }

    private func request(webSearch: Bool = true, messages: [AgentWireMessage] = [.user("hi")]) -> AgentModelRequest {
        AgentModelRequest(system: "sys", messages: messages, tools: [tool], webSearch: webSearch)
    }

    private func assemble(_ text: String) throws -> (reply: AgentModelReply, deltas: [AgentModelDelta]) {
        var parser = ServerSentEventParser()
        var assembler = OpenAIResponses.Assembler()
        var deltas: [AgentModelDelta] = []
        for message in parser.consume(Data(text.utf8), at: 0) + parser.finish(at: 0) where message.kind == .event {
            deltas += try assembler.consume(message.text ?? "")
        }
        return (try assembler.reply(), deltas)
    }

    @Test func staysOnChatCompletionsWhileOff() throws {
        let client = client(RecordingTransport([]))
        #expect(try client.urlRequest(for: request(webSearch: false)).url?.path == "/v1/chat/completions")
        #expect(client.body(for: request(webSearch: false))["tools"]?.arrayValue?.count == 1)
    }

    @Test func buildsAResponsesRequest() throws {
        let client = client(RecordingTransport([]))
        #expect(try client.urlRequest(for: request()).url?.path == "/v1/responses")

        let body = client.body(for: request(messages: [
            .user("hi"),
            .assistant(text: "Looking", toolCalls: [AgentToolCall(id: "c1", name: "get_request", arguments: "{}")]),
            .tool(callId: "c1", content: "done"),
        ]))
        #expect(body["store"] == false)
        #expect(body["instructions"] == "sys")
        #expect(body["messages"] == nil)
        #expect(body["stream_options"] == nil)

        let tools = try #require(body["tools"]?.arrayValue)
        #expect(tools.first?["name"] == "get_request")
        #expect(tools.first?["strict"] == false)
        #expect(tools.first?["function"] == nil)
        #expect(tools.last == ["type": "web_search", "external_web_access": false])

        let input = try #require(body["input"]?.arrayValue)
        #expect(input.map { $0["type"]?.stringValue ?? $0["role"]?.stringValue } == ["user", "assistant", "function_call", "function_call_output"])
        #expect(input[2]["call_id"] == "c1")
        #expect(input[3]["output"] == "done")
    }

    @Test func readsTextCallsAndUsage() throws {
        let (reply, deltas) = try assemble(sse([
            #"{"type":"response.output_text.delta","delta":"Hel"}"#,
            #"{"type":"response.output_text.delta","delta":"lo"}"#,
            #"{"type":"response.output_item.done","output_index":0,"item":{"type":"function_call","id":"fc_1","call_id":"c1","name":"get_request","arguments":"{\"a\":1}"}}"#,
            completed(),
        ]))
        #expect(reply.text == "Hello")
        #expect(reply.finish == .toolCalls)
        #expect(reply.toolCalls == [AgentToolCall(id: "c1", name: "get_request", arguments: #"{"a":1}"#)])
        #expect(reply.usage == AgentUsage(promptTokens: 3, completionTokens: 5))
        #expect(deltas == [.text("Hel"), .text("lo")])
    }

    @Test func reportsASearchAsItRuns() throws {
        let (reply, deltas) = try assemble(sse([
            #"{"type":"response.output_item.added","output_index":0,"item":{"type":"web_search_call","id":"ws_1","status":"in_progress","action":{"type":"search"}}}"#,
            #"{"type":"response.output_item.done","output_index":0,"item":{"type":"web_search_call","id":"ws_1","status":"completed","action":{"type":"search","query":"stripe api version","sources":[{"type":"url","url":"https://a.example"}]}}}"#,
            #"{"type":"response.output_item.done","output_index":1,"item":{"type":"message","content":[{"type":"output_text","text":"Done","annotations":[{"type":"url_citation","url":"https://a.example","title":"A"}]}]}}"#,
            completed(),
        ]))
        #expect(deltas == [
            .webSearch(AgentWebSearchEvent(id: "ws_1", state: .running)),
            .webSearch(AgentWebSearchEvent(id: "ws_1", state: .completed, target: "stripe api version", sources: ["https://a.example"])),
        ])
        #expect(reply.text == "Done")
        #expect(reply.citations == ["https://a.example"])
    }

    @Test func aFailedSearchIsMarked() throws {
        let (_, deltas) = try assemble(sse([
            #"{"type":"response.output_item.done","output_index":0,"item":{"type":"web_search_call","id":"ws_1","status":"failed","action":{"type":"open_page","url":"https://a.example"}}}"#,
            completed(),
        ]))
        #expect(deltas == [.webSearch(AgentWebSearchEvent(id: "ws_1", kind: .openPage, state: .failed, target: "https://a.example"))])
    }

    @Test func endsTheWaysAReplyCan() throws {
        #expect(try assemble(sse([completed(status: "incomplete", details: #"{"reason":"max_output_tokens"}"#)])).reply.finish == .length)
        #expect(throws: AgentModelError.contentFiltered) {
            try assemble(sse([completed(status: "incomplete", details: #"{"reason":"content_filter"}"#)]))
        }
        #expect(throws: AgentModelError.truncated) {
            try assemble(sse([#"{"type":"response.output_text.delta","delta":"Hel"}"#]))
        }
        #expect(throws: AgentModelError.provider("Boom")) {
            try assemble(sse([#"{"type":"response.failed","response":{"error":{"code":"server_error","message":"Boom"}}}"#]))
        }
        #expect(throws: AgentModelError.provider("Bad")) {
            try assemble(sse([#"{"type":"error","code":"x","message":"Bad"}"#]))
        }
    }

    @Test func sendsReasoningBackForTheRestOfTheTurnWithoutIds() async throws {
        let first = sse([
            #"{"type":"response.output_item.done","output_index":0,"item":{"type":"reasoning","id":"rs_1","encrypted_content":"sealed","summary":[]}}"#,
            #"{"type":"response.output_item.done","output_index":1,"item":{"type":"reasoning","id":"rs_2","summary":[]}}"#,
            #"{"type":"response.output_item.done","output_index":2,"item":{"type":"web_search_call","id":"ws_1","status":"completed","action":{"type":"search","query":"q"}}}"#,
            #"{"type":"response.output_item.done","output_index":3,"item":{"type":"function_call","id":"fc_1","call_id":"c1","name":"get_request","arguments":"not json"}}"#,
            completed(),
        ])
        let transport = RecordingTransport([(first, 200), (sse([completed()]), 200)])
        let client = client(transport)

        let reply = try await client.complete(request()) { _ in }
        _ = try await client.complete(request(messages: [
            .user("hi"),
            .assistant(text: nil, toolCalls: [AgentToolCall(id: reply.toolCalls[0].id, name: "get_request", arguments: "{}")]),
            .tool(callId: "c1", content: "done"),
        ])) { _ in }

        let input = try #require(transport.bodies[1]["input"]?.arrayValue)
        #expect(input.map { $0["type"]?.stringValue ?? "user" } == ["user", "reasoning", "web_search_call", "function_call", "function_call_output"])
        #expect(input.allSatisfy { $0["id"] == nil })
        #expect(input[1]["encrypted_content"] == "sealed")
        // As the transcript has it, not as the model wrote it.
        #expect(input[3]["arguments"] == "{}")
    }

    @Test func aModelWithoutReasoningIsAskedAgainWithoutIt() async throws {
        let refused = #"{"error":{"message":"Encrypted content is not supported with this model.","param":"include"}}"#
        let transport = RecordingTransport([(refused, 400), (sse([completed()]), 200)])
        _ = try await client(transport).complete(request()) { _ in }

        #expect(transport.bodies[0]["include"]?.arrayValue?.contains("reasoning.encrypted_content") == true)
        #expect(transport.bodies[1]["include"] == ["web_search_call.action.sources"])
    }

    @Test func aModelWithoutSearchSaysSo() async {
        let refused = #"{"error":{"message":"Tool 'web_search' is not supported with gpt-3.5-turbo."}}"#
        let transport = RecordingTransport([(refused, 400)])
        await #expect(throws: AgentModelError.webSearchUnsupported) {
            _ = try await client(transport).complete(request()) { _ in }
        }
        #expect(transport.paths == ["/v1/responses"])
    }

    @Test func aSearchRowDoesntWaitForMoreOutput() async throws {
        let transport = RecordingTransport([(sse([
            #"{"type":"response.output_item.added","output_index":0,"item":{"type":"web_search_call","id":"ws_1","status":"in_progress","action":{"type":"search"}}}"#,
            completed(),
        ]), 200)])
        let collected = Collected()
        _ = try await client(transport).complete(request()) { await collected.add($0) }
        #expect(await collected.deltas == [.webSearch(AgentWebSearchEvent(id: "ws_1", state: .running))])
    }
}

struct OpenRouterWebSearchTests {
    private func client(_ preset: IntelligenceProvider.Preset = .openRouter) -> ModelTurnDriver {
        let provider = preset.makeProvider()
        return ModelTurnDriver(provider: provider, apiKey: "key", adapter: AgentController.makeAdapter(provider: provider, model: ProviderModel(id: "m")), transport: RecordingTransport([]).transport())
    }

    @Test func addsTheServerToolAfterTheFunctions() throws {
        let client = client()
        let request = AgentModelRequest(system: "s", messages: [.user("hi")], tools: [tool], webSearch: true)
        #expect(try client.urlRequest(for: request).url?.path == "/api/v1/chat/completions")

        let tools = try #require(client.body(for: request)["tools"]?.arrayValue)
        #expect(tools.first?["type"] == "function")
        #expect(tools.last == ["type": "openrouter:web_search", "parameters": ["engine": "exa"]])
    }

    @Test func offMeansNoServerTool() throws {
        let tools = try #require(client().body(for: AgentModelRequest(system: "s", messages: [], tools: [tool]))["tools"]?.arrayValue)
        #expect(tools.count == 1)
    }

    @Test func readsCitationsOnceEach() throws {
        var assembler = ChatCompletionsAssembler()
        _ = try assembler.consume(#"{"choices":[{"delta":{"content":"Hi","annotations":[{"type":"url_citation","url_citation":{"url":"https://a.example","title":"A"}}]},"finish_reason":null}]}"#)
        _ = try assembler.consume(#"{"choices":[{"delta":{"annotations":[{"type":"url_citation","url_citation":{"url":"https://a.example"}},{"type":"url_citation","url_citation":{"url":"https://b.example"}}]},"finish_reason":"stop"}]}"#)
        #expect(try assembler.reply().citations == ["https://a.example", "https://b.example"])
    }

    @Test func onlyOpenAIAndOpenRouterHaveIt() {
        #expect(IntelligenceProvider.Preset.openAI.makeProvider().supportsHostedWebSearch)
        #expect(IntelligenceProvider.Preset.openRouter.makeProvider().supportsHostedWebSearch)
        for preset in [IntelligenceProvider.Preset.groq, .ollama, .lmStudio, .custom] {
            #expect(!preset.makeProvider().supportsHostedWebSearch)
        }
    }
}

@MainActor
struct AgentWebSearchSessionTests {
    private func session() -> AgentSession {
        AgentSession(conversation: AgentConversation(title: AgentConversation.untitled, messages: []))
    }

    private func steps(_ session: AgentSession) -> [AgentToolStep] {
        session.conversation.messages.flatMap { message -> [AgentToolStep] in
            if case .toolRun(let run) = message.content { return run.steps }
            return []
        }
    }

    @Test func oneSearchKeepsOneRow() {
        let session = session()
        session.modelCallWillStart()
        session.modelDidProduce(.webSearch(AgentWebSearchEvent(id: "ws", state: .running)))
        #expect(steps(session).map(\.status) == [.running])

        session.modelDidProduce(.webSearch(AgentWebSearchEvent(id: "ws", state: .completed, target: "stripe", sources: ["https://a.example"])))
        let step = steps(session).first
        #expect(steps(session).count == 1)
        #expect(step?.label == "Search Web")
        #expect(step?.chip == "stripe")
        #expect(step?.status == .succeeded)
        #expect(step?.detail.map(\.text) == ["https://a.example"])
    }

    @Test func citationsAloneShowARow() {
        let session = session()
        session.modelCallWillStart()
        session.modelCallDidFinish(AgentModelReply(text: "Hi", reasoning: "", toolCalls: [], finish: .stop, citations: ["https://a.example"]))
        #expect(steps(session).map(\.chip) == ["1 source"])
    }

    @Test func citationsDontRepeatAStreamedSearch() {
        let session = session()
        session.modelCallWillStart()
        session.modelDidProduce(.webSearch(AgentWebSearchEvent(id: "ws", state: .completed)))
        session.modelCallDidFinish(AgentModelReply(text: "Hi", reasoning: "", toolCalls: [], finish: .stop, citations: ["https://a.example"]))
        #expect(steps(session).count == 1)
    }

    @Test func theSystemPromptMentionsItOnlyWhenOffered() {
        let on = AgentSystemPrompt.make(hasWebSearch: true)
        let off = AgentSystemPrompt.make()
        #expect(on.contains("search the web"))
        #expect(!off.contains("search the web"))
    }
}

private final class FixedExecutor: AgentToolExecuting {
    let tools: [AgentToolSpec] = []
    func execute(_ call: AgentToolCall, arguments: [String: JSONValue]) async -> AgentToolOutput {
        AgentToolOutput(content: "", isError: false)
    }
}

private final class CapturingClient: AgentModelClient, @unchecked Sendable {
    private let lock = NSLock()
    private var _requests: [AgentModelRequest] = []
    var requests: [AgentModelRequest] { lock.withLock { _requests } }

    func complete(_ request: AgentModelRequest, onDelta: @escaping @Sendable (AgentModelDelta) async -> Void) async throws -> AgentModelReply {
        lock.withLock { _requests.append(request) }
        return AgentModelReply(text: "Done", reasoning: "", toolCalls: [], finish: .stop)
    }
}

private final class MinimalHost: AgentLoopHost {
    var transcript: [AgentWireMessage] = [.user("hi")]
    func append(_ message: AgentWireMessage) { transcript.append(message) }
    func modelCallWillStart() {}
    func modelDidProduce(_ delta: AgentModelDelta) {}
    func modelCallDidFinish(_ reply: AgentModelReply) {}
}

@MainActor
struct AgentLoopWebSearchTests {
    @Test func theLoopAsksTheSettingForEachCall() async throws {
        for enabled in [false, true] {
            let client = CapturingClient()
            let loop = AgentLoop(client: client, executor: FixedExecutor(), contextLength: nil, usesWebSearch: { enabled }, systemPrompt: { "s" })
            _ = try await loop.run(host: MinimalHost())
            #expect(client.requests.map(\.webSearch) == [enabled])
        }
    }
}
