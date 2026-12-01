import Foundation

/// What the Agent's model picker lists: which of the providers' models the Agent can use, how
/// they're named, grouped and ranked, and what each row says about them. Pure.
nonisolated enum AgentModelCatalog {
    /// How many recently chosen models the Recent section shows.
    static let recentLimit = 5

    // MARK: - Filtering

    /// Id parts that mark a model that can't hold a conversation with tools: embeddings, speech,
    /// transcription, images (`gemini-*-image`, `grok-imagine-*`), video, moderation and realtime
    /// audio. Most providers don't say what a model can do, so its id is all there is to go on.
    private static let excludedComponents: Set<String> = [
        "whisper", "tts", "transcribe", "sora", "moderation", "guard", "realtime", "audio", "image", "imagine",
    ]
    private static let excludedSubstrings = ["dall-e", "gpt-image"]

    /// Whether the Agent can use the model: it calls tools and answers in text, as far as the
    /// provider says, and its id isn't one of a kind that can't.
    static func isUsable(_ model: ProviderModel) -> Bool {
        if model.supportsTools == false || model.outputsText == false { return false }
        let id = model.id.lowercased()
        if excludedSubstrings.contains(where: id.contains) { return false }
        let components = id.split { !$0.isLetter && !$0.isNumber }
        return !components.contains { excludedComponents.contains(String($0)) || $0.hasPrefix("embed") }
    }

    // MARK: - Naming

    /// The provider's name for the model without OpenRouter's "Vendor: " prefix, or its id.
    static func displayName(_ model: ProviderModel) -> String {
        guard let name = model.name else { return model.id }
        if let range = name.range(of: ": ") {
            let rest = name[range.upperBound...].trimmingCharacters(in: .whitespaces)
            if !rest.isEmpty { return rest }
        }
        return name
    }

    private static let vendorNames: [String: String] = [
        "anthropic": "Anthropic",
        "openai": "OpenAI",
        "google": "Google",
        "meta-llama": "Meta",
        "mistralai": "Mistral",
        "x-ai": "xAI",
        "deepseek": "DeepSeek",
        "qwen": "Qwen",
        "moonshotai": "Moonshot AI",
        "cohere": "Cohere",
        "amazon": "Amazon",
        "microsoft": "Microsoft",
        "nvidia": "NVIDIA",
        "z-ai": "Z.ai",
        "minimax": "MiniMax",
        "perplexity": "Perplexity",
        "openrouter": "OpenRouter",
    ]

    /// The company behind an OpenRouter model, from its `vendor/model` id. Nil for an id without
    /// a vendor.
    static func vendor(ofOpenRouterModel id: String) -> String? {
        guard let slash = id.firstIndex(of: "/"), slash != id.startIndex else { return nil }
        let slug = id[..<slash].lowercased()
        if let name = vendorNames[slug] { return name }
        return slug.split(separator: "-").map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
    }

    // MARK: - Options

    /// The usable models of every provider, in Settings' provider order. Within a provider, its
    /// default model comes first, then the newest, then by id.
    static func options(providers: [IntelligenceProvider], models: [UUID: [ProviderModel]]) -> [AgentModelOption] {
        providers.flatMap { provider -> [AgentModelOption] in
            let usable = (models[provider.id] ?? []).filter(isUsable)
            let ordered = usable.enumerated().sorted { lhs, rhs in
                let (a, b) = (lhs.element, rhs.element)
                let aDefault = a.id == provider.defaultModel, bDefault = b.id == provider.defaultModel
                if aDefault != bDefault { return aDefault }
                switch (a.created, b.created) {
                case let (x?, y?) where x != y: return x > y
                case (_?, nil): return true
                case (nil, _?): return false
                default: return lhs.offset < rhs.offset
                }
            }
            return ordered.map { option(for: $0.element, from: provider) }
        }
    }

    static func option(for model: ProviderModel, from provider: IntelligenceProvider) -> AgentModelOption {
        AgentModelOption(
            providerID: provider.id,
            model: model,
            providerName: provider.displayName,
            logoName: provider.logoName,
            vendor: provider.kind == .openRouter ? vendor(ofOpenRouterModel: model.id) : nil
        )
    }

    // MARK: - Sections

    /// What the sheet lists for `query`. With no query: up to `recentLimit` recent models, then a
    /// section per provider, OpenRouter's split by vendor with the newest vendors first; a recent
    /// model isn't repeated in its provider's section. With a query: one section, ranked by
    /// `search`.
    static func sections(
        _ options: [AgentModelOption],
        recents: [AgentModelSelection],
        query: String
    ) -> [AgentPickerSection<AgentModelOption>] {
        if !terms(query).isEmpty {
            let results = search(options, recents: recents, query: query)
            return results.isEmpty ? [] : [AgentPickerSection(id: "results", title: nil, items: results)]
        }

        let byID = Dictionary(options.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let recent = recents.compactMap { byID[AgentModelOption.id($0.providerID, $0.modelID)] }.prefix(recentLimit)
        let recentIDs = Set(recent.map(\.id))

        var sections: [AgentPickerSection<AgentModelOption>] = []
        if !recent.isEmpty {
            sections.append(AgentPickerSection(id: "recent", title: String(localized: "Recent"), items: Array(recent)))
        }

        var providerOrder: [UUID] = []
        var grouped: [UUID: [AgentModelOption]] = [:]
        for option in options where !recentIDs.contains(option.id) {
            if grouped[option.providerID] == nil { providerOrder.append(option.providerID) }
            grouped[option.providerID, default: []].append(option)
        }
        for providerID in providerOrder {
            let items = grouped[providerID] ?? []
            guard let first = items.first else { continue }
            if items.contains(where: { $0.vendor != nil }) {
                sections += vendorSections(items, providerName: first.providerName, providerID: providerID)
            } else {
                sections.append(AgentPickerSection(id: providerID.uuidString, title: first.providerName, items: items))
            }
        }
        return sections
    }

    private static func vendorSections(
        _ items: [AgentModelOption],
        providerName: String,
        providerID: UUID
    ) -> [AgentPickerSection<AgentModelOption>] {
        var order: [String] = []
        var grouped: [String: [AgentModelOption]] = [:]
        for item in items {
            let vendor = item.vendor ?? ""
            if grouped[vendor] == nil { order.append(vendor) }
            grouped[vendor, default: []].append(item)
        }
        func newest(_ vendor: String) -> Date? {
            grouped[vendor]?.compactMap(\.model.created).max()
        }
        let sorted = order.enumerated().sorted { lhs, rhs in
            switch (newest(lhs.element), newest(rhs.element)) {
            case let (x?, y?) where x != y: return x > y
            case (_?, nil): return true
            case (nil, _?): return false
            default: return lhs.offset < rhs.offset
            }
        }.map(\.element)
        return sorted.map { vendor in
            AgentPickerSection(
                id: "\(providerID.uuidString)/\(vendor)",
                title: vendor.isEmpty ? providerName : "\(vendor) · \(providerName)",
                items: grouped[vendor] ?? []
            )
        }
    }

    // MARK: - Search

    private static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }

    private static func terms(_ query: String) -> [String] {
        query.split(whereSeparator: \.isWhitespace).map { fold(String($0)) }
    }

    /// The options matching every word of `query` (in the name, the id, the provider or the
    /// vendor, ignoring case and diacritics), best first. Each word scores by where it matched:
    /// the start of the name or of the id's model part, then the start of a word, then anywhere.
    /// Ties go to the most recently chosen, then the newest, then the given order.
    static func search(_ options: [AgentModelOption], recents: [AgentModelSelection], query: String) -> [AgentModelOption] {
        let terms = terms(query)
        guard !terms.isEmpty else { return options }
        let recentRank = Dictionary(
            recents.enumerated().map { (AgentModelOption.id($0.element.providerID, $0.element.modelID), $0.offset) },
            uniquingKeysWith: { first, _ in first }
        )

        struct Scored {
            let option: AgentModelOption
            let score: Int
            let offset: Int
        }
        let scored = options.enumerated().compactMap { offset, option -> Scored? in
            let name = fold(option.name)
            let id = fold(option.model.id)
            let modelPart = id.split(separator: "/").last.map(String.init) ?? id
            let others = [option.providerName, option.vendor ?? ""].map(fold)
            var total = 0
            for term in terms {
                let score: Int
                if name.hasPrefix(term) || modelPart.hasPrefix(term) || id.hasPrefix(term) {
                    score = 0
                } else if startsWord(term, in: name) || startsWord(term, in: id) {
                    score = 1
                } else if others.contains(where: { $0.hasPrefix(term) || startsWord(term, in: $0) }) {
                    score = 1
                } else if name.contains(term) || id.contains(term) || others.contains(where: { $0.contains(term) }) {
                    score = 2
                } else {
                    return nil
                }
                total += score
            }
            return Scored(option: option, score: total, offset: offset)
        }

        return scored.sorted { a, b in
            if a.score != b.score { return a.score < b.score }
            let ra = recentRank[a.option.id] ?? .max, rb = recentRank[b.option.id] ?? .max
            if ra != rb { return ra < rb }
            switch (a.option.model.created, b.option.model.created) {
            case let (x?, y?) where x != y: return x > y
            case (_?, nil): return true
            case (nil, _?): return false
            default: return a.offset < b.offset
            }
        }.map(\.option)
    }

    /// Whether `term` appears in `text` right after a character that isn't a letter or digit.
    private static func startsWord(_ term: String, in text: String) -> Bool {
        var searchRange = text.startIndex..<text.endIndex
        while let range = text.range(of: term, range: searchRange) {
            if range.lowerBound == text.startIndex { return true }
            let before = text[text.index(before: range.lowerBound)]
            if !before.isLetter && !before.isNumber { return true }
            searchRange = text.index(after: range.lowerBound)..<text.endIndex
        }
        return false
    }

    // MARK: - Details

    /// What a row says about the model: its context window and prompt price per million tokens,
    /// "Free" when it costs nothing, or an empty string when the provider says neither.
    static func detail(_ model: ProviderModel) -> String {
        var parts: [String] = []
        if let length = model.contextLength {
            parts.append(tokenCount(length))
        }
        if let prompt = model.promptPrice {
            if prompt == 0, (model.completionPrice ?? 0) == 0 {
                parts.append(String(localized: "Free"))
            } else {
                parts.append("$\(perMillion(prompt))/M")
            }
        }
        return parts.joined(separator: " · ")
    }

    /// 131072 → "131K", 1048576 → "1M", 1050000 → "1.1M".
    static func tokenCount(_ count: Int) -> String {
        if count >= 1_000_000 {
            let millions = (Double(count) / 100_000).rounded() / 10
            return millions == millions.rounded() ? "\(Int(millions))M" : "\(millions)M"
        }
        if count >= 1000 {
            return "\(Int((Double(count) / 1000).rounded()))K"
        }
        return "\(count)"
    }

    private static let priceFormatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = false
        formatter.maximumFractionDigits = 3
        return formatter
    }()

    /// A per-token price as dollars per million tokens: 3, 0.15, 2.50, 0.075.
    private static func perMillion(_ price: Decimal) -> String {
        let value = NSDecimalNumber(decimal: price * 1_000_000)
        let formatter = priceFormatter.copy() as! NumberFormatter
        let isWhole = value.doubleValue == value.doubleValue.rounded()
        formatter.minimumFractionDigits = isWhole ? 0 : 2
        return formatter.string(from: value) ?? value.stringValue
    }
}
