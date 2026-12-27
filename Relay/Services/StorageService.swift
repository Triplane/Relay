import Foundation

actor StorageService {
    /// The unit-test host keeps its files in a temporary folder and its key in memory, so a test
    /// that saves can't touch the user's data or prompt for Keychain access (see `RunEnvironment`).
    static let shared = RunEnvironment.isolatesUserData
        ? StorageService(
            baseURL: FileManager.default.temporaryDirectory
                .appendingPathComponent("RelayTests-\(UUID().uuidString)", isDirectory: true),
            dataKeyStore: InMemorySecretStore()
        )
        : StorageService()

    private let fileManager = FileManager.default
    private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return e
    }()
    private let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    nonisolated let baseURL: URL
    private let fieldCipher: FieldCipher
    /// Workspace folders, Relay-stored and the user's. Shares this store's key.
    nonisolated let workspaceFolders: WorkspaceFolderStore

    /// Whether `secrets/globals.json` could be read, so a save knows it may replace it.
    private var globalSecretsReadable = true
    /// What `secrets/globals.json` holds, so a save with nothing new doesn't rewrite it.
    private var lastGlobalSecrets: [String: String]?

    /// Draft files the load couldn't decode. Saves leave them on disk.
    private(set) var unreadableFiles = UnreadableFiles()

    private var draftsURL: URL { baseURL.appendingPathComponent("drafts", isDirectory: true) }
    private var historyURL: URL { baseURL.appendingPathComponent("history", isDirectory: true) }
    private var cookiesURL: URL { baseURL.appendingPathComponent("cookies", isDirectory: true) }
    private var agentChatsURL: URL { baseURL.appendingPathComponent("agent-chats", isDirectory: true) }
    private var appStateURL: URL { baseURL.appendingPathComponent("app-state.json") }
    private var globalsURL: URL { baseURL.appendingPathComponent("globals.json") }
    private var oauth2TokensURL: URL { baseURL.appendingPathComponent("oauth-tokens.json") }
    private var scriptApprovalsURL: URL { baseURL.appendingPathComponent("script-approvals.json") }
    /// User-authored code generators, one `.js` file each. Stored as source rather than wrapped in
    /// JSON so a generator stays a single readable file the user can open, share or drop in.
    var generatorsURL: URL { baseURL.appendingPathComponent("generators", isDirectory: true) }

    /// `baseURL` defaults to `~/Library/Application Support/Relay`; tests pass a temporary
    /// directory and an in-memory key store.
    ///
    /// `dataKeyStore` holds the one key everything is sealed with — the only Keychain item Relay
    /// needs for data, so at most one access prompt.
    init(
        baseURL: URL? = nil,
        // The service name predates variable encryption; it stays so existing keys are found.
        dataKeyStore: SecretStoring = KeychainSecretStore(service: "co.triplane.relay.data-key", label: "Relay Data Key")
    ) {
        let baseURL = baseURL ?? FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("Relay", isDirectory: true)
        self.baseURL = baseURL
        let fieldCipher = FieldCipher(keyStore: dataKeyStore)
        self.fieldCipher = fieldCipher
        self.workspaceFolders = WorkspaceFolderStore(
            relayStorageURL: baseURL.appendingPathComponent("workspaces", isDirectory: true),
            secretsURL: baseURL.appendingPathComponent("secrets", isDirectory: true),
            cipher: fieldCipher
        )
    }

    /// Ids of draft and cookie jar files that couldn't be decoded.
    nonisolated struct UnreadableFiles: Equatable, Sendable {
        var draftIds: Set<UUID> = []
        /// Jar files are named by their workspace's id.
        var cookieJarIds: Set<UUID> = []

        var isEmpty: Bool { draftIds.isEmpty && cookieJarIds.isEmpty }
    }

    /// Decodes every `.json` file in `directory`. A file that can't be read or decoded — damaged,
    /// or written by a newer Relay — is skipped and its id added to `unreadable`, so one bad file
    /// can't fail the whole load (and the save after it can tell not to delete it).
    private func decodeAll<T: Decodable>(_ type: T.Type, in directory: URL, unreadable: inout Set<UUID>) throws -> [T] {
        try ensureDirectories()
        let files = try fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }
        return files.compactMap { url in
            do {
                return try decoder.decode(T.self, from: Data(contentsOf: url))
            } catch {
                NSLog("[Relay] Skipping unreadable file \(url.lastPathComponent): \(error)")
                if let id = UUID(uuidString: url.deletingPathExtension().lastPathComponent) {
                    unreadable.insert(id)
                }
                return nil
            }
        }
    }

    /// The ids of the `.json` files in `directory`, without decoding them.
    private func fileIds(in directory: URL) throws -> Set<UUID> {
        try ensureDirectories()
        let files = try fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        return Set(files.filter { $0.pathExtension == "json" }.compactMap {
            UUID(uuidString: $0.deletingPathExtension().lastPathComponent)
        })
    }

    // MARK: - Directory Setup

    func ensureDirectories() throws {
        for dir in [workspaceFolders.relayStorageURL, draftsURL, historyURL, cookiesURL, generatorsURL] {
            if !fileManager.fileExists(atPath: dir.path) {
                try fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
            }
        }
    }

    // MARK: - Drafts

    /// Drafts never leave this Mac, but their auth credentials are always sealed in place, like
    /// history.
    func saveDraft(_ request: HTTPRequestModel) throws {
        try ensureDirectories()
        let url = draftsURL.appendingPathComponent("\(request.id.uuidString).json")
        var stored = request
        stored.auth = request.auth.mapSecrets { value in
            if let sealed = fieldCipher.seal(value) { return sealed }
            NSLog("[Relay] Couldn't encrypt a credential; writing it unencrypted")
            return value
        }
        try encoder.encode(stored).write(to: url, options: .atomic)
    }

    /// A draft's credentials opened. One sealed on another Mac keeps its sealed text and isn't sent
    /// (`AuthConfig.isLocked`).
    private func opened(_ request: HTTPRequestModel) -> HTTPRequestModel {
        var request = request
        request.auth = request.auth.mapSecrets { value in
            switch fieldCipher.open(value) {
            case .plaintext(let plain), .decrypted(let plain): plain
            case .unreadable(let sealed): sealed
            }
        }
        return request
    }

    func loadAllDrafts() throws -> [HTTPRequestModel] {
        unreadableFiles.draftIds = []
        return try decodeAll(HTTPRequestModel.self, in: draftsURL, unreadable: &unreadableFiles.draftIds)
            .map(opened)
            .sorted { $0.createdAt < $1.createdAt }
    }

    func draftIds() throws -> Set<UUID> {
        try fileIds(in: draftsURL)
    }

    func deleteDraft(id: UUID) throws {
        let url = draftsURL.appendingPathComponent("\(id.uuidString).json")
        if fileManager.fileExists(atPath: url.path) {
            try fileManager.removeItem(at: url)
        }
    }

    // MARK: - History

    /// Writes `entry` with its credentials encrypted, then, given a limit, prunes older entries.
    func appendHistory(_ entry: HistoryEntry, keepingNewest limit: Int? = nil) throws {
        try writeHistory(entry)
        if let limit {
            try pruneHistory(keepingNewest: limit)
        }
    }

    /// Loads the newest `limit` entries. Only those files are decoded, and one that can't be
    /// decoded is skipped rather than failing the load.
    func loadHistory(limit: Int) throws -> [HistoryEntry] {
        var entries: [HistoryEntry] = []
        for url in try historyFilesNewestFirst().prefix(limit) {
            guard let data = try? Data(contentsOf: url),
                  let stored = try? decoder.decode(HistoryEntry.self, from: data) else {
                NSLog("[Relay] Skipping unreadable history file \(url.lastPathComponent)")
                continue
            }
            entries.append(fieldCipher.opened(stored))
        }
        return entries.sorted { $0.timestamp > $1.timestamp }
    }

    /// Deletes every history file past the newest `limit`, without decoding any of them.
    func pruneHistory(keepingNewest limit: Int) throws {
        for url in try historyFilesNewestFirst().dropFirst(max(limit, 0)) {
            try? fileManager.removeItem(at: url)
        }
    }

    private func writeHistory(_ entry: HistoryEntry) throws {
        try ensureDirectories()
        let url = historyURL.appendingPathComponent("\(entry.id.uuidString).json")
        let data = try encoder.encode(fieldCipher.sealed(entry))
        try data.write(to: url, options: .atomic)
        // Files are ordered by modification date, so stamp each with its entry's time. An entry
        // restored by undo then sorts where it was rather than as the newest.
        try? fileManager.setAttributes([.modificationDate: entry.timestamp], ofItemAtPath: url.path)
    }

    private func historyFilesNewestFirst() throws -> [URL] {
        try ensureDirectories()
        let key = URLResourceKey.contentModificationDateKey
        let files = try fileManager.contentsOfDirectory(at: historyURL, includingPropertiesForKeys: [key])
            .filter { $0.pathExtension == "json" }
        let dated = files.map { url in
            (url, (try? url.resourceValues(forKeys: [key]).contentModificationDate) ?? .distantPast)
        }
        return dated.sorted { $0.1 > $1.1 }.map(\.0)
    }

    func deleteHistoryEntry(id: UUID) throws {
        try ensureDirectories()
        let url = historyURL.appendingPathComponent("\(id.uuidString).json")
        if fileManager.fileExists(atPath: url.path) {
            try fileManager.removeItem(at: url)
        }
    }

    func clearHistory() throws {
        try ensureDirectories()
        let files = try fileManager.contentsOfDirectory(at: historyURL, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }
        for file in files {
            try fileManager.removeItem(at: file)
        }
    }

    // MARK: - Cookies

    func saveCookieJar(_ jar: CookieJar) throws {
        try ensureDirectories()
        let url = cookiesURL.appendingPathComponent("\(jar.workspaceId.uuidString).json")
        let data = try encoder.encode(jar)
        try data.write(to: url, options: .atomic)
    }

    func loadCookieJar(id: UUID) throws -> CookieJar? {
        let url = cookiesURL.appendingPathComponent("\(id.uuidString).json")
        guard fileManager.fileExists(atPath: url.path) else { return nil }
        let data = try Data(contentsOf: url)
        return try decoder.decode(CookieJar.self, from: data)
    }

    /// Every jar that can be read. One that can't is skipped and recorded in
    /// `unreadableFiles.cookieJarIds`; only a directory that can't be listed throws.
    func loadAllCookieJars() throws -> [CookieJar] {
        unreadableFiles.cookieJarIds = []
        return try decodeAll(CookieJar.self, in: cookiesURL, unreadable: &unreadableFiles.cookieJarIds)
    }

    /// The workspace ids of the jar files on disk, without decoding them.
    func cookieJarIds() throws -> Set<UUID> {
        try fileIds(in: cookiesURL)
    }

    func deleteCookieJar(id: UUID) throws {
        let url = cookiesURL.appendingPathComponent("\(id.uuidString).json")
        if fileManager.fileExists(atPath: url.path) {
            try fileManager.removeItem(at: url)
        }
    }

    // MARK: - App State

    nonisolated struct PersistedAppState: Codable, Equatable, Sendable {
        var lastWorkspaceId: UUID?
        /// Draft ids in sidebar order.
        var draftOrder: [UUID]?
        /// Each workspace's active environment, as workspace id → environment id strings (a
        /// `[UUID: UUID]` would encode as a flat array).
        var activeEnvironmentIds: [String: String]?
        /// Workspace ids in the order the workspace menu lists them.
        var workspaceOrder: [UUID]?
        /// The workspaces kept in folders outside Relay, by workspace id string. A workspace without
        /// one is Relay-stored.
        var workspaceFolders: [String: WorkspaceFolderRecord]?
        /// The spec URLs this Mac fetched, by collection id string (`AppState.specURLChecks`).
        var specURLChecks: [String: SpecURLCheck]?
        /// Access to linked spec files, by collection id string (`AppState.specFileRecords`).
        var specFiles: [String: SpecFileRecord]?
    }

    func saveAppState(_ state: PersistedAppState) throws {
        try ensureDirectories()
        let data = try encoder.encode(state)
        try data.write(to: appStateURL, options: .atomic)
    }

    func loadAppState() throws -> PersistedAppState? {
        guard fileManager.fileExists(atPath: appStateURL.path) else { return nil }
        let data = try Data(contentsOf: appStateURL)
        return try decoder.decode(PersistedAppState.self, from: data)
    }

    // MARK: - Code Generators

    /// Every user-authored generator on disk, keyed by file name without `.js`. A file that can't
    /// be read comes back without a source, so the settings pane can still list it.
    func loadAllGenerators() throws -> [(id: String, source: String?, url: URL)] {
        guard fileManager.fileExists(atPath: generatorsURL.path) else { return [] }
        let files = try fileManager.contentsOfDirectory(at: generatorsURL, includingPropertiesForKeys: nil)
        return files
            .filter { $0.pathExtension == "js" && !$0.lastPathComponent.hasPrefix(".") }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .map { url in
                (id: url.deletingPathExtension().lastPathComponent, source: try? String(contentsOf: url, encoding: .utf8), url: url)
            }
    }

    /// `id` is a file name without `.js`. A generator saved in Relay has a valid generator id as
    /// its name, but one written by hand may not, and must still be saved and deleted in place.
    func saveGenerator(id: String, source: String) throws {
        guard CodeGeneratorRegistry.isSafeFileStem(id) else { throw CocoaError(.fileWriteInvalidFileName) }
        try ensureDirectories()
        let url = generatorsURL.appendingPathComponent("\(id).js")
        try Data(source.utf8).write(to: url, options: .atomic)
    }

    func deleteGenerator(id: String) throws {
        guard CodeGeneratorRegistry.isSafeFileStem(id) else { throw CocoaError(.fileWriteInvalidFileName) }
        let url = generatorsURL.appendingPathComponent("\(id).js")
        if fileManager.fileExists(atPath: url.path) {
            try fileManager.removeItem(at: url)
        }
    }

    // MARK: - Globals

    /// Writes globals with their secrets — secret variable values, credentials that aren't
    /// references and client certificates — in `secrets/globals.json`, as a workspace folder would.
    func saveGlobals(_ globals: GlobalSettings) throws {
        try ensureDirectories()
        var secrets: [String: String] = [:]
        var stored = globals
        stored.variables = WorkspaceSecrets.strippingVariables(globals.variables, owner: .globals, into: &secrets)
        stored.auth = WorkspaceSecrets.strippingAuth(globals.auth, owner: .globals, into: &secrets)
        WorkspaceSecrets.storingCertificates(globals.certificates.clientCertificates, into: &secrets, encoder: encoder)
        stored.certificates.clientCertificates = []
        try encoder.encode(stored).write(to: globalsURL, options: .atomic)
        if globalSecretsReadable, secrets != lastGlobalSecrets {
            try workspaceFolders.secretStore.write(secrets, to: LocalSecretStore.globalsName)
            lastGlobalSecrets = secrets
        }
    }

    func loadGlobals() throws -> GlobalSettings {
        var secrets: [String: String] = [:]
        switch workspaceFolders.secretStore.read(LocalSecretStore.globalsName) {
        case .entries(let entries):
            secrets = entries
            lastGlobalSecrets = entries
            globalSecretsReadable = true
        case .unreadable:
            globalSecretsReadable = false
        }
        guard fileManager.fileExists(atPath: globalsURL.path) else { return GlobalSettings() }
        let data = try Data(contentsOf: globalsURL)
        var globals = try decoder.decode(GlobalSettings.self, from: data)
        globals.variables = WorkspaceSecrets.fillingVariables(globals.variables, owner: .globals, from: secrets)
        globals.auth = WorkspaceSecrets.fillingAuth(globals.auth, owner: .globals, from: secrets)
        globals.certificates.clientCertificates = WorkspaceSecrets.certificates(from: secrets, decoder: decoder)
        return globals
    }

    // MARK: - Script Approval

    func saveScriptApprovals(_ approvals: [String: [String]]) throws {
        try ensureDirectories()
        try encoder.encode(approvals).write(to: scriptApprovalsURL, options: .atomic)
    }

    func loadScriptApprovals() -> [String: [String]] {
        guard let data = try? Data(contentsOf: scriptApprovalsURL) else { return [:] }
        return (try? decoder.decode([String: [String]].self, from: data)) ?? [:]
    }

    // MARK: - OAuth 2 Tokens

    /// Writes the tokens, always sealed, like history. Without a usable key tokens aren't written
    /// at all, so they last only until Relay quits.
    func saveOAuth2Tokens(_ tokens: [StoredOAuth2Token]) throws {
        var sealedTokens: [StoredOAuth2Token] = []
        for stored in tokens {
            var token = stored.token
            guard let accessToken = fieldCipher.seal(token.accessToken) else {
                NSLog("[Relay] Couldn't encrypt OAuth 2.0 tokens; keeping them in memory only")
                try? fileManager.removeItem(at: oauth2TokensURL)
                return
            }
            token.accessToken = accessToken
            token.refreshToken = token.refreshToken.flatMap { fieldCipher.seal($0) }
            token.idToken = token.idToken.flatMap { fieldCipher.seal($0) }
            var sealed = stored
            sealed.token = token
            sealedTokens.append(sealed)
        }
        try ensureDirectories()
        try encoder.encode(sealedTokens).write(to: oauth2TokensURL, options: .atomic)
    }

    /// The stored tokens. One that can't be opened here (sealed on another Mac) is dropped.
    func loadOAuth2Tokens() -> [StoredOAuth2Token] {
        guard let data = try? Data(contentsOf: oauth2TokensURL),
              let stored = try? decoder.decode([StoredOAuth2Token].self, from: data) else { return [] }
        func opened(_ value: String) -> String? {
            switch fieldCipher.open(value) {
            case .decrypted(let plain): plain
            case .plaintext(let plain): plain
            case .unreadable: nil
            }
        }
        return stored.compactMap { stored in
            var stored = stored
            guard let accessToken = opened(stored.token.accessToken) else { return nil }
            stored.token.accessToken = accessToken
            stored.token.refreshToken = stored.token.refreshToken.flatMap(opened)
            stored.token.idToken = stored.token.idToken.flatMap(opened)
            return stored
        }
    }
}

