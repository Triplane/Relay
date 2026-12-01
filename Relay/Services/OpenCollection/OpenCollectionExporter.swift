import Foundation

/// Writes a collection or folder as a bundled (single-file) OpenCollection 1.0.0 document, the
/// inverse of `OpenCollectionImporter`: what that importer reads back is what this writes, and
/// what the format can't hold is reported in the result's warnings. The workspace's environments
/// come along, with the active one as Bruno's default. Pure; writing YAML blocks the caller.
nonisolated enum OpenCollectionExporter {
    static let version = "1.0.0"

    static func export(_ source: ExportSource, options: ExportOptions = ExportOptions()) throws -> ExportResult {
        var writer = Writer(plan: ExportPlan(source: source, options: options, foldsEnvironment: false))
        let document = writer.document()
        writer.addSummaryWarnings()
        return ExportResult(
            format: .openCollection,
            text: try document.yamlString(),
            fileName: ExportFormat.openCollection.defaultFileName(for: writer.plan.name),
            requestCount: writer.requestCount,
            folderCount: writer.plan.folderCount,
            skippedCount: writer.skippedCount,
            warnings: writer.plan.warnings.warnings
        )
    }
}

nonisolated private struct Writer {
    var plan: ExportPlan
    private(set) var requestCount = 0
    private(set) var skippedCount = 0
    private var unsupportedAuthCounts: [(name: String, count: Int)] = []
    private var droppedBodyCount = 0
    private var filePartCount = 0
    private var operationNameCount = 0
    private var documentationCount = 0
    private var disabledScriptCount = 0
    private var foreignScriptCount = 0
    private var maximumMessageSizeCount = 0
    private var unsupportedSettings: [String] = []

    init(plan: ExportPlan) {
        self.plan = plan
    }

    mutating func document() -> DocumentValue {
        let environments = plan.environments.map { environment in
            DocumentValue.fields([("name", .string(environment.name)), ("variables", .array(variables(environment.variables)))])
        }
        let defaults = levelDefaults(auth: plan.auth, variables: plan.variables, scripts: plan.scripts, settings: plan.settings)
        let items = makeItems(plan.items)
        let extensions: DocumentValue? = plan.defaultEnvironmentName.map { name in
            .fields([("bruno", .fields([("presets", .fields([("defaultEnvironment", .string(name))]))]))])
        }
        return .fields([
            ("opencollection", .string(OpenCollectionExporter.version)),
            ("info", .fields([("name", .string(plan.name))])),
            ("config", environments.isEmpty ? nil : .fields([("environments", .array(environments))])),
            ("request", defaults),
            ("items", .array(items)),
            ("bundled", .bool(true)),
            ("extensions", extensions),
        ])
    }

    /// A collection's or folder's `request` block: the auth, variables, scripts and settings its
    /// requests inherit.
    private mutating func levelDefaults(auth: AuthPolicy, variables rows: [KeyValuePair], scripts: ScriptSet, settings: RequestSettings) -> DocumentValue? {
        let encodedAuth = encodeAuth(auth)
        let http = httpSettings(settings, encodesURL: false)
        let block = DocumentValue.fields([
            ("auth", encodedAuth),
            ("variables", .list(variables(rows))),
            ("scripts", scriptList(scripts, preRequestOnly: false)),
            ("settings", http.map { .fields([("http", $0)]) }),
        ])
        return block.objectValue?.isEmpty == true ? nil : block
    }

    // MARK: Items

    private mutating func makeItems(_ items: [CollectionItem]) -> [DocumentValue] {
        var values: [DocumentValue] = []
        for item in items {
            let seq = values.count + 1
            switch item {
            case .folder(let folder):
                values.append(.fields([
                    ("info", .fields([("name", .string(folder.name)), ("type", .string("folder")), ("seq", .integer(seq))])),
                    ("request", levelDefaults(auth: folder.auth, variables: folder.variables, scripts: folder.scripts, settings: folder.settings)),
                    ("items", .array(makeItems(folder.children))),
                ]))
            case .request(let id):
                guard let request = plan.requests[id], let value = makeRequest(request, seq: seq) else { continue }
                values.append(value)
            }
        }
        return values
    }

    private mutating func makeRequest(_ request: HTTPRequestModel, seq: Int) -> DocumentValue? {
        let type: String
        switch request.connection {
        case .none:
            if case .graphQL = request.body { type = "graphql" } else { type = "http" }
        case .webSocket:
            type = "websocket"
        case .unsupported:
            skippedCount += 1
            return nil
        }
        requestCount += 1

        let documentation = request.documentation
        if !documentation.operationId.isEmpty || documentation.isDeprecated
            || !documentation.externalDocs.url.isEmpty || !documentation.externalDocs.description.isEmpty {
            documentationCount += 1
        }
        // A one-line summary is the item's description; anything longer goes above the docs.
        let summary = documentation.summary.trimmingCharacters(in: .whitespacesAndNewlines)
        let summaryIsOneLine = !summary.contains(where: \.isNewline)
        let docs = summaryIsOneLine
            ? documentation.description
            : [summary, documentation.description].filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.joined(separator: "\n\n")
        let info = DocumentValue.fields([
            ("name", .string(request.exportName)),
            ("type", .string(type)),
            ("seq", .integer(seq)),
            ("description", summaryIsOneLine ? .text(summary) : nil),
            ("tags", .list(documentation.tags.map(DocumentValue.string))),
        ])

        var headers = request.headers
        var details: [(String, DocumentValue?)] = []
        var settings: DocumentValue?
        switch request.connection {
        case .webSocket(let config):
            if !config.subprotocols.isEmpty {
                headers.append(KeyValuePair(key: "Sec-WebSocket-Protocol", value: config.subprotocols.joined(separator: ", ")))
            }
            if config.maximumMessageSize != WebSocketConfig.defaultMaximumMessageSize { maximumMessageSizeCount += 1 }
            let (url, params) = location(request)
            details = [
                ("url", .string(url)),
                ("params", .list(params)),
                ("headers", .list(headers.map(row))),
                ("message", .list(messages(config))),
                ("auth", encodeAuth(request.auth)),
            ]
            settings = webSocketSettings(request.settings, pingInterval: config.pingInterval)
        default:
            let body = makeBody(request, headers: &headers)
            let (url, params) = location(request)
            details = [
                ("method", .string(request.method.rawValue)),
                ("url", .string(url)),
                ("params", .list(params)),
                ("headers", .list(headers.map(row))),
                ("body", body),
                ("auth", encodeAuth(request.auth)),
            ]
            settings = httpSettings(request.settings, encodesURL: true)
        }

        let scripts = scriptList(request.scripts, preRequestOnly: type == "websocket")
        return .fields([
            ("info", info),
            (type, .fields(details)),
            ("runtime", scripts.map { .fields([("scripts", $0)]) }),
            ("settings", settings),
            ("docs", .text(docs)),
        ])
    }

    // MARK: URL

    /// The URL with the enabled query rows, and the `params` rows: every query row, plus a row for
    /// each `:name` path segment giving it itself, so it's sent as written.
    private func location(_ request: HTTPRequestModel) -> (url: String, params: [DocumentValue]) {
        var base = request.url.trimmingCharacters(in: .whitespacesAndNewlines)
        var hash = ""
        if let index = base.firstIndex(of: "#") {
            hash = String(base[index...])
            base = String(base[..<index])
        }
        // The importer reads `params` as written, so rows from the URL are decoded first.
        var rows: [KeyValuePair] = []
        if let index = base.firstIndex(of: "?") {
            rows = RequestEncoding.extractQuery(from: String(base[index...])).params.filter { !($0.key.isEmpty && $0.value.isEmpty) }
            base = String(base[..<index])
        }
        rows += request.queryParams.filter { !($0.key.isEmpty && $0.value.isEmpty) }

        let enabled = rows.filter { $0.enabled && !$0.key.isEmpty }
        var url = base
        // `&` and `#` in a row would split it or start the fragment, so the URL escapes them; the
        // rows themselves are written as they are.
        func escaped(_ text: String) -> String {
            text.replacingOccurrences(of: "&", with: "%26").replacingOccurrences(of: "#", with: "%23")
        }
        if !enabled.isEmpty { url += "?" + enabled.map { "\(escaped($0.key))=\(escaped($0.value))" }.joined(separator: "&") }
        url += hash

        var params: [DocumentValue] = rows.map { pair in
            .fields([
                ("name", .string(pair.key)),
                ("value", .string(pair.value)),
                ("type", .string("query")),
                ("disabled", .flag(!pair.enabled)),
                ("description", .text(pair.description)),
            ])
        }
        let afterScheme = base.range(of: "://").map { base[$0.upperBound...] } ?? Substring(base)
        let path = afterScheme.drop { $0 != "/" }
        var seen: Set<String> = []
        for segment in path.split(separator: "/") where segment.hasPrefix(":") && segment.count > 1 {
            let name = String(segment.dropFirst())
            guard seen.insert(name).inserted else { continue }
            params.append(.fields([("name", .string(name)), ("value", .string(String(segment))), ("type", .string("path"))]))
        }
        return (url, params)
    }

    // MARK: Bodies

    /// The body, or the selected body and the inactive ones as variants. A GraphQL item's body
    /// is its query and variables.
    private mutating func makeBody(_ request: HTTPRequestModel, headers: inout [KeyValuePair]) -> DocumentValue? {
        if case .graphQL(let graphQL) = request.body {
            if !graphQL.operationName.trimmingCharacters(in: .whitespaces).isEmpty { operationNameCount += 1 }
            if !request.inactiveBodies.isEmpty { droppedBodyCount += 1 }
            return .fields([("query", .string(graphQL.query)), ("variables", .string(graphQL.variables))])
        }
        guard let active = body(request.body, headers: &headers) else {
            if !request.inactiveBodies.isEmpty { droppedBodyCount += 1 }
            return nil
        }
        var inactive: [(RequestBody, DocumentValue)] = []
        for other in request.inactiveBodies {
            if case .graphQL = other { continue }
            if let value = body(other, headers: &headers) { inactive.append((other, value)) }
        }
        if inactive.count < request.inactiveBodies.count { droppedBodyCount += 1 }
        guard !inactive.isEmpty else { return active }
        let variants = [(request.body, active, true)] + inactive.map { ($0.0, $0.1, false) }
        return .array(variants.map { body, value, selected in
            .fields([("title", .string(body.displayName)), ("selected", .bool(selected)), ("body", value)])
        })
    }

    private mutating func body(_ body: RequestBody, headers: inout [KeyValuePair]) -> DocumentValue? {
        switch body {
        case .none, .graphQL:
            return nil
        case .json(let text):
            guard !text.isEmpty else { return nil }
            return .fields([("type", .string("json")), ("data", .string(text))])
        case .raw(let text, let contentType):
            guard !text.isEmpty else { return nil }
            let type = contentType.trimmingCharacters(in: .whitespaces)
            let kind: String
            switch type.lowercased() {
            case "application/xml": kind = "xml"
            case "application/sparql-query": kind = "sparql"
            case "text/plain", "": kind = "text"
            default:
                kind = "text"
                if ExportText.contentTypeHeader(in: headers) == nil {
                    headers.append(KeyValuePair(key: "Content-Type", value: type))
                }
            }
            return .fields([("type", .string(kind)), ("data", .string(text))])
        case .formURLEncoded(let pairs):
            let rows = pairs.filter { !($0.key.isEmpty && $0.value.isEmpty) }.map(row)
            return rows.isEmpty ? nil : .fields([("type", .string("form-urlencoded")), ("data", .array(rows))])
        case .multipartFormData(let parts):
            let rows: [DocumentValue] = parts.filter { !($0.name.isEmpty && $0.value.isEmpty) }.map { part in
                if part.isFile {
                    filePartCount += 1
                    let fileName = part.fileName ?? URL(fileURLWithPath: part.value).lastPathComponent
                    return .fields([
                        ("name", .string(part.name)),
                        ("type", .string("file")),
                        ("value", .array(fileName.isEmpty ? [] : [.string(fileName)])),
                        ("contentType", part.contentType.flatMap(DocumentValue.text)),
                        ("disabled", .flag(!part.enabled)),
                    ])
                }
                return .fields([
                    ("name", .string(part.name)),
                    ("type", .string("text")),
                    ("value", .string(part.value)),
                    ("contentType", part.contentType.flatMap(DocumentValue.text)),
                    ("disabled", .flag(!part.enabled)),
                ])
            }
            return rows.isEmpty ? nil : .fields([("type", .string("multipart-form")), ("data", .array(rows))])
        }
    }

    private func messages(_ config: WebSocketConfig) -> [DocumentValue] {
        let selected = config.selectedMessage?.id
        return config.messages.map { message in
            .fields([
                ("title", .string(message.name)),
                ("selected", .bool(message.id == selected)),
                ("message", .fields([("type", .string(message.format.rawValue)), ("data", .string(message.body))])),
            ])
        }
    }

    // MARK: Auth, rows and variables

    private mutating func encodeAuth(_ policy: AuthPolicy) -> DocumentValue? {
        let (value, losses) = OpenCollectionAuth.encode(policy)
        // Dropped auth and settings are summed over the export into one warning each.
        for loss in losses {
            switch loss {
            case .droppedAuth(let name, let count):
                if let index = unsupportedAuthCounts.firstIndex(where: { $0.name == name }) {
                    unsupportedAuthCounts[index].count += count
                } else {
                    unsupportedAuthCounts.append((name, count))
                }
            case .droppedSettings(let names, _):
                for name in names where !unsupportedSettings.contains(name) { unsupportedSettings.append(name) }
            default:
                plan.warnings.warn(loss)
            }
        }
        return value
    }

    private func row(_ pair: KeyValuePair) -> DocumentValue {
        .fields([
            ("name", .string(pair.key)),
            ("value", .string(pair.value)),
            ("disabled", .flag(!pair.enabled)),
            ("description", .text(pair.description)),
        ])
    }

    /// Variable rows. A secret is marked so Bruno keeps its value on the machine; its value is
    /// written only when the export includes secrets.
    private func variables(_ rows: [KeyValuePair]) -> [DocumentValue] {
        rows.filter { !$0.key.isEmpty }.map { pair in
            .fields([
                ("name", .string(pair.key)),
                ("value", pair.secret && pair.value.isEmpty ? nil : .string(pair.value)),
                ("secret", .flag(pair.secret)),
                ("disabled", .flag(!pair.enabled)),
                ("description", .text(pair.description)),
            ])
        }
    }

    // MARK: Scripts and settings

    private mutating func scriptList(_ scripts: ScriptSet, preRequestOnly: Bool) -> DocumentValue? {
        guard scripts.hasRunnableScript else { return nil }
        guard scripts.isEnabled else {
            disabledScriptCount += 1
            return nil
        }
        if ExportText.usesForeignScriptAPI(scripts, foreign: ["pm.", "postman."]) { foreignScriptCount += 1 }
        var list: [DocumentValue] = []
        if scripts.hasRunnableScript(.preRequest) {
            list.append(.fields([("type", .string("before-request")), ("code", .string(scripts.preRequest))]))
        }
        if !preRequestOnly, scripts.hasRunnableScript(.postResponse) {
            list.append(.fields([("type", .string("after-response")), ("code", .string(scripts.postResponse))]))
        }
        return .list(list)
    }

    /// An HTTP request's (or level's) settings, Bruno's way: timeouts in milliseconds, and its
    /// defaults written out for a request so Bruno encodes the URL as Relay does.
    private mutating func httpSettings(_ settings: RequestSettings, encodesURL: Bool) -> DocumentValue? {
        noteUnsupported(settings)
        let value = DocumentValue.fields([
            ("encodeUrl", encodesURL ? .bool(true) : nil),
            ("timeout", settings.timeout.map { .decimal($0 * 1000) }),
            ("followRedirects", settings.followsRedirects.map(DocumentValue.bool)),
            ("maxRedirects", settings.maximumRedirects.map(DocumentValue.integer)),
            ("forwardAuthorizationHeader", settings.keepsAuthorizationAcrossOrigins.map(DocumentValue.bool)),
        ])
        return value.objectValue?.isEmpty == true ? nil : value
    }

    private mutating func webSocketSettings(_ settings: RequestSettings, pingInterval: TimeInterval?) -> DocumentValue? {
        var ignored = settings
        ignored.timeout = nil
        noteUnsupported(ignored, includingRedirects: true)
        let value = DocumentValue.fields([
            ("timeout", settings.timeout.map { .decimal($0 * 1000) }),
            ("keepAliveInterval", pingInterval.map { .decimal($0 * 1000) }),
        ])
        return value.objectValue?.isEmpty == true ? nil : value
    }

    private mutating func noteUnsupported(_ settings: RequestSettings, includingRedirects: Bool = false) {
        var names: [String] = []
        if settings.followsOriginalMethod != nil { names.append("original-method redirects") }
        if settings.verifiesCertificates != nil { names.append("certificate verification") }
        if settings.usesProxy != nil { names.append("proxy settings") }
        if includingRedirects, settings.followsRedirects != nil || settings.maximumRedirects != nil || settings.keepsAuthorizationAcrossOrigins != nil {
            names.append("WebSocket redirect settings")
        }
        for name in names where !unsupportedSettings.contains(name) { unsupportedSettings.append(name) }
    }

    // MARK: Warnings

    mutating func addSummaryWarnings() {
        if skippedCount > 0 {
            plan.warnings.warn(.droppedUnsupportedRequests(count: skippedCount))
        }
        for (name, count) in unsupportedAuthCounts {
            plan.warnings.warn(.droppedAuth(name: name, itemCount: count))
        }
        if droppedBodyCount > 0 {
            plan.warnings.warn(.droppedAlternativeBodies)
        }
        if filePartCount > 0 {
            plan.warnings.warn(.exportedFileFieldsWithoutFiles(.bruno))
        }
        if operationNameCount > 0 {
            plan.warnings.warn(.droppedGraphQLOperationNames)
        }
        if documentationCount > 0 {
            plan.warnings.warn(.droppedDocumentationFields(includingTags: false))
        }
        if maximumMessageSizeCount > 0 {
            plan.warnings.warn(.droppedMaximumMessageSizes)
        }
        if disabledScriptCount > 0 {
            plan.warnings.warn(.droppedDisabledScripts(count: disabledScriptCount))
        }
        if foreignScriptCount > 0 {
            plan.warnings.warn(.foreignScriptAPIs(.bruno))
        }
        if !unsupportedSettings.isEmpty {
            plan.warnings.warn(.droppedSettings(unsupportedSettings, .bruno))
        }
        plan.warnAboutUndefinedVariables(extra: plan.environments.flatMap(\.variables))
    }
}
