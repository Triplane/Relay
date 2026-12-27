import Foundation
import Observation

@Observable
final class AppState {
    var workspaces: [Workspace] = [] {
        didSet { retainClientIdentities() }
    }
    var globals: GlobalSettings = GlobalSettings() {
        didSet { retainClientIdentities() }
    }
    /// The workspace of the main window the user was in last, persisted as `lastWorkspaceId`.
    /// Each window shows its own workspace (`WindowState.workspaceId`); this is only the fallback
    /// for windows that open without one and the answer to MCP's `get_active_workspace`, so
    /// nothing observes it and no UI should be driven from it.
    @ObservationIgnored var lastActiveWorkspaceId: UUID? {
        didSet {
            guard oldValue != lastActiveWorkspaceId else { return }
            saveAppStateOnly()
        }
    }
    var requests: [UUID: HTTPRequestModel] = [:] {
        // Every way a request goes away, undo included, closes its connection.
        didSet { if !connections.isEmpty { reconcileConnections() } }
    }
    var responses: [UUID: HTTPResponseModel] = [:]
    var loadingRequests: Set<UUID> = []
    /// Responses still streaming, by the id their send is tracked under. See `AppState+Streaming`.
    var liveStreams: [UUID: LiveStream] = [:]
    /// Open and opening connections, by request id. See `AppState+Connections`.
    var connections: [UUID: ConnectionSession] = [:] {
        didSet {
            guard connections.isEmpty, !connectionDrainWaits.isEmpty else { return }
            connectionDrainWaits.forEach { $0.finish() }
            connectionDrainWaits.removeAll()
        }
    }
    /// Quitting's waits for the last connection to close. See `closeAllConnectionsForTermination`.
    @ObservationIgnored var connectionDrainWaits: [OneTimeWait] = []
    var history: [HistoryEntry] = []
    /// Per-workspace cookie jars, keyed by workspace id. Automatic cookie handling is on by
    /// default (a jar's `enabled` defaults to true).
    var cookieJars: [UUID: CookieJar] = [:]
    /// Ordered list of draft request IDs (newest last). The actual request data lives in `requests`.
    var draftIds: [UUID] = []
    /// Each workspace's active environment, by workspace id. Local selection state: persisted in
    /// `app-state.json`, shared by every window, and not undoable. An id that no longer names one
    /// of the workspace's environments means no environment.
    var activeEnvironmentIds: [UUID: UUID] = [:]

    /// The workspaces kept in folders the user chose, by id; any other workspace is Relay-stored.
    /// See `AppState+WorkspaceFolders`.
    var workspaceFolders: [UUID: WorkspaceFolderRecord] = [:]
    /// Files each workspace couldn't read. A workspace with any is read-only until they're fixed.
    var workspaceFileIssues: [UUID: [WorkspaceFileIssue]] = [:]
    /// Workspaces that can't be shown at all, and why. Each keeps a placeholder (named as last
    /// seen) in `workspaces`, so windows can show it and offer to locate or remove it.
    var unavailableWorkspaces: [UUID: WorkspaceUnavailability] = [:]
    /// A message for the main windows, such as a reload after changes on disk or a failed save.
    var notice: AppNotice?
    /// The spec URLs this Mac has fetched for each collection, by collection id: what background
    /// checks may contact and what the sidebar's Update badge reads. Per Mac, in `app-state.json`.
    /// See `AppState+OpenAPISync`.
    var specURLChecks: [UUID: SpecURLCheck] = [:]
    /// Collections whose spec is being fetched, for the badge's spinner.
    var specFetches: Set<UUID> = []
    /// Access to each collection's linked spec file on this Mac (a security-scoped bookmark), by
    /// collection id. Per Mac, in `app-state.json`. See `AppState+SpecFiles`.
    var specFileRecords: [UUID: SpecFileRecord] = [:]
    /// Watches linked spec files for changes. See `AppState+SpecFiles`.
    @ObservationIgnored var specFileWatcher: SpecFileWatcher?
    /// Each linked spec file's URL while it's being accessed, by collection id.
    @ObservationIgnored var specFileURLs: [UUID: URL] = [:]
    /// Spec digests that failed to parse, by collection id, so each failure is shown once.
    @ObservationIgnored var failedSpecDigests: [UUID: String] = [:]
    /// The persistent notice the last failed save showed, cleared by the next save that succeeds.
    @ObservationIgnored private var saveFailureNoticeId: UUID?
    /// Which scripts the user has allowed to run on this Mac. See `AppState+ScriptApproval`.
    let scriptApprovals = ScriptApprovals()

    /// Where everything is saved; tests pass their own.
    @ObservationIgnored let storage: StorageService
    /// Keeps access to workspace folders across launches; tests use plain paths.
    @ObservationIgnored let bookmarks: WorkspaceBookmarking
    /// Whether workspace folders are watched for changes made outside Relay.
    @ObservationIgnored let watchesFolders: Bool
    @ObservationIgnored var folderWatcher: WorkspaceFolderWatcher?
    /// Each folder workspace's folder, resolved from its bookmark and being accessed.
    @ObservationIgnored var folderURLs: [UUID: URL] = [:]
    /// The generation of each workspace's last load (`WorkspaceFolderStore.Load`), passed back on
    /// save so what was in memory before a reload is never written.
    @ObservationIgnored var loadedGenerations: [UUID: Int] = [:]
    /// How many watcher checks (`folderDidChange`) have started, and the latest to finish, so tests
    /// can wait for the watcher to deal with everything written so far instead of sleeping.
    @ObservationIgnored var folderChecksStarted = 0
    @ObservationIgnored var latestFinishedFolderCheck = 0
    /// The folder each workspace was last in, for undo and redo of moves, opens and removals.
    @ObservationIgnored var lastFolderRecords: [UUID: WorkspaceFolderRecord] = [:]

    /// Built-in and user-authored code generators for the request preview.
    let codeGenerators: CodeGeneratorRegistry

    /// OAuth 2 tokens, outside undo. See `AppState+OAuth2.swift`.
    let oauth2Tokens = OAuth2TokenStore()
    /// GraphQL schemas fetched by introspection or loaded from a file, by workspace and endpoint.
    /// Kept outside request models and undo, and not persisted.
    var graphQLSchemas: [GraphQLSchemaKey: GraphQLSchemaState] = [:]
    /// Token fetches and refreshes in progress, so concurrent sends share one.
    @ObservationIgnored var oauth2Fetches: [OAuth2TokenKey: Task<OAuth2Token, Error>] = [:]
    /// The network, clocks, script engines and Settings values `AppState` depends on; tests
    /// replace them. See `AppState+Environment`.
    @ObservationIgnored var environment: Environment

    /// Whether mutations are written to disk. Tests turn this off so a debounced save can never
    /// prune the real user data that lives alongside the test host.
    @ObservationIgnored let persistsChanges: Bool

    /// Bumped by `clearHistory()` so pending "Delete History Entry" undos become no-ops.
    @ObservationIgnored private var historyClearGeneration = 0
    @ObservationIgnored private var draftsClearGeneration = 0

    /// Set once `loadFromDisk()` has finished (successfully or not). Callers outside the UI, such
    /// as the MCP server, wait for this so their changes aren't overwritten by the load.
    var hasLoadedFromDisk = false
    @ObservationIgnored private var hasStartedLoading = false
    /// Writes all of this to disk. See `PersistenceController`.
    @ObservationIgnored let persistence: PersistenceController

    /// What the next main window to open should show: the workspace of the window it was opened
    /// from, and optionally an item. Consumed by `ContentView.onAppear` in the new window.
    @ObservationIgnored var pendingNewWindow: PendingNewWindow?

    /// The main windows, told when a workspace is removed or reloaded, or the load finishes.
    @ObservationIgnored let windows = WindowRegistry()


    typealias SendContext = NetworkService.SendContext

    /// Sends a resolved request.
    typealias RequestSender = @Sendable (HTTPRequestModel, SendContext) async -> NetworkService.SendOutcome

    /// In-flight sends by request id. The token tells a finishing send whether it is still the
    /// current one, since a cancelled or superseded send may complete after its replacement starts.
    @ObservationIgnored private var sendTasks: [UUID: (token: UUID, task: Task<Void, Never>)] = [:] {
        didSet {
            // A send that finishes, is cancelled or is replaced stops being current.
            for (id, observers) in sendObservers where oldValue[id] != nil && oldValue[id]?.token != sendTasks[id]?.token {
                for observer in observers.values { observer(.stoppedBeingCurrent) }
            }
        }
    }
    /// What `sendRequestAndWait` waits on, by tracked id and observer.
    @ObservationIgnored private var sendObservers: [UUID: [UUID: (SendEvent) -> Void]] = [:]

    init(
        persistsChanges: Bool = true,
        storage: StorageService = .shared,
        bookmarks: WorkspaceBookmarking = SecurityScopedBookmarks(),
        watchesFolders: Bool? = nil,
        codeGenerators: CodeGeneratorRegistry = CodeGeneratorRegistry(),
        environment: Environment = .live
    ) {
        self.persistsChanges = persistsChanges
        self.storage = storage
        self.persistence = PersistenceController(storage: storage, isEnabled: persistsChanges)
        self.bookmarks = bookmarks
        self.watchesFolders = watchesFolders ?? persistsChanges
        self.codeGenerators = codeGenerators
        self.environment = environment
        persistence.appState = self
    }

    // MARK: - Workspaces and Windows

    func workspace(withId id: UUID?) -> Workspace? {
        guard let id else { return nil }
        return workspaces.first { $0.id == id }
    }

    func hasWorkspace(_ id: UUID) -> Bool {
        workspaces.contains { $0.id == id }
    }

    /// The last-active window's workspace if it still exists, else the first: where a window
    /// without a workspace of its own starts, and what MCP reports as active.
    var activeWorkspaceId: UUID? {
        workspace(withId: lastActiveWorkspaceId)?.id ?? workspaces.first?.id
    }

    /// Records the workspace of the window the user is now in.
    func noteActiveWorkspace(_ workspaceId: UUID?) {
        guard let workspaceId, hasWorkspace(workspaceId) else { return }
        lastActiveWorkspaceId = workspaceId
    }

