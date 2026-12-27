import Foundation

/// Converts OpenAPI 3.0/3.1 documents into a Relay collection. Pure and synchronous; parsing
/// blocks the caller, so run it off the main actor.
nonisolated enum OpenAPIImporter {
    static let baseURLVariable = "baseUrl"

    static func importSpec(_ text: String, sourceURL: URL? = nil, workspaceId: UUID = UUID()) throws -> ImportResult {
        let parsed: (value: DocumentValue, warnings: [ConversionWarning])
        do {
            parsed = try DocumentValue.parse(text)
        } catch {
            throw ImportError.invalid(error.localizedDescription)
        }
        var result = try importSpec(root: parsed.value, parseWarnings: parsed.warnings, sourceURL: sourceURL, workspaceId: workspaceId)
        result.specDigest = SpecSource.digest(ofSpecText: text)
        return result
    }

    /// Imports an already-parsed spec.
    static func importSpec(root: DocumentValue, parseWarnings: [ConversionWarning] = [], sourceURL: URL? = nil, workspaceId: UUID = UUID()) throws -> ImportResult {
        let document = OpenAPIDocument(root: root)
        parseWarnings.forEach(document.warn)
        var builder = try Builder(document: document, sourceURL: sourceURL, workspaceId: workspaceId)
        return try builder.build()
    }
}

// MARK: - Builder

