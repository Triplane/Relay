import Foundation

/// Writes `AppState` to disk: debounced (`scheduleSave`), one save at a time, only what changed
/// since the last write (`SaveBaseline`), and never over what the load couldn't read
/// (`SavePruning`). History entries are appended here too, so quitting can wait for them.
/// `AppState` owns it and forwards to it; nothing else holds one.
final class PersistenceController {
    /// What a save writes: only the app state (`saveAppStateOnly`), or everything that changed.
    enum SaveScope: Int, Comparable {
        case appState, everything
        static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    let storage: StorageService
    /// Whether anything is written. Tests turn this off so a debounced save can never prune the
    /// real user data that lives alongside the test host.
    let isEnabled: Bool
    /// What saves may write and delete, given what the load could and couldn't read. The load
    /// sets it.
    var pruning = SavePruning()
    weak var appState: AppState?

    private var debounce: Task<Void, Never>?
    /// The save writing now, if any, and the save to run after it (`run`).
    private var running: Task<Void, Never>?
    private var pending: SaveScope?
    /// What the last save wrote, so the next writes only what changed.
    private var baseline = SaveBaseline()
    /// History entries being written, so quitting can wait for them.
    private var historyWrites: [UUID: Task<Void, Never>] = [:]

    init(storage: StorageService, isEnabled: Bool) {
        self.storage = storage
        self.isEnabled = isEnabled
    }

    // MARK: - Scheduling

    /// Saves after a 500 ms pause in edits.
    func scheduleSave() {
        guard isEnabled else { return }
        debounce?.cancel()
        debounce = Task {
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            await run(.everything)
        }
    }

    /// Saves now rather than after the debounce, cancelling one that's pending. Returns once
    /// what's in memory now is written, after any save already writing.
    func saveNow() async {
        debounce?.cancel()
        debounce = nil
        await run(.everything)
    }

    /// Saves `app-state.json` straight away, without the debounce or the rest of a save.
    func saveAppStateOnly() {
        // Before the load finishes, this would overwrite the saved draft order with an empty one.
        guard isEnabled, appState?.hasLoadedFromDisk == true else { return }
        Task { await run(.appState) }
    }

    /// Runs saves one at a time. A request made while a save is writing is folded into the save
    /// after it, which the running task performs before it finishes, so a burst of requests costs
    /// at most one more save and every caller returns only once its state is on disk.
    private func run(_ scope: SaveScope) async {
        pending = max(pending ?? scope, scope)
        if let running {
            await running.value
            return
        }
        let save = Task {
            while let scope = self.pending {
                self.pending = nil
                switch scope {
                case .appState: await self.performAppStateSave()
                case .everything: await self.performSave()
                }
            }
            self.running = nil
        }
        running = save
        await save.value
    }

    // MARK: - Saving

