import Foundation
import Observation

/// The app's agent chats. Windows name the chat they show (`WindowState.agentChatId`) and get the
/// shared session from here, so turns belong to the app rather than to any window.
@Observable
final class AgentController {
    typealias ClientFactory = (IntelligenceProvider, _ apiKey: String?, _ model: ProviderModel) -> AgentModelClient

    /// Newest first. Only chats that have been sent to; an empty one isn't History yet. Every saved
    /// chat is here from launch, as its summary; a chat's messages are read when it's opened.
    private(set) var history: [AgentChatSummary] = []
    /// Why chats aren't being saved, while that's so.
    private(set) var storageWarning: String?

    /// Sessions by chat id: chats opened or started since launch. Not observed: a view creating the
    /// empty chat it's about to show mustn't count as a change during the update.
    @ObservationIgnored private var sessions: [UUID: AgentSession] = [:]
    /// Saved chats being read from disk, by id.
    @ObservationIgnored private var loads: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private let appState: AppState
    @ObservationIgnored private let intelligence: IntelligenceController
    @ObservationIgnored private let store: AgentChatStoring
    @ObservationIgnored private let clientFactory: ClientFactory
    @ObservationIgnored private let limits: AgentLimits
    @ObservationIgnored private let isDocSearchEnabled: () -> Bool
    @ObservationIgnored private let docSearchClient: () -> DocSearching
    @ObservationIgnored private let isWebSearchEnabled: () -> Bool
    /// Whether each chat keeps its last model request for the Developer menu.
    @ObservationIgnored private let recordsModelRequests: () -> Bool
    /// Debounced saves waiting to run, by chat. Each removes itself once it has saved, so this
    /// holds only chats with changes not yet on disk.
    @ObservationIgnored private var saveTasks: [UUID: Task<Void, Never>] = [:]
    /// Which debounce is current for each chat, so a save finishing doesn't remove a newer one.
    @ObservationIgnored private var saveTokens: [UUID: UUID] = [:]
    @ObservationIgnored private let saveDebounce: Duration
    @ObservationIgnored private var hasLoaded = false

    static let maximumSavedChats = 200

    init(
        appState: AppState,
        intelligence: IntelligenceController,
        store: AgentChatStoring,
        limits: AgentLimits = AgentLimits(),
        clientFactory: @escaping ClientFactory = AgentController.makeClient,
        isDocSearchEnabled: @escaping () -> Bool = { UserDefaults.standard.bool(forKey: IntelligencePreferences.agentDocSearchKey) },
        docSearchClient: @escaping () -> DocSearching = { DocSearchClient() },
        isWebSearchEnabled: @escaping () -> Bool = { UserDefaults.standard.bool(forKey: IntelligencePreferences.agentWebSearchKey) },
        recordsModelRequests: @escaping () -> Bool = { UserDefaults.standard.bool(forKey: DeveloperPreferences.showsMenuKey) },
        saveDebounce: Duration = .seconds(1)
    ) {
        self.saveDebounce = saveDebounce
        self.appState = appState
        self.intelligence = intelligence
        self.store = store
        self.limits = limits
        self.clientFactory = clientFactory
        self.isDocSearchEnabled = isDocSearchEnabled
        self.docSearchClient = docSearchClient
        self.isWebSearchEnabled = isWebSearchEnabled
        self.recordsModelRequests = recordsModelRequests
    }

    /// A driver for one turn, through the provider's adapter.
    nonisolated static func makeClient(provider: IntelligenceProvider, apiKey: String?, model: ProviderModel) -> AgentModelClient {
        ModelTurnDriver(provider: provider, apiKey: apiKey, adapter: makeAdapter(provider: provider, model: model))
    }

    /// Anthropic's own Messages API for Anthropic, `chat/completions` for every other provider.
    nonisolated static func makeAdapter(provider: IntelligenceProvider, model: ProviderModel) -> any ProviderAdapter {
        switch provider.kind {
        case .anthropic: AnthropicMessagesAdapter(model: model)
        case .openAI: OpenAIChatAdapter(model: model.id)
        case .openRouter: OpenRouterAdapter(model: model.id)
        case .google: GeminiAdapter(model: model.id)
        case .xAI, .compatible: CompatibleAdapter(model: model.id)
        }
    }

    /// Reads the saved chats' summaries, once. No chat's messages are read until it's opened.
    func load() async {
        guard !hasLoaded else { return }
        hasLoaded = true
        let saved = await store.loadAgentChatSummaries()
        // A chat started during the load is already listed.
        let listed = Set(history.map(\.id))
        history = (history + saved.filter { !listed.contains($0.id) && sessions[$0.id] == nil })
            .sorted(by: AgentChatSummary.isListedBefore)
    }

