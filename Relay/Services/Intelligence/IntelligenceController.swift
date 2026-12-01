import Foundation
import Observation

/// What a future AI feature needs to call a provider.
nonisolated struct IntelligenceConfiguration: Sendable, Equatable {
    var provider: IntelligenceProvider
    var apiKey: String?
    var model: String?
}

/// Owns Settings → Intelligence: the providers, which is the default, their API keys (in the
/// Keychain, one item per provider) and whether each one answers.
///
/// Like Settings → MCP and Network, these are app preferences, not `AppState` data: they're saved
/// as soon as they change and aren't undoable.
@Observable
final class IntelligenceController {
    enum Status: Equatable {
        case unchecked
        case checking
        case connected(modelCount: Int)
        case failed(String)
    }

    /// Runs the browser part of OpenRouter's sign-in: opens the URL and returns the redirect to
    /// the callback scheme. The Settings pane passes SwiftUI's `webAuthenticationSession`; it
    /// throws `CancellationError` when the user cancels.
    typealias WebAuthenticator = @MainActor (_ url: URL, _ callbackScheme: String) async throws -> URL

    private(set) var providers: [IntelligenceProvider]
    /// The default as stored; `defaultProviderID` falls back to the first provider.
    private(set) var storedDefaultProviderID: UUID?
    private(set) var statuses: [UUID: Status] = [:]
    /// Each provider's models from its last successful check, this run or (through `modelCache`)
    /// an earlier one. A check that fails because the server couldn't be reached keeps them; one
    /// the server refuses forgets them.
    private(set) var models: [UUID: [ProviderModel]] = [:]
    /// The model the Agent was set to use, kept even when its provider's list leaves it out.
    private(set) var agentModelSelection: AgentModelSelection?
    /// Models chosen for the Agent, most recent first, at most `AgentModelCatalog.recentLimit`.
    private(set) var agentRecentModels: [AgentModelSelection] = []
    /// Providers the user has agreed the Agent may send data to.
    private(set) var agentConsents: Set<UUID> = []
    /// Providers with a key. Read from the Keychain by `loadStoredKeys()`, so people who never open
    /// the pane never touch it.
    private(set) var providersWithKeys: Set<UUID> = []
    private(set) var signingInProviderID: UUID?
    /// Set when a key couldn't be saved to the Keychain and only lasts until Relay quits.
    private(set) var keyStorageWarning: String?

    @ObservationIgnored private let keyStore: SecretStoring
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let transport: IntelligenceClient.Transport
    @ObservationIgnored private let randomBytes: @Sendable (Int) -> Data
    @ObservationIgnored private let modelCache: IntelligenceModelCache
    @ObservationIgnored private let now: @Sendable () -> Date
    /// When each provider's `models` were fetched, for `refreshModelsIfNeeded`.
    @ObservationIgnored private var modelFetchDates: [UUID: Date] = [:]
    /// Stored providers that didn't decode, written back untouched.
    @ObservationIgnored private var unreadableProviders: [Data]
    @ObservationIgnored private var hasLoadedKeys = false
    /// Keys read or saved this run, so checks don't read the Keychain each time. Also holds a
    /// key the Keychain refused, for the rest of the run.
    @ObservationIgnored private var keyCache: [UUID: String] = [:]
    @ObservationIgnored private var checkTasks: [UUID: Task<Void, Never>] = [:]
    /// Bumped per check so a late reply from an earlier one is ignored.
    @ObservationIgnored private var checkGenerations: [UUID: Int] = [:]
    /// Held here rather than by the view, so leaving a provider's page mid sign-in can still cancel it.
    @ObservationIgnored private var signInTask: Task<Void, Never>?

