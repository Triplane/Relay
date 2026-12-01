import Foundation

/// Writes a collection or folder as a Postman Collection v2.1 document, the inverse of
/// `PostmanImporter`: what that importer reads back is what this writes, and what Postman can't
/// hold is reported in the result's warnings. Pure and synchronous.
nonisolated enum PostmanExporter {
    static let schemaURL = "https://schema.getpostman.com/json/collection/v2.1.0/collection.json"

    static func export(_ source: ExportSource, options: ExportOptions = ExportOptions()) -> ExportResult {
        var writer = Writer(plan: ExportPlan(source: source, options: options, foldsEnvironment: true))
        let document = writer.document()
        writer.addSummaryWarnings()
        return ExportResult(
            format: .postman,
            text: document.jsonString(pretty: true) + "\n",
            fileName: ExportFormat.postman.defaultFileName(for: writer.plan.name),
            requestCount: writer.requestCount,
            folderCount: writer.plan.folderCount,
            skippedCount: writer.skippedConnectionCount,
            warnings: writer.plan.warnings.warnings
        )
    }

    /// `text` with the characters the importer decodes in a query row escaped: `%`, `+` (a space
    /// to it), `&` and `#`, and `=` in a key. Everything else, `{{tokens}}` included, is kept.
    static func escapedQueryComponent(_ text: String, isKey: Bool) -> String {
        var result = ""
        for character in text {
            switch character {
            case "%": result += "%25"
            case "+": result += "%2B"
            case "&": result += "%26"
            case "#": result += "%23"
            case "=" where isKey: result += "%3D"
            default: result.append(character)
            }
        }
        return result
    }
}

