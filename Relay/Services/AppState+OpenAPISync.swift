import Foundation

/// A spec URL this Mac has fetched for a collection: what background checks may contact, with the
/// validators for a conditional GET and the digest of what came back. Per Mac, in `app-state.json`
/// (`AppState.specURLChecks`), because `collection.json` can come from anyone through Git and Relay
/// shouldn't contact a host the user never chose.
nonisolated struct SpecURLCheck: Codable, Hashable, Sendable {
    var url: String
    var etag: String?
    var lastModified: String?
    /// SHA-256 of the text last fetched (`SpecSource.digest(ofSpecText:)`); nil until fetched, as
    /// for a URL typed in Collection Settings.
    var digest: String?
    var checkedAt: Date?

    init(url: String, etag: String? = nil, lastModified: String? = nil, digest: String? = nil, checkedAt: Date? = nil) {
        self.url = url
        self.etag = etag
        self.lastModified = lastModified
        self.digest = digest
        self.checkedAt = checkedAt
    }
}

/// Downloads a spec: conditionally when given an `ETag` or `Last-Modified`, when a 304 comes back
/// without text. `AppState.Environment.specFetcher`; tests answer for the network.
typealias SpecFetching = @Sendable (_ url: URL, _ etag: String?, _ lastModified: String?) async throws -> ImportLoader.FetchedText

/// Settings → Network's Check Linked Specs for Updates.
nonisolated enum SpecUpdatePreferences {
    static let checksInBackgroundKey = "checkLinkedSpecsForUpdates"

    static func checksInBackground(in defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: checksInBackgroundKey) as? Bool ?? true
    }
}

/// What the sidebar shows at the end of a collection's row.
nonisolated enum SpecUpdateBadge: Equatable, Sendable {
    case hidden
    /// The linked spec changed, or this Mac has never fetched its URL.
    case available
    case fetching
}

/// An update applied (or found unnecessary), with the spec it came from, so the summary sheet can
/// reset kept requests without reading the spec again.
struct SpecUpdate: Identifiable, Equatable {
    let id = UUID()
    var collectionId: UUID
    var report: OpenAPISyncReport
    var spec: ImportResult

    static func == (lhs: SpecUpdate, rhs: SpecUpdate) -> Bool { lhs.id == rhs.id }
}

/// How fetching or reading a spec went.
enum SpecUpdateOutcome {
    case updated(SpecUpdate)
    case upToDate(String)
    case failed(String)
}

/// Updating collections from the OpenAPI specs they were imported from: applying an update or a
/// reset as one undo step, linking a collection to a spec URL, and checking linked URLs.
///
/// The rules are `OpenAPISync`'s; this applies them.
extension AppState {
    /// How long a background check waits before contacting the same URL again.
    static let specCheckSpacing: TimeInterval = 15 * 60

    // MARK: - Lookup

    /// The workspace holding a collection, with the collection.
    func collectionPlacement(_ collectionId: UUID) -> (workspace: Workspace, collection: Collection)? {
        for workspace in workspaces {
            if let collection = workspace.collections.first(where: { $0.id == collectionId }) {
                return (workspace, collection)
            }
        }
        return nil
    }

    /// Whether any request in the collection came from an OpenAPI import (`origin`), which is when
    /// it can be updated from a spec.
    func hasImportedRequests(_ collectionId: UUID) -> Bool {
        guard let collection = collectionPlacement(collectionId)?.collection else { return false }
        return collection.items.requestIds().contains { requests[$0]?.origin != nil }
    }

    /// The collection holding a request, if it's in one.
    func collectionId(containing requestId: UUID) -> UUID? {
        locateItem(requestId)?.collectionId
    }

    // MARK: - Updating