    /// The chat with this id: open already, read from disk if it's saved, or created empty. A
    /// saved chat is `isLoading` until it's read; `open(_:)` waits for that.
    func session(id: UUID) -> AgentSession {
        if let session = sessions[id] { return session }
        guard let summary = history.first(where: { $0.id == id }) else {
            return install(AgentSession(conversation: AgentConversation(id: id, title: AgentConversation.untitled, messages: [])))
        }
        let session = install(AgentSession(
            conversation: AgentConversation(id: id, title: summary.title, messages: [], updatedAt: summary.updatedAt, workspaceId: summary.workspaceId),
            isLoading: true
        ))
        let store = store
        loads[id] = Task { [weak self, weak session] in
            let record = await store.loadAgentChat(id: id)
            guard let self, let session else { return }
            self.loads[id] = nil
            guard !Task.isCancelled else { return }
            session.finishLoading(record?.settled())
            // One that can't be read is left on disk, out of History, as a launch would leave it.
            if record == nil, self.sessions[id] === session {
                self.sessions[id] = nil
                self.removeFromHistory(id)
            }
        }
        return session
    }

    /// The chat with this id if it's open, without creating or reading one.
    func openSession(id: UUID) -> AgentSession? {
        sessions[id]
    }

    /// A saved chat, read from disk if need be, or nil if it can't be read.
    func open(_ id: UUID) async -> AgentSession? {
        let session = session(id: id)
        await loads[id]?.value
        return sessions[id] === session ? session : nil
    }

    @discardableResult
    private func install(_ session: AgentSession) -> AgentSession {
        session.loopFactory = { [unowned self] session, context in try self.makeLoop(for: session, context: context) }
        session.onChange = { [weak self, weak session] in
            guard let self, let session else { return }
            self.sessionDidChange(session)
        }
        sessions[session.conversation.id] = session
        return session
    }

    /// Whether a chat can take a new message. It can't once its workspace is gone, since it acts on
    /// that workspace and no other.
    func canSend(in session: AgentSession) -> Bool {
        guard !session.isLoading, let model = intelligence.resolvedAgentModel,
              let configuration = intelligence.configuration(for: model.providerID) else { return false }
        if configuration.provider.requiresKey, configuration.apiKey?.isEmpty ?? true { return false }
        guard let workspaceId = session.conversation.workspaceId else { return true }
        return appState.hasWorkspace(workspaceId)
    }

    func delete(_ id: UUID) {
        if let session = sessions.removeValue(forKey: id) {
            session.stop()
            session.onChange = nil
        }
        loads.removeValue(forKey: id)?.cancel()
        saveTasks.removeValue(forKey: id)?.cancel()
        saveTokens[id] = nil
        removeFromHistory(id)
        let store = store
        Task { await store.deleteAgentChat(id: id) }
    }

    // MARK: - Turns

    private func makeLoop(for session: AgentSession, context: AgentTurnContext) throws -> AgentLoop {
        guard let model = intelligence.resolvedAgentModel,
              let configuration = intelligence.configuration(for: model.providerID) else {
            throw AgentModelError.provider("Choose a model first.")
        }
        // Every way into a turn (send, Retry, Continue, a chat loaded from disk) comes through here,
        // so this is what guarantees nothing reaches a provider the user hasn't agreed to, whichever
        // model is chosen by then. The sidebar's own check only saves a round trip.
        if intelligence.needsAgentConsent(model.providerID) {
            throw AgentConsentRequired(providerId: model.providerID)
        }
        guard let workspaceId = session.conversation.workspaceId, appState.hasWorkspace(workspaceId) else {
            throw AgentModelError.provider("This chat's workspace no longer exists. Start a new chat.")
        }
        if configuration.provider.requiresKey, configuration.apiKey?.isEmpty ?? true {
            throw AgentModelError.missingKey
        }

        let host = MCPToolHost(
            appState: appState,
            context: MCPToolContext(scopedWorkspaceId: workspaceId, undo: context.undo, revealsCredentialsInCode: false)
        )
        let appState = appState
        let isDocSearchEnabled = isDocSearchEnabled
        let isWebSearchEnabled = isWebSearchEnabled
        let providerHasWebSearch = configuration.provider.supportsHostedWebSearch
        // Read on every model call, so switching it off applies mid-turn.
        let usesWebSearch = { providerHasWebSearch && isWebSearchEnabled() }
        let client = clientFactory(configuration.provider, configuration.apiKey, model.model)
        return AgentLoop(
            client: RecordingModelClient(
                inner: client,
                isEnabled: recordsModelRequests(),
                record: { [weak session] snapshot in
                    await MainActor.run { session?.lastModelRequest = snapshot }
                }
            ),
            executor: AgentToolExecutor(
                host: host,
                appState: appState,
                session: session,
                docSearch: AgentDocSearch(isEnabled: isDocSearchEnabled, client: docSearchClient())
            ),
            limits: limits,
            contextLength: model.model.contextLength,
            usesWebSearch: usesWebSearch,
            systemPrompt: {
                AgentSystemPrompt.make(hasDocSearch: isDocSearchEnabled(), hasWebSearch: usesWebSearch())
            },
            context: {
                let workspace = appState.workspace(withId: workspaceId)
                return AgentSystemPrompt.context(
                    workspaceName: workspace?.name ?? "",
                    environmentName: workspace.flatMap { appState.activeEnvironment(in: $0)?.name },
                    currentRequest: context.currentRequest().flatMap { appState.requests[$0] }
                )
            }
        )
    }