nonisolated private struct Writer {
    var plan: ExportPlan
    private(set) var requestCount = 0
    private(set) var skippedConnectionCount = 0
    private var inactiveBodyCount = 0
    private var filePartCount = 0
    private var documentationCount = 0
    private var disabledScriptCount = 0
    private var foreignScriptCount = 0
    private var unsupportedSettings: [String] = []

    init(plan: ExportPlan) {
        self.plan = plan
    }

    mutating func document() -> DocumentValue {
        let info = DocumentValue.fields([
            ("_postman_id", .string(plan.id.uuidString.lowercased())),
            ("name", .string(plan.name)),
            ("schema", .string(PostmanExporter.schemaURL)),
        ])
        let items = makeItems(plan.items)
        let auth = encodeAuth(plan.auth)
        return .fields([
            ("info", info),
            ("item", .array(items)),
            ("auth", auth),
            ("event", events(plan.scripts)),
            ("variable", .list(variables(plan.variables))),
            ("protocolProfileBehavior", behavior(plan.settings)),
        ])
    }

    // MARK: Items

    private mutating func makeItems(_ items: [CollectionItem]) -> [DocumentValue] {
        items.compactMap { item in
            switch item {
            case .folder(let folder):
                return .fields([
                    ("name", .string(folder.name)),
                    ("item", .array(makeItems(folder.children))),
                    ("auth", encodeAuth(folder.auth)),
                    ("event", events(folder.scripts)),
                    ("variable", .list(variables(folder.variables))),
                    ("protocolProfileBehavior", behavior(folder.settings)),
                ])
            case .request(let id):
                guard let request = plan.requests[id] else { return nil }
                return makeRequest(request)
            }
        }
    }

    private mutating func makeRequest(_ request: HTTPRequestModel) -> DocumentValue? {
        guard request.connection == nil else {
            skippedConnectionCount += 1
            return nil
        }
        requestCount += 1
        if !request.inactiveBodies.isEmpty { inactiveBodyCount += 1 }

        var headers = request.headers
        let body = makeBody(request.body, headers: &headers)
        let documentation = request.documentation
        if !documentation.operationId.isEmpty || !documentation.tags.isEmpty || documentation.isDeprecated
            || !documentation.externalDocs.url.isEmpty || !documentation.externalDocs.description.isEmpty {
            documentationCount += 1
        }
        let description = [documentation.summary, documentation.description]
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .joined(separator: "\n\n")

        let details = DocumentValue.fields([
            ("auth", encodeAuth(request.auth)),
            ("method", .string(request.method.rawValue)),
            ("header", .array(headers.map(row))),
            ("body", body),
            ("url", url(request)),
            ("description", .text(description)),
        ])
        return .fields([
            ("name", .string(request.exportName)),
            ("event", events(request.scripts)),
            ("protocolProfileBehavior", behavior(request.settings)),
            ("request", details),
            ("response", .array([])),
        ])
    }

    // MARK: URL

    /// `url` as Postman writes it: the raw URL with the enabled query rows, and its parts.
    private func url(_ request: HTTPRequestModel) -> DocumentValue {
        var base = request.url.trimmingCharacters(in: .whitespacesAndNewlines)
        var hash: String?
        if let index = base.firstIndex(of: "#") {
            hash = String(base[base.index(after: index)...])
            base = String(base[..<index])
        }
        var inlineQuery: [(key: String, value: String)] = []
        if let index = base.firstIndex(of: "?") {
            let query = base[base.index(after: index)...]
            base = String(base[..<index])
            inlineQuery = query.split(separator: "&", omittingEmptySubsequences: true).map { piece in
                guard let equals = piece.firstIndex(of: "=") else { return (String(piece), "") }
                return (String(piece[..<equals]), String(piece[piece.index(after: equals)...]))
            }
        }

        // Rows from the URL are already encoded; the editor's rows are escaped for the importer.
        var query: [DocumentValue] = inlineQuery.map { piece in
            .fields([("key", .string(piece.key)), ("value", .string(piece.value))])
        }
        var rawQuery = inlineQuery.map { $0.value.isEmpty && !$0.key.isEmpty ? $0.key : "\($0.key)=\($0.value)" }
        for param in request.queryParams where !(param.key.isEmpty && param.value.isEmpty) {
            let key = PostmanExporter.escapedQueryComponent(param.key, isKey: true)
            let value = PostmanExporter.escapedQueryComponent(param.value, isKey: false)
            query.append(.fields([
                ("key", .string(key)),
                ("value", .string(value)),
                ("disabled", .flag(!param.enabled)),
                ("description", .text(param.description)),
            ]))
            if param.enabled, !param.key.isEmpty { rawQuery.append("\(key)=\(value)") }
        }

        var raw = base
        if !rawQuery.isEmpty { raw += "?" + rawQuery.joined(separator: "&") }
        if let hash { raw += "#" + hash }

        let parts = Self.parts(of: base)
        // A `:name` segment is a path variable to Postman; giving it itself as its value keeps
        // the URL Relay sends, and the importer reads it back unchanged.
        let pathVariables = parts.path.filter { $0.hasPrefix(":") && $0.count > 1 }.map { segment in
            DocumentValue.fields([("key", .string(String(segment.dropFirst()))), ("value", .string(segment))])
        }

        return .fields([
            ("raw", .string(raw)),
            ("protocol", parts.scheme.map(DocumentValue.string)),
            ("host", parts.host.isEmpty ? nil : .array(parts.host.map(DocumentValue.string))),
            ("port", parts.port.map(DocumentValue.string)),
            ("path", parts.path.isEmpty ? nil : .array(parts.path.map(DocumentValue.string))),
            ("query", .list(query)),
            ("hash", hash.map(DocumentValue.string)),
            ("variable", .list(pathVariables)),
        ])
    }

    /// A URL without its query and fragment, split as Postman splits it. A host holding a
    /// `{{token}}` stays in one piece.
    static func parts(of url: String) -> (scheme: String?, host: [String], port: String?, path: [String]) {
        var rest = Substring(url)
        var scheme: String?
        if RequestEncoding.hasScheme(url), let range = rest.range(of: "://") {
            scheme = String(rest[..<range.lowerBound])
            rest = rest[range.upperBound...]
        }
        let slash = rest.firstIndex(of: "/") ?? rest.endIndex
        var authority = String(rest[..<slash])
        let pathText = rest[slash...].drop { $0 == "/" }
        var port: String?
        if let colon = authority.lastIndex(of: ":"), !authority[colon...].contains("]") {
            let candidate = authority[authority.index(after: colon)...]
            if !candidate.isEmpty, candidate.allSatisfy(\.isNumber) || (candidate.hasPrefix("{{") && candidate.hasSuffix("}}")) {
                port = String(candidate)
                authority = String(authority[..<colon])
            }
        }
        let host = authority.isEmpty ? [] : (authority.contains("{{") ? [authority] : authority.split(separator: ".", omittingEmptySubsequences: false).map(String.init))
        let path = pathText.isEmpty && !rest[slash...].hasPrefix("/") ? [] : pathText.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        return (scheme, host, port, path)
    }

    // MARK: Body

    private mutating func makeBody(_ body: RequestBody, headers: inout [KeyValuePair]) -> DocumentValue? {
        switch body {
        case .none:
            return nil
        case .json(let text):
            guard !text.isEmpty else { return nil }
            return raw(text, language: "json")
        case .raw(let text, let contentType):
            guard !text.isEmpty else { return nil }
            let type = contentType.trimmingCharacters(in: .whitespaces)
            switch type.lowercased() {
            case "application/xml": return raw(text, language: "xml")
            case "text/html": return raw(text, language: "html")
            case "application/javascript": return raw(text, language: "javascript")
            case "text/plain", "": return raw(text, language: "text")
            default:
                // Postman only implies the four types above, so any other is sent as a header.
                if ExportText.contentTypeHeader(in: headers) == nil {
                    headers.append(KeyValuePair(key: "Content-Type", value: type))
                }
                return raw(text, language: "text")
            }
        case .formURLEncoded(let pairs):
            let rows = pairs.filter { !($0.key.isEmpty && $0.value.isEmpty) }.map(row)
            return rows.isEmpty ? nil : .fields([("mode", .string("urlencoded")), ("urlencoded", .array(rows))])
        case .multipartFormData(let parts):
            let rows: [DocumentValue] = parts.filter { !($0.name.isEmpty && $0.value.isEmpty) }.map { part in
                if part.isFile {
                    filePartCount += 1
                    return .fields([
                        ("key", .string(part.name)),
                        ("type", .string("file")),
                        ("src", .text(part.fileName ?? URL(fileURLWithPath: part.value).lastPathComponent)),
                        ("disabled", .flag(!part.enabled)),
                        ("contentType", part.contentType.flatMap(DocumentValue.text)),
                    ])
                }
                return .fields([
                    ("key", .string(part.name)),
                    ("value", .string(part.value)),
                    ("type", .string("text")),
                    ("disabled", .flag(!part.enabled)),
                    ("contentType", part.contentType.flatMap(DocumentValue.text)),
                ])
            }
            return rows.isEmpty ? nil : .fields([("mode", .string("formdata")), ("formdata", .array(rows))])
        case .graphQL(let graphQL):
            return .fields([
                ("mode", .string("graphql")),
                ("graphql", .fields([
                    ("query", .string(graphQL.query)),
                    ("variables", .string(graphQL.variables)),
                    ("operationName", .text(graphQL.operationName)),
                ])),
            ])
        }
    }

    private func raw(_ text: String, language: String) -> DocumentValue {
        .fields([
            ("mode", .string("raw")),
            ("raw", .string(text)),
            ("options", .fields([("raw", .fields([("language", .string(language))]))])),
        ])
    }

    // MARK: Auth and rows

    private mutating func encodeAuth(_ policy: AuthPolicy) -> DocumentValue? {
        let (block, losses) = PostmanAuth.encode(policy)
        for loss in losses { plan.warnings.warn(loss) }
        return block
    }

    private func row(_ pair: KeyValuePair) -> DocumentValue {
        .fields([
            ("key", .string(pair.key)),
            ("value", .string(pair.value)),
            ("type", .string("text")),
            ("disabled", .flag(!pair.enabled)),
            ("description", .text(pair.description)),
        ])
    }

    private func variables(_ rows: [KeyValuePair]) -> [DocumentValue] {
        rows.filter { !$0.key.isEmpty }.map { pair in
            .fields([
                ("key", .string(pair.key)),
                ("value", .string(pair.value)),
                ("type", .string("string")),
                ("disabled", .flag(!pair.enabled)),
                ("description", .text(pair.description)),
            ])
        }
    }

    // MARK: Scripts and settings

    private mutating func events(_ scripts: ScriptSet) -> DocumentValue? {
        guard scripts.hasRunnableScript else { return nil }
        guard scripts.isEnabled else {
            disabledScriptCount += 1
            return nil
        }
        if ExportText.usesForeignScriptAPI(scripts, foreign: ["bru."]) { foreignScriptCount += 1 }
        let events: [DocumentValue] = [(ScriptPhase.preRequest, "prerequest"), (.postResponse, "test")].compactMap { phase, listen in
            guard scripts.hasRunnableScript(phase) else { return nil }
            let lines = scripts.source(for: phase).split(separator: "\n", omittingEmptySubsequences: false)
            return .fields([
                ("listen", .string(listen)),
                ("script", .fields([
                    ("type", .string("text/javascript")),
                    ("exec", .array(lines.map { .string(String($0)) })),
                ])),
            ])
        }
        return .list(events)
    }

    private mutating func behavior(_ settings: RequestSettings) -> DocumentValue? {
        if settings.timeout != nil, !unsupportedSettings.contains("timeouts") { unsupportedSettings.append("timeouts") }
        if settings.usesProxy != nil, !unsupportedSettings.contains("proxy settings") { unsupportedSettings.append("proxy settings") }
        let behavior = DocumentValue.fields([
            ("followRedirects", settings.followsRedirects.map(DocumentValue.bool)),
            ("maxRedirects", settings.maximumRedirects.map(DocumentValue.integer)),
            ("followOriginalHttpMethod", settings.followsOriginalMethod.map(DocumentValue.bool)),
            ("followAuthorizationHeader", settings.keepsAuthorizationAcrossOrigins.map(DocumentValue.bool)),
            ("strictSSL", settings.verifiesCertificates.map(DocumentValue.bool)),
        ])
        return behavior.objectValue?.isEmpty == true ? nil : behavior
    }

    // MARK: Warnings

    mutating func addSummaryWarnings() {
        if skippedConnectionCount > 0 {
            plan.warnings.warn(.droppedWebSocketRequests(count: skippedConnectionCount))
        }
        if inactiveBodyCount > 0 {
            plan.warnings.warn(.droppedInactiveBodies)
        }
        if filePartCount > 0 {
            plan.warnings.warn(.exportedFileFieldsWithoutFiles(.postman))
        }
        if documentationCount > 0 {
            plan.warnings.warn(.droppedDocumentationFields(includingTags: true))
        }
        if disabledScriptCount > 0 {
            plan.warnings.warn(.droppedDisabledScripts(count: disabledScriptCount))
        }
        if foreignScriptCount > 0 {
            plan.warnings.warn(.foreignScriptAPIs(.postman))
        }
        if !unsupportedSettings.isEmpty {
            plan.warnings.warn(.droppedSettings(unsupportedSettings, .postman))
        }
        plan.warnAboutUndefinedVariables()
    }
}
