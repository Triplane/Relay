import Foundation
import Testing
@testable import Relay

struct IntelligenceClientTests {
    private func provider(_ baseURL: String, kind: IntelligenceProvider.Kind = .compatible) -> IntelligenceProvider {
        IntelligenceProvider(kind: kind, name: "Test", baseURL: baseURL)
    }

    @Test func joinsModelsPathWithOrWithoutTrailingSlash() throws {
        let plain = try IntelligenceClient.modelsRequest(for: provider("https://api.openai.com/v1"), apiKey: nil)
        let slashed = try IntelligenceClient.modelsRequest(for: provider(" https://api.openai.com/v1// "), apiKey: nil)
        #expect(plain.url?.absoluteString == "https://api.openai.com/v1/models")
        #expect(slashed.url?.absoluteString == "https://api.openai.com/v1/models")
        #expect(plain.httpMethod == "GET")
        #expect(plain.value(forHTTPHeaderField: "Accept") == "application/json")
    }

    @Test func sendsBearerOnlyWithAKey() throws {
        let withKey = try IntelligenceClient.modelsRequest(for: provider("http://localhost:11434/v1"), apiKey: " sk-test ")
        let blank = try IntelligenceClient.modelsRequest(for: provider("http://localhost:11434/v1"), apiKey: "  ")
        let none = try IntelligenceClient.modelsRequest(for: provider("http://localhost:11434/v1"), apiKey: nil)
        #expect(withKey.value(forHTTPHeaderField: "Authorization") == "Bearer sk-test")
        #expect(blank.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(none.value(forHTTPHeaderField: "Authorization") == nil)
    }

    @Test func attributesOnlyOpenRouterRequests() throws {
        let openRouter = try IntelligenceClient.modelsRequest(for: provider("https://openrouter.ai/api/v1", kind: .openRouter), apiKey: "k")
        let openAI = try IntelligenceClient.modelsRequest(for: provider("https://api.openai.com/v1", kind: .openAI), apiKey: "k")
        #expect(openRouter.value(forHTTPHeaderField: "X-Title") == "Relay")
        #expect(openAI.value(forHTTPHeaderField: "X-Title") == nil)
    }

