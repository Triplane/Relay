import Foundation
import Synchronization

/// Calls a provider through its `ProviderAdapter` for one turn: sends, streams the reply, retries
/// the statuses worth retrying (before any text is shown), sends a refused request again as the
/// adapter's `ModelRecovery` says (once per kind), and sends a paused reply back to carry on.
/// Made per turn (`AgentController.makeClient`), so it owns the turn's `TurnMemory`. Pure apart
/// from `transport` and `sleep`, so tests answer for the server and don't wait out backoffs.
nonisolated final class ModelTurnDriver: AgentModelClient {
    /// Long enough for a local server to load a model before its first byte.
    static let timeout: TimeInterval = 300

    let provider: IntelligenceProvider
    let apiKey: String?
    let adapter: any ProviderAdapter
    private let transport: AgentModelStreaming.Transport
    private let sleep: @Sendable (Duration) async throws -> Void
    /// The loop calls `complete` one step at a time, but from whichever task runs the turn.
    private let memory = Mutex(TurnMemory())

    init(
        provider: IntelligenceProvider,
        apiKey: String?,
        adapter: any ProviderAdapter,
        transport: @escaping AgentModelStreaming.Transport = AgentModelStreaming.urlSessionTransport,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.provider = provider
        self.apiKey = apiKey
        self.adapter = adapter
        self.transport = transport
        self.sleep = sleep
    }

    /// What the turn has kept so far.
    var turnMemory: TurnMemory { memory.withLock { $0 } }

    // MARK: - Request

    func urlRequest(for request: AgentModelRequest) throws -> URLRequest {
        try urlRequest(for: request, through: adapter.adapter(for: request), continuing: [])
    }

    func body(for request: AgentModelRequest) -> JSONValue {
        adapter.adapter(for: request).encode(request, memory: turnMemory, continuing: [])
    }

    private func urlRequest(for request: AgentModelRequest, through adapter: any ProviderAdapter, continuing paused: [JSONValue]) throws -> URLRequest {
        let url: URL
        do {
            url = try IntelligenceClient.endpoint(provider.baseURL, appending: adapter.endpoint(for: request))
        } catch {
            throw AgentModelError.invalidURL
        }
        var urlRequest = URLRequest(url: url, timeoutInterval: Self.timeout)
        urlRequest.httpMethod = "POST"
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        let key = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines)
        let usableKey = key?.isEmpty == false ? key : nil
        if usableKey == nil, provider.requiresKey {
            throw AgentModelError.missingKey
        }
        for (field, value) in adapter.headers(apiKey: usableKey) {
            urlRequest.setValue(value, forHTTPHeaderField: field)
        }
        urlRequest.httpBody = try adapter.encode(request, memory: turnMemory, continuing: paused).encodedData()
        return urlRequest
    }

    // MARK: - Calling

    /// One reply, carried on through any pauses up to the adapter's `maximumContinuations`, with
    /// the paused parts' text, reasoning and citations joined to it.
    func complete(
        _ request: AgentModelRequest,
        onDelta: @escaping @Sendable (AgentModelDelta) async -> Void
    ) async throws -> AgentModelReply {
        let adapter = adapter.adapter(for: request)
        var replayItems: [JSONValue] = []
        var earlier: AgentModelReply?
        var continuations = 0

        while true {
            let assembler = try await send(request, through: adapter, continuing: replayItems, onDelta: onDelta)
            replayItems += assembler.replayItems
            var reply = try assembler.reply()
            if let earlier {
                reply.text = earlier.text + reply.text
                reply.reasoning = earlier.reasoning + reply.reasoning
                reply.citations = earlier.citations + reply.citations.filter { !earlier.citations.contains($0) }
            }
            if assembler.isPaused {
                guard continuations < adapter.maximumContinuations else { throw AgentModelError.truncated }
                continuations += 1
                earlier = reply
                continue
            }

            let extras = assembler.toolCallExtras
            memory.withLock { memory in
                memory.remember(replayItems, for: reply.toolCalls)
                memory.remember(toolCallExtras: extras)
            }
            return reply
        }
    }

    /// One request, retried on the statuses worth retrying, and sent again changed when the
    /// adapter recognises a refusal it has a recovery for and the turn hasn't used it yet.
    private func send(
        _ request: AgentModelRequest,
        through adapter: any ProviderAdapter,
        continuing paused: [JSONValue],
        onDelta: @escaping @Sendable (AgentModelDelta) async -> Void
    ) async throws -> any AgentReplyAssembling {
        var attempt = 0
        while true {
            let (stream, response) = try await transport(try urlRequest(for: request, through: adapter, continuing: paused))
            let status = response.statusCode
            if (200..<300).contains(status) {
                return try await AgentModelStreaming.read(stream, response: response, assembler: adapter.makeAssembler(), onDelta: onDelta)
            }

            let data = try await AgentModelStreaming.collect(stream, limit: AgentModelStreaming.maximumErrorBodyBytes)
            if let recovery = adapter.classify(ProviderRejection(status: status, body: data), for: request),
               memory.withLock({ $0.apply(recovery) }) {
                continue
            }
            let code = AgentModelStreaming.errorCode(data)
            let error = AgentModelError.classify(status: status, code: code, message: IntelligenceClient.errorMessage(data))
            guard AgentModelStreaming.isRetryable(status), !AgentModelStreaming.isFinal(error),
                  attempt < AgentModelStreaming.maximumRetries else { throw error }

            let delay = AgentModelStreaming.retryDelay(for: response, attempt: attempt)
            guard delay <= AgentModelStreaming.maximumRetryDelay else { throw error }
            try await sleep(.milliseconds(Int(delay * 1000)))
            attempt += 1
        }
    }
}
