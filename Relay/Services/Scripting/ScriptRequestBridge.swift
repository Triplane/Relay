import Foundation

/// Converts between Relay's models and the JSON scripts work with. Pure, so it's unit-tested.
nonisolated enum ScriptRequestBridge {
    // MARK: - Request → script

    static func data(from request: HTTPRequestModel) -> ScriptRequestData {
        ScriptRequestData(
            id: request.id.uuidString,
            name: request.name,
            method: request.method.rawValue,
            url: request.url,
            headers: request.headers.map(row),
            query: request.queryParams.map(row),
            body: body(from: request.body)
        )
    }

    private static func row(_ pair: KeyValuePair) -> ScriptRequestData.Row {
        ScriptRequestData.Row(id: pair.id.uuidString, key: pair.key, value: pair.value, enabled: pair.enabled)
    }

    private static func body(from body: RequestBody) -> ScriptRequestData.Body {
        switch body {
        case .none:
            return ScriptRequestData.Body(mode: "none")
        case .json(let text):
            return ScriptRequestData.Body(mode: "raw", raw: text, language: "json", contentType: "application/json")
        case .raw(let text, let contentType):
            return ScriptRequestData.Body(mode: "raw", raw: text, language: language(forContentType: contentType), contentType: contentType)
        case .formURLEncoded(let pairs):
            return ScriptRequestData.Body(mode: "urlencoded", urlencoded: pairs.map(row))
        case .multipartFormData(let parts):
            return ScriptRequestData.Body(mode: "formdata", formdata: parts.map { part in
                ScriptRequestData.FormRow(
                    id: part.id.uuidString,
                    key: part.name,
                    value: part.value,
                    type: part.isFile ? "file" : "text",
                    enabled: part.enabled,
                    fileName: part.fileName,
                    contentType: part.contentType
                )
            })
        case .graphQL(let graphQL):
            return ScriptRequestData.Body(mode: "graphql", graphql: ScriptRequestData.GraphQL(
                query: graphQL.query,
                variables: graphQL.variables,
                operationName: graphQL.operationName.isEmpty ? nil : graphQL.operationName
            ))
        }
    }

    static func language(forContentType contentType: String) -> String {
        let lowercased = contentType.lowercased()
        if lowercased.contains("json") { return "json" }
        if lowercased.contains("xml") { return "xml" }
        if lowercased.contains("html") { return "html" }
        if lowercased.contains("javascript") { return "javascript" }
        return "text"
    }

    static func contentType(forLanguage language: String?) -> String {
        switch language?.lowercased() {
        case "json": "application/json"
        case "xml": "application/xml"
        case "html": "text/html"
        case "javascript": "application/javascript"
        default: "text/plain"
        }
    }

    // MARK: - Script → request

    struct Applied: Equatable {
        var request: HTTPRequestModel
        var warnings: [String]
    }

    enum BridgeError: Error, Equatable {
        case invalidMethod(String)

        var message: String {
            switch self {
            case .invalidMethod(let method): "“\(method)” isn't a valid HTTP method."
            }
        }
    }

    /// The request a pre-request script left behind, or nil when it didn't change anything.
    static func apply(_ data: ScriptRequestData, to request: HTTPRequestModel) throws(BridgeError) -> Applied? {
        guard data != Self.data(from: request) else { return nil }

        var edited = request
        var warnings: [String] = []

        guard let method = HTTPMethod(rawValue: data.method) else {
            throw .invalidMethod(data.method)
        }
        // Only the parts the script changed are rebuilt, so untouched ones keep every detail the
        // round trip can't express (a raw body's exact Content-Type, say).
        let original = Self.data(from: request)
        edited.method = method
        edited.url = data.url
        if data.headers != original.headers {
            edited.headers = pairs(from: data.headers, existing: request.headers)
        }
        if data.query != original.query {
            edited.queryParams = pairs(from: data.query, existing: request.queryParams)
        }
        if data.body != original.body {
            if ["none", "raw", "urlencoded", "formdata", "graphql"].contains(data.body.mode) {
                edited.body = body(from: data.body, existing: request.body)
            } else {
                warnings.append("Body mode “\(data.body.mode)” isn't supported in Relay, so the body wasn't changed.")
            }
        }

        if edited.body.hasRequestBody && !edited.method.allowsRequestBody {
            warnings.append("\(edited.method.rawValue) requests can't have a body, so the body set by the script wasn't sent.")
            edited.body = .none
        }
        return Applied(request: edited, warnings: warnings)
    }

    /// A request for `pm.sendRequest`, sent as given: variables aren't resolved and no inherited auth
    /// applies, as in Postman.
    static func request(from data: ScriptRequestData, workspaceId: UUID) throws(BridgeError) -> HTTPRequestModel {
        guard let method = HTTPMethod(rawValue: data.method.isEmpty ? "GET" : data.method) else {
            throw .invalidMethod(data.method)
        }
        var body = body(from: data.body, existing: .none)
        if body.hasRequestBody && !method.allowsRequestBody {
            body = .none
        }
        var request = HTTPRequestModel(
            name: data.name,
            method: method,
            url: data.url,
            headers: pairs(from: data.headers, existing: []),
            queryParams: pairs(from: data.query, existing: []),
            body: .none,
            auth: .none,
            workspaceId: workspaceId
        )
        // Assigned after init, which would otherwise turn a GET with a body into a POST.
        request.body = body
        return request
    }

    private static func pairs(from rows: [ScriptRequestData.Row], existing: [KeyValuePair]) -> [KeyValuePair] {
        let byId = Dictionary(existing.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var used = Set<UUID>()
        return rows.map { row in
            if let id = row.id.flatMap(UUID.init(uuidString:)), !used.contains(id) {
                used.insert(id)
                return KeyValuePair(id: id, key: row.key, value: row.value, enabled: row.enabled, description: byId[id]?.description ?? "")
            }
            return KeyValuePair(key: row.key, value: row.value, enabled: row.enabled)
        }
    }

    private static func body(from data: ScriptRequestData.Body, existing: RequestBody) -> RequestBody {
        switch data.mode {
        case "raw":
            let text = data.raw ?? ""
            // A specific content type (application/merge-patch+json, say) is kept as raw text;
            // only plain JSON becomes a JSON body.
            if let contentType = data.contentType, !contentType.isEmpty {
                let base = contentType.split(separator: ";").first.map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
                return base == "application/json" ? .json(text) : .raw(text, contentType: contentType)
            }
            if data.language?.lowercased() == "json" {
                return .json(text)
            }
            return .raw(text, contentType: contentType(forLanguage: data.language))
        case "urlencoded":
            var existingPairs: [KeyValuePair] = []
            if case .formURLEncoded(let pairs) = existing { existingPairs = pairs }
            return .formURLEncoded(pairs(from: data.urlencoded ?? [], existing: existingPairs))
        case "formdata":
            var existingParts: [UUID: MultipartPart] = [:]
            if case .multipartFormData(let parts) = existing {
                existingParts = Dictionary(parts.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            }
            var used = Set<UUID>()
            return .multipartFormData((data.formdata ?? []).map { row in
                let isFile = row.type == "file"
                if let id = row.id.flatMap(UUID.init(uuidString:)), !used.contains(id) {
                    used.insert(id)
                    let previous = existingParts[id]
                    // A file part keeps its bookmark while it still points at the same file.
                    let bookmark = previous.flatMap { $0.isFile && isFile && $0.value == row.value ? $0.bookmark : nil }
                    return MultipartPart(id: id, name: row.key, value: row.value, isFile: isFile, enabled: row.enabled, fileName: row.fileName, contentType: row.contentType, bookmark: bookmark)
                }
                return MultipartPart(name: row.key, value: row.value, isFile: isFile, enabled: row.enabled, fileName: row.fileName, contentType: row.contentType)
            })
        case "graphql":
            let graphQL = data.graphql
            return .graphQL(GraphQLBody(
                query: graphQL?.query ?? "",
                variables: graphQL?.variables ?? "",
                operationName: graphQL?.operationName ?? ""
            ))
        default:
            return .none
        }
    }

    // MARK: - Response → script

    static func data(from response: HTTPResponseModel) -> ScriptResponseData {
        let streamed = events(from: response)
        let tooLarge = response.bodyData.count > ScriptLimits.maximumBodyBytes
        let body = tooLarge ? "" : String(decoding: response.bodyData, as: UTF8.self)
        return ScriptResponseData(
            code: response.statusCode,
            status: reasonPhrase(for: response.statusCode) ?? response.statusText,
            headers: response.headers.map { ScriptResponseData.Header(key: $0.key, value: $0.value) },
            body: body,
            bodyTooLarge: tooLarge,
            responseTime: response.timing.total * 1000,
            responseSize: response.size,
            mimeType: response.mimeType,
            cookies: cookies(from: response),
            events: streamed.list,
            eventsTooLarge: streamed.tooLarge ? true : nil
        )
    }

    /// A streamed response's events, unless their data together is over `maximumBodyBytes`.
    private static func events(from response: HTTPResponseModel) -> (list: [ScriptResponseData.Event]?, tooLarge: Bool) {
        guard let transcript = response.transcript else { return (nil, false) }
        let messages = transcript.messages.filter { $0.kind == .event }
        let bytes = messages.reduce(0) { $0 + $1.byteCount }
        guard bytes <= ScriptLimits.maximumBodyBytes else { return ([], true) }
        let list = messages.map { message in
            ScriptResponseData.Event(
                event: message.eventName ?? "message",
                data: message.text ?? "",
                id: message.attribute(ServerSentEventParser.Field.id),
                retry: message.attribute(ServerSentEventParser.Field.retry).flatMap { Int($0) },
                time: (message.offset * 1000).rounded()
            )
        }
        return (list, false)
    }

    /// The standard reason phrase, as Postman reports `pm.response.status`. Foundation's localized
    /// strings aren't reason phrases ("no error" for 200), so they're only a fallback.
    static func reasonPhrase(for code: Int) -> String? {
        let phrases: [Int: String] = [
            100: "Continue", 101: "Switching Protocols", 102: "Processing", 103: "Early Hints",
            200: "OK", 201: "Created", 202: "Accepted", 203: "Non-Authoritative Information", 204: "No Content",
            205: "Reset Content", 206: "Partial Content", 207: "Multi-Status", 208: "Already Reported", 226: "IM Used",
            300: "Multiple Choices", 301: "Moved Permanently", 302: "Found", 303: "See Other", 304: "Not Modified",
            305: "Use Proxy", 307: "Temporary Redirect", 308: "Permanent Redirect",
            400: "Bad Request", 401: "Unauthorized", 402: "Payment Required", 403: "Forbidden", 404: "Not Found",
            405: "Method Not Allowed", 406: "Not Acceptable", 407: "Proxy Authentication Required", 408: "Request Timeout",
            409: "Conflict", 410: "Gone", 411: "Length Required", 412: "Precondition Failed", 413: "Content Too Large",
            414: "URI Too Long", 415: "Unsupported Media Type", 416: "Range Not Satisfiable", 417: "Expectation Failed",
            418: "I'm a Teapot", 421: "Misdirected Request", 422: "Unprocessable Content", 423: "Locked",
            424: "Failed Dependency", 425: "Too Early", 426: "Upgrade Required", 428: "Precondition Required",
            429: "Too Many Requests", 431: "Request Header Fields Too Large", 451: "Unavailable For Legal Reasons",
            500: "Internal Server Error", 501: "Not Implemented", 502: "Bad Gateway", 503: "Service Unavailable",
            504: "Gateway Timeout", 505: "HTTP Version Not Supported", 506: "Variant Also Negotiates",
            507: "Insufficient Storage", 508: "Loop Detected", 510: "Not Extended", 511: "Network Authentication Required"
        ]
        return phrases[code]
    }

    /// Cookies from the response's `Set-Cookie` headers.
    static func cookies(from response: HTTPResponseModel) -> [ScriptResponseData.Cookie] {
        let setCookies = response.headers.filter { $0.key.caseInsensitiveCompare("Set-Cookie") == .orderedSame }
        guard !setCookies.isEmpty else { return [] }
        let url = response.requestSnapshot.flatMap { URL(string: $0.url) } ?? URL(string: "http://localhost")!
        return setCookies.flatMap { header -> [ScriptResponseData.Cookie] in
            HTTPCookie.cookies(withResponseHeaderFields: ["Set-Cookie": header.value], for: url).map { cookie in
                ScriptResponseData.Cookie(
                    name: cookie.name,
                    value: cookie.value,
                    domain: cookie.domain,
                    path: cookie.path,
                    expires: cookie.expiresDate.map { $0.timeIntervalSince1970 * 1000 },
                    httpOnly: cookie.isHTTPOnly,
                    secure: cookie.isSecure
                )
            }
        }
    }

    // MARK: - JSON

    static func json<T: Encodable>(_ value: T) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        guard let data = try? encoder.encode(value) else { return "null" }
        return String(decoding: data, as: UTF8.self)
    }

    static func decode<T: Decodable>(_ type: T.Type, from json: String) -> T? {
        try? JSONDecoder().decode(type, from: Data(json.utf8))
    }
}
