import Foundation

/// Converts Postman Collection v2.0/v2.1 documents into a Relay collection. Pure and synchronous;
/// parsing blocks the caller, so run it off the main actor.
nonisolated enum PostmanImporter {
    static let defaultTitle = "Imported Collection"

    /// Parses and imports collection JSON. Callers that don't know the format should use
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
        guard root.objectValue != nil, root["info"]?.objectValue != nil else {
            throw ImportError.invalid("The file isn't a Postman collection.")
        }
        var builder = Builder(support: ImportBuilderSupport(workspaceId: workspaceId, parseWarnings: parseWarnings))
        return try builder.build(root: root)
    }
}

// MARK: - Builder

/// Maps Postman's nodes onto Relay's model; `ImportBuilderSupport` does the rest.
nonisolated private struct Builder {
    var support: ImportBuilderSupport

    mutating func build(root: DocumentValue) throws -> ImportResult {
        let info = root["info"]
        let title = info?["name"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
            ?? PostmanImporter.defaultTitle

        noteExtras(of: root)
        if ImportBuilderSupport.hasText(info?["description"]) { support.tally.count(.droppedDescriptions) }

        let (collectionAuth, inherited) = support.rootAuth(auth(root["auth"]))
        var items = makeItems(root["item"]?.arrayValue ?? [], auth: inherited, renames: [])
        try support.requireRequests()

        let (collectionVariables, renames) = parseVariables(root["variable"])
        var variables = collectionVariables
        var rootAuth = collectionAuth
        support.applyRenames(renames, variables: &variables, rootAuth: &rootAuth, items: &items)

        return support.result(
            format: .postman,
            formatVersion: ImportFormatDetector.postmanVersion(root),
            title: title,
            apiVersion: apiVersion(info?["version"]),
            collection: Collection(name: title, items: items, scripts: scripts(from: root["event"]), settings: settings(from: root)),
            variables: variables,
            rootAuth: rootAuth,
            undefinedVariables: .postmanCollection
        )
    }

    // MARK: Items

    /// `renames` are the variable renames made by enclosing folders, applied to everything inside.
    private mutating func makeItems(_ values: [DocumentValue], auth inherited: InheritedAuth, renames: [ImportPlan.VariableRename]) -> [CollectionItem] {
        var items: [CollectionItem] = []
        for value in values where value.objectValue != nil {
            noteExtras(of: value)

            if let children = value["item"]?.arrayValue {
                if ImportBuilderSupport.hasText(value["description"]) { support.tally.count(.droppedDescriptions) }
                let (folderVariables, folderRenames) = parseVariables(value["variable"])
                let nestedRenames = renames + folderRenames
                let (folderAuth, childAuth) = support.folderAuth(auth(value["auth"]), inheriting: inherited)
                support.folderCount += 1
                let name = value["name"]?.scalarText?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty ?? "Folder"
                items.append(.folder(
                    name: name,
                    children: makeItems(children, auth: childAuth, renames: nestedRenames),
                    variables: ImportPlan.rewrite(folderVariables, renames: nestedRenames),
                    auth: folderAuth.mapFields { ImportPlan.rewrite($1, renames: nestedRenames) },
                    scripts: scripts(from: value["event"]),
                    settings: settings(from: value)
                ))
            } else if let request = value["request"], let model = makeRequest(item: value, request: request, auth: inherited) {
                support.requests.append(ImportPlan.rewrite(model, renames: renames))
                items.append(.request(id: model.id))
            }
        }
        return items
    }

    private mutating func auth(_ value: DocumentValue?) -> ImportedAuth {
        support.auth(PostmanAuth.decode(value))
    }

    // MARK: Requests

    private mutating func makeRequest(item: DocumentValue, request: DocumentValue, auth inherited: InheritedAuth) -> HTTPRequestModel? {
        guard let method = support.method(request["method"]?.stringValue ?? "") else { return nil }

        if ImportBuilderSupport.isPresent(request["proxy"]) || ImportBuilderSupport.isPresent(request["certificate"]) {
            support.tally.count(.droppedProxyAndCertificateSettings)
        }

        let urlValue: DocumentValue? = if case .string = request { request } else { request["url"] }
        let (url, queryParams) = makeURL(urlValue)
        let headers = makeHeaders(request["header"])
        let body = support.body(makeBody(request["body"], headers: headers), sentWith: method)
        let authPolicy = support.requestAuth(auth(request["auth"]), inheriting: inherited)

        let name = item["name"]?.scalarText?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
            ?? ImportBuilderSupport.defaultRequestName(method: method, url: url)

        return HTTPRequestModel(
            name: name,
            method: method,
            url: url,
            headers: headers,
            queryParams: queryParams,
            body: body,
            auth: authPolicy,
            documentation: RequestDocumentation(description: requestDescription(item: item, request: request)),
            scripts: scripts(from: item["event"]),
            settings: settings(from: item),
            workspaceId: support.workspaceId
        )
    }

    /// The request settings an item's `protocolProfileBehavior` sets. Postman inherits them from
    /// folders and the collection as Relay does.
    private func settings(from item: DocumentValue) -> RequestSettings {
        guard let behavior = item["protocolProfileBehavior"] else { return RequestSettings() }
        return RequestSettings(
            followsRedirects: behavior["followRedirects"]?.boolValue,
            maximumRedirects: behavior["maxRedirects"]?.doubleValue.flatMap { $0 >= 1 && $0.isFinite ? Int($0) : nil },
            followsOriginalMethod: behavior["followOriginalHttpMethod"]?.boolValue,
            keepsAuthorizationAcrossOrigins: behavior["followAuthorizationHeader"]?.boolValue,
            verifiesCertificates: behavior["strictSSL"]?.boolValue
        )
    }

    /// The `protocolProfileBehavior` keys `settings(from:)` reads.
    private static let mappedBehaviorKeys: Set<String> = [
        "followRedirects", "maxRedirects", "followOriginalHttpMethod", "followAuthorizationHeader", "strictSSL",
    ]

    /// The request's description, which Postman writes on the request and older exports on the
    /// item. Both are kept when they differ.
    private func requestDescription(item: DocumentValue, request: DocumentValue) -> String {
        let texts = [descriptionText(request["description"]), descriptionText(item["description"])]
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        return texts.count == 2 && texts[0] == texts[1] ? texts[0] : texts.joined(separator: "\n\n")
    }

    // MARK: URL

    private mutating func makeURL(_ value: DocumentValue?) -> (url: String, query: [KeyValuePair]) {
        switch value {
        case .string(let raw):
            let extracted = RequestEncoding.extractQuery(from: raw.trimmingCharacters(in: .whitespacesAndNewlines))
            return (support.substitutingPathVariables(in: extracted.url, values: [:]), extracted.params)
        case .object:
            break
        default:
            return ("", [])
        }
        guard let value else { return ("", []) }

        let raw = value["raw"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let extracted = RequestEncoding.extractQuery(from: raw)
        let base = raw.isEmpty ? urlFromParts(value) : extracted.url

        let query: [KeyValuePair]
        if let rows = value["query"]?.arrayValue {
            query = rows.compactMap { row in
                guard row.objectValue != nil else { return nil }
                let key = row["key"]?.scalarText ?? ""
                let rowValue = row["value"]?.scalarText ?? ""
                guard !key.isEmpty || !rowValue.isEmpty else { return nil }
                return KeyValuePair(
                    key: RequestEncoding.decodeQueryComponent(key, plusAsSpace: true),
                    value: RequestEncoding.decodeQueryComponent(rowValue, plusAsSpace: true),
                    enabled: row["disabled"]?.boolValue != true,
                    description: descriptionText(row["description"])
                )
            }
        } else {
            query = extracted.params
        }

        var pathValues: [String: String] = [:]
        for variable in value["variable"]?.arrayValue ?? [] {
            guard let name = (variable["key"] ?? variable["id"])?.scalarText, !name.isEmpty else { continue }
            if let text = variable["value"]?.scalarText, !text.isEmpty {
                pathValues[name] = text
            }
        }
        return (support.substitutingPathVariables(in: base, values: pathValues), query)
    }

    private func urlFromParts(_ value: DocumentValue) -> String {
        func joined(_ part: DocumentValue?, separator: String) -> String {
            switch part {
            case .string(let text):
                text
            case .array(let segments):
                segments.compactMap { $0.scalarText ?? $0["value"]?.scalarText }.joined(separator: separator)
            default:
                ""
            }
        }

        var url = ""
        if let scheme = value["protocol"]?.stringValue, !scheme.isEmpty { url += "\(scheme)://" }
        url += joined(value["host"], separator: ".")
        if let port = value["port"]?.scalarText, !port.isEmpty { url += ":\(port)" }
        let path = joined(value["path"], separator: "/")
        if !path.isEmpty { url += path.hasPrefix("/") ? path : "/\(path)" }
        if let hash = value["hash"]?.stringValue, !hash.isEmpty { url += "#\(hash)" }
        return url
    }

    // MARK: Headers

    private func makeHeaders(_ value: DocumentValue?) -> [KeyValuePair] {
        switch value {
        case .array(let rows):
            return rows.compactMap { row in
                guard row.objectValue != nil else { return nil }
                let key = row["key"]?.scalarText ?? ""
                let headerValue = row["value"]?.scalarText ?? ""
                guard !key.isEmpty || !headerValue.isEmpty else { return nil }
                return KeyValuePair(
                    key: key,
                    value: headerValue,
                    enabled: row["disabled"]?.boolValue != true,
                    description: descriptionText(row["description"])
                )
            }
        case .string(let text):
            // v2.0 allows "Key: Value" lines; a leading "//" disables a line.
            return text.split(whereSeparator: \.isNewline).compactMap { line in
                var line = line.trimmingCharacters(in: .whitespaces)
                var enabled = true
                if line.hasPrefix("//") {
                    enabled = false
                    line = String(line.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                }
                guard let colon = line.firstIndex(of: ":") else { return nil }
                let key = line[..<colon].trimmingCharacters(in: .whitespaces)
                guard !key.isEmpty else { return nil }
                return KeyValuePair(
                    key: key,
                    value: line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces),
                    enabled: enabled
                )
            }
        default:
            return []
        }
    }

    // MARK: Body

    private mutating func makeBody(_ value: DocumentValue?, headers: [KeyValuePair]) -> RequestBody {
        guard let value, value.objectValue != nil, value["disabled"]?.boolValue != true else { return .none }

        switch value["mode"]?.stringValue {
        case "raw":
            let text = value["raw"]?.scalarText ?? ""
            guard !text.isEmpty else { return .none }
            if let headerType = ImportBuilderSupport.contentType(in: headers) {
                return ImportBuilderSupport.textBody(text, contentType: headerType)
            }
            switch value["options"]?["raw"]?["language"]?.stringValue?.lowercased() {
            case "json": return .json(text)
            case "xml": return .raw(text, contentType: "application/xml")
            case "html": return .raw(text, contentType: "text/html")
            case "javascript": return .raw(text, contentType: "application/javascript")
            default: return .raw(text, contentType: "text/plain")
            }

        case "urlencoded":
            let pairs: [KeyValuePair] = (value["urlencoded"]?.arrayValue ?? []).compactMap { row in
                guard let key = row["key"]?.scalarText else { return nil }
                let rowValue = row["value"]?.scalarText ?? ""
                guard !key.isEmpty || !rowValue.isEmpty else { return nil }
                return KeyValuePair(
                    key: key,
                    value: rowValue,
                    enabled: row["disabled"]?.boolValue != true,
                    description: descriptionText(row["description"])
                )
            }
            return pairs.isEmpty ? .none : .formURLEncoded(pairs)

        case "formdata":
            var parts: [MultipartPart] = []
            for row in value["formdata"]?.arrayValue ?? [] {
                guard let key = row["key"]?.scalarText else { continue }
                if row["type"]?.stringValue == "file" {
                    support.tally.count(.droppedFileFields)
                } else {
                    parts.append(MultipartPart(
                        name: key,
                        value: row["value"]?.scalarText ?? "",
                        enabled: row["disabled"]?.boolValue != true,
                        contentType: row["contentType"]?.stringValue?.nonEmpty
                    ))
                }
            }
            return parts.isEmpty ? .none : .multipartFormData(parts)

        case "graphql":
            let graphQL = value["graphql"]
            return .graphQL(GraphQLBody(
                query: graphQL?["query"]?.scalarText ?? "",
                variables: ImportBuilderSupport.graphQLVariables(graphQL?["variables"]),
                operationName: graphQL?["operationName"]?.stringValue ?? ""
            ))

        case "file":
            support.tally.count(.droppedBinaryBodies)
            return .none

        default:
            return .none
        }
    }

    // MARK: Variables

    /// A collection's or folder's `variable` array.
    private mutating func parseVariables(_ value: DocumentValue?) -> ([KeyValuePair], [ImportPlan.VariableRename]) {
        support.variables((value?.arrayValue ?? []).compactMap { row in
            guard let key = (row["key"] ?? row["id"])?.scalarText, !key.isEmpty else { return nil }
            let text: String = switch row["value"] {
            case .some(let scalar) where scalar.scalarText != nil: scalar.scalarText ?? ""
            case .some(let structured): structured.jsonString(pretty: false)
            case .none: ""
            }
            return KeyValuePair(
                key: key,
                value: text,
                enabled: row["disabled"]?.boolValue != true,
                description: descriptionText(row["description"])
            )
        })
    }

    // MARK: Extras

    /// Counts what an item or the collection carries that isn't imported as it is: scripts (which
    /// wait for Allow), saved examples and settings Relay doesn't have.
    private mutating func noteExtras(of value: DocumentValue) {
        if hasScript(value["event"]) { support.tally.count(.scriptsNeedApproval) }
        support.tally.count(.droppedExamples, by: value["response"]?.arrayValue?.count ?? 0)
        for key in value["protocolProfileBehavior"]?.objectValue?.keys ?? [] where !Self.mappedBehaviorKeys.contains(key) {
            support.tally.note(key, as: .unmappedSettings)
        }
    }

    /// An item's `prerequest` and `test` scripts. They don't run until the user allows them on this
    /// Mac (`ScriptApprovals`). Disabled events are skipped, and several of one kind are joined in
    /// order.
    private func scripts(from events: DocumentValue?) -> ScriptSet {
        var preRequest: [String] = []
        var postResponse: [String] = []
        for event in events?.arrayValue ?? [] {
            if event["disabled"]?.boolValue == true { continue }
            let source: String
            switch event["script"]?["exec"] {
            case .string(let text):
                source = text
            case .array(let lines):
                source = lines.map { $0.stringValue ?? "" }.joined(separator: "\n")
            default:
                continue
            }
            guard !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            switch event["listen"]?.stringValue {
            case "prerequest": preRequest.append(source)
            case "test": postResponse.append(source)
            default: continue
            }
        }
        return ScriptSet(preRequest: preRequest.joined(separator: "\n\n"), postResponse: postResponse.joined(separator: "\n\n"))
    }

    private func hasScript(_ events: DocumentValue?) -> Bool {
        (events?.arrayValue ?? []).contains { event in
            switch event["script"]?["exec"] {
            case .string(let text):
                !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            case .array(let lines):
                lines.contains { !($0.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            default:
                false
            }
        }
    }

    private func descriptionText(_ value: DocumentValue?) -> String {
        ImportBuilderSupport.descriptionText(value)
    }

    private func apiVersion(_ value: DocumentValue?) -> String? {
        if let text = value?.scalarText, !text.isEmpty { return text }
        guard let object = value?.objectValue else { return nil }
        let parts = ["major", "minor", "patch"].compactMap { object[$0]?.scalarText }
        return parts.isEmpty ? nil : parts.joined(separator: ".")
    }
}