    /// Updates a collection from a fresh import of its spec, as one undo step whose redo replays the
    /// same snapshot and ids. `link` points the collection at the spec's URL or file from now on;
    /// nil leaves its link alone. Returns nil when the collection is gone or its workspace is
    /// read-only or unavailable.
    ///
    /// When the spec's digest is the one last applied, nothing changes (bar a new link) and the
    /// report says it's up to date.
    @discardableResult
    func updateCollection(
        _ collectionId: UUID,
        from spec: ImportResult,
        link: OpenAPISync.SpecLink? = nil,
        undoWith undo: UndoRegistrar? = nil
    ) -> OpenAPISyncReport? {
        guard let (workspace, collection) = collectionPlacement(collectionId),
              !isWorkspaceReadOnly(workspace.id) else { return nil }

        if let digest = spec.specDigest, collection.source?.digest == digest {
            if let link, var source = collection.source {
                link.apply(to: &source)
                if source != collection.source {
                    setSpecSourceValue(of: collectionId, to: source, actionName: "Link Spec", undoWith: undo)
                }
            }
            if case .path = link { restartSpecFileWatching() }
            var report = OpenAPISyncReport(collectionName: collection.name)
            report.wasUpToDate = true
            return report
        }

        let collectionRequests = Dictionary(uniqueKeysWithValues: collection.items.requestIds().compactMap { requests[$0] }.map { ($0.id, $0) })
        let outcome = OpenAPISync.apply(
            spec,
            to: collection,
            requests: collectionRequests,
            specDigest: spec.specDigest,
            link: link,
            context: syncContext(for: collection, in: workspace)
        )

        var changed = outcome.changedRequests
        for id in changed.keys { changed[id]?.workspaceId = workspace.id }
        let added = Set(changed.keys).subtracting(collectionRequests.keys)
        let removed = Set(outcome.deletedRequestIds)
        let previousRequests = Array(changed.keys.compactMap { collectionRequests[$0] } + removed.compactMap { collectionRequests[$0] })
        let previousResponses = removed.reduce(into: [UUID: HTTPResponseModel]()) { $0[$1] = responses[$1] }
        let updatedRequests = Array(changed.values)
        let updatedCollection = outcome.collection

        applyCollectionSnapshot(updatedCollection, in: workspace.id, upserting: updatedRequests, removing: removed)
        undo?.register("Update from OpenAPI Spec", touching: [workspace.id], undo: { [weak self] in
            guard let self else { return }
            self.applyCollectionSnapshot(collection, in: workspace.id, upserting: previousRequests, removing: added)
            for (id, response) in previousResponses where self.requests[id] != nil {
                self.responses[id] = response
            }
        }, redo: { [weak self] in
            self?.applyCollectionSnapshot(updatedCollection, in: workspace.id, upserting: updatedRequests, removing: removed)
        })
        if case .path = link { restartSpecFileWatching() }
        return outcome.report
    }

    /// What updating a collection from `spec` would do, without doing it: each request it would
    /// add or change, with the version it replaces (nil for one it adds). For the Agent's
    /// credentials check. Nil when the collection is gone.
    func previewCollectionUpdate(_ collectionId: UUID, from spec: ImportResult) -> [(before: HTTPRequestModel?, after: HTTPRequestModel)]? {
        guard let (workspace, collection) = collectionPlacement(collectionId) else { return nil }
        if let digest = spec.specDigest, collection.source?.digest == digest { return [] }
        let collectionRequests = Dictionary(uniqueKeysWithValues: collection.items.requestIds().compactMap { requests[$0] }.map { ($0.id, $0) })
        let outcome = OpenAPISync.apply(
            spec,
            to: collection,
            requests: collectionRequests,
            specDigest: spec.specDigest,
            context: syncContext(for: collection, in: workspace)
        )
        return outcome.changedRequests.values.map { (collectionRequests[$0.id], $0) }
    }

