import Foundation

/// One provider API as the Agent calls it: where a request goes, how it's written and read, and
/// which refusals another try can get past. Pure, so what's sent can be pinned by tests;
/// `ModelTurnDriver` does the sending, retrying and recovering for every adapter.
nonisolated protocol ProviderAdapter: Sendable {
    /// The adapter for this request: itself, unless the provider has another API for it (OpenAI's
    /// `/responses`, for web search).
    func adapter(for request: AgentModelRequest) -> any ProviderAdapter
    /// The path after the provider's base URL.
    func endpoint(for request: AgentModelRequest) -> String
    /// The key's header (`apiKey` is nil when there isn't one) and any the provider wants on every
    /// request.
    func headers(apiKey: String?) -> [String: String]
    /// The request body. `continuing` is a paused reply's content so far, sent back so the server
    /// picks up where it stopped (empty unless `maximumContinuations` allows a pause).
    func encode(_ request: AgentModelRequest, memory: TurnMemory, continuing: [JSONValue]) -> JSONValue
    func makeAssembler() -> any AgentReplyAssembling
    /// A refusal the driver can get past by sending the request again changed, once per kind.
    func classify(_ rejection: ProviderRejection, for request: AgentModelRequest) -> ModelRecovery?
    /// How many times a reply the server paused (`AgentReplyAssembling.isPaused`) is sent back to
    /// carry on before it counts as truncated.
    var maximumContinuations: Int { get }
}

nonisolated extension ProviderAdapter {
    func adapter(for request: AgentModelRequest) -> any ProviderAdapter { self }
    func classify(_ rejection: ProviderRejection, for request: AgentModelRequest) -> ModelRecovery? { nil }
    var maximumContinuations: Int { 0 }
}

/// A provider's error reply, before it's classified.
nonisolated struct ProviderRejection: Sendable {
    var status: Int
    /// At most `AgentModelStreaming.maximumErrorBodyBytes` of it.
    var body: Data
}

/// What the rest of a turn's requests leave out or change after the server refused them, as
/// recorded in `TurnMemory`. The driver applies each kind at most once per turn: a second refusal
/// of the same kind is reported.
nonisolated enum ModelRecovery: Hashable, Sendable {
    /// OpenAI's Responses API refused `reasoning.encrypted_content`, as models that don't reason do.
    case encryptedReasoningUnsupported
    /// Anthropic refused a replayed thinking block's signature, as it does once the system prompt,
    /// tools or an earlier message have changed since it was written. The turn goes without them.
    case thinkingSignatureRejected
    /// Anthropic refused `web_search_20260209`, which models before it don't take; the turn uses
    /// `web_search_20250305`.
    case webSearchVersionRefused
}

/// What one turn's model calls carry from one to the next, owned by its `ModelTurnDriver`. It means
/// nothing to a later turn, so it never reaches the saved transcript.
nonisolated struct TurnMemory: Sendable, Equatable {
    /// Replies' own items, by their first call's id, for the providers that want them back exactly
    /// as they came with the calls' results: Anthropic's content blocks (thinking with its
    /// signature) and the Responses API's output items (encrypted reasoning). The transcript keeps
    /// only text and calls.
    private var replies: [String: [JSONValue]] = [:]
    /// The `extra_content` a provider attached to tool calls, by call id. Gemini 3 puts its thought
    /// signature there and refuses a turn whose calls come back without it.
    private(set) var toolCallExtras: [String: JSONValue] = [:]
    private(set) var recoveries: Set<ModelRecovery> = []

    mutating func remember(_ items: [JSONValue], for calls: [AgentToolCall]) {
        guard let first = calls.first, !items.isEmpty else { return }
        replies[first.id] = items
    }

    func items(for calls: [AgentToolCall]) -> [JSONValue]? {
        guard let first = calls.first else { return nil }
        return replies[first.id]
    }

    mutating func remember(toolCallExtras new: [String: JSONValue]) {
        toolCallExtras.merge(new) { _, latest in latest }
    }

    /// Records a recovery, returning false if the turn already had it.
    @discardableResult
    mutating func apply(_ recovery: ModelRecovery) -> Bool {
        recoveries.insert(recovery).inserted
    }

    func has(_ recovery: ModelRecovery) -> Bool {
        recoveries.contains(recovery)
    }
}
