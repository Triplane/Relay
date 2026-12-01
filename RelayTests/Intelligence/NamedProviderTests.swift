import Foundation
import Testing
@testable import Relay

/// Anthropic, Google and xAI: their presets, and how their models are listed.
struct NamedProviderTests {
    @Test func presetsAreSingleNamedProviders() {
        let expected: [(IntelligenceProvider.Preset, IntelligenceProvider.Kind, String)] = [
            (.anthropic, .anthropic, "https://api.anthropic.com/v1"),
            (.google, .google, "https://generativelanguage.googleapis.com/v1beta/openai"),
            (.xAI, .xAI, "https://api.x.ai/v1"),
        ]
        for (preset, kind, baseURL) in expected {
            let provider = preset.makeProvider()
            #expect(provider.kind == kind)
            #expect(provider.baseURL == baseURL)
            #expect(provider.requiresKey)
            #expect(!provider.isEditable)
            #expect(preset.isSingleton)
            #expect(provider.logoName == preset.logoName)
            #expect(provider.logoName != nil)
        }
    }

    @Test func onlyAnthropicSpeaksItsOwnAPI() {
        #expect(IntelligenceProvider.Preset.anthropic.makeProvider().apiFlavor == .anthropicMessages)
        for preset in IntelligenceProvider.Preset.allCases where preset != .anthropic {
            #expect(preset.makeProvider().apiFlavor == .chatCompletions)
        }
    }

    @Test func webSearchIsOpenAIAnthropicAndOpenRouters() {
        let searching = IntelligenceProvider.Preset.allCases.filter { $0.makeProvider().supportsHostedWebSearch }
        #expect(searching == [.openAI, .anthropic, .openRouter])
    }

    @Test func newKindsSurviveARoundTrip() throws {
        let contents = IntelligenceProviderStorage.Contents(providers: [IntelligenceProvider.Preset.anthropic, .google, .xAI].map { $0.makeProvider() })
        let decoded = IntelligenceProviderStorage.decode(try IntelligenceProviderStorage.encode(contents))
        #expect(decoded == contents)
    }

    @Test func aKindFromANewerBuildIsKeptUnread() throws {
        let json = #"[{"id":"\#(UUID().uuidString)","kind":"mistral","name":"Mistral","baseURL":"https://api.mistral.ai/v1"}]"#
        let decoded = IntelligenceProviderStorage.decode(Data(json.utf8))
        #expect(decoded.providers.isEmpty)
        #expect(decoded.unreadable.count == 1)
    }

    // MARK: - Anthropic models

    @Test func anthropicModelsUseItsHeaders() throws {
        let request = try IntelligenceClient.modelsRequest(for: IntelligenceProvider.Preset.anthropic.makeProvider(), apiKey: " sk-ant ")
        #expect(request.url?.absoluteString == "https://api.anthropic.com/v1/models?limit=1000")
        #expect(request.value(forHTTPHeaderField: "x-api-key") == "sk-ant")
        #expect(request.value(forHTTPHeaderField: "anthropic-version") == AnthropicMessages.apiVersion)
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)