// MARK: - Agent Chats

/// A chat's file: enough to sort by without the key, the chat's `AgentChatSummary` sealed on its
/// own, and the whole chat sealed.
private nonisolated struct SealedAgentChat: Codable {
    var id: UUID
    var updatedAt: Date
    var summary: String
    var sealed: String
}

/// A chat's file read for History, leaving the sealed chat as it is.
private nonisolated struct SealedAgentChatSummary: Decodable {
    var summary: String
}

extension StorageService: AgentChatStoring {
    func saveAgentChat(_ record: AgentChatRecord) async -> Bool {
        guard let payload = try? JSONEncoder().encode(record),
              let summaryPayload = try? JSONEncoder().encode(AgentChatSummary(record.conversation)),
              let sealed = fieldCipher.seal(String(decoding: payload, as: UTF8.self)),
              let summary = fieldCipher.seal(String(decoding: summaryPayload, as: UTF8.self)),
              let data = try? encoder.encode(SealedAgentChat(id: record.conversation.id, updatedAt: record.conversation.updatedAt, summary: summary, sealed: sealed)) else {
            return false
        }
        do {
            try fileManager.createDirectory(at: agentChatsURL, withIntermediateDirectories: true)
            try data.write(to: agentChatURL(record.conversation.id), options: .atomic)
            return true
        } catch {
            return false
        }
    }

