import Foundation
import Testing
@testable import Relay

struct AgentModelCatalogTests {
    private let openAI = IntelligenceProvider.Preset.openAI.makeProvider()
    private let openRouter = IntelligenceProvider.Preset.openRouter.makeProvider()
    private let ollama = IntelligenceProvider.Preset.ollama.makeProvider()

    private func day(_ n: Double) -> Date { Date(timeIntervalSince1970: 1_700_000_000 + n * 86_400) }

    // MARK: - Filtering

    @Test func modelsKnownNotToCallToolsOrAnswerInTextAreLeftOut() {
        #expect(!AgentModelCatalog.isUsable(ProviderModel(id: "x/router", supportsTools: false)))
        #expect(!AgentModelCatalog.isUsable(ProviderModel(id: "x/flux", outputsText: false)))
        #expect(AgentModelCatalog.isUsable(ProviderModel(id: "x/chat", supportsTools: true, outputsText: true)))
        #expect(AgentModelCatalog.isUsable(ProviderModel(id: "llama3")))
    }

    @Test(arguments: [
        "text-embedding-3-large", "nomic-embed-text", "whisper-large-v3", "gpt-4o-mini-tts", "playai-tts",
        "gpt-4o-transcribe", "dall-e-3", "gpt-image-1", "sora-2", "omni-moderation-latest",
        "meta-llama/llama-guard-4-12b", "gpt-realtime", "gpt-4o-audio-preview",
    ])
    func nonChatIdsAreLeftOut(_ id: String) {
        #expect(!AgentModelCatalog.isUsable(ProviderModel(id: id)))
    }

    @Test(arguments: ["gpt-5", "gpt-4.1-mini", "qwen3-coder:30b", "anthropic/claude-sonnet-4.5", "moonshotai/kimi-k2-instruct"])
    func chatIdsAreKept(_ id: String) {
        #expect(AgentModelCatalog.isUsable(ProviderModel(id: id)))
    }

    // MARK: - Naming

    @Test func displayNamesDropTheVendorPrefix() {
        #expect(AgentModelCatalog.displayName(ProviderModel(id: "a/b", name: "Anthropic: Claude Sonnet 4.5")) == "Claude Sonnet 4.5")
        #expect(AgentModelCatalog.displayName(ProviderModel(id: "openrouter/auto", name: "Auto Router")) == "Auto Router")
        #expect(AgentModelCatalog.displayName(ProviderModel(id: "gpt-5")) == "gpt-5")
    }

    @Test func vendorsComeFromTheIdsPrefix() {
        #expect(AgentModelCatalog.vendor(ofOpenRouterModel: "meta-llama/llama-4") == "Meta")
        #expect(AgentModelCatalog.vendor(ofOpenRouterModel: "x-ai/grok-4") == "xAI")
        #expect(AgentModelCatalog.vendor(ofOpenRouterModel: "arcee-ai/foo") == "Arcee Ai")
        #expect(AgentModelCatalog.vendor(ofOpenRouterModel: "plain") == nil)
        #expect(AgentModelCatalog.vendor(ofOpenRouterModel: "/odd") == nil)
    }

    @Test func onlyOpenRouterModelsHaveVendors() {
        let routed = AgentModelCatalog.option(for: ProviderModel(id: "google/gemma-3"), from: openRouter)
        let local = AgentModelCatalog.option(for: ProviderModel(id: "google/gemma-3"), from: ollama)
        #expect(routed.vendor == "Google")
        #expect(local.vendor == nil)
    }

    // MARK: - Options