nonisolated private struct Builder {
    private static let methods: [String: HTTPMethod] = [
        "get": .get, "put": .put, "post": .post, "delete": .delete,
        "options": .options, "head": .head, "patch": .patch,
        "trace": HTTPMethod(rawValue: "TRACE")!, "query": HTTPMethod(rawValue: "QUERY")!
    ]
    private static let ignoredHeaderParameters: Set<String> = ["accept", "content-type", "authorization"]

    let document: OpenAPIDocument
    let generator: OpenAPIExampleGenerator
    let security: OpenAPISecurityMapper
    let sourceURL: URL?
    let workspaceId: UUID
    let specVersion: String
    let paths: DocumentObject

    private var baseURL: String?
    private var variableNames: [String] = []
    private var skippedOperationCount = 0
    private var droppedBodyCount = 0
    private var placeholderPathCount = 0

    init(document: OpenAPIDocument, sourceURL: URL?, workspaceId: UUID) throws {
        let root = document.root
        guard case .object(let rootObject) = root else {
            throw ImportError.invalid("The file isn't an OpenAPI document.")
        }
        if rootObject["swagger"] != nil {
            throw ImportError.invalid("Swagger 2.0 isn't supported. Convert the spec to OpenAPI 3 first.")
        }
        guard let version = rootObject["openapi"]?.scalarText, !version.isEmpty else {
            throw ImportError.invalid("The file isn't an OpenAPI 3 document: it has no openapi version.")
        }
        if version.hasPrefix("3.0") || version.hasPrefix("3.1") {
            // Supported.
        } else if version.hasPrefix("3.") {
            document.warn(.newerOpenAPIVersion(version))
        } else {
            throw ImportError.invalid("OpenAPI \(version) isn't supported. Relay imports OpenAPI 3.0 and 3.1.")
        }
        guard let paths = document.resolve(rootObject["paths"])?.objectValue,
              paths.keys.contains(where: { $0.hasPrefix("/") }) else {
            throw ImportError.invalid("The spec has no paths to import.")
        }

        self.document = document
        self.generator = OpenAPIExampleGenerator(document: document)
        self.security = OpenAPISecurityMapper(document: document)
        self.sourceURL = sourceURL
        self.workspaceId = workspaceId
        self.specVersion = version
        self.paths = paths
    }

    mutating func build() throws -> ImportResult {
        let root = document.root
        let title = root["info"]?["title"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
            .nonEmpty ?? "Imported API"

        baseURL = serverURL(root["servers"])
        if baseURL == nil {
            document.warn(.noServer)
        }

        let rootSecurity = security.map(root["security"])
        if let rootSecurity { addVariables(rootSecurity.variables) }
        let rootAuth = rootSecurity?.auth

        var requestsByTag: [String: [HTTPRequestModel]] = [:]
        var tagOrder = (root["tags"]?.arrayValue ?? []).compactMap { $0["name"]?.stringValue }
        var untagged: [HTTPRequestModel] = []

        for pathEntry in paths.entries where pathEntry.key.hasPrefix("/") {
            guard let pathItem = document.resolve(pathEntry.value) else { continue }
            for (method, operationValue) in operations(in: pathItem) {
                guard let operation = document.resolve(operationValue), operation.objectValue != nil else { continue }

                let request = makeRequest(
                    method: method,
                    path: pathEntry.key,
                    pathItem: pathItem,
                    operation: operation,
                    rootAuth: rootAuth,
                    rootSecurity: rootSecurity
                )

                if let tag = operation["tags"]?.arrayValue?.first?.stringValue {
                    if requestsByTag[tag] == nil, !tagOrder.contains(tag) {
                        tagOrder.append(tag)
                    }
                    requestsByTag[tag, default: []].append(request)
                } else {
                    untagged.append(request)
                }
            }
        }

        let taggedCount = requestsByTag.values.reduce(0) { $0 + $1.count }
        guard taggedCount + untagged.count > 0 else {
            throw ImportError.invalid("The spec has no operations Relay can import.")
        }

        var items: [CollectionItem] = []
        var orderedRequests: [HTTPRequestModel] = []
        var folderCount = 0
        let usedTags = tagOrder.filter { requestsByTag[$0] != nil }

        if usedTags.count == 1, untagged.isEmpty {
            orderedRequests = requestsByTag[usedTags[0]] ?? []
            items = orderedRequests.map { .request(id: $0.id) }
        } else {
            for tag in usedTags {
                let tagged = requestsByTag[tag] ?? []
                items.append(.folder(name: tag, children: tagged.map { .request(id: $0.id) }))
                orderedRequests += tagged
                folderCount += 1
            }
            items += untagged.map { .request(id: $0.id) }
            orderedRequests += untagged
        }

        addSummaryWarnings(root: root, operationCount: orderedRequests.count)
        if SpecURLPolicy.isRefusedRemoteURL(sourceURL) {
            document.warn(.specURLHoldsCredentials)
        }

        var variables = [KeyValuePair(key: OpenAPIImporter.baseURLVariable, value: baseURL ?? "")]
        // Credential placeholders: their values stay on this Mac.
        variables += variableNames.map { KeyValuePair(key: $0, value: "", secret: true) }

        return ImportResult(
            format: .openAPI,
            formatVersion: specVersion,
            title: title,
            apiVersion: root["info"]?["version"]?.scalarText,
            baseURL: baseURL,
            collection: Collection(name: title, items: items),
            requests: orderedRequests,
            variables: variables,
            rootAuth: rootAuth.map { .custom($0) } ?? .inherit,
            folderCount: folderCount,
            skippedRequestCount: skippedOperationCount,
            warnings: document.warnings,
            sourceURL: sourceURL
        )
    }

    private mutating func addSummaryWarnings(root: DocumentValue, operationCount: Int) {
        if droppedBodyCount > 0 {
            document.warn(.droppedOperationBodies(count: droppedBodyCount))
        }
        if placeholderPathCount > 0 {
            document.warn(.pathParametersWithoutExamples(count: placeholderPathCount))
        }
        if let webhooks = root["webhooks"]?.objectValue, !webhooks.isEmpty {
            document.warn(.droppedWebhooks)
        }
        if operationCount > ImportResult.largeImportThreshold {
            document.warn(.largeSpec(operationCount: operationCount))
        }
    }

    private mutating func addVariables(_ names: [String]) {
        for name in names where !variableNames.contains(name) {
            variableNames.append(name)
        }
    }

    // MARK: Requests

    /// The path item's operations in document order, including OAS 3.2 `additionalOperations`
    /// (keyed by custom method name). Additional operations whose method Relay can't send are
    /// counted as skipped.
    private mutating func operations(in pathItem: DocumentValue) -> [(method: HTTPMethod, operation: DocumentValue)] {
        var operations: [(method: HTTPMethod, operation: DocumentValue)] = []
        for entry in pathItem.objectValue?.entries ?? [] {
            let key = entry.key.lowercased()
            if let method = Self.methods[key] {
                operations.append((method, entry.value))
            } else if key == "additionaloperations" {
                for additional in document.resolve(entry.value)?.objectValue?.entries ?? [] {
                    guard let method = HTTPMethod(rawValue: additional.key) else {
                        skippedOperationCount += 1
                        document.warn(.skippedOperationMethod(additional.key))
                        continue
                    }
                    operations.append((method, additional.value))
                }
            }
        }
        return operations
    }

    private mutating func makeRequest(
        method: HTTPMethod,
        path: String,
        pathItem: DocumentValue,
        operation: DocumentValue,
        rootAuth: AuthConfig?,
        rootSecurity: OpenAPIMappedSecurity?
    ) -> HTTPRequestModel {
        let parameters = mergedParameters(pathItem: pathItem, operation: operation)

        var headers: [KeyValuePair] = []
        var queryParams: [KeyValuePair] = []
        var cookies: [(text: String, required: Bool)] = []
        var pathValues: [String: DocumentValue] = [:]

        for parameter in parameters {
            guard let name = parameter["name"]?.stringValue, !name.isEmpty else { continue }
            let location = parameter["in"]?.stringValue
            let required = parameter["required"]?.boolValue ?? (location == "path")
            let description = parameter["description"]?.stringValue ?? ""
            let value = parameterExample(parameter)

            switch location {
            case "path":
                if let value { pathValues[name] = value }
            case "query":
                let style = parameter["style"]?.stringValue ?? "form"
                let explode = parameter["explode"]?.boolValue ?? (style == "form")
                queryParams += queryPairs(name: name, value: value, style: style, explode: explode,
                                          required: required, description: description)
            case "header":
                guard !Self.ignoredHeaderParameters.contains(name.lowercased()) else { continue }
                let explode = parameter["explode"]?.boolValue ?? false
                headers.append(KeyValuePair(key: name, value: value.map { Self.simpleText($0, explode: explode) } ?? "",
                                            enabled: required, description: description))
            case "cookie":
                let explode = parameter["explode"]?.boolValue ?? true
                let text = value.map { Self.simpleText($0, explode: explode) } ?? ""
                cookies.append(("\(name)=\(text)", required))
            default:
                continue
            }
        }

        // Security: an operation-level `security` replaces the root requirement.
        let operationSecurity = operation["security"] == nil ? rootSecurity : security.map(operation["security"])
        let effectiveSecurity = operationSecurity ?? OpenAPIMappedSecurity()
        addVariables(effectiveSecurity.variables)
        headers += effectiveSecurity.headers.map(Self.copy)
        queryParams += effectiveSecurity.queryParams.map(Self.copy)
        cookies += effectiveSecurity.cookies.map { ("\($0.name)=\($0.value)", true) }

        let auth: AuthPolicy
        if operation["security"] == nil || effectiveSecurity.auth == rootAuth {
            auth = .inherit
        } else if let operationAuth = effectiveSecurity.auth {
            auth = .custom(operationAuth)
        } else {
            auth = .none
        }

        if let cookieHeader = Self.cookieHeader(cookies) {
            headers.append(cookieHeader)
        }

        var body = RequestBody.none
        if let made = makeBody(operation["requestBody"]) {
            if method.allowsRequestBody {
                body = made.body
                if let contentType = made.contentType {
                    headers.append(KeyValuePair(key: "Content-Type", value: contentType))
                }
            } else {
                droppedBodyCount += 1
            }
        }

        var request = HTTPRequestModel(
            name: requestName(method: method, path: path, operation: operation),
            method: method,
            url: url(path: path, pathItem: pathItem, operation: operation, pathValues: pathValues),
            headers: headers,
            queryParams: queryParams,
            body: body,
            auth: auth,
            documentation: documentation(pathItem: pathItem, operation: operation),
            workspaceId: workspaceId
        )
        // Last, so the digest covers the request exactly as imported.
        request.origin = ImportOrigin(operation: ImportOrigin.operationKey(method: method, path: path), request: request)
        return request
    }

    /// The operation's documentation fields as written. A path item's summary and description
    /// apply to each of its operations that has none of its own.
    private func documentation(pathItem: DocumentValue, operation: DocumentValue) -> RequestDocumentation {
        let externalDocs = document.resolve(operation["externalDocs"])
        return RequestDocumentation(
            summary: operation["summary"]?.stringValue ?? pathItem["summary"]?.stringValue ?? "",
            description: operation["description"]?.stringValue ?? pathItem["description"]?.stringValue ?? "",
            operationId: operation["operationId"]?.scalarText ?? "",
            tags: (operation["tags"]?.arrayValue ?? []).compactMap(\.scalarText).filter { !$0.isEmpty },
            isDeprecated: operation["deprecated"]?.boolValue ?? false,
            externalDocs: ExternalDocumentation(
                url: externalDocs?["url"]?.stringValue ?? "",
                description: externalDocs?["description"]?.stringValue ?? ""
            )
        )
    }

    private func requestName(method: HTTPMethod, path: String, operation: DocumentValue) -> String {
        let candidates = [operation["summary"]?.stringValue, operation["operationId"]?.stringValue]
        for candidate in candidates {
            if let line = candidate?.split(whereSeparator: \.isNewline).first?
                .trimmingCharacters(in: .whitespaces), !line.isEmpty {
                return line
            }
        }
        return "\(method.rawValue) \(path)"
    }

    /// Path-level parameters overridden by operation-level ones with the same name and location.
    private func mergedParameters(pathItem: DocumentValue, operation: DocumentValue) -> [DocumentValue] {
        var merged: [DocumentValue] = []
        var positions: [String: Int] = [:]

        for raw in (pathItem["parameters"]?.arrayValue ?? []) + (operation["parameters"]?.arrayValue ?? []) {
            guard let parameter = document.resolve(raw),
                  let name = parameter["name"]?.stringValue,
                  let location = parameter["in"]?.stringValue else { continue }
            let key = "\(location):\(location == "header" ? name.lowercased() : name)"
            if let position = positions[key] {
                merged[position] = parameter
            } else {
                positions[key] = merged.count
                merged.append(parameter)
            }
        }
        return merged
    }

    private func parameterExample(_ parameter: DocumentValue) -> DocumentValue? {
        if let example = parameter["example"] { return example }
        if let first = parameter["examples"]?.objectValue?.entries.first,
           let value = document.resolve(first.value)?["value"] {
            return value
        }
        if let schema = parameter["schema"] {
            return generator.declaredExample(for: schema)
        }
        if let media = parameter["content"]?.objectValue?.entries.first?.value {
            return media["example"] ?? generator.declaredExample(for: media["schema"])
        }
        return nil
    }

    // MARK: URLs

    private mutating func url(path: String, pathItem: DocumentValue, operation: DocumentValue, pathValues: [String: DocumentValue]) -> String {
        var prefix = "{{\(OpenAPIImporter.baseURLVariable)}}"
        if let override = serverURL(operation["servers"] ?? pathItem["servers"]), override != baseURL {
            prefix = override
            document.warn(.operationServers)
        }

        var usedPlaceholder = false
        var resolvedPath = ""
        var remainder = Substring(path)
        while let open = remainder.firstIndex(of: "{"),
              let close = remainder[open...].firstIndex(of: "}") {
            resolvedPath += remainder[..<open]
            let name = String(remainder[remainder.index(after: open)..<close])
            if let value = pathValues[name], let text = Self.pathText(value), !text.isEmpty {
                resolvedPath += text.addingPercentEncoding(withAllowedCharacters: Self.pathSegmentAllowed) ?? text
            } else {
                resolvedPath += "{{\(OpenAPISecurityMapper.sanitizedVariableName(name))}}"
                usedPlaceholder = true
            }
            remainder = remainder[remainder.index(after: close)...]
        }
        resolvedPath += remainder

        if usedPlaceholder { placeholderPathCount += 1 }
        if !resolvedPath.hasPrefix("/") { resolvedPath = "/" + resolvedPath }
        return prefix + resolvedPath
    }

    private static let pathSegmentAllowed: CharacterSet = {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/?#")
        return allowed
    }()

    /// The first server's URL with its variables filled in, without a trailing slash. Relative
    /// URLs are resolved against the address the spec was downloaded from, when there is one.
    private func serverURL(_ servers: DocumentValue?) -> String? {
        guard let server = servers?.arrayValue?.first, var url = server["url"]?.stringValue else { return nil }

        for entry in server["variables"]?.objectValue?.entries ?? [] {
            let value = entry.value["default"]?.scalarText ?? entry.value["enum"]?.arrayValue?.first?.scalarText ?? ""
            url = url.replacingOccurrences(of: "{\(entry.key)}", with: value)
        }
        if url.contains("{") {
            document.warn(.serverVariablesWithoutDefaults(url: url))
        }

        if URL(string: url)?.scheme == nil {
            if let sourceURL, ["http", "https"].contains(sourceURL.scheme?.lowercased() ?? ""),
               let resolved = URL(string: url, relativeTo: sourceURL)?.absoluteString {
                url = resolved
            } else {
                document.warn(.relativeServerURL(url))
            }
        }

        while url.hasSuffix("/") { url.removeLast() }
        return url
    }

    // MARK: Parameter serialization

    private func queryPairs(name: String, value: DocumentValue?, style: String, explode: Bool, required: Bool, description: String) -> [KeyValuePair] {
        func pair(_ key: String, _ text: String) -> KeyValuePair {
            KeyValuePair(key: key, value: text, enabled: required, description: description)
        }

        switch value {
        case .array(let values) where !values.isEmpty:
            let texts = values.map(Self.compactText)
            if explode && style == "form" {
                return texts.map { pair(name, $0) }
            }
            let separator = style == "spaceDelimited" ? " " : style == "pipeDelimited" ? "|" : ","
            return [pair(name, texts.joined(separator: separator))]
        case .object(let object) where !object.isEmpty:
            if style == "deepObject" {
                return object.entries.map { pair("\(name)[\($0.key)]", Self.compactText($0.value)) }
            }
            if explode {
                return object.entries.map { pair($0.key, Self.compactText($0.value)) }
            }
            return [pair(name, object.entries.flatMap { [$0.key, Self.compactText($0.value)] }.joined(separator: ","))]
        case .array, .object, nil:
            return [pair(name, "")]
        case .some(let scalar):
            return [pair(name, scalar.scalarText ?? "")]
        }
    }

    /// Simple-style serialization used by header and cookie parameters.
    private static func simpleText(_ value: DocumentValue, explode: Bool) -> String {
        switch value {
        case .array(let values):
            return values.map(compactText).joined(separator: ",")
        case .object(let object):
            return object.entries.map { explode ? "\($0.key)=\(compactText($0.value))" : "\($0.key),\(compactText($0.value))" }
                .joined(separator: ",")
        default:
            return value.scalarText ?? ""
        }
    }

    private static func pathText(_ value: DocumentValue) -> String? {
        switch value {
        case .array(let values): values.map(compactText).joined(separator: ",")
        case .object: nil
        default: value.scalarText
        }
    }

    private static func compactText(_ value: DocumentValue) -> String {
        value.scalarText ?? value.jsonString(pretty: false)
    }

    /// One Cookie header for every cookie, since a request can only send one. Optional cookies are
    /// listed in the description when required ones exist, or make up a disabled row on their own.
    private static func cookieHeader(_ cookies: [(text: String, required: Bool)]) -> KeyValuePair? {
        guard !cookies.isEmpty else { return nil }
        let required = cookies.filter(\.required).map(\.text)
        let optional = cookies.filter { !$0.required }.map(\.text)

        if required.isEmpty {
            return KeyValuePair(key: "Cookie", value: optional.joined(separator: "; "), enabled: false)
        }
        let description = optional.isEmpty ? "" : "Optional cookies: \(optional.joined(separator: "; "))"
        return KeyValuePair(key: "Cookie", value: required.joined(separator: "; "), description: description)
    }

    private static func copy(_ pair: KeyValuePair) -> KeyValuePair {
        KeyValuePair(key: pair.key, value: pair.value, enabled: pair.enabled, description: pair.description)
    }

    // MARK: Bodies

    private enum MediaKind: Int, Comparable {
        case json = 0, vendorJSON, form, multipart, text, wildcard, binary

        static func < (lhs: MediaKind, rhs: MediaKind) -> Bool { lhs.rawValue < rhs.rawValue }

        init(_ mediaType: String) {
            let base = ImportBuilderSupport.baseMediaType(mediaType)
            switch base {
            case "application/json": self = .json
            case _ where ImportBuilderSupport.isJSONMediaType(base): self = .vendorJSON
            case "application/x-www-form-urlencoded": self = .form
            case _ where base.hasPrefix("multipart/"): self = .multipart
            case _ where base.hasPrefix("text/") || base.hasSuffix("/xml") || base.hasSuffix("+xml"): self = .text
            case "*/*", "application/*", "": self = .wildcard
            default: self = .binary
            }
        }
    }

    /// The body for the most useful content type, plus a Content-Type header when Relay wouldn't
    /// otherwise send the right one.
    private func makeBody(_ rawRequestBody: DocumentValue?) -> (body: RequestBody, contentType: String?)? {
        guard let requestBody = document.resolve(rawRequestBody),
              let content = requestBody["content"]?.objectValue,
              let chosen = content.entries.enumerated().min(by: { lhs, rhs in
                  let left = MediaKind(lhs.element.key), right = MediaKind(rhs.element.key)
                  return left == right ? lhs.offset < rhs.offset : left < right
              })?.element else { return nil }

        let mediaType = chosen.key
        let media = document.resolve(chosen.value) ?? .object(DocumentObject())

        switch MediaKind(mediaType) {
        case .json:
            return (.json(jsonText(media)), nil)
        case .vendorJSON:
            return (.json(jsonText(media)), mediaType)
        case .form:
            return (.formURLEncoded(formPairs(media)), nil)
        case .multipart:
            return (.multipartFormData(multipartParts(media)), nil)
        case .text:
            return (.raw(mediaExample(media)?.stringValue ?? "", contentType: mediaType), nil)
        case .wildcard where !generator.isBinary(media["schema"]):
            return (.json(jsonText(media)), nil)
        case .wildcard, .binary:
            document.warn(.binaryUploadBodies)
            let contentType = MediaKind(mediaType) == .wildcard ? "application/octet-stream" : mediaType
            return (.raw("", contentType: contentType), nil)
        }
    }

    private func mediaExample(_ media: DocumentValue) -> DocumentValue? {
        if let example = media["example"] { return example }
        if let first = media["examples"]?.objectValue?.entries.first, let example = document.resolve(first.value) {
            if let value = example["value"] { return value }
            if example["externalValue"] != nil {
                document.warn(.externalExamples)
            }
        }
        return generator.example(for: media["schema"])
    }

    private func jsonText(_ media: DocumentValue) -> String {
        guard let example = mediaExample(media) else { return "{}" }
        if case .string(let text) = example {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("{") || trimmed.hasPrefix("["),
               (try? JSONSerialization.jsonObject(with: Data(trimmed.utf8))) != nil {
                return trimmed
            }
        }
        return example.jsonString(pretty: true)
    }

    private func formPairs(_ media: DocumentValue) -> [KeyValuePair] {
        let example = media["example"]?.objectValue
        let (properties, required) = objectProperties(media["schema"])

        if properties.isEmpty, let example {
            return example.entries.map { KeyValuePair(key: $0.key, value: Self.compactText($0.value)) }
        }
        return properties.map { name, schema in
            let value = example?[name] ?? generator.declaredExample(for: schema)
            let description = document.resolve(schema)?["description"]?.stringValue ?? ""
            return KeyValuePair(key: name, value: value.map(Self.compactText) ?? "",
                                enabled: required.contains(name), description: description)
        }
    }

    private func multipartParts(_ media: DocumentValue) -> [MultipartPart] {
        let example = media["example"]?.objectValue
        let encodings = media["encoding"]?.objectValue
        return objectProperties(media["schema"]).properties.map { name, schema in
            if generator.isBinary(schema) {
                return MultipartPart(name: name, isFile: true,
                                     contentType: encodings?[name]?["contentType"]?.stringValue)
            }
            let value = example?[name] ?? generator.declaredExample(for: schema)
            return MultipartPart(name: name, value: value.map(Self.compactText) ?? "")
        }
    }

    /// An object schema's properties in order, merging `allOf` branches, plus its required names.
    private func objectProperties(_ rawSchema: DocumentValue?, depth: Int = 0) -> (properties: [(String, DocumentValue)], required: Set<String>) {
        guard depth < 8, let schema = document.resolve(rawSchema) else { return ([], []) }
        var properties = DocumentObject()
        var required = Set((schema["required"]?.arrayValue ?? []).compactMap(\.stringValue))

        for branch in schema["allOf"]?.arrayValue ?? [] {
            let merged = objectProperties(branch, depth: depth + 1)
            for (name, value) in merged.properties { properties[name] = value }
            required.formUnion(merged.required)
        }
        for entry in schema["properties"]?.objectValue?.entries ?? [] {
            if document.resolve(entry.value)?["readOnly"]?.boolValue == true { continue }
            properties[entry.key] = entry.value
        }
        return (properties.entries.map { ($0.key, $0.value) }, required)
    }
}
