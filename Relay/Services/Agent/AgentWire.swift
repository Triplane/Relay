import Foundation

/// A tool the model asked for.
nonisolated struct AgentToolCall: Codable, Hashable, Sendable {
    var id: String
    var name: String
    /// JSON text as the model wrote it, so it may not parse.
    var arguments: String
}

/// One entry of the conversation as the model sees it. Saved with the chat, so a relaunch can pick
/// up where it left off.
nonisolated enum AgentWireMessage: Codable, Hashable, Sendable {
    case user(String)
    case assistant(text: String?, toolCalls: [AgentToolCall])
    case tool(callId: String, content: String)
    /// Relay's note of where things stand (the workspace, environment, date and open request),
    /// sent as user text. The loop adds one at the start of a turn and whenever it changes, and
    /// never edits or removes one, so the system prompt and every earlier message stay the same
    /// bytes from call to call and providers' prompt caches keep matching.
    case context(String)
}

/// A tool as offered to the model.
nonisolated struct AgentToolSpec: Sendable, Equatable {
    var name: String
    var description: String
    var parameters: JSONValue

    init(name: String, description: String, parameters: JSONValue) {
        self.name = name
        self.description = description
        self.parameters = parameters
    }

    init(_ definition: MCPToolDefinition) {
        self.init(name: definition.name, description: definition.description, parameters: definition.inputSchema)
    }
}

nonisolated struct AgentModelRequest: Sendable, Equatable {
    var system: String
    var messages: [AgentWireMessage]
    var tools: [AgentToolSpec]
    /// Offer the provider's own web search as well. Only set for one that has it
    /// (`IntelligenceProvider.supportsHostedWebSearch`).
    var webSearch = false
}

/// What the provider's own web search is doing. It runs on the provider's side, so the model never
/// makes a tool call Relay can see, and this is only for showing it.
nonisolated struct AgentWebSearchEvent: Sendable, Equatable {
    enum Kind: Sendable, Equatable {
        case search
        case openPage
        case findInPage
    }

    enum State: Sendable, Equatable {
        case running
        case completed
        case failed
    }

    var id: String
    var kind: Kind = .search
    var state: State
    /// The search terms or page, once the provider has said.
    var target: String?
    var sources: [String] = []
}

/// Part of a reply as it arrives.
nonisolated enum AgentModelDelta: Sendable, Equatable {
    case text(String)
    case reasoning(String)
    case webSearch(AgentWebSearchEvent)
}

nonisolated struct AgentUsage: Sendable, Equatable {
    var promptTokens: Int?
    var completionTokens: Int?
}

nonisolated struct AgentModelReply: Sendable, Equatable {
    enum Finish: Sendable, Equatable {
        case stop
        case toolCalls
        /// The model ran out of room, so its text or last tool call may be cut off.
        case length
    }

    var text: String
    var reasoning: String
    var toolCalls: [AgentToolCall]
    var finish: Finish
    var usage: AgentUsage?
    /// Pages the reply cites, from a provider's web search.
    var citations: [String] = []
}

/// Calls a model. Protocol-shaped so the loop can be tested without a server.
nonisolated protocol AgentModelClient: Sendable {
    func complete(
        _ request: AgentModelRequest,
        onDelta: @escaping @Sendable (AgentModelDelta) async -> Void
    ) async throws -> AgentModelReply
}

/// Why a model call failed. Messages are one short sentence for the chat.
nonisolated enum AgentModelError: Error, LocalizedError, Equatable, Sendable {
    case invalidURL
    case missingKey
    case unauthorized
    case rateLimited(String?)
    case quotaExceeded(String?)
    case toolsUnsupported
    case webSearchUnsupported
    case contextExceeded
    case contentFiltered
    /// The reply stopped before the model finished it.
    case truncated
    case unreadable
    case http(Int, String?)
    case provider(String)
    case unreachable(String)

    var errorDescription: String? {
        switch self {
        case .invalidURL: "Enter an http or https base URL in Settings → Intelligence."
        case .missingKey: "Add an API key in Settings → Intelligence."
        case .unauthorized: "The provider rejected the API key."
        case .rateLimited(let message): message.map { "The provider is rate limiting requests: \($0)" } ?? "The provider is rate limiting requests."
        case .quotaExceeded(let message): message ?? "The provider's account is out of credit."
        case .toolsUnsupported: "This model can't use tools. Choose another model."
        case .webSearchUnsupported: "This model can't search the web. Choose another model or turn off Web Search."
        case .contextExceeded: "This chat is too long for the model. Start a new chat."
        case .contentFiltered: "The provider's content filter stopped the reply."
        case .truncated: "The reply stopped early."
        case .unreadable: "The provider's reply couldn't be read."
        case .http(let status, let message): message.map { "HTTP \(status): \($0)" } ?? "The provider returned HTTP \(status)."
        case .provider(let message): message
        case .unreachable(let message): "Couldn't reach the provider. \(message)"
        }
    }

    /// What an error from a provider means, from its status (nil inside a 200 stream) and message.
    static func classify(status: Int?, code: String?, message: String?) -> AgentModelError {
        let text = [code, message].compactMap { $0?.lowercased() }.joined(separator: " ")
        if text.contains("context_length") || text.contains("context length")
            || text.contains("maximum context") || text.contains("too many tokens")
            || text.contains("prompt is too long") {
            return .contextExceeded
        }
        if text.contains("insufficient_quota") || text.contains("insufficient credits")
            || text.contains("credit balance is too low") {
            return .quotaExceeded(message)
        }
        // Ahead of the check below, whose words such a message would also match.
        if status == 400 || status == 404 || status == 422,
           text.contains("web_search") || text.contains("web search") {
            return .webSearchUnsupported
        }
        if status == 400 || status == 404 || status == 422,
           text.contains("tool") || text.contains("function"), text.contains("support") {
            return .toolsUnsupported
        }
        switch status {
        case 401?, 403?: return .unauthorized
        case 429?: return .rateLimited(message)
        case let status?: return .http(status, message)
        case nil: return .provider(message ?? "The provider reported an error.")
        }
    }
}