    init(
        keyStore: SecretStoring = KeychainSecretStore(
            service: IntelligencePreferences.keychainService,
            label: IntelligencePreferences.keychainLabel
        ),
        defaults: UserDefaults = .standard,
        transport: @escaping IntelligenceClient.Transport = IntelligenceClient.urlSessionTransport,
        randomBytes: @escaping @Sendable (Int) -> Data = AuthSigningEnvironment.system.randomBytes,
        modelCache: IntelligenceModelCache = FileIntelligenceModelCache(),
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.keyStore = keyStore
        self.defaults = defaults
        self.transport = transport
        self.randomBytes = randomBytes
        self.modelCache = modelCache
        self.now = now
        let contents = IntelligenceProviderStorage.decode(defaults.data(forKey: IntelligencePreferences.providersKey))
        self.providers = contents.providers
        self.unreadableProviders = contents.unreadable
        self.storedDefaultProviderID = defaults.string(forKey: IntelligencePreferences.defaultProviderKey).flatMap(UUID.init)

        let ids = Set(contents.providers.map(\.id))
        let cached = modelCache.load().filter { ids.contains($0.key) }
        self.models = cached.mapValues(\.models)
        self.modelFetchDates = cached.mapValues(\.fetchedAt)

        let decoder = JSONDecoder()
        if let data = defaults.data(forKey: IntelligencePreferences.agentModelKey),
           let selection = try? decoder.decode(AgentModelSelection.self, from: data),
           ids.contains(selection.providerID) {
            self.agentModelSelection = selection
        }
        if let data = defaults.data(forKey: IntelligencePreferences.agentRecentModelsKey),
           let recents = try? decoder.decode([AgentModelSelection].self, from: data) {
            self.agentRecentModels = Array(recents.filter { ids.contains($0.providerID) }.prefix(AgentModelCatalog.recentLimit))
        }
        if let data = defaults.data(forKey: IntelligencePreferences.agentConsentKey),
           let consents = try? decoder.decode([UUID].self, from: data) {
            self.agentConsents = Set(consents).intersection(ids)
        }
    }

    // MARK: - Reading

    var defaultProviderID: UUID? {
        if let storedDefaultProviderID, providers.contains(where: { $0.id == storedDefaultProviderID }) {
            return storedDefaultProviderID
        }
        return providers.first?.id
    }

    func provider(_ id: UUID) -> IntelligenceProvider? {
        providers.first { $0.id == id }
    }

    func status(of id: UUID) -> Status {
        statuses[id] ?? .unchecked
    }

    func hasKey(_ id: UUID) -> Bool {
        providersWithKeys.contains(id)
    }

    /// Whether a provider of this preset can be added: OpenAI and OpenRouter only once.
    func canAdd(_ preset: IntelligenceProvider.Preset) -> Bool {
        !preset.isSingleton || !providers.contains { $0.kind == preset.kind }
    }

    /// Whether the user must agree before the Agent sends data to this provider. One on this Mac
    /// receives nothing that leaves it.
    func needsAgentConsent(_ id: UUID) -> Bool {
        guard let provider = provider(id) else { return true }
        return !provider.isLocal && !agentConsents.contains(id)
    }

    func grantAgentConsent(_ id: UUID) {
        agentConsents.insert(id)
        saveAgentConsents()
    }

    func revokeAgentConsent(_ id: UUID) {
        guard agentConsents.remove(id) != nil else { return }
        saveAgentConsents()
    }

    /// Forgets every provider's agreement, so the Agent asks again: the Developer menu's Reset
    /// Agent Consent.
    func resetAgentConsents() {
        guard !agentConsents.isEmpty else { return }
        agentConsents.removeAll()
        saveAgentConsents()
    }

    private func saveAgentConsents() {
        if let data = try? JSONEncoder().encode(agentConsents.sorted { $0.uuidString < $1.uuidString }) {
            defaults.set(data, forKey: IntelligencePreferences.agentConsentKey)
        }
    }

    /// What a feature needs to call `id`, or the default provider. Nil when there's no such
    /// provider. Reads the key from the Keychain.
    func configuration(for id: UUID? = nil) -> IntelligenceConfiguration? {
        guard let id = id ?? defaultProviderID, let provider = provider(id) else { return nil }
        return IntelligenceConfiguration(provider: provider, apiKey: apiKey(for: id), model: provider.defaultModel)
    }

    // MARK: - Providers

    @discardableResult
    func addProvider(_ preset: IntelligenceProvider.Preset) -> UUID {
        if !canAdd(preset), let existing = providers.first(where: { $0.kind == preset.kind }) {
            return existing.id
        }
        let provider = preset.makeProvider()
        providers.append(provider)
        save()
        if !provider.requiresKey, !provider.baseURL.isEmpty {
            checkConnection(provider.id)
        }
        return provider.id
    }