    /// The request as a window showing `fallbackWorkspaceId` sees it: one whose workspace doesn't
    /// exist (an unassigned draft) takes the window's, so it resolves the window's variables,
    /// environment, auth and cookies.
    func request(_ request: HTTPRequestModel, resolvedIn fallbackWorkspaceId: UUID?) -> HTTPRequestModel {
        guard !hasWorkspace(request.workspaceId),
              let fallbackWorkspaceId, hasWorkspace(fallbackWorkspaceId) else { return request }
        var request = request
        request.workspaceId = fallbackWorkspaceId
        return request
    }

    // MARK: - Loading

    /// Loads everything from disk. Every main window calls this when it appears; only the first
    /// call does anything, so later windows can't clobber in-memory edits with the saved copy.
    ///
    /// Returns the load's task, which tests await; nil when a load already started.
    @discardableResult
    func loadFromDisk() -> Task<Void, Never>? {
        guard !hasStartedLoading else { return nil }
        hasStartedLoading = true
        Task {
            await codeGenerators.load()
        }
        return Task {
            let storage = self.storage
            // Each store loads on its own: one that can't be read is reported and left unwritten,
            // and the rest load and save as usual.
            var problems: [String] = []

            var persistedAppState: StorageService.PersistedAppState?
            do {
                persistedAppState = try await storage.loadAppState()
            } catch {
                self.persistence.pruning.appStateLoaded = false
                problems.append("Couldn't read the app state: \(error.localizedDescription)")
            }

            // Drafts first, so a workspace file that reuses a draft's id is caught.
            do {
                let loadedDrafts = try await storage.loadAllDrafts()
                for draft in loadedDrafts {
                    self.requests[draft.id] = draft
                }
                self.draftIds = Self.orderedDraftIds(loaded: loadedDrafts, savedOrder: persistedAppState?.draftOrder)
            } catch {
                self.persistence.pruning.draftsLoaded = false
                problems.append("Couldn't read drafts: \(error.localizedDescription)")
            }

            await self.loadWorkspaces(order: persistedAppState?.workspaceOrder, folders: persistedAppState?.workspaceFolders)
            if self.workspaces.isEmpty {
                self.workspaces = [Workspace()]
                self.scheduleSave()
            }

            let maxHistoryEntries = self.preferences.maxHistoryEntries
            do {
                self.history = try await storage.loadHistory(limit: maxHistoryEntries)
            } catch {
                problems.append("Couldn't read history: \(error.localizedDescription)")
            }
            do {
                try await storage.pruneHistory(keepingNewest: maxHistoryEntries)
            } catch {
                problems.append("Couldn't trim history: \(error.localizedDescription)")
            }

            do {
                self.globals = try await storage.loadGlobals()
                self.persistence.pruning.globalsLoaded = true
            } catch {
                problems.append("Couldn't read global variables and settings: \(error.localizedDescription)")
            }

            self.loadOAuth2Tokens(await storage.loadOAuth2Tokens())

            do {
                for jar in try await storage.loadAllCookieJars() {
                    self.cookieJars[jar.workspaceId] = jar
                }
            } catch {
                self.persistence.pruning.cookiesLoaded = false
                problems.append("Couldn't read cookies: \(error.localizedDescription)")
            }

            let unreadable = await storage.unreadableFiles
            self.persistence.pruning.unreadable = unreadable
            if !unreadable.draftIds.isEmpty {
                problems.append("\(unreadable.draftIds.count) draft(s) couldn't be read and were left untouched on disk.")
            }
            if !unreadable.cookieJarIds.isEmpty {
                problems.append("\(unreadable.cookieJarIds.count) cookie jar(s) couldn't be read and were left untouched on disk.")
            }

            self.activeEnvironmentIds = Self.activeEnvironmentIds(from: persistedAppState?.activeEnvironmentIds)
            self.loadSpecRecords(urlChecks: persistedAppState?.specURLChecks, files: persistedAppState?.specFiles)
            self.lastActiveWorkspaceId = self.restoredWorkspaceId(from: persistedAppState?.lastWorkspaceId)
            self.loadScriptApprovals(await storage.loadScriptApprovals())

            if !problems.isEmpty {
                self.report(problems.joined(separator: " "), persistent: true)
            }
            self.hasLoadedFromDisk = true
            self.startWatchingFolders()
            self.startWatchingSpecFiles()
            // Windows that opened before the load (or were restored with a workspace that's gone)
            // settle on a workspace now.
            self.windows.forEach { $0.validateWorkspaceSelection() }
        }
    }

    /// Draft ids in their saved order. Drafts the order doesn't mention (written by an older
    /// build, or the order file is missing) follow in creation order, newest last; ids without a
    /// draft file are dropped.
    nonisolated static func orderedDraftIds(loaded: [HTTPRequestModel], savedOrder: [UUID]?) -> [UUID] {
        let loadedIds = Set(loaded.map(\.id))
        var seen = Set<UUID>()
        var ordered = (savedOrder ?? []).filter { loadedIds.contains($0) && seen.insert($0).inserted }
        ordered += loaded
            .filter { !seen.contains($0.id) }
            .sorted { $0.createdAt < $1.createdAt }
            .map(\.id)
        return ordered
    }

    private func restoredWorkspaceId(from persistedWorkspaceId: UUID?) -> UUID? {
        if let persistedWorkspaceId,
           workspaces.contains(where: { $0.id == persistedWorkspaceId }) {
            return persistedWorkspaceId
        }

        return workspaces.first?.id
    }

    // MARK: - Workspace Operations

    /// Creates a workspace. `window` is the main window to show it in (and to put back on its
    /// previous workspace on undo); the Workspace Manager and MCP pass nil, so no window switches.
    @discardableResult
    func createWorkspace(name: String, selectingIn window: WorkspaceSelecting?, undoWith undo: UndoRegistrar? = nil) -> Workspace {
        let workspace = Workspace(name: name)
        let insertionIndex = workspaces.count
        let selection = WindowWorkspaceSelection(window: window, workspaceId: workspace.id)

        insertWorkspaceSnapshot(workspace, at: insertionIndex)
        selection.select()

        undo?.register("Create Workspace", touching: [workspace.id], undo: { [weak self] in
            selection.restorePrevious()
            self?.removeWorkspaceSnapshot(workspace.id)
        }, redo: { [weak self] in
            self?.insertWorkspaceSnapshot(workspace, at: insertionIndex)
            selection.select()
        })
        return workspace
    }

    /// Deletes a workspace, unless it's the last one. Every window showing it moves to the first
    /// workspace; undo shows it again only in `window`, if that window was showing it.
    ///
    /// A workspace in a folder of the user's is removed from Relay instead: its folder is kept.
    func deleteWorkspace(_ workspace: Workspace, restoringSelectionIn window: WorkspaceSelecting?, undoWith undo: UndoRegistrar? = nil) {
        guard workspaces.count > 1,
              let index = workspaces.firstIndex(where: { $0.id == workspace.id }) else { return }

        let snapshot = workspaces[index]
        let selection = WindowWorkspaceSelection(window: window, workspaceId: workspace.id)
        let wasShowing = window?.workspaceId == workspace.id

        // A folder workspace is only removed from Relay: its folder is left alone, and undo opens it
        // again from there.
        let folder = workspaceFolders[workspace.id]
        if folder != nil { forgetWorkspaceFolder(workspace.id) }
        removeWorkspaceSnapshot(workspace.id, preserveAtLeastOne: true)

        undo?.register(folder == nil ? "Delete Workspace" : "Remove from Relay", touching: [workspace.id], undo: { [weak self] in
            guard let self else { return }
            self.insertWorkspaceSnapshot(snapshot, at: index)
            if let folder { self.restoreWorkspaceFolder(snapshot.id, record: folder) }
            if wasShowing { selection.select() }
        }, redo: { [weak self] in
            guard let self else { return }
            if folder != nil { self.forgetWorkspaceFolder(snapshot.id) }
            self.removeWorkspaceSnapshot(snapshot.id, preserveAtLeastOne: true)
        })
    }

    func renameWorkspace(_ workspace: Workspace, to name: String, undoWith undo: UndoRegistrar? = nil) {
        guard !isWorkspaceReadOnly(workspace.id) else { return }
        if let idx = workspaces.firstIndex(where: { $0.id == workspace.id }) {
            let oldName = workspaces[idx].name
            setWorkspaceName(workspace.id, to: name)
            undo?.register("Rename Workspace", touching: [workspace.id], undo: { [weak self] in
                self?.setWorkspaceName(workspace.id, to: oldName)
            }, redo: { [weak self] in
                self?.setWorkspaceName(workspace.id, to: name)
            })
        }
    }

    func insertWorkspaceSnapshot(_ workspace: Workspace, at index: Int) {
        guard !workspaces.contains(where: { $0.id == workspace.id }) else { return }

        if index <= workspaces.count {
            workspaces.insert(workspace, at: index)
        } else {
            workspaces.append(workspace)
        }
        watchFolder(of: workspace.id)

        scheduleSave()
    }

    /// Removes a workspace and moves every window showing it to the first remaining one.
    private func removeWorkspaceSnapshot(_ workspaceId: UUID, preserveAtLeastOne: Bool = false) {
        guard !preserveAtLeastOne || workspaces.count > 1 else { return }
        guard let index = workspaces.firstIndex(where: { $0.id == workspaceId }) else { return }

        workspaces.remove(at: index)
        folderWatcher?.unwatch(workspaceId)
        windows.forEach { $0.workspaceWasRemoved(workspaceId) }

        scheduleSave()
    }

    /// Removes a workspace as `removeWorkspaceSnapshot` does, keeping at least one.
    func removeWorkspace(_ workspaceId: UUID) {
        removeWorkspaceSnapshot(workspaceId, preserveAtLeastOne: true)
    }

    private func setWorkspaceName(_ workspaceId: UUID, to name: String) {
        guard let index = workspaces.firstIndex(where: { $0.id == workspaceId }) else { return }

        workspaces[index].name = name
        scheduleSave()
    }

    // MARK: - Variables

    // MARK: - Cookies

    /// The cookie jar for a workspace, creating an empty (disabled) one on demand.
    func cookieJar(for workspaceId: UUID) -> CookieJar {
        cookieJars[workspaceId] ?? CookieJar(workspaceId: workspaceId)
    }

