import Foundation

/// Builds a draft request from `add_draft`'s arguments. Pure, so it can be tested on its own.
nonisolated enum MCPDraftBuilder {
    static func makeRequest(
        _ arguments: MCPArguments,
        workspaceId: UUID
    ) throws -> (request: HTTPRequestModel, warnings: [String]) {
        var warnings: [String] = []

        let rawURL = try arguments.string("url").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawURL.isEmpty else {
            throw MCPToolInputError("Argument “url” must not be empty.")
        }
        // Same split as cURL import, so a query in the URL shows up in the Params table.
        let extracted = RequestEncoding.extractQuery(from: rawURL)

        let kind = try arguments.optionalString("kind")?.lowercased() ?? "http"
        switch kind {
        case "http":
            break
        case "websocket":
            return try makeWebSocketRequest(arguments, url: extracted.url, params: extracted.params, workspaceId: workspaceId)
        default:
            throw MCPToolInputError("“\(kind)” isn't a request kind. Use http or websocket.")
        }

        let body = try makeBody(arguments.object("body"), warnings: &warnings)

        let method = try self.method(arguments) ?? (body.hasRequestBody ? .post : .get)

        // An empty name lets the sidebar title the draft from its URL, as it does for new drafts.
        let request = HTTPRequestModel(
            name: try arguments.optionalString("name") ?? "",
            method: method,
            url: extracted.url,
            headers: try keyValuePairs(arguments.array("headers"), argument: "headers"),
            queryParams: extracted.params + (try keyValuePairs(arguments.array("queryParams"), argument: "queryParams")),
            body: body,
            auth: .inherit,
            settings: try makeSettings(arguments.object("settings")),
            workspaceId: workspaceId
        )
        if request.method != method {
            warnings.append("\(method.rawValue) can't carry a body in Relay, so the method was set to \(request.method.rawValue).")
        }
        return (request, warnings)
    }

    /// A WebSocket draft: its URL (an `http(s)` one becomes `ws(s)`), headers, query
    /// parameters, subprotocols and saved messages. It has no method or body.
    private static func makeWebSocketRequest(
        _ arguments: MCPArguments,
        url: String,
        params: [KeyValuePair],
        workspaceId: UUID
    ) throws -> (request: HTTPRequestModel, warnings: [String]) {
        var warnings: [String] = []
        if arguments.value("method") != nil {
            warnings.append("A WebSocket request opens with a GET handshake, so “method” was ignored.")
        }
        if arguments.value("body") != nil {
            warnings.append("A WebSocket request has no body, so “body” was ignored; send content as “messages”.")
        }
        let subprotocols = try (arguments.array("subprotocols") ?? []).enumerated().map { index, value -> String in
            guard case .string(let name) = value else {
                throw MCPToolInputError("“subprotocols[\(index)]” must be a string.")
            }
            return name
        }
        let messages = try (arguments.array("messages") ?? []).enumerated().map { index, value -> SavedMessage in
            guard let object = value.objectValue else {
                throw MCPToolInputError("“messages[\(index)]” must be an object with body and optionally name and format.")
            }
            let item = MCPArguments(object)
            do {
                let formatName = try item.optionalString("format")?.lowercased() ?? "text"
                guard let format = SavedMessage.Format(rawValue: formatName) else {
                    throw MCPToolInputError("“\(formatName)” isn't a message format. Use text, json or binary.")
                }
                let body = try item.optionalString("body") ?? ""
                if format == .binary, Data(base64Encoded: body.filter { !$0.isWhitespace }) == nil {
                    throw MCPToolInputError("A binary message's body must be base64.")
                }
                return SavedMessage(name: try item.optionalString("name") ?? "Message \(index + 1)", format: format, body: body)
            } catch let error as MCPToolInputError {
                throw MCPToolInputError("“messages[\(index)]”: \(error.message)")
            }
        }
        var config = messages.isEmpty ? WebSocketConfig.starter() : WebSocketConfig(messages: messages, selectedMessageId: messages.first?.id)
        config.subprotocols = subprotocols
        let request = HTTPRequestModel(
            name: try arguments.optionalString("name") ?? "",
            url: RequestEncoding.replacingScheme(of: url, webSocket: true),
            headers: try keyValuePairs(arguments.array("headers"), argument: "headers"),
            queryParams: params + (try keyValuePairs(arguments.array("queryParams"), argument: "queryParams")),
            auth: .inherit,
            settings: try makeSettings(arguments.object("settings")),
            connection: .webSocket(config),
            workspaceId: workspaceId
        )
        return (request, warnings)
    }

    // MARK: - Pieces

    /// The `method` argument, validated. Nil when it's absent.
    static func method(_ arguments: MCPArguments) throws -> HTTPMethod? {
        try arguments.optionalString("method").map { name in
            guard let method = HTTPMethod(rawValue: name) else {
                let reason = HTTPMethod.validationMessage(for: name) ?? ""
                throw MCPToolInputError("“\(name)” isn't a valid HTTP method. \(reason)")
            }
            return method
        }
    }

    /// `settings`: each field the draft overrides; absent fields inherit.
    static func makeSettings(_ object: [String: JSONValue]?) throws -> RequestSettings {
        guard let object else { return RequestSettings() }
        let settings = MCPArguments(object)
        func flag(_ key: String) throws -> Bool? {
            guard settings.value(key) != nil else { return nil }
            return try settings.bool(key, default: false)
        }
        func number(_ key: String) throws -> Double? {
            switch settings.value(key) {
            case nil: return nil
            case .integer(let value)?: return Double(value)
            case .double(let value)? where value.isFinite: return value
            default: throw MCPToolInputError("“settings.\(key)” must be a number.")
            }
        }
        let timeout = try number("timeout")
        if let timeout, timeout <= 0 {
            throw MCPToolInputError("“settings.timeout” must be more than 0 seconds.")
        }
        let maximumRedirects = try number("maximumRedirects")
        if let maximumRedirects, maximumRedirects < 1 || maximumRedirects.rounded() != maximumRedirects {
            throw MCPToolInputError("“settings.maximumRedirects” must be a whole number of at least 1. Set followsRedirects to false to follow none.")
        }
        return RequestSettings(
            timeout: timeout,
            followsRedirects: try flag("followsRedirects"),
            maximumRedirects: maximumRedirects.map { Int($0) },
            followsOriginalMethod: try flag("followsOriginalMethod"),
            keepsAuthorizationAcrossOrigins: try flag("keepsAuthorizationAcrossOrigins"),
            verifiesCertificates: try flag("verifiesCertificates"),
            usesProxy: try flag("usesProxy")
        )
    }

    static func keyValuePairs(_ values: [JSONValue]?, argument: String) throws -> [KeyValuePair] {
        guard let values else { return [] }
        return try values.enumerated().map { index, value in
            guard let object = value.objectValue else {
                throw MCPToolInputError("“\(argument)[\(index)]” must be an object with key and value.")
            }
            let item = MCPArguments(object)
            do {
                return KeyValuePair(
                    key: try item.string("key"),
                    value: try item.optionalString("value") ?? "",
                    enabled: try item.bool("enabled", default: true),
                    description: try item.optionalString("description") ?? ""
                )
            } catch let error as MCPToolInputError {
                throw MCPToolInputError("“\(argument)[\(index)]”: \(error.message)")
            }
        }
    }

    static func makeBody(_ object: [String: JSONValue]?, warnings: inout [String]) throws -> RequestBody {
        guard let object else { return .none }
        let body = MCPArguments(object)
        let type = try body.string("type")

        switch type {
        case "none":
            return .none
        case "json":
            switch body.value("content") {
            case nil:
                return .json("")
            case .string(let text)?:
                return .json(text)
            case let value?:
                return .json(value.encodedString(pretty: true))
            }
        case "graphql":
            let variables: String = switch body.value("variables") {
            case nil, .null?: ""
            case .string(let text)?: text
            case let value?: value.encodedString(pretty: true)
            }
            return .graphQL(GraphQLBody(
                query: try body.optionalString("query") ?? "",
                variables: variables,
                operationName: try body.optionalString("operationName") ?? ""
            ))
        case "raw":
            return .raw(
                try body.optionalString("content") ?? "",
                contentType: try body.optionalString("contentType") ?? "text/plain"
            )
        case "formUrlEncoded":
            return .formURLEncoded(try keyValuePairs(body.array("fields"), argument: "body.fields"))
        case "multipart":
            let parts = try (body.array("parts") ?? []).enumerated().map { index, value -> MultipartPart in
                guard let object = value.objectValue else {
                    throw MCPToolInputError("“body.parts[\(index)]” must be an object.")
                }
                let part = MCPArguments(object)
                let isFile = try part.bool("isFile", default: false)
                if isFile {
                    warnings.append("Part “\(object["name"]?.stringValue ?? "")” is a file; Relay needs to be able to read that path when sending.")
                }
                return MultipartPart(
                    name: try part.string("name"),
                    value: try part.optionalString("value") ?? "",
                    isFile: isFile,
                    enabled: try part.bool("enabled", default: true),
                    fileName: try part.optionalString("fileName"),
                    contentType: try part.optionalString("contentType")
                )
            }
            return .multipartFormData(parts)
        default:
            throw MCPToolInputError("Unknown body type “\(type)”. Use none, json, formUrlEncoded, multipart or raw.")
        }
    }
}