    // MARK: - Saving

    private func sessionDidChange(_ session: AgentSession) {
        guard session.hasMessages, !session.isLoading else { return }
        updateHistory(with: AgentChatSummary(session.conversation))
        let id = session.conversation.id
        let token = UUID()
        saveTokens[id] = token
        saveTasks[id]?.cancel()
        let debounce = saveDebounce
        saveTasks[id] = Task { [weak self, weak session] in
            try? await Task.sleep(for: debounce)
            guard !Task.isCancelled, let self, let session else { return }
            await self.save(session)
            // A change during the save started a newer debounce, which stays.
            if self.saveTokens[id] == token {
                self.saveTasks[id] = nil
                self.saveTokens[id] = nil
            }
        }
    }

    private func save(_ session: AgentSession) async {
        let record = AgentChatRecord(conversation: session.conversation, transcript: session.transcript)
        let saved = await store.saveAgentChat(record)
        storageWarning = saved ? nil : "Chats can't be saved without an encryption key."
        pruneSavedChats()
    }

    /// Writes every chat with changes waiting, as Relay quits.
    func flush() async {
        let pending = saveTasks.keys.compactMap { sessions[$0] }
        for task in saveTasks.values { task.cancel() }
        saveTasks = [:]
        saveTokens = [:]
        for session in pending { await save(session) }
    }

    /// Whether quitting has to wait for a turn or a save.
    var hasWorkToFinish: Bool {
        !saveTasks.isEmpty || sessions.values.contains(where: \.isRunning)
    }

    /// Stops every turn and saves, as Relay quits.
    func prepareForTermination() async {
        for session in sessions.values {
            await session.cancelForTermination()
        }
        await flush()
    }

    private func pruneSavedChats() {
        let excess = history.count - Self.maximumSavedChats
        guard excess > 0 else { return }
        let oldest = history.reversed()
            .filter { sessions[$0.id]?.isRunning != true }
            .prefix(excess)
            .map(\.id)
        for id in oldest { delete(id) }
    }

    // MARK: - History

    /// Puts a chat's summary in its place: where it was if its date hasn't changed, else moved up
    /// to where the newer date goes, usually the front. Nothing is re-sorted, and History isn't
    /// touched when the summary is the same.
    private func updateHistory(with summary: AgentChatSummary) {
        if let index = history.firstIndex(where: { $0.id == summary.id }) {
            if history[index].updatedAt == summary.updatedAt {
                if history[index] != summary { history[index] = summary }
                return
            }
            history.remove(at: index)
        }
        let position = history.firstIndex { AgentChatSummary.isListedBefore(summary, $0) } ?? history.endIndex
        history.insert(summary, at: position)
    }

    private func removeFromHistory(_ id: UUID) {
        if let index = history.firstIndex(where: { $0.id == id }) { history.remove(at: index) }
    }
}

/// Keeps nothing on disk, for tests and the test host.
actor InMemoryAgentChatStore: AgentChatStoring {
    private(set) var records: [UUID: AgentChatRecord] = [:]
    private let canSave: Bool

    init(records: [AgentChatRecord] = [], canSave: Bool = true) {
        self.records = Dictionary(records.map { ($0.conversation.id, $0) }, uniquingKeysWith: { _, last in last })
        self.canSave = canSave
    }

    /// How many saves were asked for, for tests.
    private(set) var saveCount = 0

    func saveAgentChat(_ record: AgentChatRecord) async -> Bool {
        saveCount += 1
        guard canSave else { return false }
        records[record.conversation.id] = record
        return true
    }

    /// How many chats were read whole, for tests.
    private(set) var chatLoadCount = 0

    func loadAgentChatSummaries() async -> [AgentChatSummary] {
        records.values.map { AgentChatSummary($0.conversation) }
    }

    func loadAgentChat(id: UUID) async -> AgentChatRecord? {
        chatLoadCount += 1
        return records[id]
    }

    func deleteAgentChat(id: UUID) async {
        records[id] = nil
    }
}