    func removeProvider(_ id: UUID) {
        guard providers.contains(where: { $0.id == id }) else { return }
        if signingInProviderID == id {
            cancelSignIn()
        }
        checkTasks[id]?.cancel()
        checkTasks[id] = nil
        try? keyStore.delete(account: id.uuidString)
        keyCache[id] = nil
        providersWithKeys.remove(id)
        statuses[id] = nil
        providers.removeAll { $0.id == id }
        forgetModels(id)
        if storedDefaultProviderID == id {
            storedDefaultProviderID = nil
        }
        if agentModelSelection?.providerID == id {
            agentModelSelection = nil
        }
        agentRecentModels.removeAll { $0.providerID == id }
        revokeAgentConsent(id)
        save()
        saveAgentModels()
    }

    /// Saves a changed name, base URL or default model. Changing where it connects forgets the
    /// last check.
    func update(_ provider: IntelligenceProvider) {
        guard let index = providers.firstIndex(where: { $0.id == provider.id }) else { return }
        var provider = provider
        if !providers[index].isEditable {
            provider.name = providers[index].name
            provider.baseURL = providers[index].baseURL
        }
        if let model = provider.defaultModel?.trimmingCharacters(in: .whitespacesAndNewlines) {
            provider.defaultModel = model.isEmpty ? nil : model
        }
        guard provider != providers[index] else { return }
        let connectionChanged = provider.baseURL != providers[index].baseURL
        providers[index] = provider
        save()
        if connectionChanged {
            // The user agreed to send data to the old address, not this one.
            revokeAgentConsent(provider.id)
            checkTasks[provider.id]?.cancel()
            checkGenerations[provider.id, default: 0] += 1
            statuses[provider.id] = .unchecked
            forgetModels(provider.id)
        }
    }

    func setDefault(_ id: UUID) {
        guard providers.contains(where: { $0.id == id }) else { return }
        storedDefaultProviderID = id
        save()
    }

    private func save() {
        let contents = IntelligenceProviderStorage.Contents(providers: providers, unreadable: unreadableProviders)
        if let data = try? IntelligenceProviderStorage.encode(contents) {
            defaults.set(data, forKey: IntelligencePreferences.providersKey)
        }
        if let storedDefaultProviderID {
            defaults.set(storedDefaultProviderID.uuidString, forKey: IntelligencePreferences.defaultProviderKey)
        } else {
            defaults.removeObject(forKey: IntelligencePreferences.defaultProviderKey)
        }
    }

    // MARK: - Keys

    /// Notes which providers have a key. Only the items' names are read, not the keys.
    func loadStoredKeys() {
        guard !hasLoadedKeys else { return }
        hasLoadedKeys = true
        let accounts = (try? keyStore.allAccounts()) ?? []
        let stored = Set(accounts.compactMap(UUID.init(uuidString:)))
        providersWithKeys.formUnion(stored.filter { id in providers.contains { $0.id == id } })
    }

    /// Saves `key` for the provider and checks it. An empty key removes it.
    @discardableResult
    func setKey(_ key: String, for id: UUID) -> Task<Void, Never>? {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard provider(id) != nil else { return nil }
        guard !key.isEmpty else { return removeKey(for: id) }
        keyCache[id] = key
        providersWithKeys.insert(id)
        do {
            try keyStore.save(Data(key.utf8), account: id.uuidString)
            keyStorageWarning = nil
        } catch {
            keyStorageWarning = "The key couldn't be saved to the keychain, so Relay forgets it when it quits."
        }
        return checkConnection(id)
    }

    @discardableResult
    func removeKey(for id: UUID) -> Task<Void, Never>? {
        try? keyStore.delete(account: id.uuidString)
        keyCache[id] = nil
        providersWithKeys.remove(id)
        guard let provider = provider(id) else { return nil }
        if provider.requiresKey {
            checkTasks[id]?.cancel()
            checkGenerations[id, default: 0] += 1
            statuses[id] = .unchecked
            forgetModels(id)
            return nil
        }
        return checkConnection(id)
    }

