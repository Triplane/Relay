import Foundation

/// Reads one provider reply's server-sent events.
nonisolated protocol AgentReplyAssembling: Sendable {
    /// The reply is complete, so there's nothing more to read.
    var isDone: Bool { get }
    /// The server said how it finished, which a reply that isn't an event stream has to.
    var hasFinished: Bool { get }
    /// The server stopped its own loop part way and wants the reply sent back to carry on
    /// (Anthropic's `pause_turn`).
    var isPaused: Bool { get }
    /// The reply's own items, to send back with its calls' results (`TurnMemory`).
    var replayItems: [JSONValue] { get }
    /// Opaque data the provider wants back with each call, by call id (`TurnMemory`).
    var toolCallExtras: [String: JSONValue] { get }
    mutating func consume(_ data: String) throws -> [AgentModelDelta]
    func reply() throws -> AgentModelReply
}

nonisolated extension AgentReplyAssembling {
    var isPaused: Bool { false }
    var replayItems: [JSONValue] { [] }
    var toolCallExtras: [String: JSONValue] { [:] }
}

/// Assembles a `chat/completions` reply from its server-sent events. Pure, so every provider quirk
/// can be pinned by a test.
///
/// OpenAI-compatible servers agree on the outline and differ in the details: some send tool calls
/// without an `index`, or reuse one `index` for several calls, and many finish a tool turn with
/// `stop`. A plain JSON completion, from a server that ignored `stream`, is read the same way.
nonisolated struct ChatCompletionsAssembler: AgentReplyAssembling {
    private struct Slot: Sendable {
        var index: Int?
        var id: String?
        var name: String?
        var arguments = ""
        /// Opaque data the provider wants back with the call (Gemini's thought signature).
        var extra: JSONValue?
    }

    private(set) var text = ""
    private(set) var reasoning = ""
    private(set) var finishReason: String?
    private(set) var usage: AgentUsage?
    /// `[DONE]` arrived, so there's nothing more to read.
    private(set) var isDone = false
    private var slots: [Slot] = []
    private var citations: [String] = []

    var hasFinished: Bool { finishReason != nil }

    /// Reads one event's data, returning what's new for display. Throws an error the provider
    /// reported inside the stream.
    mutating func consume(_ data: String) throws -> [AgentModelDelta] {
        let trimmed = data.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed == "[DONE]" {
            isDone = true
            return []
        }
        guard let object = (try? JSONValue.decode(Data(trimmed.utf8)))?.objectValue else { return [] }

        if let error = object["error"], error != .null {
            throw Self.error(from: error)
        }
        if let values = object["usage"]?.objectValue {
            usage = AgentUsage(promptTokens: values["prompt_tokens"]?.intValue, completionTokens: values["completion_tokens"]?.intValue)
        }
        // Empty for the chunk that only carries usage.
        guard let choice = object["choices"]?.arrayValue?.first?.objectValue else { return [] }
        if let reason = choice["finish_reason"]?.stringValue, !reason.isEmpty {
            finishReason = reason
        }

        var deltas: [AgentModelDelta] = []
        for key in ["delta", "message"] {
            guard let part = choice[key]?.objectValue else { continue }
            if let content = part["content"]?.stringValue, !content.isEmpty {
                text += content
                deltas.append(.text(content))
            }
            for reasoningKey in ["reasoning", "reasoning_content"] {
                if let content = part[reasoningKey]?.stringValue, !content.isEmpty {
                    reasoning += content
                    deltas.append(.reasoning(content))
                }
            }
            for call in part["tool_calls"]?.arrayValue ?? [] {
                if let call = call.objectValue { apply(call) }
            }
            // OpenRouter's web search, which runs on its side and shows up only as these.
            for annotation in part["annotations"]?.arrayValue ?? [] {
                if let url = annotation["url_citation"]?["url"]?.stringValue, !citations.contains(url) {
                    citations.append(url)
                }
            }
        }
        return deltas
    }

    private mutating func apply(_ call: [String: JSONValue]) {
        let index = call["index"]?.intValue
        let id = call["id"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
        let position = position(forIndex: index, id: id)

        if slots[position].id == nil { slots[position].id = id }
        if let extra = call["extra_content"], extra != .null { slots[position].extra = extra }
        guard let function = call["function"]?.objectValue else { return }
        // A name arrives whole. Some servers repeat it on every chunk, so it's never concatenated.
        if slots[position].name == nil, let name = function["name"]?.stringValue, !name.isEmpty {
            slots[position].name = name
        }
        switch function["arguments"] {
        case .string(let fragment)?:
            slots[position].arguments += fragment
        case .object(let object)?:
            // Some local servers send the arguments already parsed.
            slots[position].arguments += JSONValue.object(object).encodedString()
        default:
            break
        }
    }

    /// The slot a delta belongs to: by `index` unless a new id on that index starts another call,
    /// and without an `index`, a new id opens a slot and anything else continues the last one.
    private mutating func position(forIndex index: Int?, id: String?) -> Int {
        if let index {
            if let found = slots.lastIndex(where: { $0.index == index }) {
                if let id, let existing = slots[found].id, existing != id {
                    slots.append(Slot(index: index))
                    return slots.count - 1
                }
                return found
            }
            slots.append(Slot(index: index))
            return slots.count - 1
        }
        if id != nil || slots.isEmpty {
            if let id, let found = slots.lastIndex(where: { $0.id == id }) { return found }
            slots.append(Slot())
            return slots.count - 1
        }
        return slots.count - 1
    }

    /// Each call's `extra_content`, by the id `reply()` gives the call.
    var toolCallExtras: [String: JSONValue] {
        var extras: [String: JSONValue] = [:]
        for (offset, slot) in slots.enumerated() where slot.name != nil {
            if let extra = slot.extra { extras[slot.id ?? "call_\(offset)"] = extra }
        }
        return extras
    }

    /// The finished reply, or why there isn't one.
    func reply() throws -> AgentModelReply {
        if finishReason == "content_filter" { throw AgentModelError.contentFiltered }

        let calls = slots.enumerated().compactMap { offset, slot -> AgentToolCall? in
            guard let name = slot.name else { return nil }
            let arguments = slot.arguments.trimmingCharacters(in: .whitespacesAndNewlines)
            return AgentToolCall(
                id: slot.id ?? "call_\(offset)",
                name: name,
                arguments: arguments.isEmpty ? "{}" : slot.arguments
            )
        }
        if finishReason == nil, !isDone { throw AgentModelError.truncated }

        let finish: AgentModelReply.Finish
        if finishReason == "length" {
            finish = .length
        } else if !calls.isEmpty {
            // Whatever the reason says: many servers finish a tool turn with `stop`.
            finish = .toolCalls
        } else {
            finish = .stop
        }
        return AgentModelReply(text: text, reasoning: reasoning, toolCalls: calls, finish: finish, usage: usage, citations: citations)
    }

    private static func error(from value: JSONValue) -> AgentModelError {
        let object = value.objectValue
        let message = value.stringValue ?? object?["message"]?.stringValue
        let code = object?["code"]?.stringValue ?? object?["type"]?.stringValue
        return AgentModelError.classify(status: nil, code: code, message: message)
    }
}
