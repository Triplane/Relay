import Foundation
import Testing
@testable import Relay

/// Answers with a plain JSON reply: `{"text": …, "paused": …, "items": […], "calls": […], "extras": {…}}`.
private struct FakeAssembler: AgentReplyAssembling {
    private var object: [String: JSONValue] = [:]
    private(set) var isDone = false

    var hasFinished: Bool { isDone }
    var isPaused: Bool { object["paused"] == true }
    var replayItems: [JSONValue] { object["items"]?.arrayValue ?? [] }
    var toolCallExtras: [String: JSONValue] { object["extras"]?.objectValue ?? [:] }

    mutating func consume(_ data: String) throws -> [AgentModelDelta] {
        object = (try? JSONValue.decode(Data(data.utf8)))?.objectValue ?? [:]
        isDone = true
        return []
    }

    func reply() throws -> AgentModelReply {
        let calls = (object["calls"]?.arrayValue ?? []).compactMap { $0.stringValue }.map { AgentToolCall(id: $0, name: "x", arguments: "{}") }
        return AgentModelReply(
            text: object["text"]?.stringValue ?? "",
            reasoning: "",
            toolCalls: calls,
            finish: calls.isEmpty ? .stop : .toolCalls,
            citations: (object["citations"]?.arrayValue ?? []).compactMap(\.stringValue)
        )
    }
}

/// Recovers from a 400 whose message is `recover:<kind>`, and writes what the memory holds into
/// the body so tests can see what each request carried.
private struct FakeAdapter: ProviderAdapter {
    var maximumContinuations = 2

    func endpoint(for request: AgentModelRequest) -> String { "fake" }
    func headers(apiKey: String?) -> [String: String] { [:] }
    func makeAssembler() -> any AgentReplyAssembling { FakeAssembler() }

    func encode(_ request: AgentModelRequest, memory: TurnMemory, continuing: [JSONValue]) -> JSONValue {
        let recoveries = memory.recoveries.map(Self.name).sorted()
        let calls = request.messages.flatMap { message -> [AgentToolCall] in
            if case .assistant(_, let calls) = message { return calls }
            return []
        }
        return [
            "recoveries": .array(recoveries.map { .string($0) }),
            "continuing": .array(continuing),
            "replayed": .array(memory.items(for: calls) ?? []),
            "extras": .object(memory.toolCallExtras)
        ]
    }

    func classify(_ rejection: ProviderRejection, for request: AgentModelRequest) -> ModelRecovery? {
        guard rejection.status == 400, let message = IntelligenceClient.errorMessage(rejection.body) else { return nil }
        return [ModelRecovery.encryptedReasoningUnsupported, .thinkingSignatureRejected, .webSearchVersionRefused]
            .first { "recover:\(Self.name($0))" == message }
    }

    static func name(_ recovery: ModelRecovery) -> String {
        switch recovery {
        case .encryptedReasoningUnsupported: "encrypted"
        case .thinkingSignatureRejected: "thinking"
        case .webSearchVersionRefused: "version"
        }
    }
}

private final class FakeServer: @unchecked Sendable {
    private let lock = NSLock()
    private var answers: [(status: Int, body: String)]
    private var _bodies: [JSONValue] = []
    private var _sleeps: [Duration] = []
    var bodies: [JSONValue] { lock.withLock { _bodies } }
    var sleeps: [Duration] { lock.withLock { _sleeps } }

    init(_ answers: [(status: Int, body: String)]) {
        self.answers = answers
    }

    func transport() -> AgentModelStreaming.Transport {
        { [self] request in
            let answer = lock.withLock {
                _bodies.append((try? JSONValue.decode(request.httpBody ?? Data())) ?? .null)
                return answers.removeFirst()
            }
            let response = HTTPURLResponse(url: request.url!, statusCode: answer.status, httpVersion: nil, headerFields: ["Content-Type": "application/json", "Retry-After": "0"])!
            let stream = AsyncThrowingStream<Data, Error> { continuation in
                continuation.yield(Data(answer.body.utf8))
                continuation.finish()
            }
            return (stream, response)
        }
    }

    func sleep(_ duration: Duration) {
        lock.withLock { _sleeps.append(duration) }
    }
}