    private func apiKey(for id: UUID) -> String? {
        if let cached = keyCache[id] { return cached }
        guard let data = try? keyStore.load(account: id.uuidString),
              let key = String(data: data, encoding: .utf8), !key.isEmpty else { return nil }
        keyCache[id] = key
        providersWithKeys.insert(id)
        return key
    }

    // MARK: - Checking

    /// Lists the provider's models, which also shows whether its URL and key work. A check
    /// already running for the provider is replaced.
    @discardableResult
    func checkConnection(_ id: UUID) -> Task<Void, Never>? {
        guard let provider = provider(id) else { return nil }
        checkTasks[id]?.cancel()
        checkGenerations[id, default: 0] += 1
        let generation = checkGenerations[id] ?? 0
        let key = apiKey(for: id)
        if provider.requiresKey, key == nil {
            statuses[id] = .unchecked
            forgetModels(id)
            return nil
        }

        statuses[id] = .checking
        let transport = transport
        let task = Task { [weak self] in
            let result: Result<[ProviderModel], Error>
            do {
                result = .success(try await IntelligenceClient.listModels(for: provider, apiKey: key, transport: transport))
            } catch {
                result = .failure(error)
            }
            self?.finishCheck(id, generation: generation, result: result)
        }
        checkTasks[id] = task
        return task
    }

    /// Checks every provider that can be checked and hasn't been, when the pane appears.
    func checkUncheckedProviders() {
        loadStoredKeys()
        for provider in providers where status(of: provider.id) == .unchecked {
            if !provider.requiresKey || hasKey(provider.id) {
                checkConnection(provider.id)
            }
        }
    }

    /// Checks the providers whose models the Agent's picker would otherwise show stale or not at
    /// all: ones not checked yet, ones whose last check failed, and ones whose list is older than
    /// `modelRefreshInterval`. A provider that needs a key it doesn't have, or is being checked,
    /// is left alone.
    func refreshModelsIfNeeded() {
        loadStoredKeys()
        let now = now()
        for provider in providers {
            guard !provider.requiresKey || hasKey(provider.id) else { continue }
            let isStale = modelFetchDates[provider.id].map { now.timeIntervalSince($0) >= Self.modelRefreshInterval } ?? true
            switch status(of: provider.id) {
            case .checking:
                continue
            case .unchecked, .failed:
                checkConnection(provider.id)
            case .connected:
                if isStale { checkConnection(provider.id) }
            }
        }
    }

    /// How old a provider's model list can be before `refreshModelsIfNeeded` fetches it again.
    static let modelRefreshInterval: TimeInterval = 60 * 60

    private func finishCheck(_ id: UUID, generation: Int, result: Result<[ProviderModel], Error>) {
        guard checkGenerations[id] == generation, provider(id) != nil else { return }
        checkTasks[id] = nil
        switch result {
        case .success(let list):
            models[id] = list
            modelFetchDates[id] = now()
            saveModelCache()
            statuses[id] = .connected(modelCount: list.count)
        case .failure(let error) where error is CancellationError:
            statuses[id] = .unchecked
        case .failure(let error):
            // A key or URL the server refuses means the list no longer applies; a server that
            // couldn't be reached or answered oddly may be back later, so its last list stays.
            if let error = error as? IntelligenceError, error == .unauthorized || error == .notFound || error == .invalidURL {
                forgetModels(id)
            }
            statuses[id] = .failed(error.localizedDescription)
        }
    }

    /// Forgets every provider's models, in memory and in `modelCache`, and cancels checks under way,
    /// so the next `refreshModelsIfNeeded` fetches them all again: the Developer menu's Clear Model
    /// Cache.
    func clearModelCache() {
        for (id, task) in checkTasks {
            task.cancel()
            checkGenerations[id, default: 0] += 1
        }
        checkTasks.removeAll()
        models.removeAll()
        modelFetchDates.removeAll()
        for provider in providers {
            statuses[provider.id] = .unchecked
        }
        modelCache.save([:])
    }

