import Foundation

/// An AI provider Relay can call: OpenAI, Anthropic, Google, xAI, OpenRouter, or any server with an
/// OpenAI-compatible API (Groq, Ollama, LM Studio, a custom base URL). Its API key is kept in the Keychain by
/// `IntelligenceController`, never in this value.
nonisolated struct IntelligenceProvider: Codable, Identifiable, Hashable, Sendable {
    enum Kind: String, Codable, Sendable {
        case openAI
        case anthropic
        case google
        case xAI
        case openRouter
        case compatible
    }

    /// The wire format the Agent speaks to it.
    enum APIFlavor: Sendable {
        /// `chat/completions`, which every kind but Anthropic offers.
        case chatCompletions
        /// Anthropic's own Messages API (`AnthropicMessages`).
        case anthropicMessages
    }

    var id: UUID
    var kind: Kind
    var name: String
    /// The API's base, such as `https://api.openai.com/v1`; requests append paths like `/models`.
    /// Fixed for the named providers, editable for compatible ones.
    var baseURL: String
    /// The provider's default model: what `IntelligenceController.configuration(for:)` returns, and
    /// the Agent's model while none is chosen. Free text: local servers may serve models their
    /// `/models` list leaves out.
    var defaultModel: String?
    /// False for local servers such as Ollama, which answer without a key.
    var requiresKey: Bool

    /// Whether it runs on this Mac, so nothing sent to it leaves.
    var isLocal: Bool {
        URLOrigin(string: baseURL)?.isLoopback ?? false
    }
    /// The Add Provider item it was made from, which picks its logo. Nil for one saved without it.
    var preset: Preset?

    init(
        id: UUID = UUID(),
        kind: Kind,
        name: String,
        baseURL: String,
        defaultModel: String? = nil,
        requiresKey: Bool = true,
        preset: Preset? = nil
    ) {
        self.id = id
        self.kind = kind
        self.name = name
        self.baseURL = baseURL
        self.defaultModel = defaultModel
        self.requiresKey = requiresKey
        self.preset = preset
    }

    private enum CodingKeys: String, CodingKey {
        case id, kind, name, baseURL, defaultModel, requiresKey, preset
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        kind = try container.decode(Kind.self, forKey: .kind)
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        baseURL = try container.decodeIfPresent(String.self, forKey: .baseURL) ?? ""
        defaultModel = try container.decodeIfPresent(String.self, forKey: .defaultModel)
        requiresKey = try container.decodeIfPresent(Bool.self, forKey: .requiresKey) ?? true
        // A preset a newer build added only loses the logo, not the provider.
        preset = try container.decodeIfPresent(String.self, forKey: .preset).flatMap(Preset.init(rawValue:))
    }

    /// Whether the Agent can use this provider's own web search. OpenAI's is on its Responses API,
    /// Anthropic's and OpenRouter's are server tools. xAI's is only on its Responses API and opens
    /// live pages, Google's isn't documented alongside function tools on the endpoint Relay uses,
    /// and Groq's works only on a few models, without function tools, which the Agent always sends.
    var supportsHostedWebSearch: Bool {
        switch kind {
        case .openAI, .anthropic, .openRouter: true
        case .google, .xAI, .compatible: false
        }
    }

    var apiFlavor: APIFlavor { kind == .anthropic ? .anthropicMessages : .chatCompletions }

    /// Whether the name and base URL can be changed. Only compatible providers' can.
    var isEditable: Bool { kind == .compatible }

    /// The asset catalog logo to show beside its name, or nil for a custom provider.
    var logoName: String? {
        switch kind {
        case .openAI: Preset.openAI.logoName
        case .anthropic: Preset.anthropic.logoName
        case .google: Preset.google.logoName
        case .xAI: Preset.xAI.logoName
        case .openRouter: Preset.openRouter.logoName
        case .compatible: preset?.logoName
        }
    }

    /// The name to show, falling back to the base URL's host for an unnamed custom provider.
    var displayName: String {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        if !trimmed.isEmpty { return trimmed }
        return URL(string: baseURL)?.host ?? "Custom Provider"
    }
}