    /// Writes what changed since the last save, then deletes what's gone.
    private func performSave() async {
        guard let appState else { return }
        let storage = self.storage
        var reloads: [UUID] = []
        var failures: [String] = []
        // The ids as the writes saw them. Pruning keeps these as well as any added while it was
        // writing, so a request moving between a collection and drafts mid-save is always on
        // disk somewhere.
        let savedWorkspaceIds = Set(appState.workspaces.map(\.id))
        let savedDraftIds = Set(appState.draftIds)

        // Write everything first and only then delete stale files.
        for id in appState.workspaces.map(\.id) {
            guard let workspace = appState.workspace(withId: id), let root = appState.saveRoot(for: id) else { continue }
            let state = SaveBaseline.WorkspaceState(
                workspace: workspace,
                requests: workspace.collections.flatMap { $0.items.requestIds() }.compactMap { appState.requests[$0] },
                root: root,
                isRelayStored: appState.workspaceFolders[id] == nil,
                generation: appState.loadedGenerations[id] ?? 0
            )
            guard baseline.workspaces[id] != state else { continue }
            do {
                let result = try await storage.workspaceFolders.save(
                    workspace,
                    requests: appState.requests,
                    newRoot: root,
                    isRelayStored: state.isRelayStored,
                    generation: state.generation
                )
                switch result {
                case .saved, .unchanged: baseline.workspaces[id] = state
                case .changedOnDisk: reloads.append(id)
                case .skipped: break
                }
            } catch {
                failures.append("Couldn't save \(workspace.name): \(error.localizedDescription)")
            }
        }

        do {
            for draftId in appState.draftIds {
                guard let draft = appState.requests[draftId], baseline.drafts[draftId] != draft else { continue }
                try await storage.saveDraft(draft)
                baseline.drafts[draftId] = draft
            }

            // Save cookie jars for existing workspaces, never over one the load couldn't read.
            for jar in appState.cookieJars.values
            where savedWorkspaceIds.contains(jar.workspaceId) && pruning.writesCookieJar(forWorkspace: jar.workspaceId)
                && baseline.cookieJars[jar.workspaceId] != jar {
                try await storage.saveCookieJar(jar)
                baseline.cookieJars[jar.workspaceId] = jar
            }

            try await saveAppStateIfChanged(appState)
            let globals = appState.globals
            if pruning.globalsLoaded, baseline.globals != globals {
                try await storage.saveGlobals(globals)
                baseline.globals = globals
            }
            let tokens = appState.oauth2Tokens.stored
            if baseline.oauth2Tokens != tokens {
                try await storage.saveOAuth2Tokens(tokens)
                baseline.oauth2Tokens = tokens
            }
            let approvals = appState.scriptApprovals.persisted
            if baseline.scriptApprovals != approvals {
                try await storage.saveScriptApprovals(approvals)
                baseline.scriptApprovals = approvals
            }

            // A Relay-stored workspace that's gone takes its files with it; a folder of the user's
            // is only forgotten.
            if pruning.deletesWorkspaces {
                for (id, isRelayStored) in await storage.workspaceFolders.trackedWorkspaces() where !appState.hasWorkspace(id) {
                    if isRelayStored {
                        await storage.workspaceFolders.deleteRelayStored(id)
                    } else {
                        await storage.workspaceFolders.forget(id)
                    }
                    baseline.workspaces[id] = nil
                }
            }
            let keptDraftIds = savedDraftIds.union(appState.draftIds)
            for id in pruning.draftIdsToDelete(onDisk: try await storage.draftIds(), inMemory: keptDraftIds) {
                try? await storage.deleteDraft(id: id)
                baseline.drafts[id] = nil
            }
            let keptWorkspaceIds = savedWorkspaceIds.union(appState.workspaces.map(\.id))
            for jarId in try await storage.cookieJarIds() where !pruning.keepsCookieJar(forWorkspace: jarId, inMemory: keptWorkspaceIds) {
                try? await storage.deleteCookieJar(id: jarId)
                baseline.cookieJars[jarId] = nil
            }
            for orphanId in appState.cookieJars.keys where !keptWorkspaceIds.contains(orphanId) {
                appState.cookieJars.removeValue(forKey: orphanId)
            }
        } catch {
            failures.append("Couldn't save: \(error.localizedDescription)")
        }

        if let failure = failures.first {
            appState.reportSaveFailure(failures.count > 1 ? "\(failure) (and \(failures.count - 1) more)" : failure)
        } else {
            appState.clearSaveFailure()
        }

        // Something outside Relay changed a file this save would have replaced: what's on disk wins.
        for id in reloads {
            await appState.reloadWorkspace(id)
        }
    }

    /// `saveAppStateOnly`'s save: just `app-state.json`, if it changed.
    private func performAppStateSave() async {
        guard let appState else { return }
        do {
            try await saveAppStateIfChanged(appState)
        } catch {
            appState.reportSaveFailure("Couldn't save: \(error.localizedDescription)")
        }
    }

    private func saveAppStateIfChanged(_ appState: AppState) async throws {
        let state = appState.persistedAppState
        guard pruning.savesAppState, baseline.appState != state else { return }
        try await storage.saveAppState(state)
        baseline.appState = state
    }

    // MARK: - History

    /// Appends a history entry in the background, reporting a failure to the main windows.
    func appendHistory(_ entry: HistoryEntry, keepingNewest maxEntries: Int) {
        guard isEnabled else { return }
        let writeId = UUID()
        historyWrites[writeId] = Task {
            do {
                try await self.storage.appendHistory(entry, keepingNewest: maxEntries)
            } catch {
                self.appState?.report("Couldn't save history: \(error.localizedDescription)")
            }
            self.historyWrites[writeId] = nil
        }
    }

    /// Waits for history entries still being written, as quitting does.
    func waitForHistoryWrites() async {
        for write in Array(historyWrites.values) {
            await write.value
        }
    }
}