    /// The workspace jar's unexpired cookies to send: none while the jar is off, or when
    /// `request` (as it will be sent) writes its own `Cookie` header.
    func jarCookies(forWorkspace workspaceId: UUID, request: HTTPRequestModel? = nil) -> [StoredCookie] {
        let jar = cookieJar(for: workspaceId)
        guard jar.enabled, !(request.map(jar.hasManualCookieHeader) ?? false) else { return [] }
        return jar.cookies.filter { !$0.isExpired }
    }

    /// The level whose OAuth 2 token a request's auth uses: the level its auth comes from, or the
    /// request itself.
    func oauth2Owner(for request: HTTPRequestModel) -> Level {
        effectiveAuth(for: request).owner ?? .request(request.id)
    }

    /// Toggle automatic cookie capture/injection for a workspace.
    func setCookieHandlingEnabled(_ enabled: Bool, for workspaceId: UUID, undoWith undo: UndoRegistrar? = nil) {
        var jar = cookieJar(for: workspaceId)
        let oldEnabled = jar.enabled
        guard oldEnabled != enabled else { return }

        jar.enabled = enabled
        cookieJars[workspaceId] = jar
        scheduleSave()

        undo?.register("Toggle Cookie Handling", touching: [], undo: { [weak self] in
            self?.setCookieHandlingEnabled(oldEnabled, for: workspaceId)
        }, redo: { [weak self] in
            self?.setCookieHandlingEnabled(enabled, for: workspaceId)
        })
    }

    /// Replace a workspace's cookies. Records an undo entry restoring the previous values.
    func setCookies(_ workspaceId: UUID, to cookies: [StoredCookie], undoWith undo: UndoRegistrar? = nil) {
        var jar = cookieJar(for: workspaceId)
        let oldCookies = jar.cookies
        guard oldCookies != cookies else { return }

        jar.cookies = cookies
        cookieJars[workspaceId] = jar
        scheduleSave()

        undo?.register("Edit Cookies", touching: [], undo: { [weak self] in
            self?.setCookies(workspaceId, to: oldCookies)
        }, redo: { [weak self] in
            self?.setCookies(workspaceId, to: cookies)
        })
    }

    /// Insert or update a single cookie by id.
    func upsertCookie(_ cookie: StoredCookie, in workspaceId: UUID, undoWith undo: UndoRegistrar? = nil) {
        var cookies = cookieJar(for: workspaceId).cookies
        if let index = cookies.firstIndex(where: { $0.id == cookie.id }) {
            cookies[index] = cookie
        } else {
            cookies.append(cookie)
        }
        setCookies(workspaceId, to: cookies, undoWith: undo)
    }

    func deleteCookie(_ cookieId: UUID, in workspaceId: UUID, undoWith undo: UndoRegistrar? = nil) {
        var cookies = cookieJar(for: workspaceId).cookies
        cookies.removeAll { $0.id == cookieId }
        setCookies(workspaceId, to: cookies, undoWith: undo)
    }

    func clearCookies(for workspaceId: UUID, undoWith undo: UndoRegistrar? = nil) {
        setCookies(workspaceId, to: [], undoWith: undo)
    }

    // MARK: - Collection Operations

    @discardableResult
    func createCollection(in workspaceId: UUID, name: String = "New Collection", colorName: String? = nil, iconName: String? = nil, undoWith undo: UndoRegistrar? = nil) -> UUID? {
        guard let idx = workspaces.firstIndex(where: { $0.id == workspaceId }), !isWorkspaceReadOnly(workspaceId) else { return nil }
        let collection = Collection(name: name, colorName: colorName, iconName: iconName)
        let index = workspaces[idx].collections.count
        insertEmptyCollection(collection, at: index, in: workspaceId)
        undo?.register("Create Collection", touching: [workspaceId], undo: { [weak self] in
            self?.removeEmptyCollection(collection.id, from: workspaceId)
        }, redo: { [weak self] in
            self?.insertEmptyCollection(collection, at: index, in: workspaceId)
        })
        return collection.id
    }

    private func insertEmptyCollection(_ collection: Collection, at index: Int, in workspaceId: UUID) {
        guard let wIdx = workspaces.firstIndex(where: { $0.id == workspaceId }),
              !workspaces[wIdx].collections.contains(where: { $0.id == collection.id }) else { return }
        workspaces[wIdx].collections.insert(collection, at: min(index, workspaces[wIdx].collections.count))
        scheduleSave()
    }

    private func removeEmptyCollection(_ collectionId: UUID, from workspaceId: UUID) {
        guard let wIdx = workspaces.firstIndex(where: { $0.id == workspaceId }),
              let cIdx = workspaces[wIdx].collections.firstIndex(where: { $0.id == collectionId }) else { return }
        removeRequestsInItems(workspaces[wIdx].collections[cIdx].items, removingResponses: true)
        workspaces[wIdx].collections.remove(at: cIdx)
        scheduleSave()
    }

    func updateCollectionAppearance(_ collectionId: UUID, in workspaceId: UUID, name: String, colorName: String?, iconName: String?, undoWith undo: UndoRegistrar? = nil) {
        guard !isWorkspaceReadOnly(workspaceId) else { return }
        guard let wIdx = workspaces.firstIndex(where: { $0.id == workspaceId }),
              let cIdx = workspaces[wIdx].collections.firstIndex(where: { $0.id == collectionId }) else { return }
        let oldName = workspaces[wIdx].collections[cIdx].name
        let oldColor = workspaces[wIdx].collections[cIdx].colorName
        let oldIcon = workspaces[wIdx].collections[cIdx].iconName
        applyCollectionAppearance(collectionId, in: workspaceId, name: name, colorName: colorName, iconName: iconName)
        // The closures apply the change directly: `UndoRegistrar` registers each inverse itself.
        undo?.register("Edit Collection", touching: [workspaceId], undo: { [weak self] in
            self?.applyCollectionAppearance(collectionId, in: workspaceId, name: oldName, colorName: oldColor, iconName: oldIcon)
        }, redo: { [weak self] in
            self?.applyCollectionAppearance(collectionId, in: workspaceId, name: name, colorName: colorName, iconName: iconName)
        })
    }

    private func applyCollectionAppearance(_ collectionId: UUID, in workspaceId: UUID, name: String, colorName: String?, iconName: String?) {
        guard let wIdx = workspaces.firstIndex(where: { $0.id == workspaceId }),
              let cIdx = workspaces[wIdx].collections.firstIndex(where: { $0.id == collectionId }) else { return }
        workspaces[wIdx].collections[cIdx].name = name
        workspaces[wIdx].collections[cIdx].colorName = colorName
        workspaces[wIdx].collections[cIdx].iconName = iconName
        scheduleSave()
    }

    func deleteCollection(_ collectionId: UUID, in workspaceId: UUID, undoWith undo: UndoRegistrar? = nil) {
        guard !isWorkspaceReadOnly(workspaceId) else { return }
        guard let wIdx = workspaces.firstIndex(where: { $0.id == workspaceId }) else { return }
        guard let cIdx = workspaces[wIdx].collections.firstIndex(where: { $0.id == collectionId }) else { return }
        let collectionSnapshot = workspaces[wIdx].collections[cIdx]

        // Snapshot all requests referenced by this collection, and their responses, for undo.
        var requestSnapshots: [UUID: HTTPRequestModel] = [:]
        collectRequestData(from: collectionSnapshot.items, into: &requestSnapshots)
        let responseSnapshots = responses.filter { requestSnapshots[$0.key] != nil }

        removeEmptyCollection(collectionId, from: workspaceId)

        undo?.register("Delete Collection", touching: [workspaceId], undo: { [weak self] in
            self?.restoreCollection(collectionSnapshot, requests: requestSnapshots, responses: responseSnapshots, at: cIdx, in: workspaceId)
        }, redo: { [weak self] in
            self?.removeEmptyCollection(collectionId, from: workspaceId)
        })
    }

    /// Puts back a deleted collection with its requests and responses. Does nothing if the
    /// collection is already there, so a repeated undo can't insert it twice.
    private func restoreCollection(
        _ collection: Collection,
        requests requestSnapshots: [UUID: HTTPRequestModel],
        responses responseSnapshots: [UUID: HTTPResponseModel],
        at index: Int,
        in workspaceId: UUID
    ) {
        guard let wIdx = workspaces.firstIndex(where: { $0.id == workspaceId }),
              !workspaces[wIdx].collections.contains(where: { $0.id == collection.id }) else { return }
        for (id, request) in requestSnapshots {
            requests[id] = request
        }
        for (id, response) in responseSnapshots where responses[id] == nil {
            responses[id] = response
        }
        workspaces[wIdx].collections.insert(collection, at: min(index, workspaces[wIdx].collections.count))
        scheduleSave()
    }

    func renameCollection(_ collectionId: UUID, in workspaceId: UUID, to name: String, undoWith undo: UndoRegistrar? = nil) {
        guard !isWorkspaceReadOnly(workspaceId) else { return }
        guard let wIdx = workspaces.firstIndex(where: { $0.id == workspaceId }),
              let cIdx = workspaces[wIdx].collections.firstIndex(where: { $0.id == collectionId }) else { return }
        let oldName = workspaces[wIdx].collections[cIdx].name
        applyCollectionName(collectionId, in: workspaceId, name: name)
        undo?.register("Rename Collection", touching: [workspaceId], undo: { [weak self] in
            self?.applyCollectionName(collectionId, in: workspaceId, name: oldName)
        }, redo: { [weak self] in
            self?.applyCollectionName(collectionId, in: workspaceId, name: name)
        })
    }

    private func applyCollectionName(_ collectionId: UUID, in workspaceId: UUID, name: String) {
        guard let wIdx = workspaces.firstIndex(where: { $0.id == workspaceId }),
              let cIdx = workspaces[wIdx].collections.firstIndex(where: { $0.id == collectionId }) else { return }
        workspaces[wIdx].collections[cIdx].name = name
        scheduleSave()
    }

    /// Collect all request model data referenced by a tree of collection items.
    private func collectRequestData(from items: [CollectionItem], into snapshots: inout [UUID: HTTPRequestModel]) {
        for item in items {
            switch item {
            case .request(let id):
                if let request = requests[id] {
                    snapshots[id] = request
                }
            case .folder(let folder):
                collectRequestData(from: folder.children, into: &snapshots)
            }
        }
    }

