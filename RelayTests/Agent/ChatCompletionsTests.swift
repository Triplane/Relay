import Foundation
import Testing
@testable import Relay

private func sse(_ events: [String]) -> String {
    events.map { "data: \($0)\n\n" }.joined()
}

/// Runs `text` through the real parser and the assembler, split at `split` if given.
private func assemble(_ text: String, splitAt split: Int? = nil) throws -> (reply: AgentModelReply, deltas: [AgentModelDelta]) {
    let data = Data(text.utf8)
    let chunks = split.map { [data.prefix($0), data.suffix(from: $0)] } ?? [data[...]]
    var parser = ServerSentEventParser()
    var assembler = ChatCompletionsAssembler()
    var deltas: [AgentModelDelta] = []
    for chunk in chunks {
        for message in parser.consume(Data(chunk), at: 0) where message.kind == .event {
            deltas += try assembler.consume(message.text ?? "")
        }
    }
    for message in parser.finish(at: 0) where message.kind == .event {
        deltas += try assembler.consume(message.text ?? "")
    }
    return (try assembler.reply(), deltas)
}

private func delta(_ fields: String, finish: String? = nil) -> String {
    let reason = finish.map { "\"\($0)\"" } ?? "null"
    return #"{"choices":[{"delta":{\#(fields)},"finish_reason":\#(reason)}]}"#
}

