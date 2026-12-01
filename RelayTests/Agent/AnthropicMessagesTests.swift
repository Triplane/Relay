import Foundation
import Testing
@testable import Relay

/// An event stream as Anthropic writes it: each event named, its data on one line.
private func stream(_ events: [String]) -> String {
    events.map { data in
        let type = (try? JSONValue.decode(Data(data.utf8)))?["type"]?.stringValue ?? "message"
        return "event: \(type)\ndata: \(data)\n\n"
    }.joined()
}

/// Runs `text` through the real parser and the assembler, split at `split` if given.
private func assemble(_ text: String, splitAt split: Int? = nil) throws -> (assembler: AnthropicMessages.Assembler, deltas: [AgentModelDelta]) {
    let data = Data(text.utf8)
    let chunks = split.map { [data.prefix($0), data.suffix(from: $0)] } ?? [data[...]]
    var parser = ServerSentEventParser()
    var assembler = AnthropicMessages.Assembler()
    var deltas: [AgentModelDelta] = []
    for chunk in chunks {
        for message in parser.consume(Data(chunk), at: 0) where message.kind == .event {
            deltas += try assembler.consume(message.text ?? "")
        }
    }
    for message in parser.finish(at: 0) where message.kind == .event {
        deltas += try assembler.consume(message.text ?? "")
    }
    return (assembler, deltas)
}

private let messageStart = #"{"type":"message_start","message":{"id":"msg_1","type":"message","role":"assistant","content":[],"usage":{"input_tokens":10,"cache_read_input_tokens":90,"output_tokens":1}}}"#
private let messageStop = #"{"type":"message_stop"}"#

private func messageDelta(_ reason: String) -> String {
    #"{"type":"message_delta","delta":{"stop_reason":"\#(reason)"},"usage":{"output_tokens":42}}"#
}

/// Thinking, some text, then a tool call whose input arrives in pieces.
private let toolTurn = stream([
    messageStart,
    #"{"type":"content_block_start","index":0,"content_block":{"type":"thinking","thinking":"","signature":""}}"#,
    #"{"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"Look it up."}}"#,
    #"{"type":"content_block_delta","index":0,"delta":{"type":"signature_delta","signature":"sig-abc"}}"#,
    #"{"type":"content_block_stop","index":0}"#,
    #"{"type":"content_block_start","index":1,"content_block":{"type":"text","text":""}}"#,
    #"{"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":"Let me "}}"#,
    #"{"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":"check."}}"#,
    #"{"type":"content_block_stop","index":1}"#,
    #"{"type":"content_block_start","index":2,"content_block":{"type":"tool_use","id":"toolu_1","name":"get_request","input":{}}}"#,
    #"{"type":"content_block_delta","index":2,"delta":{"type":"input_json_delta","partial_json":""}}"#,
    #"{"type":"content_block_delta","index":2,"delta":{"type":"input_json_delta","partial_json":"{\"requestId\":"}}"#,
    #"{"type":"content_block_delta","index":2,"delta":{"type":"input_json_delta","partial_json":"\"abc\"}"}}"#,
    #"{"type":"content_block_stop","index":2}"#,
    messageDelta("tool_use"),
    messageStop,
])

/// A web search, its results, then cited text.
private let searchTurn = stream([
    messageStart,
    #"{"type":"content_block_start","index":0,"content_block":{"type":"server_tool_use","id":"srvtoolu_1","name":"web_search","input":{}}}"#,
    #"{"type":"content_block_delta","index":0,"delta":{"type":"input_json_delta","partial_json":"{\"query\":\"relay http\"}"}}"#,
    #"{"type":"content_block_stop","index":0}"#,
    #"{"type":"content_block_start","index":1,"content_block":{"type":"web_search_tool_result","tool_use_id":"srvtoolu_1","content":[{"type":"web_search_result","url":"https://a.example","title":"A","encrypted_content":"x"},{"type":"web_search_result","url":"https://b.example","title":"B","encrypted_content":"y"}]}}"#,
    #"{"type":"content_block_stop","index":1}"#,
    #"{"type":"content_block_start","index":2,"content_block":{"type":"text","text":""}}"#,
    #"{"type":"content_block_delta","index":2,"delta":{"type":"citations_delta","citation":{"type":"web_search_result_location","url":"https://a.example","title":"A","cited_text":"t","encrypted_index":"e"}}}"#,
    #"{"type":"content_block_delta","index":2,"delta":{"type":"text_delta","text":"Found it."}}"#,
    #"{"type":"content_block_stop","index":2}"#,
    messageDelta("end_turn"),
    messageStop,
])