    @Test(arguments: ["", "api.openai.com/v1", "ftp://example.com", "https://", "https://example.com/v1?x=1", "not a url"])
    func rejectsInvalidBaseURLs(_ baseURL: String) {
        #expect(throws: IntelligenceError.invalidURL) {
            try IntelligenceClient.modelsRequest(for: provider(baseURL), apiKey: nil)
        }
    }

    @Test func parsesDataListSortedAndUnique() throws {
        let data = Data(#"{"data":[{"id":"b-model"},{"id":"a-model"},{"id":"b-model"},{"id":""},{"name":"no id"}]}"#.utf8)
        #expect(try IntelligenceClient.parseModels(data).map(\.id) == ["a-model", "b-model"])
    }

    @Test func parsesBareArray() throws {
        let data = Data(#"[{"id":"llama3"},"qwen"]"#.utf8)
        #expect(try IntelligenceClient.parseModels(data).map(\.id) == ["llama3", "qwen"])
    }

    @Test func emptyListIsNotAnError() throws {
        #expect(try IntelligenceClient.parseModels(Data(#"{"data":[]}"#.utf8)) == [])
    }

    @Test func garbageIsUnreadable() {
        #expect(throws: IntelligenceError.unreadable) {
            try IntelligenceClient.parseModels(Data("<html>".utf8))
        }
        #expect(throws: IntelligenceError.unreadable) {
            try IntelligenceClient.parseModels(Data(#"{"models":[]}"#.utf8))
        }
    }

    @Test func mapsStatuses() {
        #expect(throws: IntelligenceError.unauthorized) {
            try IntelligenceClient.checkStatus(Data(), httpResponse(401))
        }
        #expect(throws: IntelligenceError.unauthorized) {
            try IntelligenceClient.checkStatus(Data(), httpResponse(403))
        }
        #expect(throws: IntelligenceError.notFound) {
            try IntelligenceClient.checkStatus(Data(), httpResponse(404))
        }
        #expect(throws: IntelligenceError.http(500, "Overloaded")) {
            try IntelligenceClient.checkStatus(Data(#"{"error":{"message":"Overloaded"}}"#.utf8), httpResponse(500))
        }
        #expect(throws: IntelligenceError.http(502, nil)) {
            try IntelligenceClient.checkStatus(Data("Bad Gateway".utf8), httpResponse(502))
        }
        #expect(throws: Never.self) {
            try IntelligenceClient.checkStatus(Data(), httpResponse(200))
        }
    }

    @Test func readsErrorMessageShapes() {
        #expect(IntelligenceClient.errorMessage(Data(#"{"error":"bad"}"#.utf8)) == "bad")
        #expect(IntelligenceClient.errorMessage(Data(#"{"message":" slow down "}"#.utf8)) == "slow down")
        #expect(IntelligenceClient.errorMessage(Data(#"{"error":{"message":""}}"#.utf8)) == nil)
    }

    @Test func listModelsSendsAndParses() async throws {
        let server = StubIntelligenceServer { _ in (200, StubIntelligenceServer.modelsJSON) }
        let models = try await IntelligenceClient.listModels(
            for: provider("https://api.openai.com/v1", kind: .openAI),
            apiKey: "sk-test",
            transport: server.transport
        )
        #expect(models.map(\.id) == ["gpt-4.1", "gpt-5", "gpt-5-mini"])
        #expect(server.requests.first?.value(forHTTPHeaderField: "Authorization") == "Bearer sk-test")
    }

    @Test func readsOpenRoutersMetadata() throws {
        let data = Data(#"""
        {"data":[
          {"id":"anthropic/claude-sonnet-4.5","name":"Anthropic: Claude Sonnet 4.5","created":1759161676,
           "context_length":1000000,"architecture":{"output_modalities":["text"]},
           "pricing":{"prompt":"0.000003","completion":"0.000015"},
           "supported_parameters":["max_tokens","tools","tool_choice"]},
          {"id":"openrouter/auto","name":"Auto Router","context_length":2000000,
           "pricing":{"prompt":"-1","completion":"-1"},"supported_parameters":["max_tokens"]},
          {"id":"google/gemini-2.5-flash-image","architecture":{"output_modalities":["image","text"]}},
          {"id":"black-forest-labs/flux","architecture":{"output_modalities":["image"]}}
        ]}
        """#.utf8)
        let models = try IntelligenceClient.parseModels(data)
        let sonnet = try #require(models.first { $0.id == "anthropic/claude-sonnet-4.5" })
        #expect(sonnet.name == "Anthropic: Claude Sonnet 4.5")
        #expect(sonnet.contextLength == 1_000_000)
        #expect(sonnet.created == Date(timeIntervalSince1970: 1_759_161_676))
        #expect(sonnet.supportsTools == true)
        #expect(sonnet.outputsText == true)
        #expect(sonnet.promptPrice == Decimal(string: "0.000003"))
        #expect(sonnet.completionPrice == Decimal(string: "0.000015"))

        let auto = try #require(models.first { $0.id == "openrouter/auto" })
        #expect(auto.supportsTools == false)
        #expect(auto.promptPrice == nil)
        #expect(auto.outputsText == nil)

        #expect(models.first { $0.id == "google/gemini-2.5-flash-image" }?.outputsText == true)
        #expect(models.first { $0.id == "black-forest-labs/flux" }?.outputsText == false)
    }

    @Test func modelsWithoutMetadataLeaveItUnknown() throws {
        let data = Data(#"{"object":"list","data":[{"id":"gpt-5","object":"model","created":1754425777,"owned_by":"system"},"llama3"]}"#.utf8)
        let models = try IntelligenceClient.parseModels(data)
        #expect(models == [
            ProviderModel(id: "gpt-5", created: Date(timeIntervalSince1970: 1_754_425_777)),
            ProviderModel(id: "llama3"),
        ])
    }

    @Test func theFirstEntryForAnIdWins() throws {
        let data = Data(#"{"data":[{"id":"m","name":"First"},{"id":"m","name":"Second"}]}"#.utf8)
        #expect(try IntelligenceClient.parseModels(data).map(\.name) == ["First"])
    }
}

struct IntelligenceProviderStorageTests {
    @Test func roundTripsProviders() throws {
        let providers = [
            IntelligenceProvider.Preset.openAI.makeProvider(),
            IntelligenceProvider(kind: .compatible, name: "Mine", baseURL: "http://localhost:8080/v1", defaultModel: "m", requiresKey: false),
        ]
        let data = try IntelligenceProviderStorage.encode(.init(providers: providers))
        let decoded = IntelligenceProviderStorage.decode(data)
        #expect(decoded.providers == providers)
        #expect(decoded.unreadable.isEmpty)
    }

    @Test func presetsPickTheLogoAndSurviveARoundTrip() throws {
        let ollama = IntelligenceProvider.Preset.ollama.makeProvider()
        #expect(ollama.logoName == "ProviderOllama")
        #expect(IntelligenceProvider.Preset.custom.makeProvider().logoName == nil)
        let decoded = IntelligenceProviderStorage.decode(try IntelligenceProviderStorage.encode(.init(providers: [ollama])))
        #expect(decoded.providers.first?.preset == .ollama)
    }

    @Test func anUnknownPresetOnlyLosesTheLogo() {
        let json = #"[{"id":"6F1B5C3E-0B7A-4C59-9F3E-2B1D8C4A7E10","kind":"compatible","name":"X","baseURL":"http://x/v1","requiresKey":false,"preset":"future"}]"#
        let decoded = IntelligenceProviderStorage.decode(Data(json.utf8))
        #expect(decoded.providers.count == 1)
        #expect(decoded.providers.first?.preset == nil)
    }

    @Test func keepsUndecodableElementsAndWritesThemBack() throws {
        let id = UUID()
        let json = #"[{"id":"\#(id.uuidString)","kind":"openAI","name":"OpenAI","baseURL":"https://api.openai.com/v1","requiresKey":true},{"id":"\#(UUID().uuidString)","kind":"mistral","name":"Future"}]"#
        let decoded = IntelligenceProviderStorage.decode(Data(json.utf8))
        #expect(decoded.providers.map(\.id) == [id])
        #expect(decoded.unreadable.count == 1)

        let rewritten = try IntelligenceProviderStorage.encode(decoded)
        let elements = try #require(JSONSerialization.jsonObject(with: rewritten) as? [[String: Any]])
        #expect(elements.count == 2)
        #expect(elements[1]["kind"] as? String == "mistral")
        #expect(elements[1]["name"] as? String == "Future")
    }

    @Test func missingOrCorruptDataIsEmpty() {
        #expect(IntelligenceProviderStorage.decode(nil) == .init())
        #expect(IntelligenceProviderStorage.decode(Data("{".utf8)) == .init())
    }

    @Test func oldElementsWithoutOptionalFieldsDecode() {
        let json = #"[{"id":"\#(UUID().uuidString)","kind":"compatible"}]"#
        let provider = IntelligenceProviderStorage.decode(Data(json.utf8)).providers.first
        #expect(provider?.requiresKey == true)
        #expect(provider?.name == "")
        #expect(provider?.defaultModel == nil)
    }

    @Test func presetsMatchTheirKinds() {
        #expect(IntelligenceProvider.Preset.openAI.makeProvider().kind == .openAI)
        #expect(IntelligenceProvider.Preset.openRouter.makeProvider().baseURL == "https://openrouter.ai/api/v1")
        #expect(IntelligenceProvider.Preset.ollama.makeProvider().requiresKey == false)
        #expect(IntelligenceProvider.Preset.custom.makeProvider().name == "")
        #expect(IntelligenceProvider.Preset.groq.isSingleton == false)
        #expect(IntelligenceProvider.Preset.openRouter.isSingleton)
    }

    @Test func displayNameFallsBackToHost() {
        let unnamed = IntelligenceProvider(kind: .compatible, name: " ", baseURL: "https://llm.example.com/v1")
        #expect(unnamed.displayName == "llm.example.com")
    }
}