    private func forgetModels(_ id: UUID) {
        let hadModels = models[id] != nil || modelFetchDates[id] != nil
        models[id] = nil
        modelFetchDates[id] = nil
        if hadModels { saveModelCache() }
    }

    private func saveModelCache() {
        var lists: [UUID: CachedModels] = [:]
        for (id, list) in models {
            guard let fetchedAt = modelFetchDates[id] else { continue }
            lists[id] = CachedModels(fetchedAt: fetchedAt, models: list)
        }
        modelCache.save(lists)
    }

    // MARK: - The Agent's model

    /// The model the Agent uses: the one chosen for it while its provider is still here, else
    /// the default provider's default model, else none. A model its provider's list leaves out
    /// is still used, by its id.
    var resolvedAgentModel: AgentModelOption? {
        if let selection = agentModelSelection, let provider = provider(selection.providerID) {
            return agentModelOption(selection.modelID, from: provider)
        }
        if let id = defaultProviderID, let provider = provider(id), let model = provider.defaultModel {
            return agentModelOption(model, from: provider)
        }
        return nil
    }

    private func agentModelOption(_ modelID: String, from provider: IntelligenceProvider) -> AgentModelOption {
        let model = models[provider.id]?.first { $0.id == modelID } ?? ProviderModel(id: modelID)
        return AgentModelCatalog.option(for: model, from: provider)
    }

    /// Makes `option` the Agent's model and the most recent of `agentRecentModels`.
    func chooseAgentModel(_ option: AgentModelOption) {
        guard provider(option.providerID) != nil else { return }
        let selection = option.selection
        agentModelSelection = selection
        agentRecentModels.removeAll { $0 == selection }
        agentRecentModels.insert(selection, at: 0)
        agentRecentModels = Array(agentRecentModels.prefix(AgentModelCatalog.recentLimit))
        saveAgentModels()
    }

    private func saveAgentModels() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        if let agentModelSelection, let data = try? encoder.encode(agentModelSelection) {
            defaults.set(data, forKey: IntelligencePreferences.agentModelKey)
        } else {
            defaults.removeObject(forKey: IntelligencePreferences.agentModelKey)
        }
        if !agentRecentModels.isEmpty, let data = try? encoder.encode(agentRecentModels) {
            defaults.set(data, forKey: IntelligencePreferences.agentRecentModelsKey)
        } else {
            defaults.removeObject(forKey: IntelligencePreferences.agentRecentModelsKey)
        }
    }

    // MARK: - OpenRouter sign-in

    /// Starts `signInWithOpenRouter` unless a sign-in is already running; `cancelSignIn()` stops it.
    @discardableResult
    func startSignInWithOpenRouter(_ id: UUID, authenticate: @escaping WebAuthenticator) -> Task<Void, Never>? {
        guard signInTask == nil, provider(id)?.kind == .openRouter else { return nil }
        let task = Task { [weak self] in
            await self?.signInWithOpenRouter(id, authenticate: authenticate)
            self?.signInTask = nil
        }
        signInTask = task
        return task
    }

    func cancelSignIn() {
        signInTask?.cancel()
    }

    /// Signs in to OpenRouter in the browser and saves the key it issues. Cancelling (the task or
    /// the browser sheet) leaves everything as it was.
    func signInWithOpenRouter(_ id: UUID, authenticate: WebAuthenticator) async {
        guard provider(id)?.kind == .openRouter, signingInProviderID == nil else { return }
        signingInProviderID = id
        defer { signingInProviderID = nil }

        let attempt = OpenRouterSignIn.begin(randomBytes: randomBytes)
        do {
            try Task.checkCancellation()
            let callback = try await authenticate(attempt.url, OpenRouterSignIn.callbackScheme)
            try Task.checkCancellation()
            let code = try OpenRouterSignIn.code(from: callback, expectedState: attempt.state)
            let key = try await OpenRouterSignIn.exchange(code: code, verifier: attempt.verifier, transport: transport)
            try Task.checkCancellation()
            await setKey(key, for: id)?.value
        } catch is CancellationError {
            return
        } catch where provider(id) != nil {
            statuses[id] = .failed(error.localizedDescription)
        } catch {
            return
        }
    }
}
