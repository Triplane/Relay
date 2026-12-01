import Foundation

/// Anthropic's Messages API (`AnthropicMessages`).
nonisolated struct AnthropicMessagesAdapter: ProviderAdapter {
    /// How many times a reply the server paused mid-search is sent back to carry on.
    static let maximumContinuations = 5

    var model: String
    var options: AnthropicMessages.ModelOptions

    init(model: ProviderModel) {
        self.model = model.id
        self.options = AnthropicMessages.ModelOptions(model: model)
    }

    var maximumContinuations: Int { Self.maximumContinuations }

    func endpoint(for request: AgentModelRequest) -> String { "messages" }

    func headers(apiKey: String?) -> [String: String] {
        var headers = ["anthropic-version": AnthropicMessages.apiVersion]
        headers["x-api-key"] = apiKey
        return headers
    }

    /// The server stops its own search loop after a few rounds with `pause_turn`, and continues
    /// when its reply so far is sent back as the last assistant message.
    func encode(_ request: AgentModelRequest, memory: TurnMemory, continuing paused: [JSONValue]) -> JSONValue {
        AnthropicMessages.body(model: model, options: options, request: request, memory: memory, continuing: paused)
    }

    func makeAssembler() -> any AgentReplyAssembling { AnthropicMessages.Assembler() }

    func classify(_ rejection: ProviderRejection, for request: AgentModelRequest) -> ModelRecovery? {
        guard rejection.status == 400 else { return nil }
        if AnthropicMessages.rejectsThinkingSignature(rejection.body) { return .thinkingSignatureRejected }
        if request.webSearch, AnthropicMessages.rejectsWebSearchVersion(rejection.body) { return .webSearchVersionRefused }
        return nil
    }
}