private func refusal(_ kind: String) -> (status: Int, body: String) {
    (400, #"{"error":{"message":"recover:\#(kind)"}}"#)
}

private func ok(_ text: String = "Hi", paused: Bool = false, items: String = "[]", calls: String = "[]", extras: String = "{}") -> (status: Int, body: String) {
    (200, #"{"text":"\#(text)","paused":\#(paused),"items":\#(items),"calls":\#(calls),"extras":\#(extras)}"#)
}

struct ModelTurnDriverTests {
    private let request = AgentModelRequest(system: "s", messages: [.user("hi")], tools: [])

    private func driver(_ server: FakeServer, adapter: FakeAdapter = FakeAdapter()) -> ModelTurnDriver {
        var provider = IntelligenceProvider.Preset.custom.makeProvider()
        provider.baseURL = "https://example.com/v1"
        provider.requiresKey = false
        return ModelTurnDriver(provider: provider, apiKey: nil, adapter: adapter, transport: server.transport(), sleep: { server.sleep($0) })
    }

    private func recoveries(_ body: JSONValue) -> [String] {
        (body["recoveries"]?.arrayValue ?? []).compactMap(\.stringValue)
    }

    @Test func aRecoveryIsTriedOncePerTurn() async throws {
        let server = FakeServer([refusal("thinking"), ok(), refusal("thinking")])
        let driver = driver(server)
        #expect(try await driver.complete(request) { _ in }.text == "Hi")

        // The turn already went without; the same refusal again is reported.
        await #expect(throws: AgentModelError.http(400, "recover:thinking")) {
            try await driver.complete(request) { _ in }
        }
        #expect(server.bodies.map(recoveries) == [[], ["thinking"], ["thinking"]])
        #expect(server.sleeps.isEmpty)
    }

    @Test func eachKindGetsItsOwnTry() async throws {
        let server = FakeServer([refusal("version"), refusal("thinking"), refusal("encrypted"), ok()])
        #expect(try await driver(server).complete(request) { _ in }.text == "Hi")
        #expect(server.bodies.map(recoveries) == [[], ["version"], ["thinking", "version"], ["encrypted", "thinking", "version"]])
    }

    @Test func aRecoveryDoesntUseUpARetry() async throws {
        let server = FakeServer([
            (429, "{}"),
            refusal("encrypted"),
            (503, "{}"),
            (500, "{}"),
            ok(),
        ])
        #expect(try await driver(server).complete(request) { _ in }.text == "Hi")
        #expect(server.sleeps.count == AgentModelStreaming.maximumRetries)
    }

    @Test func aRefusalItDoesntRecogniseIsReported() async {
        let server = FakeServer([(400, #"{"error":{"message":"Nope"}}"#)])
        await #expect(throws: AgentModelError.http(400, "Nope")) {
            try await driver(server).complete(request) { _ in }
        }
        #expect(server.bodies.count == 1)
    }

    @Test func aPausedReplyIsSentBackAndJoined() async throws {
        let server = FakeServer([
            ok("One. ", paused: true, items: #"["a"]"#),
            ok("Two. ", paused: true, items: #"["b"]"#),
            ok("Three.", items: #"["c"]"#, calls: #"["call"]"#),
            ok(),
        ])
        let driver = driver(server)
        let reply = try await driver.complete(request) { _ in }
        #expect(reply.text == "One. Two. Three.")
        #expect(server.bodies.map { $0["continuing"] } == [[], ["a"], ["a", "b"]])

        // The whole reply's items go back with its calls for the rest of the turn.
        _ = try await driver.complete(AgentModelRequest(system: "s", messages: [.user("hi"), .assistant(text: nil, toolCalls: reply.toolCalls)], tools: [])) { _ in }
        #expect(server.bodies.last?["replayed"] == ["a", "b", "c"])
    }

    @Test func pausesPastTheLimitAreTruncated() async {
        let server = FakeServer(Array(repeating: ok(paused: true), count: 3))
        await #expect(throws: AgentModelError.truncated) {
            try await driver(server).complete(request) { _ in }
        }
        #expect(server.bodies.count == 3)
    }

    @Test func anAdapterThatDoesntPauseNeverContinues() async {
        let server = FakeServer([ok(paused: true)])
        await #expect(throws: AgentModelError.truncated) {
            try await driver(server, adapter: FakeAdapter(maximumContinuations: 0)).complete(request) { _ in }
        }
    }

    @Test func remembersToolCallExtrasForTheTurn() async throws {
        let server = FakeServer([
            ok(calls: #"["g1"]"#, extras: #"{"g1":"sig"}"#),
            ok(extras: #"{"g2":"later"}"#),
        ])
        let driver = driver(server)
        _ = try await driver.complete(request) { _ in }
        _ = try await driver.complete(request) { _ in }
        #expect(server.bodies.last?["extras"] == ["g1": "sig"])
        #expect(driver.turnMemory.toolCallExtras == ["g1": "sig", "g2": "later"])
    }
}

struct ProviderAdapterTests {
    private let request = AgentModelRequest(system: "s", messages: [.user("hi")], tools: [])

    private func rejection(_ status: Int, _ message: String) -> ProviderRejection {
        ProviderRejection(status: status, body: Data(#"{"error":{"type":"invalid_request_error","message":"\#(message)"}}"#.utf8))
    }

    @Test func picksAnAdapterByKind() {
        func adapter(_ preset: IntelligenceProvider.Preset) -> any ProviderAdapter {
            AgentController.makeAdapter(provider: preset.makeProvider(), model: ProviderModel(id: "m"))
        }
        #expect(adapter(.anthropic) is AnthropicMessagesAdapter)
        #expect(adapter(.openAI) is OpenAIChatAdapter)
        #expect(adapter(.openRouter) is OpenRouterAdapter)
        #expect(adapter(.google) is GeminiAdapter)
        for preset in [IntelligenceProvider.Preset.xAI, .groq, .ollama, .lmStudio, .custom] {
            #expect(adapter(preset) is CompatibleAdapter)
        }
    }

    @Test func openAIUsesResponsesOnlyForWebSearch() {
        var searching = request
        searching.webSearch = true
        #expect(OpenAIChatAdapter(model: "m").adapter(for: request) is OpenAIChatAdapter)
        #expect(OpenAIChatAdapter(model: "m").adapter(for: searching) is OpenAIResponsesAdapter)
        #expect(OpenRouterAdapter(model: "m").adapter(for: searching) is OpenRouterAdapter)
    }

    @Test func extraContentGoesBackWhereAProviderCanSendIt() {
        var memory = TurnMemory()
        memory.remember(toolCallExtras: ["c1": ["google": ["thought_signature": "sig"]]])
        let request = AgentModelRequest(system: "s", messages: [.user("hi"), .assistant(text: nil, toolCalls: [AgentToolCall(id: "c1", name: "x", arguments: "{}")])], tools: [])
        func extra(_ adapter: any ProviderAdapter) -> JSONValue? {
            adapter.encode(request, memory: memory, continuing: [])["messages"]?.arrayValue?[2]["tool_calls"]?.arrayValue?.first?["extra_content"]
        }
        #expect(extra(GeminiAdapter(model: "m")) != nil)
        #expect(extra(CompatibleAdapter(model: "m")) != nil)
        #expect(extra(OpenRouterAdapter(model: "m")) != nil)
        #expect(extra(OpenAIChatAdapter(model: "m")) == nil)
    }

    @Test func openRouterNamesTheApp() {
        #expect(OpenRouterAdapter(model: "m").headers(apiKey: "k") == ["Authorization": "Bearer k", "X-Title": "Relay"])
        #expect(CompatibleAdapter(model: "m").headers(apiKey: nil).isEmpty)
    }

    @Test func anthropicClassifiesItsRefusals() {
        let adapter = AnthropicMessagesAdapter(model: ProviderModel(id: "m"))
        var searching = request
        searching.webSearch = true
        let signature = rejection(400, "messages.1.content.0: Invalid `signature` in `thinking` block.")
        let version = rejection(400, "'claude-haiku-4-5' does not support tool types: web_search_20260209.")
        #expect(adapter.classify(signature, for: request) == .thinkingSignatureRejected)
        #expect(adapter.classify(version, for: searching) == .webSearchVersionRefused)
        #expect(adapter.classify(version, for: request) == nil)
        #expect(adapter.classify(rejection(500, "signature thinking"), for: request) == nil)
    }

    @Test func responsesClassifiesEncryptedReasoning() {
        let adapter = OpenAIResponsesAdapter(model: "m")
        #expect(adapter.classify(rejection(400, "Encrypted content is not supported with this model."), for: request) == .encryptedReasoningUnsupported)
        #expect(adapter.classify(rejection(400, "Something else"), for: request) == nil)
        #expect(OpenAIChatAdapter(model: "m").classify(rejection(400, "Encrypted content is not supported."), for: request) == nil)
    }
}