    private func removeRequestsInItems(_ items: [CollectionItem], removingResponses: Bool = false) {
        for item in items {
            switch item {
            case .request(let id):
                requests.removeValue(forKey: id)
                if removingResponses { responses.removeValue(forKey: id) }
            case .folder(let folder):
                removeRequestsInItems(folder.children, removingResponses: removingResponses)
            }
        }
    }

    // MARK: - Import

    /// Inserts a prebuilt workspace (with its collections, variables, environments and auth) and the
    /// requests its collections reference, as a single undoable step. Returns the inserted
    /// workspace's id.
    ///
    /// `activatingEnvironment` names one of the workspace's environments to make active.
    @discardableResult
    func importWorkspace(
        _ workspace: Workspace,
        requests importedRequests: [HTTPRequestModel],
        activatingEnvironment environmentId: UUID? = nil,
        selectingIn window: WorkspaceSelecting?,
        actionName: String,
        undoWith undo: UndoRegistrar? = nil
    ) -> UUID {
        var workspace = workspace
        if workspaces.contains(where: { $0.id == workspace.id }) {
            workspace.id = UUID()
        }
        var collections = workspace.collections
        let importedRequests = prepareImportedRequests(importedRequests, collections: &collections, workspaceId: workspace.id)
        workspace.collections = collections
        let activeEnvironmentId = workspace.environments.contains { $0.id == environmentId } ? environmentId : nil

        let insertionIndex = workspaces.count
        let selection = WindowWorkspaceSelection(window: window, workspaceId: workspace.id)
        insertImportedWorkspaceSnapshot(workspace, requests: importedRequests, at: insertionIndex, activating: activeEnvironmentId)
        selection.select()

        undo?.register(actionName, touching: [workspace.id], undo: { [weak self] in
            selection.restorePrevious()
            self?.removeImportedWorkspaceSnapshot(workspace)
        }, redo: { [weak self] in
            self?.insertImportedWorkspaceSnapshot(workspace, requests: importedRequests, at: insertionIndex, activating: activeEnvironmentId)
            selection.select()
        })
        return workspace.id
    }

    /// Appends a prebuilt collection (with its variables) and its requests to a workspace, as a
    /// single undoable step. Returns the inserted collection's id, or nil if the workspace doesn't
    /// exist or is read-only.
    ///
    /// `environments` that came with it are added after the workspace's own, in the same step, and
    /// `activatingEnvironment` (one of them) becomes active if the workspace has no active one.
    @discardableResult
    func importCollection(
        _ collection: Collection,
        requests importedRequests: [HTTPRequestModel],
        environments importedEnvironments: [WorkspaceEnvironment] = [],
        activatingEnvironment environmentId: UUID? = nil,
        into workspaceId: UUID,
        actionName: String,
        undoWith undo: UndoRegistrar? = nil
    ) -> UUID? {
        guard let workspace = workspaces.first(where: { $0.id == workspaceId }), !isWorkspaceReadOnly(workspaceId) else { return nil }

        var collection = collection
        if workspaces.contains(where: { $0.collections.contains { $0.id == collection.id } }) {
            collection.id = UUID()
        }
        var collections = [collection]
        let importedRequests = prepareImportedRequests(importedRequests, collections: &collections, workspaceId: workspaceId)
        collection = collections[0]

        let environments = importedEnvironments.map { environment in
            var environment = environment
            if workspace.environments.contains(where: { $0.id == environment.id }) { environment.id = UUID() }
            return environment
        }
        let activates: UUID? = activeEnvironment(in: workspace) == nil
            ? zip(importedEnvironments, environments).first { $0.0.id == environmentId }?.1.id
            : nil
        let previousActiveId = activeEnvironmentIds[workspaceId]

        insertCollectionSnapshot(collection, requests: importedRequests, into: workspaceId)
        insertImportedEnvironments(environments, into: workspaceId, activating: activates)

        undo?.register(actionName, touching: [workspaceId], undo: { [weak self] in
            self?.removeCollectionSnapshot(collection, from: workspaceId)
            self?.removeImportedEnvironments(environments, from: workspaceId, restoringActiveTo: previousActiveId)
        }, redo: { [weak self] in
            self?.insertCollectionSnapshot(collection, requests: importedRequests, into: workspaceId)
            self?.insertImportedEnvironments(environments, into: workspaceId, activating: activates)
        })
        return collection.id
    }

    /// Stamps imported requests with their workspace and gives any whose id is already taken a
    /// fresh one, rewriting the collection trees to match. Requests the trees don't reference are
    /// dropped, since a save would discard them anyway.
    private func prepareImportedRequests(
        _ importedRequests: [HTTPRequestModel],
        collections: inout [Collection],
        workspaceId: UUID
    ) -> [HTTPRequestModel] {
        let referenced = Set(collections.flatMap { $0.items.requestIds() })

        var replacements: [UUID: UUID] = [:]
        var seen = Set<UUID>()
        var prepared: [HTTPRequestModel] = []
        for var request in importedRequests where referenced.contains(request.id) && seen.insert(request.id).inserted {
            if requests[request.id] != nil {
                let newId = UUID()
                replacements[request.id] = newId
                request.id = newId
            }
            request.workspaceId = workspaceId
            prepared.append(request)
        }

        if !replacements.isEmpty {
            for index in collections.indices {
                collections[index].items = Self.replacingRequestIds(in: collections[index].items, using: replacements)
            }
        }
        return prepared
    }

    private static func replacingRequestIds(in items: [CollectionItem], using replacements: [UUID: UUID]) -> [CollectionItem] {
        items.map { item in
            switch item {
            case .request(let id):
                return .request(id: replacements[id] ?? id)
            case .folder(var folder):
                folder.children = replacingRequestIds(in: folder.children, using: replacements)
                return .folder(folder)
            }
        }
    }

    private func insertImportedWorkspaceSnapshot(_ workspace: Workspace, requests importedRequests: [HTTPRequestModel], at index: Int, activating environmentId: UUID?) {
        guard !workspaces.contains(where: { $0.id == workspace.id }) else { return }
        for request in importedRequests {
            requests[request.id] = request
        }
        insertWorkspaceSnapshot(workspace, at: index)
        if let environmentId {
            activeEnvironmentIds[workspace.id] = environmentId
            saveAppStateOnly()
        }
    }

    private func insertImportedEnvironments(_ environments: [WorkspaceEnvironment], into workspaceId: UUID, activating environmentId: UUID?) {
        guard !environments.isEmpty, let wIdx = workspaces.firstIndex(where: { $0.id == workspaceId }) else { return }
        let existing = Set(workspaces[wIdx].environments.map(\.id))
        workspaces[wIdx].environments += environments.filter { !existing.contains($0.id) }
        scheduleSave()
        if let environmentId {
            activeEnvironmentIds[workspaceId] = environmentId
            saveAppStateOnly()
        }
    }

    private func removeImportedEnvironments(_ environments: [WorkspaceEnvironment], from workspaceId: UUID, restoringActiveTo previousActiveId: UUID?) {
        guard !environments.isEmpty, let wIdx = workspaces.firstIndex(where: { $0.id == workspaceId }) else { return }
        let ids = Set(environments.map(\.id))
        workspaces[wIdx].environments.removeAll { ids.contains($0.id) }
        scheduleSave()
        if let active = activeEnvironmentIds[workspaceId], ids.contains(active) {
            if let previousActiveId {
                activeEnvironmentIds[workspaceId] = previousActiveId
            } else {
                activeEnvironmentIds.removeValue(forKey: workspaceId)
            }
            saveAppStateOnly()
        }
    }

    private func removeImportedWorkspaceSnapshot(_ workspace: Workspace) {
        // Remove the requests the workspace holds now, which includes any added after the import.
        // Only when this call removes it: a workspace deleted elsewhere keeps its requests in memory
        // so that delete's own undo can bring them back.
        guard let current = workspaces.first(where: { $0.id == workspace.id }) else { return }
        removeWorkspaceSnapshot(workspace.id, preserveAtLeastOne: true)
        guard !workspaces.contains(where: { $0.id == workspace.id }) else { return }
        for collection in current.collections {
            removeRequestsInItems(collection.items, removingResponses: true)
        }
    }

    private func insertCollectionSnapshot(_ collection: Collection, requests importedRequests: [HTTPRequestModel], into workspaceId: UUID) {
        guard let wIdx = workspaces.firstIndex(where: { $0.id == workspaceId }),
              !workspaces[wIdx].collections.contains(where: { $0.id == collection.id }) else { return }

        for request in importedRequests {
            requests[request.id] = request
        }
        workspaces[wIdx].collections.append(collection)
        scheduleSave()
    }

    /// Removes an imported collection along with its requests.
    private func removeCollectionSnapshot(_ collection: Collection, from workspaceId: UUID) {
        guard let wIdx = workspaces.firstIndex(where: { $0.id == workspaceId }),
              let cIdx = workspaces[wIdx].collections.firstIndex(where: { $0.id == collection.id }) else { return }

        removeRequestsInItems(workspaces[wIdx].collections[cIdx].items, removingResponses: true)
        workspaces[wIdx].collections.remove(at: cIdx)
        scheduleSave()
    }

    // MARK: - Request Operations

    @discardableResult
    func createRequest(in collectionId: UUID, workspaceId: UUID, undoWith undo: UndoRegistrar? = nil) -> UUID? {
        guard workspaces.first(where: { $0.id == workspaceId })?.collections.contains(where: { $0.id == collectionId }) == true else { return nil }
        return createRequest(in: .collection(collectionId), undoWith: undo)
    }

    func deleteRequest(_ requestId: UUID, undoWith undo: UndoRegistrar? = nil) {
        guard !isRequestReadOnly(requestId) else { return }
        let requestSnapshot = requests[requestId]
        let responseSnapshot = responses[requestId]

        // Find where the request lives (including inside folders) so we can restore it on undo
        let location = locateItem(requestId)

        removeRequestFromTrees(requestId)

        if let requestSnapshot {
            undo?.register("Delete Request", touching: location.map { [$0.workspaceId] } ?? [], undo: { [weak self] in
                guard let self else { return }
                self.requests[requestId] = requestSnapshot
                if let responseSnapshot { self.responses[requestId] = responseSnapshot }
                if let location {
                    self.restoreRequest(requestId, at: location)
                }
                self.scheduleSave()
            }, redo: { [weak self] in
                self?.removeRequestFromTrees(requestId)
            })
        }
    }

