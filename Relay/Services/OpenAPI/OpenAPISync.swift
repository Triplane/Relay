import Foundation

/// What an update from an OpenAPI spec did to a collection, for the notice and the summary sheet.
nonisolated struct OpenAPISyncReport: Hashable, Sendable {
    /// A request the update added, changed, deleted or kept.
    struct Item: Hashable, Sendable, Identifiable {
        /// The request's id in the collection (for a deleted one, the id it had).
        var id: UUID
        var name: String
        var method: HTTPMethod
        /// Its operation key, such as `GET /pets/{}`.
        var operation: String

        init(_ request: HTTPRequestModel, operation: String? = nil) {
            id = request.id
            name = request.sidebarTitle(isDraft: false)
            method = request.method
            self.operation = operation ?? request.origin?.operation ?? ""
        }
    }

    var collectionName = ""
    var added: [Item] = []
    var updated: [Item] = []
    var deleted: [Item] = []
    /// Requests the user edited whose operation changed in the spec: they gained only rows the
    /// spec added ("changed in spec, kept your edits").
    var keptEdited: [Item] = []
    /// Requests the user edited whose operation is gone from the spec ("removed from spec, kept").
    var keptRemoved: [Item] = []
    var variablesAdded: [String] = []
    /// The importer's warnings, then the update's own.
    var warnings: [ImportWarning] = []
    /// The spec's text was the one last applied, so nothing was looked at.
    var wasUpToDate = false

    /// Whether any request or variable changed.
    var hasChanges: Bool {
        !added.isEmpty || !updated.isEmpty || !deleted.isEmpty || !keptEdited.isEmpty || !variablesAdded.isEmpty
    }

    /// Whether requests were kept that the user may want to reset or delete, which the summary
    /// sheet lists.
    var hasKeptRequests: Bool { !keptEdited.isEmpty || !keptRemoved.isEmpty }

    /// What the notice after an update says: "Petstore updated".
    var noticeMessage: String { "\(collectionName) updated" }

    /// "Updated Petstore: 3 added, 5 updated, 1 deleted.", or that it's up to date (MCP's summary).
    var summary: String {
        if wasUpToDate || (!hasChanges && keptRemoved.isEmpty) {
            return "\(collectionName) is up to date."
        }
        var parts: [String] = []
        if !added.isEmpty { parts.append("\(added.count) added") }
        if !updated.isEmpty { parts.append("\(updated.count) updated") }
        if !deleted.isEmpty { parts.append("\(deleted.count) deleted") }
        let kept = keptEdited.count + keptRemoved.count
        if kept > 0 { parts.append("\(kept) kept") }
        if !variablesAdded.isEmpty {
            parts.append("\(variablesAdded.count) \(variablesAdded.count == 1 ? "variable" : "variables") added")
        }
        return "Updated \(collectionName): \(parts.joined(separator: ", "))."
    }
}

