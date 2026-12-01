import Foundation

/// Converts an OpenCollection (Bruno's YAML collection format, spec 1.0.0) into a Relay collection
/// and its environments. Reads the bundled tree: a single-file collection as written, or a folder
/// assembled by `OpenCollectionFolderReader`. Pure and synchronous; parsing blocks the caller, so
/// run it off the main actor.
///
/// Where the spec leaves meaning to the app, this follows Bruno's reader
/// (`bruno-filestore/src/formats/yml`) and runtime, so a collection sends what it sent in Bruno.
nonisolated enum OpenCollectionImporter {
    static let defaultTitle = "Imported Collection"
    static let folderPartMessage = "This file is part of a collection folder. Choose the folder instead."

    /// Parses and imports a bundled collection. Callers that don't know the format should use
    /// `ImportFormatDetector.importText`.
    static func importCollection(_ text: String, workspaceId: UUID = UUID()) throws -> ImportResult {
        let parsed: (value: DocumentValue, warnings: [ConversionWarning])
        do {
            parsed = try DocumentValue.parse(text)
        } catch {
            throw ImportError.invalid(error.localizedDescription)
        }
        return try importCollection(root: parsed.value, parseWarnings: parsed.warnings, workspaceId: workspaceId)
    }

    /// Imports an already-parsed collection.
    static func importCollection(root: DocumentValue, parseWarnings: [ConversionWarning] = [], workspaceId: UUID = UUID()) throws -> ImportResult {
        guard root.objectValue != nil, root["opencollection"] != nil else {
            throw ImportError.invalid("The file isn't an OpenCollection.")
        }
        // A folder's opencollection.yml has no items: its requests are the files beside it.
        if root["items"] == nil, root["bundled"]?.boolValue != true {
            throw ImportError.invalid(folderPartMessage)
        }
        var builder = Builder(support: ImportBuilderSupport(workspaceId: workspaceId, parseWarnings: parseWarnings))
        return try builder.build(root: root)
    }
}

// MARK: - Builder

/// What kind of item a value of `items` is.
nonisolated private enum ItemKind {
    case folder, http, graphql, websocket, grpc, script, app, unknown

    init(_ value: DocumentValue) {
        if value["info"] == nil, value["type"]?.stringValue == "script" {
            self = .script
            return
        }
        switch value["info"]?["type"]?.stringValue?.lowercased() {
        case "folder": self = .folder
        case "http": self = .http
        case "graphql": self = .graphql
        case "websocket": self = .websocket
        case "grpc": self = .grpc
        case "app": self = .app
        default:
            if value["items"] != nil { self = .folder }
            else if value["http"] != nil { self = .http }
            else if value["graphql"] != nil { self = .graphql }
            else if value["websocket"] != nil { self = .websocket }
            else if value["grpc"] != nil { self = .grpc }
            else { self = .unknown }
        }
    }
}