    /// Removes a request's model, response and every reference to it in the collection trees.
    private func removeRequestFromTrees(_ requestId: UUID) {
        requests.removeValue(forKey: requestId)
        responses.removeValue(forKey: requestId)
        for wIdx in workspaces.indices {
            for cIdx in workspaces[wIdx].collections.indices {
                while workspaces[wIdx].collections[cIdx].items.removeItem(withId: requestId) != nil {}
            }
        }
        scheduleSave()
    }

    /// Copies a request or draft to just after the original, named "… (Copy)".
    @discardableResult
    func duplicateRequest(_ requestId: UUID, undoWith undo: UndoRegistrar? = nil) -> UUID? {
        guard let position = currentPosition(of: requestId) else { return nil }
        let destination: ItemDestination = switch position {
        case .collection(let id, let index): .collection(id, index: index + 1)
        case .folder(let id, let index): .folder(id, index: index + 1)
        case .drafts(let index): .drafts(index: index + 1)
        }
        return copyItem(requestId, to: destination, actionName: "Duplicate Request", undoWith: undo)
    }

    @discardableResult
    func duplicateHistoryEntry(_ historyEntryId: UUID, undoWith undo: UndoRegistrar? = nil) -> UUID? {
        guard let entry = history.first(where: { $0.id == historyEntryId }) else { return nil }
        let duplicate = duplicateCopy(of: entry.request)
        carryScriptApproval(from: .request(entry.request.id), to: .request(duplicate.id), scripts: duplicate.scripts)
        insertDraftSnapshot(duplicate, actionName: "Duplicate Request", undoWith: undo)
        return duplicate.id
    }

    /// Appends a prebuilt draft and registers one undo step whose redo puts back the same draft,
    /// with the same id, rather than building a new one.
    private func insertDraftSnapshot(_ draft: HTTPRequestModel, actionName: String, undoWith undo: UndoRegistrar?) {
        let index = draftIds.count
        insertImportedDraftSnapshot(draft, at: index)
        undo?.register(actionName, touching: [], undo: { [weak self] in
            self?.removeImportedDraftSnapshot(draft.id)
        }, redo: { [weak self] in
            self?.insertImportedDraftSnapshot(draft, at: index)
        })
    }

    private func duplicateCopy(of request: HTTPRequestModel) -> HTTPRequestModel {
        var duplicate = request
        duplicate.id = UUID()
        duplicate.name = request.name != "" ? "\(request.name) (Copy)" : ""
        duplicate.origin = nil
        duplicate.createdAt = Date()
        duplicate.updatedAt = Date()
        return duplicate
    }

    /// Replaces a request that exists and isn't in a read-only workspace; anything else is
    /// ignored, so a stale binding can't add a request or edit one that can't be saved.
    func updateRequest(_ request: HTTPRequestModel) {
        guard requests[request.id] != nil, !isRequestReadOnly(request.id) else { return }
        requests[request.id] = request
        scheduleSave()
    }

    /// Update a request with undo support. Used for discrete (non-text) edits like toggles, pickers, add/remove rows.
    func updateRequest(_ request: HTTPRequestModel, oldValue: HTTPRequestModel, actionName: String, undoWith undo: UndoRegistrar? = nil) {
        guard requests[request.id] != nil, !isRequestReadOnly(request.id) else { return }
        updateRequest(request)
        undo?.register(actionName, touching: undoScope(ofRequest: request.id), undo: { [weak self] in
            self?.updateRequest(oldValue)
        }, redo: { [weak self] in
            self?.updateRequest(request)
        })
    }

    // MARK: - Collection Lookup

    /// Find the collection that contains a given request, in whichever workspace holds it.
    func collectionForRequest(_ requestId: UUID) -> Collection? {
        guard let location = locateItem(requestId) else { return nil }
        return workspace(withId: location.workspaceId)?.collections.first { $0.id == location.collectionId }
    }

    // MARK: - Draft Operations

    /// Returns true if the given request ID is a draft.
    func isDraft(_ requestId: UUID) -> Bool {
        draftIds.contains(requestId)
    }

    /// Custom methods used by the drafts or by the given workspace's requests, sorted by name.
    /// Drafts are shown with every workspace, so their methods are offered in every workspace
    /// and the workspace's methods are offered while editing a draft.
    func customMethodsInUse(workspaceId: UUID?) -> [HTTPMethod] {
        let draftIdSet = Set(draftIds)
        let methods = Set(
            requests.values
                .filter { !$0.method.isStandard && ($0.workspaceId == workspaceId || draftIdSet.contains($0.id)) }
                .map(\.method)
        )
        return methods.sorted { $0.rawValue < $1.rawValue }
    }

    /// Create a new draft request of `kind` in a workspace (or `HTTPRequestModel.unassignedWorkspaceId`)
    /// and return its ID.
    @discardableResult
    func createDraft(in workspaceId: UUID, kind: HTTPRequestModel.Kind = .http, undoWith undo: UndoRegistrar? = nil) -> UUID {
        let request = HTTPRequestModel.new(kind, workspaceId: workspaceId, method: preferences.defaultMethod)
        insertDraftSnapshot(request, actionName: kind == .webSocket ? "Create WebSocket Draft" : "Create Draft", undoWith: undo)
        return request.id
    }

    /// Insert a request produced by the cURL importer as a durable draft.
    @discardableResult
    func importCurlDraft(_ importedRequest: HTTPRequestModel, undoWith undo: UndoRegistrar? = nil) -> UUID? {
        insertDraft(importedRequest, actionName: "Import cURL Request", undoWith: undo)
    }

    /// Insert a fully built request (from an importer or the MCP server) as a durable draft.
    /// Returns nil when the request's workspace doesn't exist, unless it's deliberately
    /// unassigned (`HTTPRequestModel.unassignedWorkspaceId`).
    ///
    /// The snapshot owns its identity so undo/redo can restore the same draft rather than
    /// rebuilding it and generating a different request ID.
    @discardableResult
    func insertDraft(_ importedRequest: HTTPRequestModel, actionName: String, undoWith undo: UndoRegistrar? = nil) -> UUID? {
        guard importedRequest.workspaceId == HTTPRequestModel.unassignedWorkspaceId
                || hasWorkspace(importedRequest.workspaceId) else {
            return nil
        }

        var request = importedRequest
        if requests[request.id] != nil {
            request.id = UUID()
        }
        let insertionIndex = draftIds.count
        insertImportedDraftSnapshot(request, at: insertionIndex)

        undo?.register(actionName, touching: [], undo: { [weak self] in
            self?.removeImportedDraftSnapshot(request.id)
        }, redo: { [weak self] in
            self?.insertImportedDraftSnapshot(request, at: insertionIndex)
        })
        return request.id
    }

    private func insertImportedDraftSnapshot(_ request: HTTPRequestModel, at index: Int) {
        guard requests[request.id] == nil, !draftIds.contains(request.id) else { return }

        requests[request.id] = request
        draftIds.insert(request.id, at: min(index, draftIds.count))
        scheduleSave()
    }

    private func removeImportedDraftSnapshot(_ requestId: UUID) {
        guard draftIds.contains(requestId) else { return }

        draftIds.removeAll { $0 == requestId }
        requests.removeValue(forKey: requestId)
        responses.removeValue(forKey: requestId)
        scheduleSave()
    }

    /// Create a draft from an existing request (e.g. from history).
    @discardableResult
    func createDraft(from source: HTTPRequestModel, undoWith undo: UndoRegistrar? = nil) -> UUID {
        var draft = source
        draft.id = UUID()
        draft.name = source.url.isEmpty ? "Draft" : source.url
        // A copy: the original, if it still exists, is the one an update follows.
        draft.origin = nil
        draft.createdAt = Date()
        draft.updatedAt = Date()
        carryScriptApproval(from: .request(source.id), to: .request(draft.id), scripts: draft.scripts)
        insertDraftSnapshot(draft, actionName: "Create Draft", undoWith: undo)
        return draft.id
    }

    /// Delete a draft.
    func deleteDraft(_ draftId: UUID, undoWith undo: UndoRegistrar? = nil) {
        let requestSnapshot = requests[draftId]
        let responseSnapshot = responses[draftId]
        let draftIndex = draftIds.firstIndex(of: draftId)

        removeDraft(draftId)

        if let requestSnapshot {
            let generation = draftsClearGeneration
            undo?.register("Delete Draft", touching: [], undo: { [weak self] in
                // Deleting all drafts isn't undoable, so an earlier delete mustn't resurrect one.
                guard let self, self.draftsClearGeneration == generation,
                      !self.draftIds.contains(draftId) else { return }
                self.requests[draftId] = requestSnapshot
                if let responseSnapshot { self.responses[draftId] = responseSnapshot }
                self.draftIds.insert(draftId, at: min(draftIndex ?? .max, self.draftIds.count))
                self.scheduleSave()
            }, redo: { [weak self] in
                self?.removeDraft(draftId)
            })
        }
    }

    private func removeDraft(_ draftId: UUID) {
        draftIds.removeAll { $0 == draftId }
        requests.removeValue(forKey: draftId)
        responses.removeValue(forKey: draftId)
        scheduleSave()
    }

    /// Removes every draft. Intentionally not undoable.
    func deleteAllDrafts() {
        for draftId in draftIds {
            requests.removeValue(forKey: draftId)
            responses.removeValue(forKey: draftId)
        }
        draftIds.removeAll()
        draftsClearGeneration += 1
        scheduleSave()
    }

    /// Move a draft to the end of a collection, removing it from drafts.
    func saveDraftToCollection(_ draftId: UUID, collectionId: UUID, workspaceId: UUID, undoWith undo: UndoRegistrar? = nil) {
        guard isDraft(draftId),
              workspaces.first(where: { $0.id == workspaceId })?.collections.contains(where: { $0.id == collectionId }) == true else { return }
        moveItem(draftId, to: .collection(collectionId, index: .max), actionName: "Save to Collection", undoWith: undo)
    }

