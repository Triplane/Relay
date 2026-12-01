import Foundation

/// An OpenAI-compatible `chat/completions` endpoint, which every provider but Anthropic offers.
/// Each provider's adapter adds its own few fields to the shared body.
nonisolated protocol ChatCompletionsAdapter: ProviderAdapter {
    var model: String { get }
    /// Whether calls go back with the `extra_content` the provider attached to them.
    var echoesExtraContent: Bool { get }
    /// What this provider adds to the shared body.
    func adjust(_ body: inout [String: JSONValue], for request: AgentModelRequest)
}

nonisolated extension ChatCompletionsAdapter {
    var echoesExtraContent: Bool { false }
    func adjust(_ body: inout [String: JSONValue], for request: AgentModelRequest) {}

    func endpoint(for request: AgentModelRequest) -> String { "chat/completions" }

    func headers(apiKey: String?) -> [String: String] {
        apiKey.map { ["Authorization": "Bearer \($0)"] } ?? [:]
    }

    func encode(_ request: AgentModelRequest, memory: TurnMemory, continuing: [JSONValue]) -> JSONValue {
        var body = ChatCompletions.body(model: model, request: request, extras: echoesExtraContent ? memory.toolCallExtras : [:])
        adjust(&body, for: request)
        return .object(body)
    }

    func makeAssembler() -> any AgentReplyAssembling { ChatCompletionsAssembler() }
}

/// The `chat/completions` body every provider shares.
nonisolated enum ChatCompletions {
    /// Temperature, token limits and tool choice are left out: some models and servers reject
    /// them, and the defaults suit.
    static func body(model: String, request: AgentModelRequest, extras: [String: JSONValue]) -> [String: JSONValue] {
        var body: [String: JSONValue] = [
            "model": .string(model),
            "stream": true,
            "messages": .array([["role": "system", "content": .string(request.system)]] + encode(request.messages, extras: extras))
        ]
        if !request.tools.isEmpty {
            body["tools"] = .array(request.tools.map { tool in
                [
                    "type": "function",
                    "function": [
                        "name": .string(tool.name),
                        "description": .string(tool.description),
                        "parameters": tool.parameters
                    ]
                ]
            })
        }
        return body
    }

    /// The transcript as messages. A context note joins the user's message it follows rather than
    /// making a second one in a row, which some servers' chat templates refuse; after tool
    /// results it's a user message of its own.
    private static func encode(_ messages: [AgentWireMessage], extras: [String: JSONValue]) -> [JSONValue] {
        var encoded: [JSONValue] = []
        for message in messages {
            if case .context(let note) = message, let last = encoded.last?.objectValue,
               last["role"]?.stringValue == "user", let text = last["content"]?.stringValue {
                encoded[encoded.count - 1] = ["role": "user", "content": .string(text + "\n\n" + note)]
            } else {
                encoded.append(encode(message, extras: extras))
            }
        }
        return encoded
    }

    private static func encode(_ message: AgentWireMessage, extras: [String: JSONValue]) -> JSONValue {
        switch message {
        case .user(let text), .context(let text):
            return ["role": "user", "content": .string(text)]
        case .assistant(let text, let toolCalls):
            var object: [String: JSONValue] = ["role": "assistant", "content": text.map { .string($0) } ?? .null]
            if !toolCalls.isEmpty {
                object["tool_calls"] = .array(toolCalls.map { call in
                    var entry: [String: JSONValue] = [
                        "id": .string(call.id),
                        "type": "function",
                        "function": ["name": .string(call.name), "arguments": .string(call.arguments)]
                    ]
                    entry["extra_content"] = extras[call.id]
                    return .object(entry)
                })
            }
            return .object(object)
        case .tool(let callId, let content):
            return ["role": "tool", "tool_call_id": .string(callId), "content": .string(content)]
        }
    }
}

/// OpenAI. With web search on, a call goes to `/responses` instead (`OpenAIResponsesAdapter`):
/// it's the only OpenAI API with a search tool that works alongside function tools.
nonisolated struct OpenAIChatAdapter: ChatCompletionsAdapter {
    var model: String

    func adapter(for request: AgentModelRequest) -> any ProviderAdapter {
        request.webSearch ? OpenAIResponsesAdapter(model: model) : self
    }

    /// `stream_options` is OpenAI's own, and others can refuse it.
    func adjust(_ body: inout [String: JSONValue], for request: AgentModelRequest) {
        body["stream_options"] = ["include_usage": true]
    }
}

/// OpenRouter, whose web search is a server tool it runs itself. Calls go back with whatever
/// `extra_content` it attached, since it routes to Gemini too.
nonisolated struct OpenRouterAdapter: ChatCompletionsAdapter {
    var model: String
    var echoesExtraContent: Bool { true }

    func headers(apiKey: String?) -> [String: String] {
        (apiKey.map { ["Authorization": "Bearer \($0)"] } ?? [:]).merging(IntelligenceClient.openRouterAttribution) { current, _ in current }
    }

    func adjust(_ body: inout [String: JSONValue], for request: AgentModelRequest) {
        guard request.webSearch else { return }
        // After the functions, so the prefix a provider may have cached stays the same. Exa only
        // runs searches, where a model's native search could open any page it's told to.
        body["tools"] = .array((body["tools"]?.arrayValue ?? []) + [["type": "openrouter:web_search", "parameters": ["engine": "exa"]]])
    }
}

/// Google, through Gemini's OpenAI-compatible endpoint. Gemini 3 attaches its thought signature to
/// tool calls as `extra_content` and refuses a turn whose calls come back without it.
nonisolated struct GeminiAdapter: ChatCompletionsAdapter {
    var model: String
    var echoesExtraContent: Bool { true }
}

/// Any other OpenAI-compatible server: xAI, Groq, Ollama, LM Studio and custom ones. Calls go back
/// with whatever `extra_content` the server attached, since one may front Gemini.
nonisolated struct CompatibleAdapter: ChatCompletionsAdapter {
    var model: String
    var echoesExtraContent: Bool { true }
}
