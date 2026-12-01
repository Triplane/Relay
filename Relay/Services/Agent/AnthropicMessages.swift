import Foundation

/// Anthropic's Messages API (`POST /v1/messages`), which the Agent uses for Anthropic providers.
/// Pure, so what's sent and how replies are read can be pinned by tests.
///
/// A reply's thinking blocks, with their signatures, have to go back exactly as they came with its
/// tool results, and the transcript keeps only text and calls, so its content blocks are kept in
/// `TurnMemory` for the turn. Leaving out every earlier turn's thinking is allowed.
///
/// Its OpenAI-compatible endpoint isn't used: it drops thinking blocks, which have to go back with
/// tool results, and has no web search, prompt caching or `pause_turn`.
nonisolated enum AnthropicMessages {
    /// The `anthropic-version` header for every request, models included.
    static let apiVersion = "2026-10-21"
    /// `max_tokens` when the model's list entry doesn't give its output limit.
    static let defaultMaxTokens = 32_000
    /// Replies stream, so a large limit doesn't time out; this keeps one reply's cost bounded.
    static let maximumMaxTokens = 64_000
    static let webSearchMaxUses: Int64 = 5

    /// The web search tool's version. The newer filters results with code execution, and models
    /// before it refuse it, so a refusal switches the turn to the basic one
    /// (`ModelRecovery.webSearchVersionRefused`).
    enum WebSearchTool: String, Sendable {
        case dynamic = "web_search_20260209"
        case basic = "web_search_20250305"

        init(_ memory: TurnMemory) {
            self = memory.has(.webSearchVersionRefused) ? .basic : .dynamic
        }
    }

    /// What the request needs to know about the model, from its entry in the provider's list.
    struct ModelOptions: Sendable, Equatable {
        var maxTokens: Int
        var adaptiveThinking: Bool

        init(maxTokens: Int = AnthropicMessages.defaultMaxTokens, adaptiveThinking: Bool = false) {
            self.maxTokens = maxTokens
            self.adaptiveThinking = adaptiveThinking
        }

        init(model: ProviderModel) {
            self.init(
                maxTokens: min(model.maxOutputTokens ?? AnthropicMessages.defaultMaxTokens, AnthropicMessages.maximumMaxTokens),
                adaptiveThinking: model.supportsAdaptiveThinking == true
            )
        }
    }

    // MARK: - Request

    /// The request body. `continuing` is a paused reply's content, sent back as the last assistant
    /// message so the server picks up where it stopped.
    ///
    /// Thinking is asked for only from a model that says it takes adaptive thinking, with
    /// summaries so it shows; others think or not by their own default. Sampling settings aren't
    /// sent, which this API version refuses. The top-level `cache_control` caches the tools,
    /// system prompt and history between the turn's calls.
    static func body(
        model: String,
        options: ModelOptions,
        request: AgentModelRequest,
        memory: TurnMemory,
        continuing paused: [JSONValue]? = nil
    ) -> JSONValue {
        var tools: [JSONValue] = request.tools.map { tool in
            [
                "name": .string(tool.name),
                "description": .string(tool.description),
                "input_schema": inputSchema(tool.parameters)
            ]
        }
        if request.webSearch {
            // After the functions, so the cached prefix stays the same with it off and on. It only
            // searches: nothing here can open a page a misled model names.
            tools.append([
                "type": .string(WebSearchTool(memory).rawValue),
                "name": "web_search",
                "max_uses": .integer(webSearchMaxUses)
            ])
        }

        var messages = encode(request.messages, memory: memory)
        if let paused, !paused.isEmpty {
            messages.append(["role": "assistant", "content": .array(paused)])
        }

        var body: [String: JSONValue] = [
            "model": .string(model),
            "max_tokens": .integer(Int64(options.maxTokens)),
            "stream": true,
            "messages": .array(messages),
            "cache_control": ["type": "ephemeral"]
        ]
        if !request.system.isEmpty {
            body["system"] = .string(request.system)
        }
        if !tools.isEmpty {
            body["tools"] = .array(tools)
        }
        if options.adaptiveThinking {
            body["thinking"] = ["type": "adaptive", "display": "summarized"]
        }
        return .object(body)
    }

    /// The API wants an object schema; MCP's always are, but one without a `type` is refused.
    private static func inputSchema(_ parameters: JSONValue) -> JSONValue {
        guard var object = parameters.objectValue else { return ["type": "object"] }
        if object["type"] == nil { object["type"] = "object" }
        return .object(object)
    }

    /// The transcript as alternating user and assistant messages. Neighbouring entries of one role
    /// are joined, which puts a step's tool results, and any message or context note after them,
    /// in one user message as the API wants.
    static func encode(_ wire: [AgentWireMessage], memory: TurnMemory) -> [JSONValue] {
        var turns: [(role: String, content: [JSONValue])] = []
        func append(_ role: String, _ blocks: [JSONValue]) {
            guard !blocks.isEmpty else { return }
            if turns.last?.role == role {
                turns[turns.count - 1].content += blocks
            } else {
                turns.append((role, blocks))
            }
        }

        for message in wire {
            switch message {
            case .user(let text), .context(let text):
                append("user", text.isEmpty ? [] : [["type": "text", "text": .string(text)]])
            case .assistant(let text, let calls):
                if let replayed = replay(memory.items(for: calls), calls: calls, omittingThinking: memory.has(.thinkingSignatureRejected)) {
                    append("assistant", replayed)
                    continue
                }
                var blocks: [JSONValue] = []
                if let text, !text.isEmpty { blocks.append(["type": "text", "text": .string(text)]) }
                blocks += calls.map { call in
                    ["type": "tool_use", "id": .string(call.id), "name": .string(call.name), "input": input(call.arguments)]
                }
                append("assistant", blocks)
            case .tool(let callId, let content):
                append("user", [["type": "tool_result", "tool_use_id": .string(callId), "content": .string(content)]])
            }
        }
        return turns.map { ["role": .string($0.role), "content": .array($0.content)] }
    }

    /// A call's arguments as the object `input` must be. Arguments that don't parse were already
    /// answered with an error, so `{}` stands in for them.
    private static func input(_ arguments: String) -> JSONValue {
        guard let value = try? JSONValue.decode(Data(arguments.utf8)), value.objectValue != nil else { return [:] }
        return value
    }

    /// A reply's own blocks, or nil if they don't cover `calls`. Tool inputs come from the
    /// transcript, which has replaced any that didn't parse.
    private static func replay(_ content: [JSONValue]?, calls: [AgentToolCall], omittingThinking: Bool) -> [JSONValue]? {
        guard let content else { return nil }
        let arguments = Dictionary(calls.map { ($0.id, $0.arguments) }, uniquingKeysWith: { first, _ in first })
        var seen = Set<String>()
        let blocks: [JSONValue] = content.compactMap { block in
            guard var object = block.objectValue else { return nil }
            switch object["type"]?.stringValue {
            case "thinking", "redacted_thinking":
                if omittingThinking { return nil }
            case "tool_use":
                guard let id = object["id"]?.stringValue, let stored = arguments[id] else { return nil }
                seen.insert(id)
                object["input"] = input(stored)
            default:
                break
            }
            return .object(object)
        }
        return seen.count == arguments.count ? blocks : nil
    }

    /// Whether a 400 refused a replayed thinking block's signature.
    static func rejectsThinkingSignature(_ data: Data) -> Bool {
        guard let message = IntelligenceClient.errorMessage(data)?.lowercased() else { return false }
        return message.contains("signature") && message.contains("thinking")
    }

    /// Whether a 400 refused the newer web search tool, which models before it don't take.
    static func rejectsWebSearchVersion(_ data: Data) -> Bool {
        IntelligenceClient.errorMessage(data)?.contains(WebSearchTool.dynamic.rawValue) == true
    }

    // MARK: - Reply

    /// Assembles a reply from the API's server-sent events: content blocks by index, each built from
    /// its `content_block_start` and deltas. A whole message, from a server that ignored `stream`,
    /// is read too.
    struct Assembler: AgentReplyAssembling {
        private var starts: [Int: [String: JSONValue]] = [:]
        private var texts: [Int: String] = [:]
        private var thinking: [Int: String] = [:]
        private var signatures: [Int: String] = [:]
        private var citationLists: [Int: [JSONValue]] = [:]
        private var partialJSON: [Int: String] = [:]
        /// Each search's terms, by its `server_tool_use` id, for when its results arrive.
        private var searchQueries: [String: String] = [:]

        private(set) var text = ""
        private(set) var reasoning = ""
        private(set) var stopReason: String?
        private(set) var isDone = false
        private var inputTokens: Int?
        private var outputTokens: Int?
        private var citations: [String] = []

        var hasFinished: Bool { stopReason != nil }
        /// The server's own loop, running searches, stopped and wants the reply sent back.
        var isPaused: Bool { stopReason == "pause_turn" }
        var replayItems: [JSONValue] { contentBlocks }

        mutating func consume(_ data: String) throws -> [AgentModelDelta] {
            guard let object = (try? JSONValue.decode(Data(data.utf8)))?.objectValue,
                  let type = object["type"]?.stringValue else { return [] }

            switch type {
            case "message_start":
                readUsage(object["message"]?["usage"]?.objectValue)
                return []
            case "content_block_start":
                guard let index = object["index"]?.intValue, let block = object["content_block"]?.objectValue else { return [] }
                return start(block, at: index)
            case "content_block_delta":
                guard let index = object["index"]?.intValue, let delta = object["delta"]?.objectValue else { return [] }
                return apply(delta, at: index)
            case "content_block_stop":
                guard let index = object["index"]?.intValue else { return [] }
                return stop(at: index)
            case "message_delta":
                if let reason = object["delta"]?["stop_reason"]?.stringValue { stopReason = reason }
                readUsage(object["usage"]?.objectValue)
                return []
            case "message_stop":
                isDone = true
                return []
            case "message":
                return readWhole(object)
            case "error":
                let error = object["error"]?.objectValue ?? [:]
                throw AgentModelError.classify(status: nil, code: error["type"]?.stringValue, message: error["message"]?.stringValue)
            default:
                return []
            }
        }

        private mutating func readUsage(_ usage: [String: JSONValue]?) {
            guard let usage else { return }
            // The whole prompt, cached or not.
            let input = ["input_tokens", "cache_creation_input_tokens", "cache_read_input_tokens"].compactMap { usage[$0]?.intValue }
            if !input.isEmpty { inputTokens = input.reduce(0, +) }
            if let output = usage["output_tokens"]?.intValue { outputTokens = output }
        }

        private mutating func start(_ block: [String: JSONValue], at index: Int) -> [AgentModelDelta] {
            starts[index] = block
            var deltas: [AgentModelDelta] = []
            switch block["type"]?.stringValue {
            case "text":
                if let initial = block["text"]?.stringValue, !initial.isEmpty {
                    texts[index, default: ""] += initial
                    text += initial
                    deltas.append(.text(initial))
                }
            case "thinking":
                if let initial = block["thinking"]?.stringValue, !initial.isEmpty {
                    thinking[index, default: ""] += initial
                    reasoning += initial
                    deltas.append(.reasoning(initial))
                }
            case "server_tool_use":
                guard block["name"]?.stringValue == "web_search", let id = block["id"]?.stringValue else { break }
                let query = block["input"]?["query"]?.stringValue
                if let query { searchQueries[id] = query }
                deltas.append(.webSearch(AgentWebSearchEvent(id: id, state: .running, target: query)))
            case "web_search_tool_result":
                guard let id = block["tool_use_id"]?.stringValue else { break }
                var event = AgentWebSearchEvent(id: id, state: .completed, target: searchQueries[id])
                if let results = block["content"]?.arrayValue {
                    event.sources = results.compactMap { $0["url"]?.stringValue }
                } else {
                    // An error object, such as `max_uses_exceeded`, in place of the results.
                    event.state = .failed
                }
                deltas.append(.webSearch(event))
            default:
                break
            }
            return deltas
        }

        private mutating func apply(_ delta: [String: JSONValue], at index: Int) -> [AgentModelDelta] {
            switch delta["type"]?.stringValue {
            case "text_delta":
                guard let part = delta["text"]?.stringValue, !part.isEmpty else { return [] }
                texts[index, default: ""] += part
                text += part
                return [.text(part)]
            case "thinking_delta":
                guard let part = delta["thinking"]?.stringValue, !part.isEmpty else { return [] }
                thinking[index, default: ""] += part
                reasoning += part
                return [.reasoning(part)]
            case "signature_delta":
                signatures[index, default: ""] += delta["signature"]?.stringValue ?? ""
            case "input_json_delta":
                partialJSON[index, default: ""] += delta["partial_json"]?.stringValue ?? ""
            case "citations_delta":
                guard let citation = delta["citation"] else { return [] }
                citationLists[index, default: []].append(citation)
                if let url = citation["url"]?.stringValue, !citations.contains(url) { citations.append(url) }
            default:
                break
            }
            return []
        }

        private mutating func stop(at index: Int) -> [AgentModelDelta] {
            guard let block = starts[index], block["type"]?.stringValue == "server_tool_use",
                  block["name"]?.stringValue == "web_search", let id = block["id"]?.stringValue,
                  let query = parsedInput(at: index)?["query"]?.stringValue, searchQueries[id] != query else { return [] }
            searchQueries[id] = query
            return [.webSearch(AgentWebSearchEvent(id: id, state: .running, target: query))]
        }

        /// A message read whole, from a server that ignored `stream`.
        private mutating func readWhole(_ message: [String: JSONValue]) -> [AgentModelDelta] {
            readUsage(message["usage"]?.objectValue)
            var deltas: [AgentModelDelta] = []
            for (index, block) in (message["content"]?.arrayValue ?? []).enumerated() {
                guard var object = block.objectValue else { continue }
                if let input = object["input"], object["type"]?.stringValue == "tool_use" {
                    partialJSON[index] = input.encodedString()
                }
                for citation in object["citations"]?.arrayValue ?? [] {
                    if let url = citation["url"]?.stringValue, !citations.contains(url) { citations.append(url) }
                }
                citationLists[index] = object["citations"]?.arrayValue
                signatures[index] = object["signature"]?.stringValue
                object["citations"] = nil
                deltas += start(object, at: index)
            }
            stopReason = message["stop_reason"]?.stringValue ?? "end_turn"
            isDone = true
            return deltas
        }

        private func parsedInput(at index: Int) -> JSONValue? {
            guard let json = partialJSON[index] else { return starts[index]?["input"] }
            let trimmed = json.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { return [:] }
            return try? JSONValue.decode(Data(trimmed.utf8))
        }

        /// The reply's content blocks, in order and as the API takes them back: deltas folded in,
        /// and empty text blocks, which it refuses, left out.
        var contentBlocks: [JSONValue] {
            starts.keys.sorted().compactMap { index in
                guard var block = starts[index] else { return nil }
                switch block["type"]?.stringValue {
                case "text":
                    let whole = texts[index] ?? ""
                    guard !whole.isEmpty else { return nil }
                    block["text"] = .string(whole)
                    if let list = citationLists[index], !list.isEmpty { block["citations"] = .array(list) } else { block["citations"] = nil }
                case "thinking":
                    block["thinking"] = .string(thinking[index] ?? "")
                    if let signature = signatures[index] { block["signature"] = .string(signature) }
                case "tool_use", "server_tool_use":
                    block["input"] = parsedInput(at: index) ?? [:]
                default:
                    break
                }
                return .object(block)
            }
        }

        func reply() throws -> AgentModelReply {
            if stopReason == "refusal" { throw AgentModelError.contentFiltered }
            guard stopReason != nil else { throw AgentModelError.truncated }

            let calls = starts.keys.sorted().compactMap { index -> AgentToolCall? in
                guard let block = starts[index], block["type"]?.stringValue == "tool_use",
                      let id = block["id"]?.stringValue, let name = block["name"]?.stringValue else { return nil }
                let arguments = (partialJSON[index] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                return AgentToolCall(id: id, name: name, arguments: arguments.isEmpty ? "{}" : arguments)
            }
            let finish: AgentModelReply.Finish
            if stopReason == "max_tokens" {
                finish = .length
            } else if !calls.isEmpty {
                finish = .toolCalls
            } else {
                finish = .stop
            }
            let usage = inputTokens == nil && outputTokens == nil ? nil : AgentUsage(promptTokens: inputTokens, completionTokens: outputTokens)
            return AgentModelReply(text: text, reasoning: reasoning, toolCalls: calls, finish: finish, usage: usage, citations: citations)
        }
    }
}
