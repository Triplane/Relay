import Foundation

/// A model as an AI provider's `/models` lists it. Only the id is always there: OpenRouter,
/// Anthropic and Google also describe each model, OpenAI and Groq add when it was made, and local
/// servers send ids alone, so everything else is optional and nil means the provider didn't say.
nonisolated struct ProviderModel: Codable, Hashable, Sendable {
    var id: String
    /// The provider's name for it, such as OpenRouter's "Anthropic: Claude Sonnet 4.5".
    var name: String?
    /// The context window, in tokens.
    var contextLength: Int?
    var created: Date?
    /// Whether it can call tools (OpenRouter's `supported_parameters`).
    var supportsTools: Bool?
    /// Whether it answers in text (OpenRouter's `architecture.output_modalities`).
    var outputsText: Bool?
    /// US dollars per prompt token.
    var promptPrice: Decimal?
    /// US dollars per completion token.
    var completionPrice: Decimal?
    /// The most tokens one reply can have (Anthropic's `max_tokens`, Google's `outputTokenLimit`).
    var maxOutputTokens: Int?
    /// Whether it takes Anthropic's adaptive thinking (`capabilities.thinking.types.adaptive`).
    var supportsAdaptiveThinking: Bool?

    init(
        id: String,
        name: String? = nil,
        contextLength: Int? = nil,
        created: Date? = nil,
        supportsTools: Bool? = nil,
        outputsText: Bool? = nil,
        promptPrice: Decimal? = nil,
        completionPrice: Decimal? = nil,
        maxOutputTokens: Int? = nil,
        supportsAdaptiveThinking: Bool? = nil
    ) {
        self.id = id
        self.name = name
        self.contextLength = contextLength
        self.created = created
        self.supportsTools = supportsTools
        self.outputsText = outputsText
        self.promptPrice = promptPrice
        self.completionPrice = completionPrice
        self.maxOutputTokens = maxOutputTokens
        self.supportsAdaptiveThinking = supportsAdaptiveThinking
    }

    /// Reads one entry of a `/models` reply: an object with at least an `id`, or a bare id.
    init?(entry: JSONValue) {
        if let id = entry.stringValue {
            guard !id.isEmpty else { return nil }
            self.init(id: id)
            return
        }
        guard let object = entry.objectValue,
              let id = object["id"]?.stringValue, !id.isEmpty else { return nil }
        self.init(id: id)

        if let name = object["name"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            self.name = name
        }
        if let length = Self.integer(object["context_length"]), length > 0 {
            contextLength = length
        }
        if let seconds = Self.number(object["created"]), seconds > 0 {
            created = Date(timeIntervalSince1970: seconds)
        }
        if let parameters = object["supported_parameters"]?.arrayValue {
            supportsTools = parameters.contains("tools")
        }
        if let modalities = object["architecture"]?["output_modalities"]?.arrayValue {
            outputsText = modalities.contains("text")
        }
        if let pricing = object["pricing"]?.objectValue {
            promptPrice = Self.price(pricing["prompt"])
            completionPrice = Self.price(pricing["completion"])
        }
    }

    /// Reads one entry of Anthropic's `/v1/models`: `display_name`, an RFC 3339 `created_at`,
    /// `max_input_tokens`, `max_tokens` and `capabilities`.
    init?(anthropicEntry entry: JSONValue) {
        guard let object = entry.objectValue,
              let id = object["id"]?.stringValue, !id.isEmpty else { return nil }
        self.init(id: id)
        if let name = object["display_name"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            self.name = name
        }
        if let text = object["created_at"]?.stringValue {
            created = Self.rfc3339Date(text)
        }
        if let length = Self.integer(object["max_input_tokens"]), length > 0 {
            contextLength = length
        }
        if let limit = Self.integer(object["max_tokens"]), limit > 0 {
            maxOutputTokens = limit
        }
        if let supported = object["capabilities"]?["thinking"]?["types"]?["adaptive"]?["supported"]?.boolValue {
            supportsAdaptiveThinking = supported
        }
    }

    /// Reads one entry of Gemini's native `/v1beta/models`, or nil for a model that can't hold a
    /// conversation (one without `generateContent`, such as embeddings, Imagen and Veo). Its
    /// `name` is `models/<id>`, and the OpenAI-compatible endpoint takes the bare id.
    init?(googleEntry entry: JSONValue) {
        guard let object = entry.objectValue,
              var id = object["name"]?.stringValue else { return nil }
        if id.hasPrefix("models/") { id.removeFirst("models/".count) }
        guard !id.isEmpty else { return nil }
        if let methods = object["supportedGenerationMethods"]?.arrayValue, !methods.contains("generateContent") {
            return nil
        }
        self.init(id: id)
        if let name = object["displayName"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            self.name = name
        }
        if let length = Self.integer(object["inputTokenLimit"]), length > 0 {
            contextLength = length
        }
        if let limit = Self.integer(object["outputTokenLimit"]), limit > 0 {
            maxOutputTokens = limit
        }
    }

    private static func rfc3339Date(_ text: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        if let date = formatter.date(from: text) { return date }
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: text)
    }

    private static func number(_ value: JSONValue?) -> Double? {
        switch value {
        case .integer(let number)?: Double(number)
        case .double(let number)?: number
        case .string(let string)?: Double(string)
        default: nil
        }
    }

    private static func integer(_ value: JSONValue?) -> Int? {
        number(value).flatMap { $0.isFinite ? Int(exactly: $0.rounded()) : nil }
    }

    /// OpenRouter writes prices as decimal strings; a negative one ("-1") means the price depends
    /// on the model a router picks, so it's unknown.
    private static func price(_ value: JSONValue?) -> Decimal? {
        let decimal: Decimal?
        switch value {
        case .string(let string)?: decimal = Decimal(string: string, locale: Locale(identifier: "en_US_POSIX"))
        case .integer(let number)?: decimal = Decimal(number)
        // Through its shortest text, so 0.000003 stays exact rather than becoming the nearest double.
        case .double(let number)?: decimal = Decimal(string: "\(number)", locale: Locale(identifier: "en_US_POSIX"))
        default: decimal = nil
        }
        guard let decimal, decimal >= 0 else { return nil }
        return decimal
    }
}

/// A model the Agent was set to use: a provider in Settings → Intelligence and the model's id
/// there. The id is free text, so it may be one the provider's list leaves out.
nonisolated struct AgentModelSelection: Codable, Hashable, Sendable {
    var providerID: UUID
    var modelID: String
}
