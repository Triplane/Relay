import Foundation

/// OpenAI's Responses API, which the Agent uses only with web search on. Pure, so what's sent and
/// how replies are read can be pinned by tests.
///
/// OpenAI wants a call's reasoning items sent back with its result, and nothing is stored on its
/// side (`store: false`), so a reply's output items are kept in `TurnMemory` for the turn.
nonisolated enum OpenAIResponses {
    // MARK: - Request

    /// `external_web_access: false` keeps searches in OpenAI's cached index: a live search can open
    /// any page, so a response written to mislead the model could send data out in a URL.
    /// `strict: false` because the tools' schemas aren't written for strict mode.
    static func body(model: String, request: AgentModelRequest, memory: TurnMemory) -> JSONValue {
        var tools: [JSONValue] = request.tools.map { tool in
            [
                "type": "function",
                "name": .string(tool.name),
                "description": .string(tool.description),
                "parameters": tool.parameters,
                "strict": false
            ]
        }
        tools.append(["type": "web_search", "external_web_access": false])

        var include: [JSONValue] = ["web_search_call.action.sources"]
        if !memory.has(.encryptedReasoningUnsupported) { include.append("reasoning.encrypted_content") }

        return [
            "model": .string(model),
            "stream": true,
            "store": false,
            "instructions": .string(request.system),
            "input": .array(request.messages.flatMap { input(for: $0, memory: memory) }),
            "tools": .array(tools),
            "include": .array(include)
        ]
    }

    private static func input(for message: AgentWireMessage, memory: TurnMemory) -> [JSONValue] {
        switch message {
        case .user(let text), .context(let text):
            return [["role": "user", "content": .string(text)]]
        case .assistant(let text, let calls):
            if let replayed = replay(memory.items(for: calls), calls: calls) { return replayed }
            var items: [JSONValue] = []
            if let text, !text.isEmpty { items.append(["role": "assistant", "content": .string(text)]) }
            items += calls.map { call in
                [
                    "type": "function_call",
                    "call_id": .string(call.id),
                    "name": .string(call.name),
                    "arguments": .string(call.arguments)
                ]
            }
            return items
        case .tool(let callId, let content):
            return [["type": "function_call_output", "call_id": .string(callId), "output": .string(content)]]
        }
    }

    /// A reply's own items, in the state OpenAI will take them back, or nil if they don't cover
    /// `calls`. An item's `id` would ask OpenAI to look up something it never stored, and a
    /// reasoning item is only usable with its encrypted content. Arguments come from the transcript,
    /// which has replaced any that didn't parse.
    private static func replay(_ output: [JSONValue]?, calls: [AgentToolCall]) -> [JSONValue]? {
        guard let output else { return nil }
        let arguments = Dictionary(calls.map { ($0.id, $0.arguments) }, uniquingKeysWith: { first, _ in first })
        var seen = Set<String>()

        let items: [JSONValue] = output.compactMap { item in
            guard var object = item.objectValue else { return nil }
            object["id"] = nil
            switch object["type"]?.stringValue {
            case "reasoning":
                guard object["encrypted_content"]?.stringValue != nil else { return nil }
            case "function_call":
                guard let callId = object["call_id"]?.stringValue, let stored = arguments[callId] else { return nil }
                seen.insert(callId)
                object["arguments"] = .string(stored)
            default:
                break
            }
            return .object(object)
        }
        return seen.count == arguments.count ? items : nil
    }

    /// Whether a 400 refused the `include` asking for encrypted reasoning.
    static func rejectsEncryptedReasoning(_ data: Data) -> Bool {
        guard let error = (try? JSONValue.decode(data))?.objectValue?["error"]?.objectValue else { return false }
        return error["message"]?.stringValue?.lowercased().contains("encrypted") == true
    }

    // MARK: - Reply

    /// Assembles a reply from the API's server-sent events.
    struct Assembler: AgentReplyAssembling {
        private(set) var text = ""
        private(set) var isDone = false
        private var usage: AgentUsage?
        private var incompleteReason: String?
        private var items: [Int: JSONValue] = [:]

        var hasFinished: Bool { isDone }

        /// The reply's items, in order.
        var outputItems: [JSONValue] {
            items.keys.sorted().compactMap { items[$0] }
        }

        var replayItems: [JSONValue] { outputItems }

        mutating func consume(_ data: String) throws -> [AgentModelDelta] {
            guard let object = (try? JSONValue.decode(Data(data.utf8)))?.objectValue,
                  let type = object["type"]?.stringValue else { return [] }

            switch type {
            case "response.output_text.delta", "response.refusal.delta":
                guard let delta = object["delta"]?.stringValue, !delta.isEmpty else { return [] }
                text += delta
                return [.text(delta)]
            case "response.output_item.added":
                guard let item = object["item"]?.objectValue, item["type"]?.stringValue == "web_search_call" else { return [] }
                return event(from: item, finished: false).map { [.webSearch($0)] } ?? []
            case "response.output_item.done":
                guard let value = object["item"], let item = value.objectValue else { return [] }
                items[object["output_index"]?.intValue ?? items.count] = value
                guard item["type"]?.stringValue == "web_search_call" else { return [] }
                return event(from: item, finished: true).map { [.webSearch($0)] } ?? []
            case "response.completed", "response.incomplete":
                finish(object["response"]?.objectValue ?? [:])
                return []
            case "response.failed":
                throw Self.error(object["response"]?["error"]?.objectValue ?? [:])
            case "error":
                throw Self.error(object)
            default:
                return []
            }
        }

        private mutating func finish(_ response: [String: JSONValue]) {
            isDone = true
            incompleteReason = response["incomplete_details"]?["reason"]?.stringValue
            if let values = response["usage"]?.objectValue {
                usage = AgentUsage(promptTokens: values["input_tokens"]?.intValue, completionTokens: values["output_tokens"]?.intValue)
            }
            if items.isEmpty {
                for (index, item) in (response["output"]?.arrayValue ?? []).enumerated() {
                    items[index] = item
                }
            }
        }

        private func event(from item: [String: JSONValue], finished: Bool) -> AgentWebSearchEvent? {
            guard let id = item["id"]?.stringValue else { return nil }
            let status = item["status"]?.stringValue
            let action = item["action"]?.objectValue ?? [:]

            var event = AgentWebSearchEvent(id: id, state: !finished ? .running : (status == "failed" || status == "incomplete" ? .failed : .completed))
            switch action["type"]?.stringValue {
            case "open_page":
                event.kind = .openPage
                event.target = action["url"]?.stringValue
            case "find_in_page", "find":
                event.kind = .findInPage
                event.target = action["pattern"]?.stringValue
            default:
                event.target = action["query"]?.stringValue ?? action["queries"]?.arrayValue?.first?.stringValue
                event.sources = (action["sources"]?.arrayValue ?? []).compactMap { $0["url"]?.stringValue }
            }
            return event
        }

        func reply() throws -> AgentModelReply {
            if incompleteReason == "content_filter" { throw AgentModelError.contentFiltered }
            guard isDone else { throw AgentModelError.truncated }

            let objects = outputItems.compactMap(\.objectValue)
            let calls = objects.compactMap { item -> AgentToolCall? in
                guard item["type"]?.stringValue == "function_call",
                      let id = item["call_id"]?.stringValue,
                      let name = item["name"]?.stringValue else { return nil }
                let arguments = item["arguments"]?.stringValue ?? ""
                return AgentToolCall(id: id, name: name, arguments: arguments.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "{}" : arguments)
            }

            let parts = objects
                .filter { $0["type"]?.stringValue == "message" }
                .flatMap { $0["content"]?.arrayValue ?? [] }
            var citations: [String] = []
            for annotation in parts.flatMap({ $0["annotations"]?.arrayValue ?? [] }) {
                if annotation["type"]?.stringValue == "url_citation", let url = annotation["url"]?.stringValue, !citations.contains(url) {
                    citations.append(url)
                }
            }

            let finish: AgentModelReply.Finish = incompleteReason == "max_output_tokens" ? .length : (calls.isEmpty ? .stop : .toolCalls)
            let whole = text.isEmpty ? parts.compactMap { $0["text"]?.stringValue }.joined() : text
            return AgentModelReply(text: whole, reasoning: "", toolCalls: calls, finish: finish, usage: usage, citations: citations)
        }

        private static func error(_ object: [String: JSONValue]) -> AgentModelError {
            AgentModelError.classify(status: nil, code: object["code"]?.stringValue, message: object["message"]?.stringValue)
        }
    }
}

/// OpenAI's Responses API, for a call with web search on (`OpenAIChatAdapter.adapter(for:)`).
nonisolated struct OpenAIResponsesAdapter: ProviderAdapter {
    var model: String

    func endpoint(for request: AgentModelRequest) -> String { "responses" }

    func headers(apiKey: String?) -> [String: String] {
        apiKey.map { ["Authorization": "Bearer \($0)"] } ?? [:]
    }

    func encode(_ request: AgentModelRequest, memory: TurnMemory, continuing: [JSONValue]) -> JSONValue {
        OpenAIResponses.body(model: model, request: request, memory: memory)
    }

    func makeAssembler() -> any AgentReplyAssembling { OpenAIResponses.Assembler() }

    func classify(_ rejection: ProviderRejection, for request: AgentModelRequest) -> ModelRecovery? {
        guard rejection.status == 400, OpenAIResponses.rejectsEncryptedReasoning(rejection.body) else { return nil }
        return .encryptedReasoningUnsupported
    }
}