/// Updates a collection imported from an OpenAPI spec from a newer version of the spec, without
/// overwriting anything the user changed. Pure: `AppState.updateCollection` applies the result.
///
/// Each request's `origin` (`ImportOrigin`) says which operation it came from and what the import
/// made. A request whose spec-owned fields still match that digest follows the spec completely; one
/// the user edited only gains the header and query rows the spec added, and is reported. Requests
/// made by hand are never touched.
nonisolated enum OpenAPISync {
    /// The collection after an update.
    struct Outcome: Sendable {
        var collection: Collection
        /// Requests added or changed, by id. Anything else in the collection is as it was.
        var changedRequests: [UUID: HTTPRequestModel]
        /// Requests the update deleted.
        var deletedRequestIds: [UUID]
        var report: OpenAPISyncReport
    }

    /// What the collection can see besides its own variables and auth: its workspace's variables
    /// and environments, and the auth it inherits.
    struct Context: Sendable {
        /// Variable names defined above the collection (workspace and environments). An update
        /// doesn't add a variable any of them already has.
        var inheritedVariableKeys: Set<String> = []
        /// The value of `baseUrl` above the collection, if one level defines it.
        var inheritedBaseURL: String?
        /// The auth the collection's requests get when the collection inherits.
        var inheritedAuth: AuthPolicy = .inherit
        /// Ids already used outside the collection (drafts, other collections), which a new
        /// request or folder mustn't take.
        var takenIds: Set<UUID> = []
    }

    /// Applies `spec` (a fresh import of the new spec) to `collection`, whose requests are looked
    /// up in `requests`. `specDigest` (the SHA-256 of the spec's text) becomes the collection's
    /// `source.digest`; `link` replaces its path or URL when given. `makeId` makes the ids a
    /// collision needs; tests pass a fixed sequence.
    static func apply(
        _ spec: ImportResult,
        to collection: Collection,
        requests: [UUID: HTTPRequestModel],
        specDigest: String?,
        link: SpecLink? = nil,
        context: Context = Context(),
        now: Date = Date(),
        makeId: @escaping () -> UUID = UUID.init
    ) -> Outcome {
        var sync = Sync(collection: collection, requests: requests, context: context, now: now, makeId: makeId)
        sync.apply(spec)
        var collection = sync.collection
        if let specDigest {
            var source = collection.source ?? SpecSource(digest: specDigest)
            source.digest = specDigest
            link?.apply(to: &source)
            collection.source = source
        }
        var report = sync.report
        report.collectionName = collection.name
        return Outcome(
            collection: collection,
            changedRequests: sync.changed,
            deletedRequestIds: sync.deleted,
            report: report
        )
    }

    /// Where a collection should follow its spec from after an update: a URL, or a file's path
    /// relative to the workspace folder. Setting one clears the other.
    enum SpecLink: Hashable, Sendable {
        case url(String)
        case path(String)

        func apply(to source: inout SpecSource) {
            switch self {
            case .url(let url):
                source.url = url
                source.path = nil
            case .path(let path):
                source.path = path
                source.url = nil
            }
        }
    }

    /// The spec's version of `request`, found as an update finds it: by operation key, then by
    /// `operationId`. Nil for a request without an origin or whose operation the spec doesn't have.
    static func specRequest(for request: HTTPRequestModel, in spec: ImportResult) -> HTTPRequestModel? {
        guard let origin = request.origin else { return nil }
        if let match = spec.requests.first(where: { $0.origin?.operation == origin.operation }) {
            return match
        }
        let operationId = request.documentation.operationId
        guard !operationId.isEmpty else { return nil }
        return spec.requests.first { $0.documentation.operationId == operationId }
    }

    /// `request` with the spec's version of its spec-owned fields and a fresh digest; the rest is
    /// the user's. Nil when the spec has no version of it.
    static func reset(_ request: HTTPRequestModel, to spec: ImportResult, now: Date = Date()) -> HTTPRequestModel? {
        guard let specRequest = specRequest(for: request, in: spec) else { return nil }
        var reset = request
        reset.replaceSpecOwnedFields(with: specRequest)
        reset.updatedAt = now
        return reset
    }

    /// The id a request for `operation` gets when an update adds it to `collectionId`.
    static func requestId(for operation: String, in collectionId: UUID) -> UUID {
        UUID(namespace: collectionId, name: operation)
    }

    /// The id a tag's folder gets when an update creates it in `collectionId`.
    static func folderId(forTag tag: String, in collectionId: UUID) -> UUID {
        UUID(namespace: collectionId, name: "tag:\(tag)")
    }

    // MARK: - Applying

    private struct Sync {
        var collection: Collection
        let requests: [UUID: HTTPRequestModel]
        let context: Context
        let now: Date
        let makeId: () -> UUID

        var changed: [UUID: HTTPRequestModel] = [:]
        var deleted: [UUID] = []
        var report = OpenAPISyncReport()
        var warnings = ConversionWarnings()

        init(collection: Collection, requests: [UUID: HTTPRequestModel], context: Context, now: Date, makeId: @escaping () -> UUID) {
            self.collection = collection
            self.requests = requests
            self.context = context
            self.now = now
            self.makeId = makeId
        }

        /// Every id in use: the collection's, what's outside it, and what this update added.
        private var usedIds: Set<UUID> {
            context.takenIds
                .union(collection.items.requestIds())
                .union(collection.items.folderIds())
                .union([collection.id])
                .union(changed.keys)
        }

        mutating func apply(_ spec: ImportResult) {
            for warning in spec.warnings { warnings.warn(warning.kind) }

            // The collection's imported requests in tree order, indexed for matching.
            let imported = collection.items.requestIds().compactMap { requests[$0] }.filter { $0.origin != nil }
            var byOperation: [String: [UUID]] = [:]
            var byOperationId: [String: [UUID]] = [:]
            for request in imported {
                byOperation[request.origin!.operation, default: []].append(request.id)
                let operationId = request.documentation.operationId
                if !operationId.isEmpty { byOperationId[operationId, default: []].append(request.id) }
            }
            let specOperations = Set(spec.requests.compactMap { $0.origin?.operation })
            var claimed: Set<UUID> = []
            // OpenAPI forbids two operations with one method and normalized path, but a spec
            // can still have them; the second's new request then can't take the derived id.
            var seenOperations: Set<String> = []
            var duplicates: [String] = []
            for operation in spec.requests.compactMap({ $0.origin?.operation })
            where !seenOperations.insert(operation).inserted && !duplicates.contains(operation) {
                duplicates.append(operation)
            }

            for specRequest in spec.requests {
                guard let specOrigin = specRequest.origin else { continue }
                let key = specOrigin.operation

                // By operation key first; then by operationId, but only a request whose own
                // operation is gone, so one still in the spec is never taken from its operation.
                var match = byOperation[key]?.first { !claimed.contains($0) }
                if match == nil, !specRequest.documentation.operationId.isEmpty {
                    match = byOperationId[specRequest.documentation.operationId]?.first { id in
                        !claimed.contains(id) && !specOperations.contains(requests[id]?.origin?.operation ?? "")
                    }
                }

                if let id = match, let current = requests[id] {
                    claimed.insert(id)
                    update(current, to: specRequest)
                } else {
                    add(specRequest, from: spec)
                }
            }
            if !duplicates.isEmpty {
                warnings.warn(.duplicateOperations(duplicates))
            }

            // Operations gone from the spec.
            for request in imported where !claimed.contains(request.id) {
                guard let operation = request.origin?.operation, !specOperations.contains(operation) else { continue }
                if request.isUnchangedSinceImport {
                    _ = collection.items.removeItem(withId: request.id)
                    deleted.append(request.id)
                    report.deleted.append(.init(request))
                } else {
                    report.keptRemoved.append(.init(request))
                }
            }

            addVariables(from: spec)
            checkCollectionLevel(against: spec)
            report.warnings = warnings.warnings
        }

        /// One matched request, by the rules table.
        private mutating func update(_ current: HTTPRequestModel, to specRequest: HTTPRequestModel) {
            guard let currentOrigin = current.origin, let specOrigin = specRequest.origin else { return }
            let specChanged = currentOrigin.digest != specOrigin.digest

            if current.isUnchangedSinceImport {
                guard specChanged || currentOrigin.operation != specOrigin.operation else { return }
                var updated = current
                updated.replaceSpecOwnedFields(with: specRequest)
                updated.updatedAt = now
                changed[current.id] = updated
                report.updated.append(.init(updated))
                return
            }

            guard specChanged else { return }
            // Edited: only rows the spec added, switched on as the spec has them, so optional
            // parameters arrive off. Storing the spec's new digest means the next update of the
            // same spec leaves it alone, and a request edited to match the spec counts as unchanged.
            var updated = current
            let headerKeys = Set(current.headers.map { $0.key.lowercased() })
            for row in specRequest.headers where !headerKeys.contains(row.key.lowercased()) {
                updated.headers.append(KeyValuePair(key: row.key, value: row.value, enabled: row.enabled, description: row.description))
            }
            let queryKeys = Set(current.queryParams.map(\.key))
            for row in specRequest.queryParams where !queryKeys.contains(row.key) {
                updated.queryParams.append(KeyValuePair(key: row.key, value: row.value, enabled: row.enabled, description: row.description))
            }
            updated.origin = specOrigin
            updated.updatedAt = now
            changed[current.id] = updated
            report.keptEdited.append(.init(updated))
        }

        /// A new operation, in the folder its first tag names (found by name at the collection's
        /// top level, created at the end if missing), or at the top level as the importer places it.
        private mutating func add(_ specRequest: HTTPRequestModel, from spec: ImportResult) {
            guard let operation = specRequest.origin?.operation else { return }
            var request = specRequest
            let id = OpenAPISync.requestId(for: operation, in: collection.id)
            request.id = usedIds.contains(id) ? makeId() : id
            request.createdAt = now
            request.updatedAt = now

            let folderName = Self.folderName(of: specRequest, in: spec)
            var folderId: UUID?
            if let folderName {
                if let existing = collection.items.compactMap(\.folder).first(where: { $0.name == folderName }) {
                    folderId = existing.id
                } else {
                    let id = OpenAPISync.folderId(forTag: folderName, in: collection.id)
                    let folder = CollectionFolder(id: usedIds.contains(id) ? makeId() : id, name: folderName)
                    collection.items.append(.folder(folder))
                    folderId = folder.id
                }
            }
            let siblings = collection.items.children(ofFolder: folderId)?.count ?? collection.items.count
            _ = collection.items.insert(.request(id: request.id), inFolder: folderId, at: siblings)
            changed[request.id] = request
            report.added.append(.init(request))
        }

        /// The folder the spec's import puts `request` in, or, when the spec has a single tag (and
        /// so no folders), the folder its first tag names if the collection has one.
        private static func folderName(of request: HTTPRequestModel, in spec: ImportResult) -> String? {
            for item in spec.collection.items {
                if case .folder(let folder) = item, folder.children.requestIds().contains(request.id) {
                    return folder.name
                }
            }
            return request.documentation.tags.first
        }

        /// The variables the import makes (`baseUrl`, credential placeholders), for each name no
        /// level the collection sees already has. Values are never changed.
        private mutating func addVariables(from spec: ImportResult) {
            let existing = Set(collection.variables.map(\.key)).union(context.inheritedVariableKeys)
            for variable in spec.variables where !existing.contains(variable.key) {
                collection.variables.append(variable)
                report.variablesAdded.append(variable.key)
            }
        }

        /// What an update reports but doesn't apply: a new server URL and new root security.
        private mutating func checkCollectionLevel(against spec: ImportResult) {
            if let baseURL = spec.baseURL {
                let current = collection.variables.first { $0.enabled && $0.key == OpenAPIImporter.baseURLVariable }?.value
                    ?? context.inheritedBaseURL
                if let current, current != baseURL, !report.variablesAdded.contains(OpenAPIImporter.baseURLVariable) {
                    warnings.warn(.changedServerURL(baseURL))
                }
            }
            let currentAuth = collection.auth == .inherit ? context.inheritedAuth : collection.auth
            if spec.rootAuth != .inherit, currentAuth != spec.rootAuth {
                warnings.warn(.changedRootSecurity)
            }
        }
    }
}