    /// Move a saved request out of a collection and into drafts.
    func convertRequestToDraft(_ requestId: UUID, undoWith undo: UndoRegistrar? = nil) {
        guard !isDraft(requestId), locateItem(requestId) != nil else { return }
        moveItem(requestId, to: .drafts(index: draftIds.count), actionName: "Convert to Draft", undoWith: undo)
    }

    // MARK: - Sending Requests

    /// Builds the effective resolver for a request: its folders (innermost first), the
    /// workspace's active environment, its collection, the workspace, then globals. A request
    /// whose workspace doesn't exist (an unassigned draft) gets globals only; a window resolves it
    /// in its own workspace first (`WindowState.contextualized`).
    func variableResolver(for request: HTTPRequestModel) -> VariableResolver {
        VariableResolver(layers: variableLayers(for: request))
    }

    func variableLayers(for request: HTTPRequestModel) -> [VariableResolver.Layer] {
        let workspace = workspaces.first(where: { $0.id == request.workspaceId })
        let placement = workspace.flatMap { collectionPlacement(of: request.id, in: $0) }
        return variableLayers(workspace: workspace, collection: placement?.collection, folders: placement?.folders ?? [])
    }

    /// The layers seen from inside a folder, a collection or a workspace (or globals): what
    /// settings at that level, such as its auth, resolve their variables with.
    func variableLayers(forScope owner: Level) -> [VariableResolver.Layer] {
        let placement = placement(of: owner) ?? .none
        return variableLayers(workspace: placement.workspace, collection: placement.collection, folders: placement.folders)
    }

    /// The collection holding a request in `workspace`, and the folders above it, innermost
    /// first. Nil for a draft or a request in another workspace.
    func collectionPlacement(of requestId: UUID, in workspace: Workspace) -> (collection: Collection, folders: [CollectionFolder])? {
        for collection in workspace.collections {
            if let path = collection.items.folderPath(to: requestId) {
                return (collection, path.reversed())
            }
        }
        return nil
    }

    /// Folders (innermost first), the workspace's active environment, the collection, the
    /// workspace, then globals.
    private func variableLayers(workspace: Workspace?, collection: Collection?, folders: [CollectionFolder]) -> [VariableResolver.Layer] {
        var layers = folders.map { folder in
            VariableResolver.Layer(
                scope: .folder(folder.name, colorName: collection?.colorName),
                variables: folder.variables,
                location: .folder(folder.id)
            )
        }
        if let workspace, let environment = activeEnvironment(in: workspace) {
            layers.append(VariableResolver.Layer(
                scope: .environment(environment.name, workspaceName: workspace.name),
                variables: environment.variables,
                location: .environment(workspaceId: workspace.id, environmentId: environment.id)
            ))
        }
        if let collection {
            layers.append(VariableResolver.Layer(
                scope: .collection(collection.name, iconName: collection.iconName, colorName: collection.colorName),
                variables: collection.variables,
                location: .collection(collection.id)
            ))
        }
        layers.append(VariableResolver.Layer(
            scope: .workspace(workspace?.name ?? ""),
            variables: workspace?.variables ?? [],
            location: workspace.map { .workspace($0.id) }
        ))
        layers.append(VariableResolver.Layer(scope: .global, variables: globals.variables, location: .global))
        return layers
    }

    /// Applies the same inherited auth, variable expansion, and cookie selection used when
    /// sending. Request previews use this too, so they remain an accurate representation of
    /// the configured request.
    ///
    /// Previews and code export never run scripts; only a send does, and it passes the values its
    /// scripts set with `pm.variables.set` as `localVariables`, which take precedence over every
    /// other layer.
    ///
    /// Dynamic variables (`{{$guid}}`) are left as written unless `dynamicValues` is `.generated`,
    /// as it is for a send. An OAuth 2 token is stored under its config with them left as written
    /// (`oauth2TokenKey`), so a fresh value in a config field doesn't miss the stored token.
    func preparedRequest(
        for request: HTTPRequestModel,
        localVariables: [KeyValuePair] = [],
        dynamicValues: VariableResolver.DynamicValues = .literal
    ) -> (request: HTTPRequestModel, missingVariables: [String], cookies: [StoredCookie], oauth2TokenKey: OAuth2Auth?) {
        var requestToResolve = request
        requestToResolve.auth = appliedAuth(for: request)

        var layers = variableLayers(for: request)
        if !localVariables.isEmpty {
            layers.insert(VariableResolver.Layer(scope: .scriptLocal, variables: localVariables), at: 0)
        }
        let resolution = VariableResolver(layers: layers, dynamicValues: dynamicValues).resolveRequest(requestToResolve)
        let resolvedRequest = resolution.request

        var oauth2TokenKey: OAuth2Auth?
        if case .custom(.oauth2(let oauth2)) = requestToResolve.auth {
            oauth2TokenKey = resolvedOAuth2(oauth2, layers: layers)
        }

        let cookies = jarCookies(forWorkspace: request.workspaceId, request: resolvedRequest)

        return (resolvedRequest, resolution.missing, cookies, oauth2TokenKey)
    }

    /// The request as a code generator sees it: variables resolved (unless the caller asks for the
    /// literal `{{token}}` text), auth precedence applied, and jar cookies attached. With
    /// `revealingCredentials` off, the effective auth's values are replaced by a placeholder.
    func exportRequest(
        for request: HTTPRequestModel,
        resolvingVariables: Bool = true,
        revealingCredentials: Bool = true,
        defaultUserAgent: String? = RequestPreferences.configuredDefaultUserAgent()
    ) -> ExportRequest? {
        guard var export = exportRequest(
            for: request,
            resolvingVariables: resolvingVariables,
            redactingFoldedCredentials: !revealingCredentials,
            defaultUserAgent: defaultUserAgent
        ) else { return nil }

        if !revealingCredentials {
            export.auth = export.auth.redactingCredentials()
        }
        return export
    }

    /// The export with credentials as they are, except that with `redactingFoldedCredentials` the
    /// ones of auth exported as plain headers and query parameters are already replaced: once
    /// folded in, they can't be told apart from the user's own rows.
    private func exportRequest(
        for request: HTTPRequestModel,
        resolvingVariables: Bool,
        redactingFoldedCredentials: Bool,
        defaultUserAgent: String?
    ) -> ExportRequest? {
        let prepared = preparedRequest(for: request)
        // An OAuth 2 token is exported as stored, without fetching or refreshing one. It's stored
        // under the resolved config, so it's found the same way whether variables are resolved.
        var credentials = AuthCredentials.none
        if case .custom(.oauth2(let oauth2)) = prepared.request.auth {
            let owner = oauth2Owner(for: request)
            credentials.oauth2Token = storedOAuth2Token(for: oauth2, owner: owner)?.value(for: oauth2)
        }

        if resolvingVariables {
            var resolved = prepared.request
            var missingVariables = prepared.missingVariables
            // A WebSocket's saved messages are resolved when each is sent, not with the request,
            // so the export resolves them here, as sending them would.
            if var webSocket = resolved.webSocket, !webSocket.messages.isEmpty {
                let resolver = VariableResolver(layers: variableLayers(for: request))
                for index in webSocket.messages.indices where webSocket.messages[index].format != .binary {
                    let result = resolver.resolve(webSocket.messages[index].body)
                    webSocket.messages[index].body = result.output
                    missingVariables += result.missing.filter { !missingVariables.contains($0) }
                }
                resolved.webSocket = webSocket
            }
            return ExportRequestBuilder.build(
                from: resolved,
                cookies: prepared.cookies,
                defaultUserAgent: defaultUserAgent,
                missingVariables: missingVariables,
                variablesResolved: true,
                redactingFoldedAuth: redactingFoldedCredentials,
                credentials: credentials,
                settings: resolvedRequestSettings(for: request)
            )
        }

        // Auth precedence still has to be applied — `.inherit` means nothing to a generator — but
        // the values themselves are left as the user wrote them.
        var unresolved = request
        unresolved.auth = appliedAuth(for: request)

        let cookies = jarCookies(forWorkspace: request.workspaceId, request: unresolved)

        return ExportRequestBuilder.build(
            from: unresolved,
            cookies: cookies,
            defaultUserAgent: defaultUserAgent,
            variablesResolved: false,
            redactingFoldedAuth: redactingFoldedCredentials,
            credentials: credentials,
            settings: resolvedRequestSettings(for: request)
        )
    }

    /// Sends a request. `undo` is the sending window's registrar, used only if a script clears a
    /// whole variable table; other script writes aren't undoable.
    /// Returns the send's task, which ends however the send does; tests await it rather than
    /// sleeping. Nil if nothing was sent.
    @discardableResult
    func sendRequest(_ requestId: UUID, undoWith undo: UndoRegistrar? = nil) -> Task<Void, Never>? {
        guard let request = requests[requestId] else { return nil }
        return send(request, trackedAs: requestId, undoWith: undo) { [weak self] _, response in
            self?.responses[requestId] = response
        }
    }

    /// Sends a history entry's request again, exactly as it was recorded, and records the result
    /// as a new history entry. The loading state is tracked under the entry's ID, so a window
    /// viewing it shows progress and can cancel; the entry itself and its response are untouched.
    ///
    /// An entry whose workspace no longer exists resolves in `fallbackWorkspaceId`, the workspace of
    /// the window resending it.
    func resendHistoryEntry(
        _ historyEntryId: UUID,
        resolvingIn fallbackWorkspaceId: UUID? = nil,
        undoWith undo: UndoRegistrar? = nil,
        completion: ((HistoryEntry) -> Void)? = nil
    ) {
        guard let entry = history.first(where: { $0.id == historyEntryId }) else { return }
        send(request(entry.request, resolvedIn: fallbackWorkspaceId), trackedAs: historyEntryId, undoWith: undo) { entry, _ in completion?(entry) }
    }

    /// Sends `request`, tracking loading and cancellation under `requestId`, then records the
    /// result in history. `onComplete` receives the new history entry and the full response.
    ///
    /// With scripts, the order is: pre-request scripts on the request as written (collection,
    /// folders, request), their variable writes applied; variables resolved, auth applied and an
    /// OAuth 2 token fetched for the edited request; the send; then post-response scripts and
    /// their writes. A pre-request failure stops the send with a status-0 response.
    ///
    /// Returns the send's task, which ends however the send does, or nil if nothing was sent
    /// because the URL is empty.
    @discardableResult
    private func send(
        _ request: HTTPRequestModel,
        trackedAs requestId: UUID,
        undoWith undo: UndoRegistrar? = nil,
        onComplete: @escaping (HistoryEntry, HTTPResponseModel) -> Void
    ) -> Task<Void, Never>? {
        guard !request.url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }

        // A newer send replaces one still in flight, so a slow earlier response can't land on top.
        sendTasks.removeValue(forKey: requestId)?.task.cancel()
        liveStreams.removeValue(forKey: requestId)
        loadingRequests.insert(requestId)

        let jar = cookieJar(for: request.workspaceId)
        let token = UUID()
        let sender = self.environment.sender
        let chain = scriptChain(for: request)
        let skippedScripts = unapprovedScriptNotices(for: request)
        let transport = transportOptions(for: request)
        let session = chain.isEmpty ? nil : makeScriptSession(for: request, transport: transport)

        let task = Task {
            defer { session?.close() }
            var report = ScriptReport()
            for notice in skippedScripts { report.appendNotice(notice) }
            var working = request
            var local: [KeyValuePair] = []

            switch await self.runPreRequestScripts(
                for: request, chain: chain, session: session, report: &report, undoWith: undo,
                isCurrent: { self.isCurrentSend(requestId, token: token) }
            ) {
            case .proceed(let edited, let localVariables):
                working = edited
                local = localVariables
            case .stopped(let response):
                self.finishSend(request, response: response, trackedAs: requestId, onComplete: onComplete)
                return
            case .abandoned:
                return
            }

            let prepared = self.preparedRequest(for: working, localVariables: local, dynamicValues: .generated(self.environment.dynamicVariables))
            let resolvedRequest = prepared.request
            let authOwner = self.oauth2Owner(for: working)
            let control = StreamControl()
            let requestDefaults = self.preferences.requestDefaults
            var context = SendContext(
                missingVariables: prepared.missingVariables,
                cookies: prepared.cookies,
                captureCookies: jar.enabled,
                signing: self.environment.authSigning,
                streamControl: control,
                transport: transport
            )
            context.requestDefaults = requestDefaults
            // Updates arrive in order on a background queue; the main queue keeps that order. The
            // send's task already holds `self`, and the observer lives only as long as the send.
            context.streamObserver = { update in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard self.sendTasks[requestId]?.token == token else { return }
                        self.applyStreamUpdate(update, for: requestId, control: control)
                    }
                }
            }
            let result: NetworkService.SendOutcome
            do {
                if case .custom(.oauth2(let oauth2)) = resolvedRequest.auth {
                    let token = try await self.oauth2TokenForSending(oauth2, owner: authOwner, keyedBy: prepared.oauth2TokenKey)
                    context.credentials.oauth2Token = token.value(for: oauth2)
                }
                result = await sender(resolvedRequest, context)
            } catch {
                result = .failed(NetworkService.SendFailure(.other, error, requestId: resolvedRequest.id))
            }
            // Cancelled or superseded: the send was abandoned, so it leaves no response, cookies
            // or history behind. `cancelRequest` has already cleared the loading state.
            guard self.isCurrentSend(requestId, token: token) else { return }

            var response = result.response
            // The finished stream keeps the live one's id, so the inspector's state carries over.
            if response.transcript != nil, let live = self.liveStreams[requestId] {
                response.id = live.responseId
            }
            // What was actually sent, signatures and generated values included; rebuilt for a
            // sender that doesn't report it.
            response.requestSnapshot = result.sentRequest ?? RequestSnapshot(
                method: resolvedRequest.method.rawValue,
                url: resolvedRequest.url,
                headers: NetworkService.shared.requestHeaders(for: resolvedRequest, defaults: requestDefaults, cookies: prepared.cookies),
                queryParams: resolvedRequest.queryParams,
                body: resolvedRequest.body
            )

            // Post-response scripts need a response; a send that failed outright has none.
            if let session, !chain.postResponse.isEmpty, result.failure == nil {
                let post = await session.run(
                    .postResponse,
                    levels: chain.postResponse,
                    response: response,
                    sentRequest: resolvedRequest,
                    refreshedVariables: self.scriptVariableState(for: request, local: local)
                )
                guard self.isCurrentSend(requestId, token: token) else { return }
                report.merge(post.report)
                self.applyScriptOutcome(post, workspaceId: request.workspaceId, into: &report, undoWith: undo)
            }
            if !report.isEmpty { response.scriptReport = report }

            // Capture any cookies the response set (including across redirects), now that the
            // exchange is kept.
            self.mergeCookies(result.setCookies, into: request.workspaceId)
            self.finishSend(request, response: response, trackedAs: requestId, onComplete: onComplete)
        }
        sendTasks[requestId] = (token, task)
        return task
    }

    /// How a send awaited through `sendRequestAndWait` ended.
    enum AwaitedSend {
        /// It finished, perhaps with a status-0 response, and was recorded.
        case finished(HTTPResponseModel)
        /// It was cancelled or replaced, so there's no response.
        case abandoned
        /// It never started, for this reason.
        case refused(String)
    }

    /// Sends a request and waits for it, for callers such as tools that need the response.
    ///
    /// `onComplete` alone can't end the wait, because cancelled and superseded sends never call
    /// it. Nor can the send's task: a replaced send's script or network call may take its time to
    /// notice. So the wait ends when the task does or when the send stops being the current one.
    /// A stream, which needn't ever end, is stopped once it's been open for `streamLimit`; anything
    /// still going at `overallLimit` is abandoned. Cancelling the caller cancels this send, but
    /// never a newer one of the same request.
    func sendRequestAndWait(
        _ requestId: UUID,
        undoWith undo: UndoRegistrar? = nil,
        streamLimit: Duration = .seconds(15),
        overallLimit: Duration = .seconds(300)
    ) async -> AwaitedSend {
        guard let request = requests[requestId] else {
            return .refused("No request with id \(requestId.uuidString).")
        }
        guard !request.isConnection else {
            return .refused("A WebSocket request is connected, not sent.")
        }
        guard !loadingRequests.contains(requestId) else {
            return .refused("This request is already being sent.")
        }

        var finished: HTTPResponseModel?
        let started = send(request, trackedAs: requestId, undoWith: undo) { [weak self] _, response in
            self?.responses[requestId] = response
            finished = response
        }
        guard let task = started else {
            return .refused("The request has no URL.")
        }

        let wait = OneTimeWait()
        var streamLimitTimer: Task<Void, Never>?
        let observer = observeSend(requestId) { [weak self] event in
            switch event {
            case .stoppedBeingCurrent:
                wait.finish()
            case .streamOpened:
                // It goes on to finish as a kept response, so the wait carries on for that.
                streamLimitTimer = Task { [weak self] in
                    try? await Task.sleep(for: streamLimit)
                    guard !Task.isCancelled, let self, self.isSend(task, of: requestId) else { return }
                    self.stopStream(requestId)
                }
            }
        }
        let overallLimitTimer = Task { [weak self] in
            try? await Task.sleep(for: overallLimit)
            guard !Task.isCancelled, let self, self.isSend(task, of: requestId) else { return }
            self.cancelRequest(requestId)
        }
        Task {
            await task.value
            wait.finish()
        }
        await withTaskCancellationHandler {
            await wait.value()
        } onCancel: {
            Task { @MainActor [weak self] in
                guard let self, self.isSend(task, of: requestId) else { return }
                self.cancelRequest(requestId)
            }
        }
        overallLimitTimer.cancel()
        streamLimitTimer?.cancel()
        sendObservers[requestId]?[observer] = nil
        if sendObservers[requestId]?.isEmpty == true { sendObservers[requestId] = nil }
        return finished.map(AwaitedSend.finished) ?? .abandoned
    }

    /// What happens to a send that `sendRequestAndWait` is waiting on.
    enum SendEvent {
        /// Its response started streaming.
        case streamOpened
        /// It finished, was cancelled or was replaced by a newer send of the same request.
        case stoppedBeingCurrent
    }

    /// Calls `body` for the current send of `requestId`; the returned id removes it.
    private func observeSend(_ requestId: UUID, _ body: @escaping (SendEvent) -> Void) -> UUID {
        let id = UUID()
        sendObservers[requestId, default: [:]][id] = body
        return id
    }

    /// Tells `sendRequestAndWait` a send's stream opened.
    func noteStreamOpened(_ requestId: UUID) {
        sendObservers[requestId]?.values.forEach { $0(.streamOpened) }
    }

    private func isSend(_ task: Task<Void, Never>, of requestId: UUID) -> Bool {
        sendTasks[requestId]?.task == task
    }

    private func isCurrentSend(_ requestId: UUID, token: UUID) -> Bool {
        !Task.isCancelled && sendTasks[requestId]?.token == token
    }

    /// What the pre-request phase leaves a send or connection with.
    enum PreRequestOutcome {
        /// Go ahead with the request as the scripts left it, and the values they set with
        /// `pm.variables.set`.
        case proceed(HTTPRequestModel, localVariables: [KeyValuePair])
        /// A script failed or skipped the request: the status-0 response to record, report included.
        case stopped(HTTPResponseModel)
        /// Cancelled or superseded while the scripts ran: nothing is recorded.
        case abandoned
    }

    /// Runs `chain`'s pre-request scripts on `request` as written and applies their variable writes
    /// and cookies, merging what they report into `report`. `isCurrent` tells it, once the scripts
    /// finish, whether the send or connection still wants the outcome. Shared by sends and
    /// connections (`AppState+Connections.swift`).
    func runPreRequestScripts(
        for request: HTTPRequestModel,
        chain: ScriptChain,
        session: ScriptSession?,
        report: inout ScriptReport,
        undoWith undo: UndoRegistrar?,
        isCurrent: () -> Bool
    ) async -> PreRequestOutcome {
        guard let session, !chain.preRequest.isEmpty else { return .proceed(request, localVariables: []) }
        let pre = await session.run(.preRequest, levels: chain.preRequest)
        // Cancelled or superseded: no writes, response or history.
        guard isCurrent() else { return .abandoned }
        report.merge(pre.report)
        applyScriptOutcome(pre, workspaceId: request.workspaceId, into: &report, undoWith: undo)
        if let failure = pre.failure {
            var response = HTTPResponseModel(statusCode: 0, statusText: "Pre-request script failed: \(failure.summary)", requestId: request.id)
            response.scriptReport = report
            return .stopped(response)
        }
        if pre.skipRequest {
            var response = HTTPResponseModel(statusCode: 0, statusText: "Skipped by a pre-request script", requestId: request.id)
            response.scriptReport = report
            return .stopped(response)
        }
        return .proceed(pre.request ?? request, localVariables: pre.localVariables)
    }

    /// Ends a send: clears its loading state and records it in history (with the request as the
    /// user wrote it, unresolved tokens included). A streamed response's transcript is cut to the
    /// history cap there; `onComplete` also gets the full response. Connections end here too.
    func finishSend(
        _ request: HTTPRequestModel,
        response: HTTPResponseModel,
        trackedAs requestId: UUID,
        onComplete: @escaping (HistoryEntry, HTTPResponseModel) -> Void
    ) {
        sendTasks.removeValue(forKey: requestId)
        loadingRequests.remove(requestId)
        liveStreams.removeValue(forKey: requestId)

        var recorded = response
        // Binary frames are kept as base64 text, so sealing history covers them like any text.
        recorded.transcript = response.transcript?.trimmed(to: .history).storingBinaryAsText()
        // Bodies kept for switching type back are editing state, not part of what was sent.
        var sent = request
        sent.inactiveBodies = []
        // A body sent as written (no variables, no script edits) is already in the entry's request.
        if recorded.requestSnapshot?.body == sent.body {
            recorded.requestSnapshot?.body = nil
        }
        let entry = HistoryEntry(request: sent, response: recorded)
        history.insert(entry, at: 0)
        let maxEntries = preferences.maxHistoryEntries
        if history.count > maxEntries {
            history = Array(history.prefix(maxEntries))
        }
        onComplete(entry, response)

        persistence.appendHistory(entry, keepingNewest: maxEntries)
    }

    /// Waits for history entries still being written, as quitting does.
    func waitForHistoryWrites() async {
        await persistence.waitForHistoryWrites()
    }

    func mergeCookies(_ cookies: [StoredCookie], into workspaceId: UUID) {
        // A request without a workspace has no jar to keep them in.
        guard hasWorkspace(workspaceId) else { return }
        let jar = cookieJar(for: workspaceId)
        guard jar.enabled, !cookies.isEmpty else { return }
        var updatedJar = jar
        updatedJar.merge(cookies)
        updatedJar.pruneExpired()
        if updatedJar != jar {
            cookieJars[workspaceId] = updatedJar
            scheduleSave()
        }
    }

    /// A script session for one send. `pm.sendRequest` goes through the same sender, outside
    /// history, with the jar's cookies and the sending request's settings; it doesn't resolve
    /// variables or apply inherited auth.
    func makeScriptSession(for request: HTTPRequestModel, transport: TransportOptions) -> ScriptSession {
        let jar = cookieJar(for: request.workspaceId)
        let scriptContext = SendContext(
            cookies: jarCookies(forWorkspace: request.workspaceId),
            captureCookies: jar.enabled,
            signing: environment.authSigning,
            transport: transport,
            requestDefaults: preferences.requestDefaults
        )
        let sender = self.environment.sender
        let workspace = workspaces.first { $0.id == request.workspaceId }
        let collectionName = workspace.flatMap { collectionPlacement(of: request.id, in: $0) }?.collection.name
        return environment.scriptRunner.makeSession(ScriptSession.Configuration(
            request: request,
            info: ScriptInfo(requestName: request.name, requestId: request.id.uuidString, collectionName: collectionName),
            variables: scriptVariableState(for: request),
            transport: { scriptRequest in await sender(scriptRequest, scriptContext) },
            timeout: ScriptPreferences.configuredTimeout()
        ))
    }

    /// Applies a phase's variable writes and `sendRequest` cookies, noting what couldn't be applied.
    func applyScriptOutcome(_ outcome: ScriptPhaseOutcome, workspaceId: UUID, into report: inout ScriptReport, undoWith undo: UndoRegistrar?) {
        for warning in applyScriptWrites(outcome.variableWrites, undoWith: undo) {
            report.appendNotice(warning)
        }
        mergeCookies(outcome.cookies, into: workspaceId)
    }

    /// Applies the Max History Entries setting straight away, in memory and on disk.
    func trimHistory() {
        let maxEntries = preferences.maxHistoryEntries
        if history.count > maxEntries {
            history = Array(history.prefix(maxEntries))
        }
        guard persistsChanges else { return }
        Task {
            do {
                try await self.storage.pruneHistory(keepingNewest: maxEntries)
            } catch {
                self.report("Couldn't trim history: \(error.localizedDescription)")
            }
        }
    }

    func deleteHistoryEntry(_ historyEntryId: UUID, undoWith undo: UndoRegistrar? = nil) {
        guard let index = history.firstIndex(where: { $0.id == historyEntryId }) else { return }
        let snapshot = history[index]
        removeHistoryEntry(historyEntryId)
        let generation = historyClearGeneration
        undo?.register("Delete History Entry", touching: [], undo: { [weak self] in
            // Clearing history is not undoable, so don't let an older delete resurrect an entry.
            guard let self, self.historyClearGeneration == generation,
                  !self.history.contains(where: { $0.id == historyEntryId }) else { return }
            let insertIdx = min(index, self.history.count)
            self.history.insert(snapshot, at: insertIdx)
            if self.persistsChanges {
                Task {
                    do {
                        try await self.storage.appendHistory(snapshot)
                    } catch {
                        self.report("Couldn't save history: \(error.localizedDescription)")
                    }
                }
            }
        }, redo: { [weak self] in
            self?.removeHistoryEntry(historyEntryId)
        })
    }

    private func removeHistoryEntry(_ historyEntryId: UUID) {
        guard let index = history.firstIndex(where: { $0.id == historyEntryId }) else { return }
        history.remove(at: index)
        if persistsChanges {
            Task {
                do {
                    try await self.storage.deleteHistoryEntry(id: historyEntryId)
                } catch {
                    self.report("Couldn't delete the history entry: \(error.localizedDescription)")
                }
            }
        }
    }

    /// Removes every history entry. Intentionally not undoable.
    func clearHistory() {
        history.removeAll()
        historyClearGeneration += 1
        guard persistsChanges else { return }
        Task {
            do {
                try await self.storage.clearHistory()
            } catch {
                self.report("Couldn't clear history: \(error.localizedDescription)")
            }
        }
    }

    /// Abandons a send: no response, cookies or history. `stopStream` ends a stream and keeps it.
    func cancelRequest(_ requestId: UUID) {
        sendTasks.removeValue(forKey: requestId)?.task.cancel()
        loadingRequests.remove(requestId)
        liveStreams.removeValue(forKey: requestId)
    }

    // MARK: - Persistence

    /// Saves after a 500 ms pause in edits.
    func scheduleSave() {
        persistence.scheduleSave()
    }

    /// Saves now rather than after the debounce, cancelling one that's pending. For tests, for
    /// quitting, and for anything that must be on disk before it goes on. Returns once what's in
    /// memory now is written, after any save already writing.
    func saveNow() async {
        await persistence.saveNow()
    }

    /// Everything quitting must finish: connections closed and recorded, pending edits saved,
    /// history written. `RelayAppDelegate` bounds how long it may take.
    func prepareForTermination() async {
        await closeAllConnectionsForTermination()
        // A save before the load finished would replace what's on disk with an empty state.
        if persistsChanges, hasLoadedFromDisk {
            await saveNow()
        }
        await waitForHistoryWrites()
    }

    var persistedAppState: StorageService.PersistedAppState {
        StorageService.PersistedAppState(
            lastWorkspaceId: lastActiveWorkspaceId,
            draftOrder: draftIds,
            activeEnvironmentIds: persistedActiveEnvironmentIds,
            workspaceOrder: workspaces.map(\.id),
            workspaceFolders: persistedWorkspaceFolders,
            specURLChecks: specURLChecks.isEmpty ? nil : Dictionary(uniqueKeysWithValues: specURLChecks.map { ($0.key.uuidString, $0.value) }),
            specFiles: specFileRecords.isEmpty ? nil : Dictionary(uniqueKeysWithValues: specFileRecords.map { ($0.key.uuidString, $0.value) })
        )
    }

    /// The active environments worth writing: entries for workspaces and environments that still
    /// exist. Deleted ones stay in memory so undo can restore the selection.
    private var persistedActiveEnvironmentIds: [String: String] {
        var result: [String: String] = [:]
        for (workspaceId, environmentId) in activeEnvironmentIds {
            guard let workspace = workspaces.first(where: { $0.id == workspaceId }),
                  workspace.environments.contains(where: { $0.id == environmentId }) else { continue }
            result[workspaceId.uuidString] = environmentId.uuidString
        }
        return result
    }

    nonisolated static func activeEnvironmentIds(from persisted: [String: String]?) -> [UUID: UUID] {
        var result: [UUID: UUID] = [:]
        for (workspaceId, environmentId) in persisted ?? [:] {
            guard let workspaceId = UUID(uuidString: workspaceId),
                  let environmentId = UUID(uuidString: environmentId) else { continue }
            result[workspaceId] = environmentId
        }
        return result
    }

    /// Saves `app-state.json` straight away, without the debounce or the rest of a save: for
    /// selection state such as the active environment, which no other save may be pending for.
    func saveAppStateOnly() {
        persistence.saveAppStateOnly()
    }

    // MARK: - Reporting

    /// Shows a failure in the main windows' notice (`AppNoticeView`). A persistent one stays
    /// until it's dismissed or replaced.
    func report(_ message: String, persistent: Bool = false) {
        NSLog("[Relay] \(message)")
        notice = .failure(message, persistent: persistent)
    }

    /// Shows a save failure until a later save succeeds: what's in memory isn't on disk.
    func reportSaveFailure(_ message: String) {
        if let notice, notice.id == saveFailureNoticeId, notice.message == message { return }
        report(message, persistent: true)
        saveFailureNoticeId = notice?.id
    }

    func clearSaveFailure() {
        guard let id = saveFailureNoticeId else { return }
        if notice?.id == id { notice = nil }
        saveFailureNoticeId = nil
    }
}