    func loadAgentChatSummaries() async -> [AgentChatSummary] {
        guard let files = try? fileManager.contentsOfDirectory(at: agentChatsURL, includingPropertiesForKeys: nil) else { return [] }
        return files.filter { $0.pathExtension == "json" }.compactMap { file in
            guard let data = try? Data(contentsOf: file),
                  let wrapper = try? decoder.decode(SealedAgentChatSummary.self, from: data),
                  case .decrypted(let payload) = fieldCipher.open(wrapper.summary) else { return nil }
            return try? JSONDecoder().decode(AgentChatSummary.self, from: Data(payload.utf8))
        }
    }

    func loadAgentChat(id: UUID) async -> AgentChatRecord? {
        guard let data = try? Data(contentsOf: agentChatURL(id)),
              let wrapper = try? decoder.decode(SealedAgentChat.self, from: data),
              case .decrypted(let payload) = fieldCipher.open(wrapper.sealed) else { return nil }
        return try? JSONDecoder().decode(AgentChatRecord.self, from: Data(payload.utf8))
    }

    func deleteAgentChat(id: UUID) async {
        try? fileManager.removeItem(at: agentChatURL(id))
    }

    private func agentChatURL(_ id: UUID) -> URL {
        agentChatsURL.appendingPathComponent("\(id.uuidString).json")
    }
}