    /// Gives each request the spec's version of its spec-owned fields and a fresh digest, keeping
    /// its settings, scripts and place: one undo step. Requests the spec has no version of, or in a
    /// read-only workspace, are skipped. Returns the ids reset.
    @discardableResult
    func resetRequestsToSpec(_ ids: [UUID], from spec: ImportResult, undoWith undo: UndoRegistrar? = nil) -> [UUID] {
        var before: [HTTPRequestModel] = []
        var after: [HTTPRequestModel] = []
        for id in ids {
            guard let request = requests[id], !isRequestReadOnly(id),
                  let reset = OpenAPISync.reset(request, to: spec) else { continue }
            before.append(request)
            after.append(reset)
        }
        guard !after.isEmpty else { return [] }
        let scope = Set(after.flatMap { undoScope(ofRequest: $0.id) })
        applyRequests(after)
        undo?.register(after.count == 1 ? "Reset to Spec" : "Reset All to Spec", touching: scope, undo: { [weak self] in
            self?.applyRequests(before)
        }, redo: { [weak self] in
            self?.applyRequests(after)
        })
        return after.map(\.id)
    }

    /// What `OpenAPISync` needs to know about the collection's surroundings.
    private func syncContext(for collection: Collection, in workspace: Workspace) -> OpenAPISync.Context {
        var inheritedKeys = Set(workspace.variables.filter { !$0.key.isEmpty }.map(\.key))
        for environment in workspace.environments {
            inheritedKeys.formUnion(environment.variables.filter { !$0.key.isEmpty }.map(\.key))
        }
        let baseURLRows = (activeEnvironment(in: workspace)?.variables ?? []) + workspace.variables
        let collectionIds = Set(collection.items.requestIds() + collection.items.folderIds() + [collection.id])
        var taken = Set(requests.keys)
        for other in workspaces.flatMap(\.collections) where other.id != collection.id {
            taken.insert(other.id)
            taken.formUnion(other.items.folderIds())
        }
        return OpenAPISync.Context(
            inheritedVariableKeys: inheritedKeys,
            inheritedBaseURL: baseURLRows.first { $0.enabled && $0.key == OpenAPIImporter.baseURLVariable }?.value,
            inheritedAuth: workspace.auth,
            takenIds: taken.subtracting(collectionIds)
        )
    }

    /// Puts a collection and its requests in place without registering undo.
    private func applyCollectionSnapshot(_ collection: Collection, in workspaceId: UUID, upserting changed: [HTTPRequestModel], removing removedIds: Set<UUID>) {
        guard let wIdx = workspaces.firstIndex(where: { $0.id == workspaceId }),
              let cIdx = workspaces[wIdx].collections.firstIndex(where: { $0.id == collection.id }) else { return }
        for id in removedIds {
            requests.removeValue(forKey: id)
            responses.removeValue(forKey: id)
        }
        for request in changed {
            requests[request.id] = request
        }
        workspaces[wIdx].collections[cIdx] = collection
        scheduleSave()
    }

    private func applyRequests(_ changed: [HTTPRequestModel]) {
        for request in changed where requests[request.id] != nil {
            requests[request.id] = request
        }
        scheduleSave()
    }

    // MARK: - Linking

    /// Why a spec source can't be set.
    enum SpecSourceError: Error, Equatable {
        case refused(SpecURLPolicy.Refusal)
        case readOnly

        var message: String {
            switch self {
            case .refused(let refusal): refusal.message
            case .readOnly: WorkspaceFolderError.readOnly.message
            }
        }
    }

    /// Points a collection at a spec URL (Collection Settings' Spec card): one undo step. Applies
    /// nothing; the URL counts as one this Mac chose, so it's checked on the next trigger. An empty
    /// URL detaches.
    @discardableResult
    func setSpecURL(of collectionId: UUID, to text: String, undoWith undo: UndoRegistrar? = nil) -> Result<Void, SpecSourceError> {
        guard let (workspace, collection) = collectionPlacement(collectionId) else { return .success(()) }
        guard !isWorkspaceReadOnly(workspace.id) else { return .failure(.readOnly) }
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            detachFromSpec(collectionId, undoWith: undo)
            return .success(())
        }
        let url: String
        switch SpecURLPolicy.linkableURL(text) {
        case .success(let linked): url = linked
        case .failure(let refusal): return .failure(.refused(refusal))
        }
        var source = collection.source ?? SpecSource(digest: "")
        OpenAPISync.SpecLink.url(url).apply(to: &source)
        guard source != collection.source else { return .success(()) }