/// Maps OpenCollection's nodes onto Relay's model; `ImportBuilderSupport` does the rest.
nonisolated private struct Builder {
    var support: ImportBuilderSupport
    /// Variables the translated scripts set (request and post-response variables), which requests
    /// may use without anything defining them.
    private var scriptSetNames: Set<String> = []

    init(support: ImportBuilderSupport) {
        self.support = support
    }

    mutating func build(root: DocumentValue) throws -> ImportResult {
        let info = root["info"]
        let title = info?["name"]?.scalarText?.trimmed.nonEmpty ?? OpenCollectionImporter.defaultTitle
        let defaults = root["request"]

        let (collectionAuth, inherited) = support.rootAuth(auth(defaults?["auth"]))
        if hasText(root["docs"]) { support.tally.count(.droppedDescriptions) }
        let config = root["config"]
        if ImportBuilderSupport.isPresent(config?["proxy"]) || !(config?["clientCertificates"]?.arrayValue ?? []).isEmpty {
            support.tally.count(.droppedProxyAndCertificateSettings)
        }

        let rootHeaders = inheritedHeaders(parent: [], own: makeHeaders(defaults?["headers"]))
        let collectionScripts = translate(scripts: defaults?["scripts"], actions: defaults?["actions"])
        let collectionSettings = settings(from: defaults?["settings"]?["http"])

        var items = makeItems(root["items"]?.arrayValue ?? [], headers: rootHeaders, auth: inherited, renames: [])
        try support.requireRequests()

        let (collectionVariables, variableRenames) = parseVariables(defaults?["variables"])
        let (parsedEnvironments, environmentRenames) = makeEnvironments(config?["environments"])
        let renames = variableRenames + environmentRenames.filter { !variableRenames.contains($0) }
        var variables = collectionVariables
        var rootAuth = collectionAuth
        support.applyRenames(renames, variables: &variables, rootAuth: &rootAuth, items: &items)
        let environments = parsedEnvironments.map { environment in
            var environment = environment
            environment.variables = ImportPlan.rewrite(environment.variables, renames: renames)
            return environment
        }

        return support.result(
            format: .openCollection,
            formatVersion: root["opencollection"]?.scalarText?.nonEmpty ?? "1.0.0",
            title: title,
            apiVersion: info?["version"]?.scalarText?.nonEmpty,
            collection: Collection(name: title, items: items, scripts: collectionScripts, settings: collectionSettings),
            variables: variables,
            rootAuth: rootAuth,
            environments: environments,
            activeEnvironmentId: defaultEnvironment(environments, root: root),
            undefinedVariables: .collection,
            ignoring: scriptSetNames
        )
    }

    // MARK: Items

    /// Items in the order Bruno shows them: by `seq`, then by name; items without a `seq` last.
    private func sorted(_ values: [DocumentValue]) -> [DocumentValue] {
        values.enumerated().sorted { lhs, rhs in
            let left = lhs.element["info"]?["seq"]?.doubleValue ?? .infinity
            let right = rhs.element["info"]?["seq"]?.doubleValue ?? .infinity
            if left != right { return left < right }
            if left == .infinity { return lhs.offset < rhs.offset }
            let leftName = lhs.element["info"]?["name"]?.scalarText ?? ""
            let rightName = rhs.element["info"]?["name"]?.scalarText ?? ""
            if leftName != rightName { return leftName.localizedStandardCompare(rightName) == .orderedAscending }
            return lhs.offset < rhs.offset
        }.map(\.element)
    }

    /// `headers` are the enabled headers of the folders and collection above, which Relay has no
    /// level for, so each request gets a copy. `renames` are the variable renames made by enclosing
    /// folders, applied to everything inside.
    private mutating func makeItems(
        _ values: [DocumentValue],
        headers: [KeyValuePair],
        auth: InheritedAuth,
        renames: [ImportPlan.VariableRename]
    ) -> [CollectionItem] {
        var items: [CollectionItem] = []
        for value in sorted(values) where value.objectValue != nil {
            switch ItemKind(value) {
            case .folder:
                items.append(makeFolder(value, headers: headers, auth: auth, renames: renames))
            case .http, .graphql, .websocket:
                if let model = makeRequest(value, kind: ItemKind(value), headers: headers, auth: auth, renames: renames) {
                    support.requests.append(model)
                    items.append(.request(id: model.id))
                }
            case .grpc:
                support.tally.count(.skippedGRPCRequests)
            case .script:
                support.tally.count(.droppedScriptFiles)
            case .app:
                support.tally.count(.droppedBrunoApps)
            case .unknown:
                support.tally.count(.skippedUnknownItems)
            }
        }
        return items
    }

    /// Bruno lets a folder's auth, "none" included, override the collection's, and reads a
    /// folder.yml without auth as "none"; only `inherit` passes the collection's auth through.
    private mutating func makeFolder(
        _ value: DocumentValue,
        headers: [KeyValuePair],
        auth inherited: InheritedAuth,
        renames: [ImportPlan.VariableRename]
    ) -> CollectionItem {
        let defaults = value["request"]
        if hasText(value["docs"]) { support.tally.count(.droppedDescriptions) }
        let (folderVariables, folderRenames) = parseVariables(defaults?["variables"])
        let nestedRenames = renames + folderRenames
        let (folderAuth, childAuth) = support.folderAuth(auth(defaults?["auth"]), inheriting: inherited)
        support.folderCount += 1
        let name = value["info"]?["name"]?.scalarText?.trimmed.nonEmpty ?? "Folder"
        let childHeaders = inheritedHeaders(parent: headers, own: makeHeaders(defaults?["headers"]))
        return .folder(
            name: name,
            children: makeItems(value["items"]?.arrayValue ?? [], headers: childHeaders, auth: childAuth, renames: nestedRenames),
            variables: ImportPlan.rewrite(folderVariables, renames: nestedRenames),
            auth: folderAuth.mapFields { ImportPlan.rewrite($1, renames: nestedRenames) },
            scripts: translate(scripts: defaults?["scripts"], actions: defaults?["actions"]),
            settings: settings(from: defaults?["settings"]?["http"])
        )
    }

    private mutating func auth(_ value: DocumentValue?) -> ImportedAuth {
        support.auth(OpenCollectionAuth.decode(value))
    }

    // MARK: Requests

    private mutating func makeRequest(
        _ value: DocumentValue,
        kind: ItemKind,
        headers inherited: [KeyValuePair],
        auth inheritedAuth: InheritedAuth,
        renames: [ImportPlan.VariableRename]
    ) -> HTTPRequestModel? {
        let key = switch kind {
        case .graphql: "graphql"
        case .websocket: "websocket"
        default: "http"
        }
        let details = value[key]
        let info = value["info"]

        let method: HTTPMethod
        if kind == .websocket {
            method = .get
        } else {
            guard let parsed = support.method(details?["method"]?.scalarText ?? "", fallback: kind == .graphql ? .post : .get) else { return nil }
            method = parsed
        }

        let location = makeURL(details?["url"], params: details?["params"])
        var url = location.url
        let ownHeaders = makeHeaders(details?["headers"])
        var headers = merged(inherited: inherited, own: ownHeaders)

        var body = RequestBody.none
        var inactiveBodies: [RequestBody] = []
        var connection: ConnectionConfig?
        switch kind {
        case .graphql:
            body = makeGraphQLBody(details?["body"])
        case .websocket:
            url = RequestEncoding.replacingScheme(of: url, webSocket: true)
            var config = makeWebSocketConfig(details?["message"], settings: value["settings"])
            // Relay sends subprotocols itself; Bruno users type them as a header.
            config.subprotocols = headers
                .filter { $0.enabled && $0.key.caseInsensitiveCompare("Sec-WebSocket-Protocol") == .orderedSame }
                .flatMap { $0.value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } }
                .filter { !$0.isEmpty }
            headers.removeAll { $0.enabled && $0.key.caseInsensitiveCompare("Sec-WebSocket-Protocol") == .orderedSame }
            connection = .webSocket(config)
        default:
            (body, inactiveBodies) = makeHTTPBody(details?["body"], headers: headers)
        }
        body = support.body(body, sentWith: method)

        let authPolicy = support.requestAuth(auth(details?["auth"]), inheriting: inheritedAuth)

        let runtime = value["runtime"]
        let (requestVariables, requestRenames) = parseVariables(runtime?["variables"])
        let scripts = translate(
            scripts: runtime?["scripts"],
            requestVariables: requestVariables,
            actions: runtime?["actions"],
            assertions: runtime?["assertions"],
            preRequestOnly: kind == .websocket
        )

        support.tally.count(.droppedExamples, by: value["examples"]?.arrayValue?.count ?? 0)
        let name = info?["name"]?.scalarText?.trimmed.nonEmpty ?? ImportBuilderSupport.defaultRequestName(method: method, url: url)
        // A one-line description is the summary; a longer one goes above the docs.
        let itemDescription = descriptionText(info?["description"]).trimmed
        let docs = descriptionText(value["docs"])
        let isSummary = !itemDescription.contains(where: \.isNewline)
        let documentation = RequestDocumentation(
            summary: isSummary ? itemDescription : "",
            description: isSummary || itemDescription.isEmpty ? docs : [itemDescription, docs].filter { !$0.trimmed.isEmpty }.joined(separator: "\n\n"),
            tags: (info?["tags"]?.arrayValue ?? []).compactMap { $0.scalarText?.trimmed.nonEmpty }
        )

        let model = HTTPRequestModel(
            name: name,
            method: method,
            url: url,
            headers: headers,
            queryParams: location.query,
            body: body,
            inactiveBodies: inactiveBodies,
            auth: authPolicy,
            documentation: documentation,
            scripts: scripts,
            settings: kind == .websocket ? webSocketSettings(from: value["settings"]) : settings(from: value["settings"]),
            connection: connection,
            workspaceId: support.workspaceId
        )
        return ImportPlan.rewrite(model, renames: renames + requestRenames)
    }

    // MARK: URL

    /// The URL without its query, and the query rows. Bruno keeps the query in both the URL and
    /// `params`; the `params` rows win when there are any, since they also hold disabled rows.
    private mutating func makeURL(_ value: DocumentValue?, params: DocumentValue?) -> (url: String, query: [KeyValuePair]) {
        let raw = (value?.scalarText ?? "").trimmed
        let extracted = RequestEncoding.extractQuery(from: raw)
        let rows = params?.arrayValue ?? []

        let queryRows = rows.filter { ($0["type"]?.stringValue ?? "query") == "query" }
        let query: [KeyValuePair] = queryRows.isEmpty ? extracted.params : queryRows.compactMap { row in
            let key = row["name"]?.scalarText ?? ""
            let rowValue = row["value"]?.scalarText ?? ""
            guard !key.isEmpty || !rowValue.isEmpty else { return nil }
            return KeyValuePair(key: key, value: rowValue, enabled: row["disabled"]?.boolValue != true, description: descriptionText(row["description"]))
        }

        var pathValues: [String: String] = [:]
        for row in rows where row["type"]?.stringValue == "path" && row["disabled"]?.boolValue != true {
            guard let name = row["name"]?.scalarText, !name.isEmpty,
                  let text = row["value"]?.scalarText, !text.isEmpty else { continue }
            pathValues[name] = text
        }
        return (support.substitutingPathVariables(in: extracted.url, values: pathValues), query)
    }

    // MARK: Headers

    private func makeHeaders(_ value: DocumentValue?) -> [KeyValuePair] {
        (value?.arrayValue ?? []).compactMap { row in
            guard row.objectValue != nil else { return nil }
            let key = row["name"]?.scalarText ?? ""
            let headerValue = row["value"]?.scalarText ?? ""
            guard !key.isEmpty || !headerValue.isEmpty else { return nil }
            return KeyValuePair(
                key: key,
                value: headerValue,
                enabled: row["disabled"]?.boolValue != true,
                description: descriptionText(row["description"])
            )
        }
    }

    /// The enabled headers a level passes down: its parent's, with its own replacing any of the
    /// same name, as Bruno merges them.
    private func inheritedHeaders(parent: [KeyValuePair], own: [KeyValuePair]) -> [KeyValuePair] {
        let enabled = own.filter { $0.enabled && !$0.key.isEmpty }
        return parent.filter { header in !enabled.contains { $0.key.caseInsensitiveCompare(header.key) == .orderedSame } } + enabled
    }

    /// A request's headers: the inherited ones its own enabled headers don't replace, then its own.
    private mutating func merged(inherited: [KeyValuePair], own: [KeyValuePair]) -> [KeyValuePair] {
        let copies = inherited
            .filter { header in !own.contains { $0.enabled && $0.key.caseInsensitiveCompare(header.key) == .orderedSame } }
            .map { header in
                var header = header
                header.id = UUID()
                return header
            }
        if !copies.isEmpty { support.tally.count(.copiedInheritedHeaders) }
        return copies + own
    }

    // MARK: Bodies

    /// The selected body (or the first of several), with the other variants kept as inactive
    /// bodies, one per type, so switching the body type in Relay brings them back.
    private mutating func makeHTTPBody(_ value: DocumentValue?, headers: [KeyValuePair]) -> (RequestBody, [RequestBody]) {
        guard let value else { return (.none, []) }
        guard let variants = value.arrayValue else { return (makeBody(value, headers: headers), []) }

        let bodies = variants.map { (selected: $0["selected"]?.boolValue == true, body: makeBody($0["body"], headers: headers)) }
        guard let activeIndex = bodies.firstIndex(where: \.selected) ?? (bodies.isEmpty ? nil : 0) else { return (.none, []) }
        let active = bodies[activeIndex].body
        var inactive: [RequestBody] = []
        for (index, variant) in bodies.enumerated() where index != activeIndex && !variant.body.isEmpty {
            if variant.body.bodyType != active.bodyType, !inactive.contains(where: { $0.bodyType == variant.body.bodyType }) {
                inactive.append(variant.body)
            } else {
                support.tally.count(.droppedBodyVariants)
            }
        }
        return (active, inactive)
    }

    private mutating func makeBody(_ value: DocumentValue?, headers: [KeyValuePair]) -> RequestBody {
        guard let value, value.objectValue != nil else { return .none }
        let type = value["type"]?.stringValue?.lowercased() ?? ""

        switch type {
        case "json", "text", "xml", "sparql":
            let text = value["data"]?.scalarText ?? ""
            guard !text.isEmpty else { return .none }
            if type == "json" { return .json(text) }
            if let headerType = ImportBuilderSupport.contentType(in: headers) {
                return ImportBuilderSupport.textBody(text, contentType: headerType)
            }
            switch type {
            case "xml": return .raw(text, contentType: "application/xml")
            case "sparql": return .raw(text, contentType: "application/sparql-query")
            default: return .raw(text, contentType: "text/plain")
            }

        case "form-urlencoded":
            let pairs: [KeyValuePair] = (value["data"]?.arrayValue ?? []).compactMap { row in
                let key = row["name"]?.scalarText ?? ""
                let rowValue = row["value"]?.scalarText ?? ""
                guard !key.isEmpty || !rowValue.isEmpty else { return nil }
                return KeyValuePair(key: key, value: rowValue, enabled: row["disabled"]?.boolValue != true, description: descriptionText(row["description"]))
            }
            return pairs.isEmpty ? .none : .formURLEncoded(pairs)

        case "multipart-form":
            var parts: [MultipartPart] = []
            for row in value["data"]?.arrayValue ?? [] {
                guard let key = row["name"]?.scalarText else { continue }
                if row["type"]?.stringValue == "file" {
                    support.tally.count(.droppedFileFields)
                    continue
                }
                let partValue: String = switch row["value"] {
                case .array(let values): values.compactMap(\.scalarText).joined(separator: ",")
                case let other: other?.scalarText ?? ""
                }
                parts.append(MultipartPart(
                    name: key,
                    value: partValue,
                    enabled: row["disabled"]?.boolValue != true,
                    contentType: row["contentType"]?.stringValue?.nonEmpty
                ))
            }
            return parts.isEmpty ? .none : .multipartFormData(parts)

        case "file":
            if !(value["data"]?.arrayValue ?? []).isEmpty { support.tally.count(.droppedBinaryBodies) }
            return .none

        default:
            return .none
        }
    }

    /// A GraphQL request's body.
    private mutating func makeGraphQLBody(_ value: DocumentValue?) -> RequestBody {
        guard var value else { return .graphQL(GraphQLBody(query: "", variables: "", operationName: "")) }
        if let variants = value.arrayValue {
            let chosen = variants.firstIndex { $0["selected"]?.boolValue == true } ?? 0
            support.tally.count(.droppedBodyVariants, by: variants.count - 1)
            value = variants.indices.contains(chosen) ? (variants[chosen]["body"] ?? .null) : .null
        }
        return .graphQL(GraphQLBody(
            query: value["query"]?.scalarText ?? "",
            variables: ImportBuilderSupport.graphQLVariables(value["variables"]),
            operationName: ""
        ))
    }

    // MARK: WebSocket

    private mutating func makeWebSocketConfig(_ value: DocumentValue?, settings: DocumentValue?) -> WebSocketConfig {
        var messages: [SavedMessage] = []
        var selectedId: UUID?
        func message(_ value: DocumentValue?, name: String) -> SavedMessage {
            let data = value?["data"]?.scalarText ?? ""
            let format: SavedMessage.Format
            switch value?["type"]?.stringValue?.lowercased() {
            case "json":
                format = .json
            case "binary":
                if Data(base64Encoded: data.filter { !$0.isWhitespace }) != nil {
                    format = .binary
                } else {
                    support.tally.count(.binaryMessagesAsText)
                    format = .text
                }
            default:
                format = .text
            }
            return SavedMessage(name: name, format: format, body: data)
        }

        if let variants = value?.arrayValue {
            for (index, variant) in variants.enumerated() {
                let saved = message(variant["message"], name: variant["title"]?.scalarText?.trimmed.nonEmpty ?? "Message \(index + 1)")
                messages.append(saved)
                if selectedId == nil, variant["selected"]?.boolValue == true { selectedId = saved.id }
            }
        } else if let value, !(value["data"]?.scalarText ?? "").isEmpty {
            messages.append(message(value, name: "Message 1"))
        }

        var config = messages.isEmpty ? WebSocketConfig.starter() : WebSocketConfig(messages: messages, selectedMessageId: selectedId ?? messages.first?.id)
        if let interval = settings?["keepAliveInterval"]?.doubleValue, interval > 0 {
            config.pingInterval = interval / 1000
        }
        return config
    }

    // MARK: Settings

    /// Request settings from an OpenCollection `settings` block. Bruno writes its defaults
    /// (follow redirects, at most 5, forward `Authorization`, encode the URL) into every request,
    /// so only values that differ from them are kept; the rest inherit. Timeouts are milliseconds,
    /// and 0 means none of its own.
    private mutating func settings(from value: DocumentValue?) -> RequestSettings {
        guard let value, let object = value.objectValue else { return RequestSettings() }
        for key in object.keys where !Self.mappedSettingKeys.contains(key) {
            support.tally.note(key, as: .unmappedSettings)
        }
        if value["encodeUrl"]?.boolValue == false {
            support.tally.note("encodeUrl", as: .unmappedSettings)
        }
        if !(value["omitHeaders"]?.arrayValue ?? []).isEmpty {
            support.tally.note("omitHeaders", as: .unmappedSettings)
        }

        var settings = RequestSettings()
        if let milliseconds = value["timeout"]?.doubleValue, milliseconds > 0, milliseconds.isFinite {
            settings = RequestSettings(timeout: milliseconds / 1000)
        }
        if value["followRedirects"]?.boolValue == false {
            settings.followsRedirects = false
        }
        if let maximum = value["maxRedirects"]?.doubleValue, maximum.isFinite, maximum != Self.brunoMaximumRedirects {
            if maximum < 1 {
                settings.followsRedirects = false
            } else {
                settings.maximumRedirects = RequestSettings.clampedMaximumRedirects(Int(maximum))
            }
        }
        if value["forwardAuthorizationHeader"]?.boolValue == false {
            settings.keepsAuthorizationAcrossOrigins = false
        }
        return settings
    }

    private func webSocketSettings(from value: DocumentValue?) -> RequestSettings {
        guard let milliseconds = value?["timeout"]?.doubleValue, milliseconds > 0, milliseconds.isFinite else { return RequestSettings() }
        return RequestSettings(timeout: milliseconds / 1000)
    }

    private static let brunoMaximumRedirects = 5.0

    /// The keys `settings(from:)` reads or knows to be Bruno's defaults (`encodeUrl` and
    /// `omitHeaders` are only reported when they change what's sent).
    private static let mappedSettingKeys: Set<String> = [
        "timeout", "followRedirects", "maxRedirects", "forwardAuthorizationHeader", "encodeUrl", "omitHeaders", "keepAliveInterval",
    ]

    // MARK: Scripts

    private mutating func translate(
        scripts: DocumentValue?,
        requestVariables: [KeyValuePair] = [],
        actions: DocumentValue? = nil,
        assertions: DocumentValue? = nil,
        preRequestOnly: Bool = false
    ) -> ScriptSet {
        let translation = OpenCollectionScripts.translate(
            scripts: scripts,
            requestVariables: requestVariables,
            actions: actions,
            assertions: assertions,
            preRequestOnly: preRequestOnly
        )
        if translation.hasScripts { support.tally.count(.scriptsNeedApproval) }
        if translation.convertedBrunoFeatures { support.tally.count(.convertedBrunoFeatures) }
        scriptSetNames.formUnion(requestVariables.filter(\.enabled).map(\.key))
        for action in actions?.arrayValue ?? [] where action["disabled"]?.boolValue != true {
            if let name = action["variable"]?["name"]?.scalarText, !name.isEmpty { scriptSetNames.insert(name) }
        }
        support.tally.count(.droppedHookScripts, by: translation.droppedScriptCount)
        support.tally.count(.droppedWebSocketPostResponseScripts, by: translation.droppedPostResponseCount)
        for op in translation.unknownOperators {
            support.tally.note(op, as: .unknownAssertionOperators)
        }
        return translation.scripts
    }

    // MARK: Variables

    /// A `variables` array: plain variables (`value` a string, a typed `{type, data}` or a list of
    /// alternatives, the selected one used) and secret ones, which Bruno writes without a value.
    private mutating func parseVariables(_ value: DocumentValue?) -> ([KeyValuePair], [ImportPlan.VariableRename]) {
        support.variables((value?.arrayValue ?? []).compactMap { row in
            guard let key = row["name"]?.scalarText, !key.isEmpty else { return nil }
            // Bruno never writes a secret's value; a file exported with its secrets (from Relay,
            // say) does, and then the value is kept.
            return KeyValuePair(
                key: key,
                value: variableValue(row["value"]),
                enabled: row["disabled"]?.boolValue != true,
                description: descriptionText(row["description"]),
                secret: row["secret"]?.boolValue == true
            )
        })
    }

    private func variableValue(_ value: DocumentValue?) -> String {
        switch value {
        case .none, .some(.null):
            return ""
        case .some(.array(let variants)):
            let chosen = variants.first { $0["selected"]?.boolValue == true } ?? variants.first
            return variableValue(chosen?["value"])
        case .some(let other):
            if let text = other.scalarText { return text }
            if other["data"] != nil { return other["data"]?.scalarText ?? other["data"]?.jsonString(pretty: false) ?? "" }
            return other.jsonString(pretty: false)
        }
    }

    // MARK: Environments

    /// The environments and the variable renames made in them. What Relay can't keep of them is
    /// added to the tally.
    private mutating func makeEnvironments(_ value: DocumentValue?) -> ([WorkspaceEnvironment], [ImportPlan.VariableRename]) {
        var renames: [ImportPlan.VariableRename] = []
        var environments: [WorkspaceEnvironment] = []
        for row in value?.arrayValue ?? [] where row.objectValue != nil {
            let name = row["name"]?.scalarText?.trimmed.nonEmpty ?? "Environment"
            let (variables, environmentRenames) = parseVariables(row["variables"])
            renames += environmentRenames.filter { !renames.contains($0) }
            support.tally.count(.emptySecretValues, by: variables.count { $0.secret && $0.value.isEmpty })
            if !(row["extends"]?.scalarText ?? "").isEmpty { support.tally.count(.extendedEnvironments) }
            if !(row["dotEnvFilePath"]?.scalarText ?? "").isEmpty { support.tally.count(.droppedDotEnvFiles) }
            if ImportBuilderSupport.isPresent(row["externalSecrets"]) { support.tally.count(.droppedExternalSecrets) }
            if !(row["clientCertificates"]?.arrayValue ?? []).isEmpty { support.tally.count(.droppedProxyAndCertificateSettings) }
            environments.append(WorkspaceEnvironment(name: name, variables: variables))
        }
        return (environments, renames)
    }

    /// The environment Bruno opens the collection with (`extensions.bruno.presets.defaultEnvironment`),
    /// else the first.
    private func defaultEnvironment(_ environments: [WorkspaceEnvironment], root: DocumentValue) -> UUID? {
        if let name = root["extensions"]?["bruno"]?["presets"]?["defaultEnvironment"]?.scalarText,
           let match = environments.first(where: { $0.name == name }) {
            return match.id
        }
        return environments.first?.id
    }

    // MARK: Helpers

    private func hasText(_ value: DocumentValue?) -> Bool {
        ImportBuilderSupport.hasText(value)
    }

    private func descriptionText(_ value: DocumentValue?) -> String {
        ImportBuilderSupport.descriptionText(value)
    }
}

private extension String {
    nonisolated var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