struct AnthropicMessagesAssemblerTests {
    @Test func assemblesThinkingTextAndToolCalls() throws {
        let (assembler, deltas) = try assemble(toolTurn)
        let reply = try assembler.reply()
        #expect(reply.text == "Let me check.")
        #expect(reply.reasoning == "Look it up.")
        #expect(reply.finish == .toolCalls)
        #expect(reply.toolCalls == [AgentToolCall(id: "toolu_1", name: "get_request", arguments: #"{"requestId":"abc"}"#)])
        #expect(reply.usage == AgentUsage(promptTokens: 100, completionTokens: 42))
        #expect(deltas == [.reasoning("Look it up."), .text("Let me "), .text("check.")])
    }

    @Test func isTheSameWhereverTheBytesAreSplit() throws {
        let whole = try assemble(toolTurn).assembler.reply()
        for split in stride(from: 0, through: Data(toolTurn.utf8).count, by: 7) {
            #expect(try assemble(toolTurn, splitAt: split).assembler.reply() == whole)
        }
    }

    @Test func keepsBlocksAsTheAPITakesThemBack() throws {
        let blocks = try assemble(toolTurn).assembler.contentBlocks
        #expect(blocks.count == 3)
        #expect(blocks[0] == ["type": "thinking", "thinking": "Look it up.", "signature": "sig-abc"])
        #expect(blocks[1] == ["type": "text", "text": "Let me check."])
        #expect(blocks[2] == ["type": "tool_use", "id": "toolu_1", "name": "get_request", "input": ["requestId": "abc"]])
    }

