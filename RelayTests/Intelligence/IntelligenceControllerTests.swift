import Foundation
import Testing
@testable import Relay

@MainActor
struct IntelligenceControllerTests {
    private let defaults: UserDefaults
    private let keys = InMemorySecretStore()
    private let server = StubIntelligenceServer { _ in (200, StubIntelligenceServer.modelsJSON) }
    private let cache = InMemoryIntelligenceModelCache()
    private let clock = TestClock()

    init() throws {
        defaults = try #require(UserDefaults(suiteName: "IntelligenceControllerTests.\(UUID().uuidString)"))
    }

    private func makeController() -> IntelligenceController {
        IntelligenceController(
            keyStore: keys,
            defaults: defaults,
            transport: server.transport,
            randomBytes: { Data(repeating: 0x11, count: $0) },
            modelCache: cache,
            now: { [clock] in clock.now }
        )
    }

    // MARK: - Providers

    @Test func addsProvidersAndDefaultsToTheFirst() {
        let controller = makeController()
        #expect(controller.defaultProviderID == nil)
        let openAI = controller.addProvider(.openAI)
        let groq = controller.addProvider(.groq)
        #expect(controller.providers.map(\.kind) == [.openAI, .compatible])
        #expect(controller.defaultProviderID == openAI)

        controller.setDefault(groq)
        #expect(controller.defaultProviderID == groq)
    }

    @Test func addsOpenAIAndOpenRouterOnlyOnce() {
        let controller = makeController()
        let first = controller.addProvider(.openAI)
        #expect(!controller.canAdd(.openAI))
        #expect(controller.addProvider(.openAI) == first)
        #expect(controller.providers.count == 1)
        controller.addProvider(.groq)
        controller.addProvider(.groq)
        #expect(controller.canAdd(.groq))
        #expect(controller.providers.count == 3)
    }

    @Test func removingTheDefaultFallsBackAndDeletesItsKey() async {
        let controller = makeController()
        let openAI = controller.addProvider(.openAI)
        let groq = controller.addProvider(.groq)
        controller.setDefault(groq)
        await controller.setKey("gsk-1", for: groq)?.value
        #expect(keys.accounts.contains(groq.uuidString))

        controller.removeProvider(groq)
        #expect(controller.defaultProviderID == openAI)
        #expect(!keys.accounts.contains(groq.uuidString))
        #expect(!controller.hasKey(groq))
    }

    @Test func persistsAcrossInstances() {
        let first = makeController()
        let id = first.addProvider(.custom)
        var provider = first.provider(id)!
        provider.name = "Work"
        provider.baseURL = "https://llm.internal.example.com/v1"
        provider.defaultModel = "  big-model "
        first.update(provider)
        let openAI = first.addProvider(.openAI)
        first.setDefault(openAI)

        let second = makeController()
        #expect(second.providers.map(\.name) == ["Work", "OpenAI"])
        #expect(second.provider(id)?.defaultModel == "big-model")
        #expect(second.defaultProviderID == openAI)
    }

    @Test func keepsProvidersItCantRead() throws {
        let future = #"{"id":"\#(UUID().uuidString)","kind":"mistral","name":"Future"}"#
        defaults.set(Data("[\(future)]".utf8), forKey: IntelligencePreferences.providersKey)
        let controller = makeController()
        #expect(controller.providers.isEmpty)
        controller.addProvider(.openAI)

        let stored = try #require(defaults.data(forKey: IntelligencePreferences.providersKey))
        let elements = try #require(JSONSerialization.jsonObject(with: stored) as? [[String: Any]])
        #expect(elements.map { $0["kind"] as? String } == ["openAI", "mistral"])
    }

    @Test func fixedProvidersKeepTheirNameAndURL() {
        let controller = makeController()
        let id = controller.addProvider(.openAI)
        var provider = controller.provider(id)!
        provider.name = "Changed"
        provider.baseURL = "https://evil.example.com"
        provider.defaultModel = "gpt-5"
        controller.update(provider)
        #expect(controller.provider(id)?.name == "OpenAI")
        #expect(controller.provider(id)?.baseURL == "https://api.openai.com/v1")
        #expect(controller.provider(id)?.defaultModel == "gpt-5")
    }