    @Test func optionsFollowProviderOrderWithTheDefaultThenTheNewestFirst() {
        var openAI = openAI
        openAI.defaultModel = "gpt-4.1"
        let options = AgentModelCatalog.options(
            providers: [openAI, ollama],
            models: [
                ollama.id: [ProviderModel(id: "llama3")],
                openAI.id: [
                    ProviderModel(id: "gpt-4.1", created: day(1)),
                    ProviderModel(id: "gpt-5", created: day(3)),
                    ProviderModel(id: "gpt-5-mini", created: day(2)),
                    ProviderModel(id: "text-embedding-3-small", created: day(4)),
                    ProviderModel(id: "zzz"),
                ],
            ]
        )
        #expect(options.map(\.model.id) == ["gpt-4.1", "gpt-5", "gpt-5-mini", "zzz", "llama3"])
    }

    @Test func theSameModelFromTwoProvidersHasTwoIds() {
        let direct = AgentModelCatalog.option(for: ProviderModel(id: "gpt-5"), from: openAI)
        let routed = AgentModelCatalog.option(for: ProviderModel(id: "gpt-5"), from: openRouter)
        #expect(direct.id != routed.id)
    }

    // MARK: - Sections

    private var mixed: [AgentModelOption] {
        AgentModelCatalog.options(
            providers: [openRouter, ollama],
            models: [
                openRouter.id: [
                    ProviderModel(id: "anthropic/claude-sonnet-4.5", name: "Anthropic: Claude Sonnet 4.5", created: day(5)),
                    ProviderModel(id: "anthropic/claude-haiku-4.5", name: "Anthropic: Claude Haiku 4.5", created: day(6)),
                    ProviderModel(id: "google/gemini-3-pro", name: "Google: Gemini 3 Pro", created: day(9)),
                    ProviderModel(id: "mistralai/old", name: "Mistral: Old", created: day(1)),
                ],
                ollama.id: [ProviderModel(id: "qwen3:30b"), ProviderModel(id: "gpt-oss:20b")],
            ]
        )
    }

    @Test func withoutAQueryProvidersAreSectionedAndOpenRouterIsSplitByVendor() {
        let sections = AgentModelCatalog.sections(mixed, recents: [], query: "  ")
        #expect(sections.map(\.title) == ["Google · OpenRouter", "Anthropic · OpenRouter", "Mistral · OpenRouter", "Ollama"])
        #expect(sections[1].items.map(\.name) == ["Claude Haiku 4.5", "Claude Sonnet 4.5"])
        #expect(sections[3].items.map(\.model.id) == ["qwen3:30b", "gpt-oss:20b"])
    }

    @Test func recentsComeFirstAndArentRepeated() {
        let recents = [
            AgentModelSelection(providerID: ollama.id, modelID: "gpt-oss:20b"),
            AgentModelSelection(providerID: ollama.id, modelID: "gone"),
            AgentModelSelection(providerID: openRouter.id, modelID: "mistralai/old"),
        ]
        let sections = AgentModelCatalog.sections(mixed, recents: recents, query: "")
        #expect(sections.first?.title == "Recent")
        #expect(sections.first?.items.map(\.model.id) == ["gpt-oss:20b", "mistralai/old"])
        #expect(!sections.contains { $0.title == "Mistral · OpenRouter" })
        let ids = sections.flatMap(\.items).map(\.id)
        #expect(Set(ids).count == ids.count)
        #expect(ids.count == mixed.count)
    }

    @Test func recentsAreCapped() {
        let options = (0..<8).map { AgentModelCatalog.option(for: ProviderModel(id: "m\($0)"), from: ollama) }
        let recents = options.map(\.selection)
        let sections = AgentModelCatalog.sections(options, recents: recents, query: "")
        #expect(sections.first?.items.count == AgentModelCatalog.recentLimit)
    }

    @Test func aQueryGivesOneUntitledSection() {
        let sections = AgentModelCatalog.sections(mixed, recents: [], query: "claude")
        #expect(sections.count == 1)
        #expect(sections.first?.title == nil)
        #expect(AgentModelCatalog.sections(mixed, recents: [], query: "nothing-like-this").isEmpty)
    }

    // MARK: - Search

    private func model(_ id: String, _ name: String? = nil, created: Date? = nil, from provider: IntelligenceProvider? = nil) -> AgentModelOption {
        AgentModelCatalog.option(for: ProviderModel(id: id, name: name, created: created), from: provider ?? openRouter)
    }