    @Test func showsSearchesAndCollectsCitations() throws {
        let (assembler, deltas) = try assemble(searchTurn)
        let reply = try assembler.reply()
        #expect(reply.text == "Found it.")
        #expect(reply.finish == .stop)
        #expect(reply.citations == ["https://a.example"])
        let searches = deltas.compactMap { delta -> AgentWebSearchEvent? in
            if case .webSearch(let event) = delta { event } else { nil }
        }
        #expect(searches == [
            AgentWebSearchEvent(id: "srvtoolu_1", state: .running, target: nil),
            AgentWebSearchEvent(id: "srvtoolu_1", state: .running, target: "relay http"),
            AgentWebSearchEvent(id: "srvtoolu_1", state: .completed, target: "relay http", sources: ["https://a.example", "https://b.example"]),
        ])
        let text = try #require(assembler.contentBlocks.last)
        #expect(text["citations"]?.arrayValue?.count == 1)
    }

    @Test func aFailedSearchIsMarked() throws {
        let (_, deltas) = try assemble(stream([
            messageStart,
            #"{"type":"content_block_start","index":0,"content_block":{"type":"web_search_tool_result","tool_use_id":"s","content":{"type":"web_search_tool_result_error","error_code":"max_uses_exceeded"}}}"#,
            messageDelta("end_turn"),
            messageStop,
        ]))
        #expect(deltas == [.webSearch(AgentWebSearchEvent(id: "s", state: .failed))])
    }

    @Test func stopReasonsMapToFinishes() throws {
        func finish(_ reason: String) throws -> AgentModelReply.Finish {
            try assemble(stream([messageStart, messageDelta(reason), messageStop])).assembler.reply().finish
        }
        #expect(try finish("end_turn") == .stop)
        #expect(try finish("max_tokens") == .length)
        #expect(try assemble(stream([messageStart, messageDelta("pause_turn"), messageStop])).assembler.isPaused)
        #expect(throws: AgentModelError.contentFiltered) {
            try assemble(stream([messageStart, messageDelta("refusal"), messageStop])).assembler.reply()
        }
    }

    @Test func endingWithoutAStopReasonIsTruncated() {
        #expect(throws: AgentModelError.truncated) {
            try assemble(stream([messageStart, #"{"type":"content_block_start","index":0,"content_block":{"type":"text","text":"Hi"}}"#])).assembler.reply()
        }
    }

    @Test func anErrorInsideTheStreamIsThrown() {
        #expect(throws: AgentModelError.provider("Overloaded")) {
            try assemble(stream([messageStart, #"{"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}}"#]))
        }
    }

    @Test func aWholeMessageIsRead() throws {
        var assembler = AnthropicMessages.Assembler()
        let deltas = try assembler.consume(#"{"type":"message","content":[{"type":"text","text":"Hi"},{"type":"tool_use","id":"t","name":"x","input":{"a":1}}],"stop_reason":"tool_use","usage":{"input_tokens":3,"output_tokens":4}}"#)
        #expect(deltas == [.text("Hi")])
        #expect(assembler.hasFinished)
        let reply = try assembler.reply()
        #expect(reply.toolCalls == [AgentToolCall(id: "t", name: "x", arguments: #"{"a":1}"#)])
    }
}

struct AnthropicMessagesBodyTests {
    private let tools = [AgentToolSpec(name: "get_request", description: "Gets one.", parameters: ["type": "object", "properties": [:]])]

    @Test func buildsTheBody() throws {
        let request = AgentModelRequest(system: "Be brief.", messages: [.user("hi")], tools: tools)
        let body = AnthropicMessages.body(model: "claude-opus-5-5", options: .init(maxTokens: 64_000, adaptiveThinking: true), request: request, memory: .init())
        #expect(body["model"] == "claude-opus-5-5")
        #expect(body["max_tokens"] == 64_000)
        #expect(body["stream"] == true)
        #expect(body["system"] == "Be brief.")
        #expect(body["cache_control"] == ["type": "ephemeral"])
        #expect(body["thinking"] == ["type": "adaptive", "display": "summarized"])
        #expect(body["temperature"] == nil)
        #expect(body["tools"] == [["name": "get_request", "description": "Gets one.", "input_schema": ["type": "object", "properties": [:]]]])
        #expect(body["messages"] == [["role": "user", "content": [["type": "text", "text": "hi"]]]])
    }

    @Test func thinkingIsOnlyAskedOfModelsThatTakeIt() {
        let request = AgentModelRequest(system: "", messages: [.user("hi")], tools: [])
        let body = AnthropicMessages.body(model: "claude-haiku-4-5", options: .init(), request: request, memory: .init())
        #expect(body["thinking"] == nil)
        #expect(body["system"] == nil)
        #expect(body["tools"] == nil)
    }

    @Test func optionsComeFromTheModelsEntry() {
        #expect(AnthropicMessages.ModelOptions(model: ProviderModel(id: "a", maxOutputTokens: 128_000, supportsAdaptiveThinking: true))
            == .init(maxTokens: AnthropicMessages.maximumMaxTokens, adaptiveThinking: true))
        #expect(AnthropicMessages.ModelOptions(model: ProviderModel(id: "b", maxOutputTokens: 8_192))
            == .init(maxTokens: 8_192, adaptiveThinking: false))
        #expect(AnthropicMessages.ModelOptions(model: ProviderModel(id: "typed-by-hand"))
            == .init(maxTokens: AnthropicMessages.defaultMaxTokens, adaptiveThinking: false))
    }

    @Test func aSchemaWithoutATypeBecomesAnObject() {
        let request = AgentModelRequest(system: "", messages: [.user("hi")], tools: [AgentToolSpec(name: "x", description: "", parameters: ["properties": [:]])])
        let body = AnthropicMessages.body(model: "m", options: .init(), request: request, memory: .init())
        #expect(body["tools"]?.arrayValue?.first?["input_schema"]?["type"] == "object")
    }

    @Test func webSearchComesAfterTheFunctions() {
        var memory = TurnMemory()
        var request = AgentModelRequest(system: "", messages: [.user("hi")], tools: tools)
        request.webSearch = true
        let search = AnthropicMessages.body(model: "m", options: .init(), request: request, memory: memory)["tools"]?.arrayValue?.last
        #expect(search == ["type": "web_search_20260209", "name": "web_search", "max_uses": 5])

        memory.apply(.webSearchVersionRefused)
        let basic = AnthropicMessages.body(model: "m", options: .init(), request: request, memory: memory)["tools"]?.arrayValue?.last
        #expect(basic?["type"] == "web_search_20250305")
    }

    @Test func joinsAStepsResultsIntoOneUserMessage() {
        let messages = AnthropicMessages.encode([
            .user("Check both."),
            .assistant(text: nil, toolCalls: [
                AgentToolCall(id: "a", name: "x", arguments: #"{"n":1}"#),
                AgentToolCall(id: "b", name: "x", arguments: "not json"),
            ]),
            .tool(callId: "a", content: "one"),
            .tool(callId: "b", content: "two"),
            .user("And then?"),
            .assistant(text: "", toolCalls: []),
        ], memory: .init())
        #expect(messages == [
            ["role": "user", "content": [["type": "text", "text": "Check both."]]],
            ["role": "assistant", "content": [
                ["type": "tool_use", "id": "a", "name": "x", "input": ["n": 1]],
                ["type": "tool_use", "id": "b", "name": "x", "input": [:]],
            ]],
            ["role": "user", "content": [
                ["type": "tool_result", "tool_use_id": "a", "content": "one"],
                ["type": "tool_result", "tool_use_id": "b", "content": "two"],
                ["type": "text", "text": "And then?"],
            ]],
        ])
    }

    @Test func replaysThisTurnsThinking() throws {
        var memory = TurnMemory()
        let call = AgentToolCall(id: "toolu_1", name: "get_request", arguments: #"{"requestId":"abc"}"#)
        memory.remember(try assemble(toolTurn).assembler.contentBlocks, for: [call])
        let wire: [AgentWireMessage] = [.user("hi"), .assistant(text: "Let me check.", toolCalls: [call]), .tool(callId: "toolu_1", content: "ok")]

        let replayed = AnthropicMessages.encode(wire, memory: memory)[1]["content"]?.arrayValue
        #expect(replayed?.first == ["type": "thinking", "thinking": "Look it up.", "signature": "sig-abc"])
        #expect(replayed?.count == 3)

        memory.apply(.thinkingSignatureRejected)
        let without = AnthropicMessages.encode(wire, memory: memory)[1]["content"]?.arrayValue
        #expect(without?.map { $0["type"] } == ["text", "tool_use"])
    }

    @Test func blocksThatDontCoverTheCallsAreNotReplayed() throws {
        var memory = TurnMemory()
        let other = AgentToolCall(id: "other", name: "x", arguments: "{}")
        memory.remember(try assemble(toolTurn).assembler.contentBlocks, for: [other])
        let content = AnthropicMessages.encode([.user("hi"), .assistant(text: nil, toolCalls: [other])], memory: memory)[1]["content"]
        #expect(content == [["type": "tool_use", "id": "other", "name": "x", "input": [:]]])
    }

    @Test func classifiesAnthropicsErrors() {
        #expect(AgentModelError.classify(status: 400, code: "invalid_request_error", message: "prompt is too long: 1200000 tokens > 1000000 maximum") == .contextExceeded)
        #expect(AgentModelError.classify(status: 400, code: "invalid_request_error", message: "Your credit balance is too low to access the Anthropic API.") == .quotaExceeded("Your credit balance is too low to access the Anthropic API."))
        #expect(AgentModelError.classify(status: 400, code: "invalid_request_error", message: "'claude-3-haiku' does not support tool types: web_search_20250305.") == .webSearchUnsupported)
    }
}

private final class ScriptedTransport: @unchecked Sendable {
    struct Answer {
        var status: Int
        var headers: [String: String] = ["Content-Type": "text/event-stream"]
        var body: String
    }

    private let lock = NSLock()
    private var answers: [Answer]
    private(set) var requests: [URLRequest] = []
    private(set) var sleeps: [Duration] = []

    init(_ answers: [Answer]) {
        self.answers = answers
    }

    var bodies: [JSONValue] {
        lock.withLock { requests.compactMap { $0.httpBody.flatMap { try? JSONValue.decode($0) } } }
    }

    func transport() -> AgentModelStreaming.Transport {
        { [self] request in
            let answer = lock.withLock {
                requests.append(request)
                return answers.removeFirst()
            }
            let response = HTTPURLResponse(url: request.url!, statusCode: answer.status, httpVersion: nil, headerFields: answer.headers)!
            let stream = AsyncThrowingStream<Data, Error> { continuation in
                continuation.yield(Data(answer.body.utf8))
                continuation.finish()
            }
            return (stream, response)
        }
    }

    func sleep(_ duration: Duration) {
        lock.withLock { sleeps.append(duration) }
    }
}

struct AnthropicMessagesDriverTests {
    private func client(_ transport: ScriptedTransport, apiKey: String? = "sk-ant", model: ProviderModel = ProviderModel(id: "claude-opus-5-5", supportsAdaptiveThinking: true)) -> ModelTurnDriver {
        ModelTurnDriver(
            provider: IntelligenceProvider.Preset.anthropic.makeProvider(),
            apiKey: apiKey,
            adapter: AnthropicMessagesAdapter(model: model),
            transport: transport.transport(),
            sleep: { transport.sleep($0) }
        )
    }

    private let request = AgentModelRequest(system: "sys", messages: [.user("hi")], tools: [])
    private let ok = stream([
        messageStart,
        #"{"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}}"#,
        #"{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"Hi"}}"#,
        messageDelta("end_turn"),
        messageStop,
    ])

    @Test func buildsTheRequest() throws {
        let urlRequest = try client(ScriptedTransport([])).urlRequest(for: request)
        #expect(urlRequest.url?.absoluteString == "https://api.anthropic.com/v1/messages")
        #expect(urlRequest.httpMethod == "POST")
        #expect(urlRequest.value(forHTTPHeaderField: "x-api-key") == "sk-ant")
        #expect(urlRequest.value(forHTTPHeaderField: "anthropic-version") == AnthropicMessages.apiVersion)
        #expect(urlRequest.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(urlRequest.timeoutInterval == ModelTurnDriver.timeout)
    }

    @Test func aMissingKeyIsRefused() {
        #expect(throws: AgentModelError.missingKey) {
            try client(ScriptedTransport([]), apiKey: " ").urlRequest(for: request)
        }
    }

    @Test func retriesWhenOverloaded() async throws {
        let transport = ScriptedTransport([
            .init(status: 529, body: #"{"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}}"#),
            .init(status: 200, body: ok),
        ])
        #expect(try await client(transport).complete(request) { _ in }.text == "Hi")
        #expect(transport.requests.count == 2)
        #expect(transport.sleeps.count == 1)
    }

    @Test func aRefusedSignatureIsRetriedWithoutThinking() async throws {
        let call = AgentToolCall(id: "toolu_1", name: "get_request", arguments: #"{"requestId":"abc"}"#)
        let transport = ScriptedTransport([
            .init(status: 200, body: toolTurn),
            .init(status: 400, body: #"{"type":"error","error":{"type":"invalid_request_error","message":"messages.1.content.0: Invalid `signature` in `thinking` block. The block is bound to a different conversation."}}"#),
            .init(status: 200, body: ok),
        ])
        let client = client(transport)
        let first = try await client.complete(request) { _ in }
        #expect(first.toolCalls == [call])

        let next = AgentModelRequest(system: "changed", messages: [.user("hi"), .assistant(text: first.text, toolCalls: [call]), .tool(callId: call.id, content: "ok")], tools: [])
        #expect(try await client.complete(next) { _ in }.text == "Hi")

        let bodies = transport.bodies
        #expect(bodies.count == 3)
        #expect(bodies[1]["messages"]?.arrayValue?[1]["content"]?.arrayValue?.first?["type"] == "thinking")
        #expect(bodies[2]["messages"]?.arrayValue?[1]["content"]?.arrayValue?.map { $0["type"] } == ["text", "tool_use"])
        #expect(transport.sleeps.isEmpty)
    }

    @Test func anOlderModelGetsTheBasicWebSearch() async throws {
        let transport = ScriptedTransport([
            .init(status: 400, body: #"{"type":"error","error":{"type":"invalid_request_error","message":"'claude-haiku-4-5' does not support tool types: web_search_20260209. Did you mean one of: web_search_20250305"}}"#),
            .init(status: 200, body: ok),
        ])
        var searching = request
        searching.webSearch = true
        #expect(try await client(transport).complete(searching) { _ in }.text == "Hi")
        #expect(transport.bodies.map { $0["tools"]?.arrayValue?.last?["type"] } == ["web_search_20260209", "web_search_20250305"])
    }

    @Test func aPausedReplyIsSentBackAndJoined() async throws {
        let paused = stream([
            messageStart,
            #"{"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}}"#,
            #"{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"Searching. "}}"#,
            #"{"type":"content_block_start","index":1,"content_block":{"type":"server_tool_use","id":"srv","name":"web_search","input":{"query":"q"}}}"#,
            messageDelta("pause_turn"),
            messageStop,
        ])
        let transport = ScriptedTransport([.init(status: 200, body: paused), .init(status: 200, body: ok)])
        let reply = try await client(transport).complete(request) { _ in }
        #expect(reply.text == "Searching. Hi")
        #expect(reply.finish == .stop)

        let continued = try #require(transport.bodies.last?["messages"]?.arrayValue?.last)
        #expect(continued["role"] == "assistant")
        #expect(continued["content"]?.arrayValue?.map { $0["type"] } == ["text", "server_tool_use"])
    }

    @Test func endlessPausesAreReportedAsTruncated() async {
        let paused = stream([messageStart, messageDelta("pause_turn"), messageStop])
        let transport = ScriptedTransport(Array(repeating: .init(status: 200, body: paused), count: AnthropicMessagesAdapter.maximumContinuations + 1))
        await #expect(throws: AgentModelError.truncated) {
            try await client(transport).complete(request) { _ in }
        }
    }
}