    // MARK: - Keys and checks

    @Test func savingAKeyChecksIt() async throws {
        let controller = makeController()
        let id = controller.addProvider(.openAI)
        #expect(controller.status(of: id) == .unchecked)

        await controller.setKey(" sk-test ", for: id)?.value
        #expect(controller.status(of: id) == .connected(modelCount: 3))
        #expect(controller.models[id]?.map(\.id) == ["gpt-4.1", "gpt-5", "gpt-5-mini"])
        #expect(try keys.load(account: id.uuidString) == Data("sk-test".utf8))
        #expect(server.requests.last?.value(forHTTPHeaderField: "Authorization") == "Bearer sk-test")
        #expect(controller.configuration()?.apiKey == "sk-test")
    }

    @Test func aRejectedKeyFails() async {
        server.respond { _ in (401, #"{"error":{"message":"Incorrect API key"}}"#) }
        let controller = makeController()
        let id = controller.addProvider(.openAI)
        await controller.setKey("sk-bad", for: id)?.value
        #expect(controller.status(of: id) == .failed("The API key was rejected."))
        #expect(controller.models[id] == nil)
    }

    @Test func providersThatNeedAKeyArentCheckedWithout() {
        let controller = makeController()
        let id = controller.addProvider(.openAI)
        #expect(controller.checkConnection(id) == nil)
        #expect(controller.status(of: id) == .unchecked)
        #expect(server.requests.isEmpty)
    }

    @Test func localProvidersAreCheckedWithoutAKey() async {
        let controller = makeController()
        let id = controller.addProvider(.ollama)
        await controller.checkConnection(id)?.value
        #expect(controller.status(of: id) == .connected(modelCount: 3))
        #expect(server.requests.last?.url?.absoluteString == "http://localhost:11434/v1/models")
        #expect(server.requests.last?.value(forHTTPHeaderField: "Authorization") == nil)
    }

    @Test func removingAKeyForgetsTheCheck() async {
        let controller = makeController()
        let id = controller.addProvider(.openAI)
        await controller.setKey("sk-test", for: id)?.value
        controller.removeKey(for: id)
        #expect(!controller.hasKey(id))
        #expect(controller.status(of: id) == .unchecked)
        #expect(controller.models[id] == nil)
        #expect(!keys.accounts.contains(id.uuidString))
    }

    @Test func loadsWhichProvidersHaveKeysWithoutReadingThem() async {
        let first = makeController()
        let id = first.addProvider(.openAI)
        await first.setKey("sk-test", for: id)?.value

        let second = makeController()
        #expect(!second.hasKey(id))
        second.loadStoredKeys()
        #expect(second.hasKey(id))
    }

    @Test func aLateReplyFromAnEarlierCheckIsIgnored() async {
        let gate = AsyncGate()
        server.respond { request in
            if request.value(forHTTPHeaderField: "Authorization") == "Bearer slow" {
                await gate.wait()
                return (401, "")
            }
            return (200, StubIntelligenceServer.modelsJSON)
        }
        let controller = makeController()
        let id = controller.addProvider(.openAI)
        let slow = controller.setKey("slow", for: id)
        await controller.setKey("fast", for: id)?.value
        #expect(controller.status(of: id) == .connected(modelCount: 3))

        await gate.open()
        await slow?.value
        #expect(controller.status(of: id) == .connected(modelCount: 3))
    }

    @Test func changingTheBaseURLForgetsTheCheck() async {
        let controller = makeController()
        let id = controller.addProvider(.ollama)
        await controller.checkConnection(id)?.value
        var provider = controller.provider(id)!
        provider.baseURL = "http://localhost:9999/v1"
        controller.update(provider)
        #expect(controller.status(of: id) == .unchecked)
        #expect(controller.models[id] == nil)
    }

    @Test func keysNeverReachUserDefaults() async throws {
        let controller = makeController()
        let id = controller.addProvider(.openAI)
        await controller.setKey("sk-secret-value", for: id)?.value
        let stored = try #require(defaults.data(forKey: IntelligencePreferences.providersKey))
        #expect(!String(decoding: stored, as: UTF8.self).contains("sk-secret-value"))
    }

    // MARK: - Model lists

    @Test func aSuccessfulCheckIsCachedAndSeedsTheNextLaunch() async {
        let first = makeController()
        let id = first.addProvider(.ollama)
        await first.checkConnection(id)?.value
        #expect(cache.stored[id]?.models.map(\.id) == ["gpt-4.1", "gpt-5", "gpt-5-mini"])
        #expect(cache.stored[id]?.fetchedAt == clock.now)

        let second = makeController()
        #expect(second.models[id]?.map(\.id) == ["gpt-4.1", "gpt-5", "gpt-5-mini"])
        #expect(second.status(of: id) == .unchecked)
    }

    @Test func clearingTheModelCacheForgetsEveryListAndRefreshesThem() async {
        let controller = makeController()
        let id = controller.addProvider(.ollama)
        await controller.checkConnection(id)?.value
        #expect(controller.models[id] != nil)

        controller.clearModelCache()
        #expect(controller.models.isEmpty)
        #expect(controller.status(of: id) == .unchecked)
        #expect(cache.stored.isEmpty)

        controller.refreshModelsIfNeeded()
        #expect(controller.status(of: id) == .checking)
    }

    @Test func resettingAgentConsentForgetsEveryProvider() {
        let controller = makeController()
        let openAI = controller.addProvider(.openAI)
        let groq = controller.addProvider(.groq)
        controller.grantAgentConsent(openAI)
        controller.grantAgentConsent(groq)
        #expect(!controller.needsAgentConsent(openAI))

        controller.resetAgentConsents()
        #expect(controller.needsAgentConsent(openAI))
        #expect(controller.needsAgentConsent(groq))
        #expect(makeController().agentConsents.isEmpty)
    }

    @Test func cachedListsOfRemovedProvidersAreIgnored() {
        cache.save([UUID(): CachedModels(fetchedAt: clock.now, models: [ProviderModel(id: "m")])])
        #expect(makeController().models.isEmpty)
    }

    @Test func anUnreachableServerKeepsTheLastList() async {
        let controller = makeController()
        let id = controller.addProvider(.ollama)
        await controller.checkConnection(id)?.value
        server.respond { _ in throw IntelligenceError.unreachable("Offline.") }
        await controller.checkConnection(id)?.value
        #expect(controller.status(of: id) == .failed(IntelligenceError.unreachable("Offline.").localizedDescription))
        #expect(controller.models[id]?.count == 3)
        #expect(cache.stored[id]?.models.count == 3)

        server.respond { _ in (500, "") }
        await controller.checkConnection(id)?.value
        #expect(controller.models[id]?.count == 3)
    }

    @Test func aRefusedKeyForgetsTheList() async {
        let controller = makeController()
        let id = controller.addProvider(.openAI)
        await controller.setKey("sk-test", for: id)?.value
        server.respond { _ in (401, "") }
        await controller.checkConnection(id)?.value
        #expect(controller.models[id] == nil)
        #expect(cache.stored[id] == nil)
    }

    @Test func removingAProviderForgetsItsListAndModels() async {
        let controller = makeController()
        let id = controller.addProvider(.ollama)
        let other = controller.addProvider(.lmStudio)
        await controller.checkConnection(id)?.value
        await controller.checkConnection(other)?.value
        controller.chooseAgentModel(option("gpt-5", from: id, in: controller))
        controller.chooseAgentModel(option("gpt-4.1", from: other, in: controller))
        controller.chooseAgentModel(option("gpt-5-mini", from: id, in: controller))

        controller.removeProvider(id)
        #expect(controller.models[id] == nil)
        #expect(cache.stored[id] == nil)
        #expect(cache.stored[other] != nil)
        #expect(controller.agentModelSelection == nil)
        #expect(controller.agentRecentModels == [AgentModelSelection(providerID: other, modelID: "gpt-4.1")])
    }

    @Test func refreshChecksOnlyWhatsMissingFailedOrStale() async {
        let controller = makeController()
        let local = controller.addProvider(.ollama)
        let keyless = controller.addProvider(.openAI)
        await controller.checkConnection(local)?.value

        controller.refreshModelsIfNeeded()
        #expect(controller.status(of: local) == .connected(modelCount: 3))
        #expect(controller.status(of: keyless) == .unchecked)

        clock.advance(by: IntelligenceController.modelRefreshInterval)
        controller.refreshModelsIfNeeded()
        #expect(controller.status(of: local) == .checking)
    }

    @Test func refreshChecksAProviderSeededFromTheCache() {
        let id = UUID()
        let provider = IntelligenceProvider(id: id, kind: .compatible, name: "Local", baseURL: "http://localhost:11434/v1", requiresKey: false)
        defaults.set(try? IntelligenceProviderStorage.encode(.init(providers: [provider])), forKey: IntelligencePreferences.providersKey)
        cache.save([id: CachedModels(fetchedAt: clock.now, models: [ProviderModel(id: "m")])])
        let controller = makeController()
        controller.refreshModelsIfNeeded()
        #expect(controller.status(of: id) == .checking)
        #expect(controller.models[id]?.map(\.id) == ["m"])
    }

    // MARK: - The Agent's model

    private func option(_ model: String, from providerID: UUID, in controller: IntelligenceController) -> AgentModelOption {
        AgentModelCatalog.option(for: ProviderModel(id: model), from: controller.provider(providerID)!)
    }

    @Test func theChosenModelPersistsAcrossInstances() {
        let first = makeController()
        let id = first.addProvider(.ollama)
        first.chooseAgentModel(option("qwen3:30b", from: id, in: first))
        #expect(first.resolvedAgentModel?.model.id == "qwen3:30b")

        let second = makeController()
        #expect(second.agentModelSelection == AgentModelSelection(providerID: id, modelID: "qwen3:30b"))
        #expect(second.resolvedAgentModel?.providerID == id)
        #expect(second.agentRecentModels == [AgentModelSelection(providerID: id, modelID: "qwen3:30b")])
    }

    @Test func withoutAChoiceTheDefaultProvidersModelIsUsed() {
        let controller = makeController()
        #expect(controller.resolvedAgentModel == nil)
        let id = controller.addProvider(.ollama)
        #expect(controller.resolvedAgentModel == nil)
        var provider = controller.provider(id)!
        provider.defaultModel = "gpt-oss:20b"
        controller.update(provider)
        #expect(controller.resolvedAgentModel?.model.id == "gpt-oss:20b")
        #expect(controller.resolvedAgentModel?.providerName == "Ollama")
    }

    @Test func aChosenModelKeepsItsListedMetadata() async {
        server.respond { _ in (200, #"{"data":[{"id":"m","name":"Vendor: Model","context_length":8192}]}"#) }
        let controller = makeController()
        let id = controller.addProvider(.ollama)
        await controller.checkConnection(id)?.value
        controller.chooseAgentModel(option("m", from: id, in: controller))
        #expect(controller.resolvedAgentModel?.name == "Model")
        #expect(controller.resolvedAgentModel?.model.contextLength == 8192)
    }

    @Test func recentsMoveToTheFrontAndAreCapped() {
        let controller = makeController()
        let id = controller.addProvider(.ollama)
        for index in 0..<7 {
            controller.chooseAgentModel(option("m\(index)", from: id, in: controller))
        }
        controller.chooseAgentModel(option("m3", from: id, in: controller))
        #expect(controller.agentRecentModels.map(\.modelID) == ["m3", "m6", "m5", "m4", "m2"])
    }

    // MARK: - OpenRouter

    @Test func openRouterSignInSavesTheIssuedKey() async throws {
        server.respond { request in
            if request.url?.path == "/api/v1/auth/keys" {
                return (200, #"{"key":"sk-or-v1-issued"}"#)
            }
            return (200, StubIntelligenceServer.modelsJSON)
        }
        let controller = makeController()
        let id = controller.addProvider(.openRouter)
        var openedURL: URL?
        await controller.signInWithOpenRouter(id) { url, scheme in
            openedURL = url
            #expect(scheme == "relay")
            let state = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "state" }?.value ?? ""
            return URL(string: "relay://intelligence/openrouter?code=the-code&state=\(state)")!
        }

        #expect(openedURL?.host == "openrouter.ai")
        #expect(try keys.load(account: id.uuidString) == Data("sk-or-v1-issued".utf8))
        #expect(controller.status(of: id) == .connected(modelCount: 3))
        #expect(controller.signingInProviderID == nil)
        let exchange = try #require(server.requests.first { $0.url?.path == "/api/v1/auth/keys" })
        let body = try #require(JSONSerialization.jsonObject(with: exchange.httpBody ?? Data()) as? [String: String])
        #expect(body["code"] == "the-code")
    }

    @Test func cancellingOpenRouterSignInChangesNothing() async {
        let controller = makeController()
        let id = controller.addProvider(.openRouter)
        await controller.signInWithOpenRouter(id) { _, _ in throw CancellationError() }
        #expect(controller.status(of: id) == .unchecked)
        #expect(!controller.hasKey(id))
        #expect(controller.signingInProviderID == nil)
        #expect(server.requests.isEmpty)
    }

    @Test func cancellingAStartedSignInStopsIt() async {
        let gate = AsyncGate()
        let controller = makeController()
        let id = controller.addProvider(.openRouter)
        let task = controller.startSignInWithOpenRouter(id) { _, _ in
            await gate.wait()
            try Task.checkCancellation()
            return URL(string: "relay://intelligence/openrouter?code=x")!
        }
        #expect(controller.startSignInWithOpenRouter(id) { _, _ in URL(string: "relay://x")! } == nil)
        while controller.signingInProviderID == nil { await Task.yield() }
        controller.cancelSignIn()
        await gate.open()
        await task?.value
        #expect(controller.signingInProviderID == nil)
        #expect(controller.status(of: id) == .unchecked)
        #expect(server.requests.isEmpty)
    }

    @Test func removingOpenRouterMidSignInCancelsIt() async {
        let gate = AsyncGate()
        let controller = makeController()
        let id = controller.addProvider(.openRouter)
        let task = controller.startSignInWithOpenRouter(id) { url, _ in
            await gate.wait()
            let state = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "state" }?.value ?? ""
            return URL(string: "relay://intelligence/openrouter?code=x&state=\(state)")!
        }
        while controller.signingInProviderID == nil { await Task.yield() }
        controller.removeProvider(id)
        await gate.open()
        await task?.value
        #expect(controller.providers.isEmpty)
        #expect(!controller.hasKey(id))
        #expect(server.requests.isEmpty)
    }

    @Test func aRefusedOpenRouterCodeFails() async {
        server.respond { _ in (403, #"{"error":"Invalid code or code_verifier"}"#) }
        let controller = makeController()
        let id = controller.addProvider(.openRouter)
        await controller.signInWithOpenRouter(id) { url, _ in
            let state = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "state" }?.value ?? ""
            return URL(string: "relay://intelligence/openrouter?code=x&state=\(state)")!
        }
        #expect(controller.status(of: id) == .failed("OpenRouter didn't accept the sign-in."))
        #expect(!controller.hasKey(id))
    }
}

/// Holds a stubbed reply until the test opens it.
private actor AsyncGate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        guard !isOpen else { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func open() {
        isOpen = true
        waiters.forEach { $0.resume() }
        waiters = []
    }
}