nonisolated extension IntelligenceProvider {
    /// The providers Settings → Intelligence offers to add.
    nonisolated enum Preset: String, CaseIterable, Codable, Identifiable, Sendable {
        case openAI
        case anthropic
        case google
        case xAI
        case openRouter
        case groq
        case ollama
        case lmStudio
        case custom

        var id: String { rawValue }

        var title: String {
            switch self {
            case .openAI: "OpenAI"
            case .anthropic: "Anthropic"
            case .google: "Google"
            case .xAI: "xAI"
            case .openRouter: "OpenRouter"
            case .groq: "Groq"
            case .ollama: "Ollama"
            case .lmStudio: "LM Studio"
            case .custom: "Custom"
            }
        }

        var kind: Kind {
            switch self {
            case .openAI: .openAI
            case .anthropic: .anthropic
            case .google: .google
            case .xAI: .xAI
            case .openRouter: .openRouter
            case .groq, .ollama, .lmStudio, .custom: .compatible
            }
        }

        var baseURL: String {
            switch self {
            case .openAI: "https://api.openai.com/v1"
            case .anthropic: "https://api.anthropic.com/v1"
            // Gemini's OpenAI-compatible endpoint. Models are listed from the native API instead
            // (`IntelligenceClient.googleModelsURL`), which says what each can do.
            case .google: "https://generativelanguage.googleapis.com/v1beta/openai"
            case .xAI: "https://api.x.ai/v1"
            case .openRouter: "https://openrouter.ai/api/v1"
            case .groq: "https://api.groq.com/openai/v1"
            case .ollama: "http://localhost:11434/v1"
            case .lmStudio: "http://localhost:1234/v1"
            case .custom: ""
            }
        }

        var requiresKey: Bool {
            switch self {
            case .openAI, .anthropic, .google, .xAI, .openRouter, .groq: true
            case .ollama, .lmStudio, .custom: false
            }
        }

        /// Template images in the asset catalog, drawn in the text color.
        var logoName: String? {
            switch self {
            case .openAI: "ProviderOpenAI"
            case .anthropic: "ProviderAnthropic"
            case .google: "ProviderGoogle"
            case .xAI: "ProviderXAI"
            case .openRouter: "ProviderOpenRouter"
            case .groq: "ProviderGroq"
            case .ollama: "ProviderOllama"
            case .lmStudio: "ProviderLMStudio"
            case .custom: nil
            }
        }

        /// The named providers each have one account's worth of settings, so they can be added
        /// once; any number of compatible providers can be.
        var isSingleton: Bool { kind != .compatible }

        func makeProvider(id: UUID = UUID()) -> IntelligenceProvider {
            IntelligenceProvider(
                id: id,
                kind: kind,
                name: self == .custom ? "" : title,
                baseURL: baseURL,
                requiresKey: requiresKey,
                preset: self
            )
        }
    }
}

/// Reads and writes the providers list in UserDefaults. A provider that can't be decoded (say, a
/// kind a newer build added) is kept as it was and written back unchanged, never dropped.
nonisolated enum IntelligenceProviderStorage {
    struct Contents: Equatable, Sendable {
        var providers: [IntelligenceProvider] = []
        /// Elements that didn't decode, as JSON, in the order they were found.
        var unreadable: [Data] = []
    }

    static func decode(_ data: Data?) -> Contents {
        guard let data, let elements = (try? JSONValue.decode(data))?.arrayValue else { return Contents() }
        var contents = Contents()
        let decoder = JSONDecoder()
        for element in elements {
            guard let elementData = try? element.encodedData() else { continue }
            if let provider = try? decoder.decode(IntelligenceProvider.self, from: elementData) {
                contents.providers.append(provider)
            } else {
                contents.unreadable.append(elementData)
            }
        }
        return contents
    }

    static func encode(_ contents: Contents) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let elements = try contents.providers.map { try encoder.encode($0) } + contents.unreadable
        var data = Data("[".utf8)
        for (index, element) in elements.enumerated() {
            if index > 0 { data.append(Data(",".utf8)) }
            data.append(element)
        }
        data.append(Data("]".utf8))
        return data
    }
}