struct ChatCompletionsAssemblerTests {
    private let toolStream = sse([
        delta(#""content":"Let me "#.appending(#"check.""#)),
        delta(#""tool_calls":[{"index":0,"id":"call_1","type":"function","function":{"name":"get_request","arguments":""}}]"#),
        delta(#""tool_calls":[{"index":0,"function":{"arguments":"{\"requestId\":"}}]"#),
        delta(#""tool_calls":[{"index":0,"function":{"arguments":"\"abc\"}"}}]"#),
        delta("", finish: "tool_calls"),
        "[DONE]",
    ])

    @Test func assemblesTextAndToolCalls() throws {
        let (reply, deltas) = try assemble(toolStream)
        #expect(reply.text == "Let me check.")
        #expect(reply.finish == .toolCalls)
        #expect(reply.toolCalls == [AgentToolCall(id: "call_1", name: "get_request", arguments: #"{"requestId":"abc"}"#)])
        #expect(deltas == [.text("Let me check.")])
    }

    @Test func isTheSameWhereverTheBytesAreSplit() throws {
        let whole = try assemble(toolStream).reply
        for split in 0...Data(toolStream.utf8).count {
            #expect(try assemble(toolStream, splitAt: split).reply == whole)
        }
    }

    @Test func aToolTurnFinishedWithStopIsStillAToolTurn() throws {
        let reply = try assemble(sse([
            delta(#""tool_calls":[{"index":0,"id":"a","function":{"name":"x","arguments":"{}"}}]"#, finish: "stop"),
        ])).reply
        #expect(reply.finish == .toolCalls)
    }

    @Test func aNewIdOnTheSameIndexStartsAnotherCall() throws {
        let reply = try assemble(sse([
            delta(#""tool_calls":[{"index":0,"id":"a","function":{"name":"x","arguments":"{}"}}]"#),
            delta(#""tool_calls":[{"index":0,"id":"b","function":{"name":"y","arguments":"{}"}}]"#, finish: "tool_calls"),
        ])).reply
        #expect(reply.toolCalls.map(\.id) == ["a", "b"])
    }

    @Test func callsWithoutAnIndexGoByTheirIds() throws {
        let reply = try assemble(sse([
            delta(#""tool_calls":[{"id":"a","function":{"name":"x","arguments":"{\"p\":"}}]"#),
            delta(#""tool_calls":[{"function":{"arguments":"1}"}}]"#),
            delta(#""tool_calls":[{"id":"b","function":{"name":"y","arguments":"{}"}}]"#, finish: "tool_calls"),
        ])).reply
        #expect(reply.toolCalls == [
            AgentToolCall(id: "a", name: "x", arguments: #"{"p":1}"#),
            AgentToolCall(id: "b", name: "y", arguments: "{}"),
        ])
    }

    @Test func aRepeatedNameIsNotDoubled() throws {
        let reply = try assemble(sse([
            delta(#""tool_calls":[{"index":0,"id":"a","function":{"name":"x","arguments":"{"}}]"#),
            delta(#""tool_calls":[{"index":0,"function":{"name":"x","arguments":"}"}}]"#, finish: "tool_calls"),
        ])).reply
        #expect(reply.toolCalls.first?.name == "x")
        #expect(reply.toolCalls.first?.arguments == "{}")
    }

    @Test func parsedArgumentsAndMissingOnesBecomeText() throws {
        let reply = try assemble(sse([
            delta(#""tool_calls":[{"index":0,"function":{"name":"x","arguments":{"a":1}}},{"index":1,"function":{"name":"y"}}]"#, finish: "tool_calls"),
        ])).reply
        #expect(reply.toolCalls == [
            AgentToolCall(id: "call_0", name: "x", arguments: #"{"a":1}"#),
            AgentToolCall(id: "call_1", name: "y", arguments: "{}"),
        ])
    }

    @Test func reasoningIsKeptApartFromText() throws {
        let (reply, deltas) = try assemble(sse([
            delta(#""reasoning":"Hmm"#.appending(#"""#)),
            delta(#""reasoning_content":" ok""#),
            delta(#""content":"Hi""#, finish: "stop"),
        ]))
        #expect(reply.reasoning == "Hmm ok")
        #expect(reply.text == "Hi")
        #expect(deltas == [.reasoning("Hmm"), .reasoning(" ok"), .text("Hi")])
    }

    @Test func usageCanArriveInAChunkWithNoChoices() throws {
        let reply = try assemble(sse([
            delta(#""content":"Hi""#, finish: "stop"),
            #"{"choices":[],"usage":{"prompt_tokens":12,"completion_tokens":3}}"#,
            "[DONE]",
        ])).reply
        #expect(reply.usage == AgentUsage(promptTokens: 12, completionTokens: 3))
    }

    @Test func anErrorInsideTheStreamIsThrown() {
        #expect(throws: AgentModelError.provider("Overloaded")) {
            try assemble(sse([#"{"error":{"message":"Overloaded"}}"#]))
        }
    }

    @Test func stoppingWithoutAnEndIsTruncated() {
        #expect(throws: AgentModelError.truncated) {
            try assemble(sse([delta(#""content":"Hi""#)]))
        }
    }

    @Test func doneIsEnoughOfAnEnd() throws {
        #expect(try assemble(sse([delta(#""content":"Hi""#), "[DONE]"])).reply.finish == .stop)
    }

    @Test func runningOutOfRoomIsReported() throws {
        #expect(try assemble(sse([delta(#""content":"Hi""#, finish: "length")])).reply.finish == .length)
    }

    @Test func aContentFilterIsAnError() {
        #expect(throws: AgentModelError.contentFiltered) {
            try assemble(sse([delta("", finish: "content_filter")]))
        }
    }

    @Test func commentsAreIgnored() throws {
        #expect(try assemble(": OPENROUTER PROCESSING\n\n" + sse([delta(#""content":"Hi""#, finish: "stop")])).reply.text == "Hi")
    }
}

struct AgentModelErrorTests {
    @Test func classifiesProviderErrors() {
        #expect(AgentModelError.classify(status: 401, code: nil, message: "no") == .unauthorized)
        #expect(AgentModelError.classify(status: 429, code: nil, message: "slow") == .rateLimited("slow"))
        #expect(AgentModelError.classify(status: 400, code: "context_length_exceeded", message: "x") == .contextExceeded)
        #expect(AgentModelError.classify(status: 429, code: "insufficient_quota", message: "pay") == .quotaExceeded("pay"))
        #expect(AgentModelError.classify(status: 404, code: nil, message: "No endpoints found that support tool use") == .toolsUnsupported)
        #expect(AgentModelError.classify(status: 400, code: nil, message: "model does not support tools") == .toolsUnsupported)
        #expect(AgentModelError.classify(status: 404, code: nil, message: "no such model") == .http(404, "no such model"))
        // About a malformed conversation, not about the model's abilities.
        #expect(AgentModelError.classify(status: 400, code: nil, message: "tool_calls must be followed by tool messages") == .http(400, "tool_calls must be followed by tool messages"))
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

private func provider(_ preset: IntelligenceProvider.Preset = .openRouter) -> IntelligenceProvider {
    preset.makeProvider()
}

struct ChatCompletionsDriverTests {
    private func client(_ transport: ScriptedTransport, provider: IntelligenceProvider = provider(), apiKey: String? = "key") -> ModelTurnDriver {
        ModelTurnDriver(
            provider: provider,
            apiKey: apiKey,
            adapter: AgentController.makeAdapter(provider: provider, model: ProviderModel(id: "m")),
            transport: transport.transport(),
            sleep: { transport.sleep($0) }
        )
    }

    private let request = AgentModelRequest(
        system: "sys",
        messages: [
            .user("hi"),
            .assistant(text: nil, toolCalls: [AgentToolCall(id: "1", name: "x", arguments: "{}")]),
            .tool(callId: "1", content: "done"),
        ],
        tools: [AgentToolSpec(name: "x", description: "d", parameters: ["type": "object"])]
    )
    private let ok = sse([delta(#""content":"Hi""#, finish: "stop")])

    @Test func buildsTheRequest() throws {
        let client = client(ScriptedTransport([]))
        let urlRequest = try client.urlRequest(for: request)
        #expect(urlRequest.url?.absoluteString == "https://openrouter.ai/api/v1/chat/completions")
        #expect(urlRequest.value(forHTTPHeaderField: "Authorization") == "Bearer key")
        #expect(urlRequest.timeoutInterval == ModelTurnDriver.timeout)

        let body = client.body(for: request)
        #expect(body["stream"] == true)
        #expect(body["stream_options"] == nil)
        #expect(body["temperature"] == nil)
        let messages = try #require(body["messages"]?.arrayValue)
        #expect(messages.first?["role"] == "system")
        #expect(messages[2]["content"] == .null)
        #expect(messages[2]["tool_calls"]?.arrayValue?.first?["function"]?["name"] == "x")
        #expect(messages[3]["tool_call_id"] == "1")
        #expect(body["tools"]?.arrayValue?.first?["function"]?["name"] == "x")
    }

    @Test func onlyOpenAIGetsStreamOptions() {
        let body = client(ScriptedTransport([]), provider: provider(.openAI)).body(for: request)
        #expect(body["stream_options"]?["include_usage"] == true)
    }

    @Test func aMissingRequiredKeyIsRefused() {
        #expect(throws: AgentModelError.missingKey) {
            try client(ScriptedTransport([]), apiKey: nil).urlRequest(for: request)
        }
    }

    @Test func aLocalServerNeedsNoKey() throws {
        let urlRequest = try client(ScriptedTransport([]), provider: provider(.ollama), apiKey: nil).urlRequest(for: request)
        #expect(urlRequest.value(forHTTPHeaderField: "Authorization") == nil)
    }

    @Test func aPlainJSONReplyIsRead() async throws {
        let transport = ScriptedTransport([.init(
            status: 200,
            headers: ["Content-Type": "application/json"],
            body: #"{"choices":[{"message":{"content":"Whole"},"finish_reason":"stop"}]}"#
        )])
        #expect(try await client(transport).complete(request) { _ in }.text == "Whole")
    }

    @Test func retriesARateLimitThenSucceeds() async throws {
        let transport = ScriptedTransport([
            .init(status: 429, headers: ["Retry-After": "2"], body: "{}"),
            .init(status: 503, body: "{}"),
            .init(status: 200, body: ok),
        ])
        #expect(try await client(transport).complete(request) { _ in }.text == "Hi")
        #expect(transport.requests.count == 3)
        #expect(transport.sleeps.first == .seconds(2))
    }

    @Test func givesUpAfterItsRetries() async {
        let transport = ScriptedTransport(Array(repeating: .init(status: 500, body: #"{"error":{"message":"Boom"}}"#), count: 4))
        await #expect(throws: AgentModelError.http(500, "Boom")) {
            try await client(transport).complete(request) { _ in }
        }
        #expect(transport.requests.count == 4)
    }

    @Test func aLongWaitIsReportedRatherThanSatThrough() async {
        let transport = ScriptedTransport([.init(status: 429, headers: ["Retry-After": "120"], body: "{}")])
        await #expect(throws: AgentModelError.rateLimited(nil)) {
            try await client(transport).complete(request) { _ in }
        }
        #expect(transport.sleeps.isEmpty)
    }

    @Test func runningOutOfCreditIsNotRetried() async {
        let body = #"{"error":{"code":"insufficient_quota","message":"Pay up"}}"#
        let transport = ScriptedTransport([.init(status: 429, body: body)])
        await #expect(throws: AgentModelError.quotaExceeded("Pay up")) {
            try await client(transport).complete(request) { _ in }
        }
        #expect(transport.requests.count == 1)
    }

    @Test func aModelWithoutToolsIsNamedAsSuch() async {
        let body = #"{"error":{"message":"this model does not support tools"}}"#
        await #expect(throws: AgentModelError.toolsUnsupported) {
            try await client(ScriptedTransport([.init(status: 400, body: body)])).complete(request) { _ in }
        }
    }

    @Test func sendsBackATurnsExtraContent() async throws {
        // Gemini 3's thought signature, which it refuses a turn's calls without.
        let signature: JSONValue = ["google": ["thought_signature": "c2ln"]]
        let transport = ScriptedTransport([
            .init(status: 200, body: sse([
                delta(#""tool_calls":[{"index":0,"id":"g1","type":"function","function":{"name":"x","arguments":"{}"},"extra_content":{"google":{"thought_signature":"c2ln"}}}]"#),
                delta(#""tool_calls":[{"index":1,"id":"g2","type":"function","function":{"name":"x","arguments":"{}"}}]"#, finish: "tool_calls"),
                "[DONE]",
            ])),
            .init(status: 200, body: ok),
        ])
        let client = client(transport, provider: provider(.google))
        let first = try await client.complete(AgentModelRequest(system: "s", messages: [.user("hi")], tools: [])) { _ in }
        #expect(first.toolCalls.map(\.id) == ["g1", "g2"])

        let next = AgentModelRequest(system: "s", messages: [
            .user("hi"),
            .assistant(text: nil, toolCalls: first.toolCalls),
            .tool(callId: "g1", content: "a"),
            .tool(callId: "g2", content: "b"),
        ], tools: [])
        let calls = try #require(client.body(for: next)["messages"]?.arrayValue?[2]["tool_calls"]?.arrayValue)
        #expect(calls[0]["extra_content"] == signature)
        #expect(calls[1]["extra_content"] == nil)
        _ = try await client.complete(next) { _ in }
    }

    @Test func textReachesTheDisplay() async throws {
        let collected = Collected()
        let reply = try await client(ScriptedTransport([.init(status: 200, body: sse([
            delta(#""content":"He""#),
            delta(#""content":"llo""#, finish: "stop"),
            "[DONE]",
        ]))])).complete(request) { await collected.add($0) }
        #expect(reply.text == "Hello")
        #expect(await collected.text == "Hello")
    }
}

private actor Collected {
    private(set) var text = ""

    func add(_ delta: AgentModelDelta) {
        if case .text(let part) = delta { text += part }
    }
}