    @Test func aPrefixBeatsAWordWhichBeatsASubstring() {
        let options = [
            model("x/unsonnetted", "X: Unsonnetted"),
            model("anthropic/claude-sonnet-4.5", "Anthropic: Claude Sonnet 4.5"),
            model("y/sonnet-mini", "Y: Sonnet Mini"),
        ]
        let results = AgentModelCatalog.search(options, recents: [], query: "sonnet")
        #expect(results.map(\.name) == ["Sonnet Mini", "Claude Sonnet 4.5", "Unsonnetted"])
    }

    @Test func everyWordHasToMatchSomewhere() {
        let results = AgentModelCatalog.search(mixed, recents: [], query: "claude 4.5 openrouter")
        #expect(Set(results.map(\.model.id)) == ["anthropic/claude-sonnet-4.5", "anthropic/claude-haiku-4.5"])
        #expect(AgentModelCatalog.search(mixed, recents: [], query: "claude ollama").isEmpty)
        #expect(AgentModelCatalog.search(mixed, recents: [], query: "GEMINI").map(\.name) == ["Gemini 3 Pro"])
    }

    @Test func vendorsAndProvidersAreSearched() {
        #expect(AgentModelCatalog.search(mixed, recents: [], query: "mistral").map(\.model.id) == ["mistralai/old"])
        #expect(AgentModelCatalog.search(mixed, recents: [], query: "ollama").count == 2)
    }

    @Test func searchIgnoresDiacritics() {
        let options = [model("x/cafe", "X: Café")]
        #expect(AgentModelCatalog.search(options, recents: [], query: "cafe").count == 1)
        #expect(AgentModelCatalog.search([model("x/cafe", "X: Cafe")], recents: [], query: "café").count == 1)
    }

    @Test func tiesGoToRecentThenNewest() {
        let old = model("v/alpha-old", "V: Alpha Old", created: day(1))
        let new = model("v/alpha-new", "V: Alpha New", created: day(2))
        let undated = model("v/alpha-undated", "V: Alpha Undated")
        #expect(AgentModelCatalog.search([old, undated, new], recents: [], query: "alpha").map(\.name) == ["Alpha New", "Alpha Old", "Alpha Undated"])
        #expect(AgentModelCatalog.search([old, undated, new], recents: [old.selection], query: "alpha").first?.name == "Alpha Old")
    }

    // MARK: - Details

    @Test func detailsGiveContextAndPrice() {
        #expect(AgentModelCatalog.detail(ProviderModel(id: "m", contextLength: 200_000, promptPrice: Decimal(string: "0.000003"))) == "200K · $3/M")
        #expect(AgentModelCatalog.detail(ProviderModel(id: "m", contextLength: 1_048_576, promptPrice: Decimal(string: "0.00000015"))) == "1M · $0.15/M")
        #expect(AgentModelCatalog.detail(ProviderModel(id: "m", promptPrice: Decimal(string: "0.0000025"))) == "$2.50/M")
        #expect(AgentModelCatalog.detail(ProviderModel(id: "m", promptPrice: Decimal(string: "0.000000075"))) == "$0.075/M")
        #expect(AgentModelCatalog.detail(ProviderModel(id: "m", contextLength: 32_768, promptPrice: 0, completionPrice: 0)) == "33K · Free")
        #expect(AgentModelCatalog.detail(ProviderModel(id: "m")) == "")
    }

    @Test func tokenCounts() {
        #expect(AgentModelCatalog.tokenCount(131_072) == "131K")
        #expect(AgentModelCatalog.tokenCount(1_000_000) == "1M")
        #expect(AgentModelCatalog.tokenCount(1_050_000) == "1.1M")
        #expect(AgentModelCatalog.tokenCount(2_000_000) == "2M")
        #expect(AgentModelCatalog.tokenCount(512) == "512")
    }
}