        let next = try IntelligenceClient.modelsRequest(for: IntelligenceProvider.Preset.anthropic.makeProvider(), apiKey: "k", pageToken: "claude-x")
        #expect(next.url?.absoluteString == "https://api.anthropic.com/v1/models?limit=1000&after_id=claude-x")
    }

    @Test func readsAnthropicModels() throws {
        let data = Data(#"""
        {"data":[
          {"id":"claude-opus-5-5","display_name":"Claude Opus 5.5","created_at":"2026-09-01T00:00:00Z","max_input_tokens":1000000,"max_tokens":128000,
           "capabilities":{"thinking":{"supported":true,"types":{"enabled":{"supported":false},"adaptive":{"supported":true}}}}},
          {"id":"claude-haiku-4-5","display_name":"Claude Haiku 4.5","created_at":"2025-10-01T00:00:00.123Z","max_input_tokens":200000,"max_tokens":64000,
           "capabilities":{"thinking":{"supported":true,"types":{"enabled":{"supported":true},"adaptive":{"supported":false}}}}},
          {"id":"claude-bare"}
        ],"has_more":true,"last_id":"claude-bare"}
        """#.utf8)
        let page = try IntelligenceClient.parseModelPage(data, for: .anthropic)
        #expect(page.next == "claude-bare")
        let opus = try #require(page.models.first)
        #expect(opus.name == "Claude Opus 5.5")
        #expect(opus.contextLength == 1_000_000)
        #expect(opus.maxOutputTokens == 128_000)
        #expect(opus.supportsAdaptiveThinking == true)
        #expect(opus.created == ISO8601DateFormatter().date(from: "2026-09-01T00:00:00Z"))
        #expect(page.models[1].supportsAdaptiveThinking == false)
        #expect(page.models[1].created != nil)
        #expect(page.models[2] == ProviderModel(id: "claude-bare"))

        let last = try IntelligenceClient.parseModelPage(Data(#"{"data":[],"has_more":false,"last_id":null}"#.utf8), for: .anthropic)
        #expect(last.next == nil)
    }

    @Test func followsAnthropicsPages() async throws {
        let server = StubIntelligenceServer { request in
            if request.url?.query?.contains("after_id=b") == true {
                return (200, #"{"data":[{"id":"c"}],"has_more":false,"last_id":"c"}"#)
            }
            return (200, #"{"data":[{"id":"b"},{"id":"a"}],"has_more":true,"last_id":"b"}"#)
        }
        let models = try await IntelligenceClient.listModels(
            for: IntelligenceProvider.Preset.anthropic.makeProvider(),
            apiKey: "k",
            transport: server.transport
        )
        #expect(models.map(\.id) == ["a", "b", "c"])
        #expect(server.requests.count == 2)
    }

    @Test func stopsAtTheMaximumPages() async throws {
        let counter = Counter()
        let server = StubIntelligenceServer { _ in
            let page = counter.next()
            return (200, #"{"data":[{"id":"m\#(page)"}],"has_more":true,"last_id":"m\#(page)"}"#)
        }
        let models = try await IntelligenceClient.listModels(
            for: IntelligenceProvider.Preset.anthropic.makeProvider(),
            apiKey: "k",
            transport: server.transport
        )
        #expect(models.count == IntelligenceClient.maximumModelPages)
    }

    // MARK: - Google models

    @Test func googleModelsComeFromTheNativeAPI() throws {
        let request = try IntelligenceClient.modelsRequest(for: IntelligenceProvider.Preset.google.makeProvider(), apiKey: "AIza")
        #expect(request.url?.absoluteString == "https://generativelanguage.googleapis.com/v1beta/models?pageSize=1000")
        #expect(request.value(forHTTPHeaderField: "x-goog-api-key") == "AIza")
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(IntelligenceClient.googleNativeBase("https://example.com/v1beta/openai/") == "https://example.com/v1beta")
    }

    @Test func readsGoogleModelsThatCanConverse() throws {
        let data = Data(#"""
        {"models":[
          {"name":"models/gemini-3-pro","displayName":"Gemini 3 Pro","inputTokenLimit":1048576,"outputTokenLimit":65536,
           "supportedGenerationMethods":["generateContent","countTokens"]},
          {"name":"models/text-embedding-004","supportedGenerationMethods":["embedContent"]},
          {"name":"models/imagen-4","supportedGenerationMethods":["predict"]}
        ],"nextPageToken":"page2"}
        """#.utf8)
        let page = try IntelligenceClient.parseModelPage(data, for: .google)
        #expect(page.next == "page2")
        #expect(page.models == [ProviderModel(id: "gemini-3-pro", name: "Gemini 3 Pro", contextLength: 1_048_576, maxOutputTokens: 65_536)])
        #expect(try IntelligenceClient.parseModelPage(Data("{}".utf8), for: .google).models.isEmpty)
    }

    @Test func aBadGoogleKeyIsUnauthorized() {
        let body = Data(#"[{"error":{"code":400,"message":"API key not valid. Please pass a valid API key.","status":"INVALID_ARGUMENT","details":[{"reason":"API_KEY_INVALID"}]}}]"#.utf8)
        #expect(throws: IntelligenceError.unauthorized) {
            try IntelligenceClient.checkStatus(body, httpResponse(400))
        }
        #expect(IntelligenceClient.errorMessage(body) == "API key not valid. Please pass a valid API key.")
    }

    // MARK: - xAI models

    @Test func xAIModelsUseTheOpenAIShape() throws {
        let request = try IntelligenceClient.modelsRequest(for: IntelligenceProvider.Preset.xAI.makeProvider(), apiKey: "xai-k")
        #expect(request.url?.absoluteString == "https://api.x.ai/v1/models")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer xai-k")
        let page = try IntelligenceClient.parseModelPage(Data(#"{"data":[{"id":"grok-4","created":1752019200}]}"#.utf8), for: .xAI)
        #expect(page.models.map(\.id) == ["grok-4"])
        #expect(page.next == nil)
    }

    // MARK: - Picker

    @Test func imageModelsAreLeftOut() {
        #expect(!AgentModelCatalog.isUsable(ProviderModel(id: "gemini-2.5-flash-image")))
        #expect(!AgentModelCatalog.isUsable(ProviderModel(id: "grok-imagine-image")))
        #expect(!AgentModelCatalog.isUsable(ProviderModel(id: "grok-2-image-1212")))
        #expect(AgentModelCatalog.isUsable(ProviderModel(id: "gemini-3-pro")))
        #expect(AgentModelCatalog.isUsable(ProviderModel(id: "grok-4")))
        #expect(AgentModelCatalog.isUsable(ProviderModel(id: "claude-opus-5-5")))
    }
}

