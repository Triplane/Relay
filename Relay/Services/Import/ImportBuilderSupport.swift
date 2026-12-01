import Foundation

/// What the Postman and OpenCollection importers share while building a collection: the requests
/// built so far, the tally of what was lost, auth inheritance, variable naming and renames, and
/// the closing warnings. The importers keep only the mapping from their format's nodes to Relay's
/// model.
nonisolated struct ImportBuilderSupport: Sendable {
    let workspaceId: UUID
    var tally = ImportTally()
    /// Every request built so far, in tree order.
    var requests: [HTTPRequestModel] = []
    var folderCount = 0
    /// Names `:name` path segments became `{{name}}` placeholders for. They're already warned about,
    /// so they aren't reported as undefined.
    private(set) var pathPlaceholderNames: Set<String> = []
    private var parseWarnings = ConversionWarnings()

    /// `parseWarnings` are the parser's, shown first. Both formats keep their order in arrays, so
    /// JSON losing its key order doesn't reorder anything and isn't reported.
    init(workspaceId: UUID, parseWarnings: [ConversionWarning]) {
        self.workspaceId = workspaceId
        for warning in parseWarnings where warning != .unorderedJSONKeys {
            self.parseWarnings.warn(warning)
        }
    }

    // MARK: Requests

    /// `name` as a method Relay can send (`fallback` when it's empty), or nil after counting the
    /// request as skipped.
    mutating func method(_ name: String, fallback: HTTPMethod = .get) -> HTTPMethod? {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard let method = name.isEmpty ? fallback : HTTPMethod(rawValue: name) else {
            tally.note(name, as: .skippedMethods)
            return nil
        }
        return method
    }

    /// `body`, or none (counted) when `method` can't send one.
    mutating func body(_ body: RequestBody, sentWith method: HTTPMethod) -> RequestBody {
        guard !method.allowsRequestBody, body != .none else { return body }
        tally.count(.droppedBodies)
        return .none
    }

    /// Replaces `:name` path segments with their value from `values`, or a `{{name}}` placeholder,
    /// counting the request when it gets one.
    mutating func substitutingPathVariables(in url: String, values: [String: String]) -> String {
        let (result, placeholders) = ImportPathVariables.substitute(url, values: values)
        if !placeholders.isEmpty {
            pathPlaceholderNames.formUnion(placeholders)
            tally.count(.pathVariablesWithoutValues)
        }
        return result
    }

    /// Throws when nothing could be imported.
    func requireRequests() throws {
        guard requests.isEmpty else { return }
        throw ImportError.invalid(tally.skippedRequestCount > 0
            ? "The collection has no requests Relay can import."
            : "The collection has no requests to import.")
    }

    /// The name of a request that has none: "GET /items".
    static func defaultRequestName(method: HTTPMethod, url: String) -> String {
        "\(method.rawValue) \(displayPath(url))"
    }

    /// The part of `url` after its host, or the whole of it without a scheme.
    static func displayPath(_ url: String) -> String {
        guard let schemeEnd = url.range(of: "://") else { return url.isEmpty ? "/" : url }
        let afterHost = url[schemeEnd.upperBound...].drop { $0 != "/" }
        return afterHost.isEmpty ? "/" : String(afterHost)
    }

    /// The last enabled `Content-Type` header's value, if it has one.
    static func contentType(in headers: [KeyValuePair]) -> String? {
        headers.last { $0.enabled && $0.key.caseInsensitiveCompare("Content-Type") == .orderedSame }?
            .value.trimmingCharacters(in: .whitespaces).nonEmpty
    }

    /// A text body of `contentType`: JSON when the type says so, else raw.
    static func textBody(_ text: String, contentType: String) -> RequestBody {
        isJSONMediaType(contentType) ? .json(text) : .raw(text, contentType: contentType)
    }

    /// `mediaType`'s type and subtype, lowercased, without parameters.
    static func baseMediaType(_ mediaType: String) -> String {
        mediaType.split(separator: ";").first?
            .trimmingCharacters(in: .whitespaces).lowercased() ?? ""
    }

    /// Whether `mediaType` holds one JSON document: `application/json`, a `/json` subtype or a
    /// `+json` suffix. Types that merely mention JSON, such as `application/x-ndjson` or
    /// `application/json-seq`, don't.
    static func isJSONMediaType(_ mediaType: String) -> Bool {
        let base = baseMediaType(mediaType)
        return base.hasSuffix("/json") || base.hasSuffix("+json")
    }

    /// GraphQL variables as text. They're copied as written: they may hold unquoted `{{tokens}}`
    /// that only become valid JSON once substituted.
    static func graphQLVariables(_ value: DocumentValue?) -> String {
        switch value {
        case .string(let text): text.trimmingCharacters(in: .whitespacesAndNewlines)
        case .some(let other) where other.objectValue != nil: other.jsonString(pretty: true)
        default: ""
        }
    }

    // MARK: Auth

    /// A decoded `auth` block, with what the decoder couldn't keep added to the tally.
    mutating func auth(_ decoded: (ImportedAuth, [ConversionWarning])) -> ImportedAuth {
        tally.record(decoded.1)
        return decoded.0
    }

    /// The collection's auth in Relay, and what its contents inherit. Nothing sits above a
    /// collection in either format, so no auth there and inheriting are the same; in Relay the
    /// workspace and globals sit above, so both inherit. Auth Relay can't use turns auth off at the
    /// collection, as at a folder, so its requests don't pick up the auth of the workspace it's
    /// imported into.
    mutating func rootAuth(_ auth: ImportedAuth) -> (AuthPolicy, InheritedAuth) {
        switch auth {
        case .inherit, .none: (.inherit, .inherit)
        default: folderAuth(auth, inheriting: .inherit)
        }
    }

    /// A folder's own auth in Relay, and what its contents inherit. Unsupported auth turns the
    /// folder's auth off, so its requests don't pick up the auth of the levels above, and each of
    /// them that inherits is counted for the summary.
    mutating func folderAuth(_ auth: ImportedAuth, inheriting parent: InheritedAuth) -> (AuthPolicy, InheritedAuth) {
        switch auth {
        case .inherit:
            return (.inherit, parent)
        case .none:
            return (.none, .inherit)
        case .config(let config):
            return (.custom(config), .inherit)
        case .unsupported(let name):
            return (.none, .unsupported(name))
        case .incompleteAPIKey:
            tally.count(.apiKeyWithoutName)
            return (.none, .inherit)
        }
    }

    /// A request's auth in Relay. A request without auth Relay can use is imported without any,
    /// and counted.
    mutating func requestAuth(_ auth: ImportedAuth, inheriting parent: InheritedAuth) -> AuthPolicy {
        switch (auth, parent) {
        case (.inherit, .inherit):
            return .inherit
        case (.inherit, .unsupported(let name)), (.unsupported(let name), _):
            tally.noteUnsupportedAuth(name)
            return .none
        case (.none, _):
            return .none
        case (.config(let config), _):
            return .custom(config)
        case (.incompleteAPIKey, _):
            tally.count(.apiKeyWithoutName)
            return .none
        }
    }

    // MARK: Variables

    /// A level's variables, as the format read them with their keys as written: renamed where
    /// Relay can't use the name, and only the first of each name kept. Renames and duplicates are
    /// added to the tally; the renames are returned for the importer to apply to what uses them.
    mutating func variables(_ rows: [KeyValuePair]) -> ([KeyValuePair], [ImportPlan.VariableRename]) {
        let (variables, renames, duplicates) = Self.uniqueVariables(rows)
        for rename in renames { tally.note(rename) }
        for name in duplicates { tally.note(name, as: .duplicateVariables) }
        return (variables, renames)
    }

    /// `rows` with names Relay can use and each name once, the first value kept; the renames made
    /// and the names that were repeated.
    static func uniqueVariables(_ rows: [KeyValuePair]) -> (
        variables: [KeyValuePair], renames: [ImportPlan.VariableRename], duplicates: [String]
    ) {
        var variables: [KeyValuePair] = []
        var renames: [ImportPlan.VariableRename] = []
        var duplicates: [String] = []
        var seen: Set<String> = []
        for row in rows where !row.key.isEmpty {
            let key = ImportPlan.sanitizedVariableName(row.key)
            guard seen.insert(key).inserted else {
                if !duplicates.contains(key) { duplicates.append(key) }
                continue
            }
            if key != row.key { renames.append(ImportPlan.VariableRename(from: row.key, to: key)) }
            var variable = row
            variable.key = key
            variables.append(variable)
        }
        return (variables, renames, duplicates)
    }

    /// Renames tokens throughout what was built: `variables`, the requests, `rootAuth` and every
    /// folder's variables and auth.
    mutating func applyRenames(
        _ renames: [ImportPlan.VariableRename],
        variables: inout [KeyValuePair],
        rootAuth: inout AuthPolicy,
        items: inout [CollectionItem]
    ) {
        guard !renames.isEmpty else { return }
        variables = ImportPlan.rewrite(variables, renames: renames)
        requests = requests.map { ImportPlan.rewrite($0, renames: renames) }
        rootAuth = rootAuth.mapFields { ImportPlan.rewrite($1, renames: renames) }
        items = Self.rewritingFolders(items, renames: renames)
    }

    /// The tree with tokens in every folder's variable values and auth renamed.
    static func rewritingFolders(_ items: [CollectionItem], renames: [ImportPlan.VariableRename]) -> [CollectionItem] {
        items.map { item in
            guard case .folder(var folder) = item else { return item }
            folder.children = rewritingFolders(folder.children, renames: renames)
            folder.variables = ImportPlan.rewrite(folder.variables, renames: renames)
            folder.auth = folder.auth.mapFields { ImportPlan.rewrite($1, renames: renames) }
            return .folder(folder)
        }
    }

    // MARK: Text

    /// A description is a string, or `{content, type}`.
    static func descriptionText(_ value: DocumentValue?) -> String {
        value?.stringValue ?? value?["content"]?.scalarText ?? ""
    }

    /// Whether a description has any text.
    static func hasText(_ value: DocumentValue?) -> Bool {
        !descriptionText(value).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Whether a value holds anything: not missing, null, or an empty object or array.
    static func isPresent(_ value: DocumentValue?) -> Bool {
        guard let value, !value.isNull else { return false }
        if let object = value.objectValue { return !object.isEmpty }
        if let array = value.arrayValue { return !array.isEmpty }
        return true
    }

    // MARK: Result

    /// The import's result. Its warnings are the parser's, the tally's summary, the variables
    /// requests use that nothing imported defines (`extra` being anything defined beside
    /// `variables`, such as environments, and `ignoring` names already warned about another way),
    /// then the size warning.
    func result(
        format: ImportFormat,
        formatVersion: String,
        title: String,
        apiVersion: String?,
        collection: Collection,
        variables: [KeyValuePair],
        rootAuth: AuthPolicy,
        environments: [WorkspaceEnvironment] = [],
        activeEnvironmentId: UUID? = nil,
        undefinedVariables context: ConversionWarning.UndefinedVariablesContext,
        ignoring ignoredNames: Set<String> = []
    ) -> ImportResult {
        var warnings = parseWarnings
        for warning in tally.summaryWarnings() { warnings.warn(warning) }

        let undefined = VariableReferenceScan.undefinedNames(
            variables: variables,
            extra: environments.flatMap(\.variables),
            rootAuth: rootAuth,
            items: collection.items,
            requests: requests,
            workspaceId: workspaceId,
            ignoring: pathPlaceholderNames.union(ignoredNames)
        )
        // Bruno's process.env variables come from a .env file, which Relay doesn't read.
        let processEnvironment = undefined.filter { $0.hasPrefix("process.env.") }
        let others = undefined.filter { !$0.hasPrefix("process.env.") }
        if !processEnvironment.isEmpty {
            warnings.warn(.processEnvironmentVariables(processEnvironment))
        }
        if !others.isEmpty {
            warnings.warn(.undefinedVariables(others, context: context))
        }
        if requests.count > ImportResult.largeImportThreshold {
            warnings.warn(.largeCollection(requestCount: requests.count))
        }

        return ImportResult(
            format: format,
            formatVersion: formatVersion,
            title: title,
            apiVersion: apiVersion,
            baseURL: nil,
            collection: collection,
            requests: requests,
            variables: variables,
            rootAuth: rootAuth,
            folderCount: folderCount,
            skippedRequestCount: tally.skippedRequestCount,
            warnings: warnings.warnings,
            environments: environments,
            activeEnvironmentId: activeEnvironmentId
        )
    }
}