        if specURLChecks[collectionId]?.url != url {
            specURLChecks[collectionId] = SpecURLCheck(url: url)
            saveAppStateOnly()
        }
        forgetSpecFile(of: collectionId)
        setSpecSourceValue(of: collectionId, to: source, actionName: "Change Spec URL", undoWith: undo)
        return .success(())
    }

    /// Stops a collection following its spec's URL or file. Its digest and its requests' origins
    /// stay, so Update > From OpenAPI Spec… still works: one undo step.
    func detachFromSpec(_ collectionId: UUID, undoWith undo: UndoRegistrar? = nil) {
        guard let (workspace, collection) = collectionPlacement(collectionId),
              !isWorkspaceReadOnly(workspace.id), var source = collection.source, source.isLinked else { return }
        source.url = nil
        source.path = nil
        let check = specURLChecks.removeValue(forKey: collectionId)
        let fileRecord = specFileRecords[collectionId]
        forgetSpecFile(of: collectionId)
        saveAppStateOnly()
        applySpecSource(of: collectionId, to: source)
        undo?.register("Detach from Spec", touching: [workspace.id], undo: { [weak self] in
            guard let self else { return }
            if let check { self.specURLChecks[collectionId] = check }
            if let fileRecord { self.specFileRecords[collectionId] = fileRecord }
            self.saveAppStateOnly()
            self.applySpecSource(of: collectionId, to: collection.source)
            self.restartSpecFileWatching()
        }, redo: { [weak self] in
            guard let self else { return }
            self.specURLChecks.removeValue(forKey: collectionId)
            self.forgetSpecFile(of: collectionId)
            self.saveAppStateOnly()
            self.applySpecSource(of: collectionId, to: source)
        })
    }

    func setSpecSourceValue(of collectionId: UUID, to source: SpecSource?, actionName: String, undoWith undo: UndoRegistrar?) {
        guard let (workspace, collection) = collectionPlacement(collectionId) else { return }
        let previous = collection.source
        applySpecSource(of: collectionId, to: source)
        undo?.register(actionName, touching: [workspace.id], undo: { [weak self] in
            self?.applySpecSource(of: collectionId, to: previous)
        }, redo: { [weak self] in
            self?.applySpecSource(of: collectionId, to: source)
        })
    }

    private func applySpecSource(of collectionId: UUID, to source: SpecSource?) {
        for wIdx in workspaces.indices {
            if let cIdx = workspaces[wIdx].collections.firstIndex(where: { $0.id == collectionId }) {
                workspaces[wIdx].collections[cIdx].source = source
                scheduleSave()
                return
            }
        }
    }

    // MARK: - Badge

    /// What the sidebar's collection row shows: Update when the collection has a spec URL and a
    /// check found the spec changed or this Mac has never fetched that URL for it; a spinner while
    /// fetching. Hidden in read-only and unavailable workspaces.
    func specUpdateBadge(for collection: Collection, in workspaceId: UUID) -> SpecUpdateBadge {
        guard let url = collection.source?.url, !isWorkspaceReadOnly(workspaceId) else { return .hidden }
        if specFetches.contains(collection.id) { return .fetching }
        guard let check = specURLChecks[collection.id], check.url == url, let fetched = check.digest else { return .available }
        return fetched == collection.source?.digest ? .hidden : .available
    }

    /// Every collection's badge in a workspace, for the sidebar's snapshot (only those not hidden).
    func specUpdateBadges(in workspace: Workspace) -> [UUID: SpecUpdateBadge] {
        var result: [UUID: SpecUpdateBadge] = [:]
        for collection in workspace.collections {
            let badge = specUpdateBadge(for: collection, in: workspace.id)
            if badge != .hidden { result[collection.id] = badge }
        }
        return result
    }

    // MARK: - Fetching

    /// Fetches a collection's spec URL and updates the collection from it, as one undo step (the
    /// badge, Update > From URL and Reset to Spec). The fetch counts as this Mac choosing the URL.
    func updateCollectionFromSpecURL(_ collectionId: UUID, undoWith undo: UndoRegistrar? = nil) async -> SpecUpdateOutcome {
        guard let (workspace, collection) = collectionPlacement(collectionId),
              let urlText = collection.source?.url, let url = URL(string: urlText) else {
            return .failed("This collection isn't linked to a spec URL.")
        }
        guard !isWorkspaceReadOnly(workspace.id) else { return .failed(WorkspaceFolderError.readOnly.message) }
        guard !specFetches.contains(collectionId) else { return .failed("This collection is already updating.") }

        specFetches.insert(collectionId)
        defer { specFetches.remove(collectionId) }
        let fetched: ImportLoader.FetchedText
        do {
            fetched = try await environment.specFetcher(url, nil, nil)
        } catch {
            return .failed("Couldn't update \(collection.name): \(error.localizedDescription)")
        }
        guard let text = fetched.text else { return .failed("Couldn't update \(collection.name): the server sent no spec.") }
        let digest = SpecSource.digest(ofSpecText: text)
        recordSpecFetch(collectionId, url: urlText, fetched: fetched, digest: digest)

        return await applySpecText(text, sourceURL: url, digest: digest, to: collectionId, link: nil, undoWith: undo)
    }

    /// Parses a spec off the main actor and updates the collection from it, unless its digest is
    /// the one last applied.
    func applySpecText(_ text: String, sourceURL: URL?, digest: String, to collectionId: UUID, link: OpenAPISync.SpecLink?, undoWith undo: UndoRegistrar?) async -> SpecUpdateOutcome {
        guard let (_, collection) = collectionPlacement(collectionId) else { return .failed("The collection no longer exists.") }
        if collection.source?.digest == digest {
            return .upToDate("\(collection.name) is up to date.")
        }
        let spec: ImportResult
        do {
            spec = try await Task.detached(priority: .userInitiated) {
                try OpenAPIImporter.importSpec(text, sourceURL: sourceURL)
            }.value
        } catch {
            return .failed("Couldn't update \(collection.name): \(error.localizedDescription)")
        }
        guard let report = updateCollection(collectionId, from: spec, link: link, undoWith: undo) else {
            return .failed(WorkspaceFolderError.readOnly.message)
        }
        if report.wasUpToDate { return .upToDate(report.summary) }
        return .updated(SpecUpdate(collectionId: collectionId, report: report, spec: spec))
    }

    /// Check for Updates: fetches the spec URL like a background check, ignoring the spacing, and
    /// only sets the badge. The notice says whether the spec changed.
    func checkSpecForUpdates(_ collectionId: UUID) async {
        guard let (_, collection) = collectionPlacement(collectionId), let urlText = collection.source?.url else { return }
        switch await checkSpecURL(collectionId, url: urlText, conditional: false) {
        case .success(let digest):
            if digest == collection.source?.digest {
                notice = AppNotice(message: "\(collection.name) is up to date.", systemImage: "checkmark.circle")
            } else {
                notice = AppNotice(message: "The spec for \(collection.name) changed.", systemImage: "arrow.triangle.2.circlepath")
            }
        case .failure(let error):
            report("Couldn't check \(collection.name) for updates: \(error.localizedDescription)")
        }
    }

    /// Background checks for a workspace's linked spec URLs: when a window first shows it and when
    /// Relay becomes active. Only URLs this Mac has fetched for the collection, at most once every
    /// `specCheckSpacing` per URL; failures are silent and nothing is ever applied.
    func checkLinkedSpecsInBackground(in workspaceId: UUID?) {
        guard preferences.checksSpecsInBackground, let workspaceId,
              let workspace = workspace(withId: workspaceId), !isWorkspaceReadOnly(workspaceId) else { return }
        let now = environment.now()
        for collection in workspace.collections {
            guard let url = collection.source?.url, let check = specURLChecks[collection.id], check.url == url,
                  !specFetches.contains(collection.id) else { continue }
            if let checkedAt = check.checkedAt, now.timeIntervalSince(checkedAt) < Self.specCheckSpacing { continue }
            Task { [weak self] in
                _ = await self?.checkSpecURL(collection.id, url: url, conditional: true)
            }
        }
    }

    /// Fetches a spec URL and records what came back, returning the digest of the spec now there.
    /// `conditional` sends the record's validators, and a 304 keeps the digest last fetched.
    @discardableResult
    func checkSpecURL(_ collectionId: UUID, url urlText: String, conditional: Bool) async -> Result<String, Error> {
        guard let url = URL(string: urlText) else { return .failure(ImportError.invalid("Enter an http or https URL.")) }
        let record = specURLChecks[collectionId].flatMap { $0.url == urlText ? $0 : nil }
        let sendsValidators = conditional && record?.digest != nil
        specFetches.insert(collectionId)
        defer { specFetches.remove(collectionId) }
        do {
            let fetched = try await environment.specFetcher(url, sendsValidators ? record?.etag : nil, sendsValidators ? record?.lastModified : nil)
            let digest: String
            if let text = fetched.text {
                digest = SpecSource.digest(ofSpecText: text)
            } else if let previous = record?.digest {
                digest = previous
            } else {
                return .failure(ImportError.invalid("The server sent no spec."))
            }
            recordSpecFetch(collectionId, url: urlText, fetched: fetched, digest: digest)
            return .success(digest)
        } catch {
            return .failure(error)
        }
    }

    /// Notes that this Mac fetched `url` for the collection.
    func recordSpecFetch(_ collectionId: UUID, url: String, fetched: ImportLoader.FetchedText, digest: String) {
        let previous = specURLChecks[collectionId].flatMap { $0.url == url ? $0 : nil }
        specURLChecks[collectionId] = SpecURLCheck(
            url: url,
            etag: fetched.etag ?? (fetched.text == nil ? previous?.etag : nil),
            lastModified: fetched.lastModified ?? (fetched.text == nil ? previous?.lastModified : nil),
            digest: digest,
            checkedAt: environment.now()
        )
        saveAppStateOnly()
    }

    /// After an import or update from a URL in a window: the URL counts as one this Mac chose.
    func recordSpecImport(_ collectionId: UUID, from spec: ImportResult) {
        guard let url = SpecURLPolicy.link(for: spec.sourceURL), let digest = spec.specDigest,
              collectionPlacement(collectionId)?.collection.source?.url == url else { return }
        recordSpecFetch(collectionId, url: url, fetched: ImportLoader.FetchedText(), digest: digest)
    }

    // MARK: - Loading

    /// Reads the per-Mac spec records saved in `app-state.json`, dropping those for collections
    /// that no longer exist (unless a workspace couldn't be read, whose collections are unknown).
    func loadSpecRecords(urlChecks: [String: SpecURLCheck]?, files: [String: SpecFileRecord]?) {
        let known = Set(workspaces.flatMap(\.collections).map(\.id))
        let prunes = unavailableWorkspaces.isEmpty
        func ids<Value>(_ persisted: [String: Value]?) -> [UUID: Value] {
            var result: [UUID: Value] = [:]
            for (key, value) in persisted ?? [:] {
                guard let id = UUID(uuidString: key), !prunes || known.contains(id) else { continue }
                result[id] = value
            }
            return result
        }
        specURLChecks = ids(urlChecks)
        specFileRecords = ids(files)
    }
}
