import Foundation

/// Algolia's DocSearch MCP server as optional Agent tools, switched on in Settings → Agent or the
/// prompt field's tools popover.
///
/// The tools are declared here rather than read from the server's `tools/list`, for two reasons:
/// a remote server's descriptions would be instructions to the model that nobody reviewed, and the
/// server's schemas invite the model to send `originalQuery` (the user's whole message) and
/// `userIntent`. `outgoing` passes on only the fields below.
nonisolated enum DocSearchTools {
    static let searchDocs = "algolia_docsearch_search_docs"
    static let resolveDocset = "algolia_docsearch_resolve_docset"
    static let queryDocs = "algolia_docsearch_query_docs"

    /// How the sidebar shows these tools' calls.
    static let presentations: [String: AgentToolPresentation.Spec] = [
        searchDocs: .init(.read, "Search Docs", chip: .argument("library"), detail: { _, result in sources(in: result.text) }),
        resolveDocset: .init(.read, "Find Docs", chip: .argument("query")),
        queryDocs: .init(.read, "Read Docs", chip: .argument("query"), detail: { _, result in sources(in: result.text) })
    ]

    /// These bound what a model misled by something it read can send to Algolia; they don't stop
    /// it sending anything. Each call carries a library name of at most 200 characters and a query
    /// of at most 500, or at most 10 docset ids in Algolia's form, and a turn makes at most
    /// `maximumCallsPerTurn` calls (`AgentToolExecutor` counts them), so a turn sends a few
    /// kilobytes at most: room for a short value the model was shown, such as an id or a URL, but
    /// not for a response body. Secrets the model is never shown (`MCPRedaction`) can't go at all.
    static let maximumLibraryLength = 200
    static let maximumQueryLength = 500
    static let maximumDocsets = 10
    static let maximumCallsPerTurn = 5

    /// Whether `id` has the form of Algolia's docset ids: a lowercase kind, then one to three
    /// segments of ASCII letters, numbers, ".", "_" and "-", such as `website/docs.stripe.com` or
    /// `repo/vitejs/vite`.
    static func isDocsetId(_ id: String) -> Bool {
        let parts = id.split(separator: "/", omittingEmptySubsequences: false)
        guard id.count <= maximumLibraryLength, (2...4).contains(parts.count),
              let kind = parts.first, !kind.isEmpty,
              kind.allSatisfy({ $0.isASCII && $0.isLowercase }) else { return false }
        return parts.dropFirst().allSatisfy { part in
            guard let first = part.first, first.isASCII, first.isLetter || first.isNumber else { return false }
            return part.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0)) }
        }
    }

    /// What a call past `maximumCallsPerTurn` gets instead of a search.
    static let callLimitMessage = """
        Docs search is limited to \(maximumCallsPerTurn) calls per turn, and they've been used. \
        Answer from what you've found, or tell the user what you couldn't find.
        """

    private static let querySchema: JSONValue = [
        "type": "string",
        "description": "What to find, as a full question or task, such as “how to verify webhook signatures”."
    ]

    private static func limit(_ range: ClosedRange<Int>, default value: Int, _ description: String) -> JSONValue {
        [
            "type": "integer",
            "minimum": .integer(Int64(range.lowerBound)),
            "maximum": .integer(Int64(range.upperBound)),
            "default": .integer(Int64(value)),
            "description": .string(description)
        ]
    }

    private static let resultLimits = 1...8
    private static let docsetLimits = 1...5
    private static let candidateLimits = 1...10

    static let specs: [AgentToolSpec] = [
        AgentToolSpec(
            name: searchDocs,
            description: """
            Searches the public documentation of a product, library, SDK or platform and returns ranked \
            excerpts with their source URLs. Use this for most lookups. If the library isn't clearly \
            matched it returns candidate docsets instead: pass one's id to \(queryDocs).
            """,
            parameters: [
                "type": "object",
                "properties": [
                    "library": ["type": "string", "description": "The product's official name, such as Stripe or Next.js."],
                    "query": querySchema,
                    "maxResults": limit(resultLimits, default: 5, "How many excerpts to return."),
                    "maxDocsets": limit(docsetLimits, default: 1, "How many of the best-matching docsets to search.")
                ],
                "required": ["library", "query"]
            ]
        ),
        AgentToolSpec(
            name: resolveDocset,
            description: "Finds the documentation sets for a product and returns candidates with their docset_id. Use it before \(queryDocs) when a question spans several products.",
            parameters: [
                "type": "object",
                "properties": [
                    "query": ["type": "string", "description": "The product, including its vendor, such as “Stripe payments API”."],
                    "topN": limit(candidateLimits, default: 3, "How many candidates to return.")
                ],
                "required": ["query"]
            ]
        ),
        AgentToolSpec(
            name: queryDocs,
            description: "Searches specific documentation sets by the docset ids \(resolveDocset) or \(searchDocs) returned.",
            parameters: [
                "type": "object",
                "properties": [
                    "query": querySchema,
                    "docsetIds": ["type": "array", "items": ["type": "string"], "description": "One or more docset_id values, such as website/docs.stripe.com."],
                    "maxResults": limit(resultLimits, default: 5, "How many excerpts to return.")
                ],
                "required": ["query", "docsetIds"]
            ]
        )
    ]

    static func handles(_ tool: String) -> Bool {
        tool == searchDocs || tool == resolveDocset || tool == queryDocs
    }

    /// What's actually sent for a call: its declared fields and nothing else. Throws what the model
    /// needs to correct its call.
    static func outgoing(tool: String, arguments: [String: JSONValue]) throws -> [String: JSONValue] {
        var fields: [String: JSONValue] = [:]

        func text(_ key: String, limit: Int) throws {
            let value = arguments[key]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !value.isEmpty else { throw MCPToolInputError("\(key) is required.") }
            guard value.count <= limit else {
                throw MCPToolInputError("\(key) can be at most \(limit) characters. Send only a short question, with nothing from the workspace.")
            }
            fields[key] = .string(value)
        }

        func clamped(_ key: String, to range: ClosedRange<Int>) {
            guard let value = arguments[key]?.intValue else { return }
            fields[key] = .integer(Int64(min(max(value, range.lowerBound), range.upperBound)))
        }

        switch tool {
        case searchDocs:
            try text("library", limit: maximumLibraryLength)
            try text("query", limit: maximumQueryLength)
            clamped("maxResults", to: resultLimits)
            clamped("maxDocsets", to: docsetLimits)
        case resolveDocset:
            try text("query", limit: maximumQueryLength)
            clamped("topN", to: candidateLimits)
        case queryDocs:
            try text("query", limit: maximumQueryLength)
            let ids = (arguments["docsetIds"]?.arrayValue ?? []).compactMap(\.stringValue)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            guard !ids.isEmpty else { throw MCPToolInputError("docsetIds needs at least one docset id.") }
            guard ids.count <= maximumDocsets else {
                throw MCPToolInputError("docsetIds can hold at most \(maximumDocsets) docset ids.")
            }
            guard ids.allSatisfy(isDocsetId) else {
                throw MCPToolInputError("docsetIds takes only the docset_id values \(resolveDocset) or \(searchDocs) returned, such as website/docs.stripe.com or repo/vitejs/vite.")
            }
            fields["docsetIds"] = .array(ids.map(JSONValue.string))
        default:
            throw MCPToolInputError("There's no tool named “\(tool)”.")
        }
        return fields
    }

    /// The JSON-RPC reply with this id, from a body that's plain JSON or an event stream, as MCP's
    /// Streamable HTTP allows.
    static func reply(in body: Data, contentType: String?, id: Int) throws -> [String: JSONValue] {
        var candidates: [Data] = [body]
        if contentType?.lowercased().contains("text/event-stream") == true {
            var parser = ServerSentEventParser()
            let events = parser.consume(body, at: 0) + parser.finish(at: 0)
            candidates = events.filter { $0.kind == .event }.compactMap { $0.text.map { Data($0.utf8) } }
        }
        for candidate in candidates {
            guard let message = (try? JSONValue.decode(candidate))?.objectValue, message["id"]?.intValue == id else { continue }
            return message
        }
        throw DocSearchError("Algolia's reply couldn't be read.")
    }

    /// A `tools/call` reply as a result for the model. Its text is untrusted, like any tool's.
    static func result(from reply: [String: JSONValue]) throws -> MCPToolResult {
        if let error = reply["error"]?.objectValue {
            throw DocSearchError(error["message"]?.stringValue ?? "Algolia refused the search.")
        }
        guard let result = reply["result"]?.objectValue else {
            throw DocSearchError("Algolia's reply couldn't be read.")
        }
        let text = (result["content"]?.arrayValue ?? [])
            .compactMap { $0.objectValue?["text"]?.stringValue }
            .joined(separator: "\n\n")
        return MCPToolResult(text: text, structuredContent: nil, isError: result["isError"]?.boolValue == true)
    }

    /// The pages a result quotes, for the tool row.
    static func sources(in text: String) -> [String] {
        var sources: [String] = []
        for line in text.split(whereSeparator: \.isNewline) where line.hasPrefix("Source: ") {
            let source = String(line.dropFirst("Source: ".count))
            if !sources.contains(source) { sources.append(source) }
        }
        return sources
    }
}

nonisolated struct DocSearchError: LocalizedError, Sendable {
    var errorDescription: String?

    init(_ message: String) {
        errorDescription = message
    }
}

/// Runs a DocSearch tool. Protocol-shaped so tests don't reach Algolia.
protocol DocSearching: Sendable {
    func call(tool: String, arguments: [String: JSONValue]) async -> MCPToolResult
}

/// An MCP client for the one endpoint, over Streamable HTTP. No account, key or credential is
/// involved, and nothing is sent until the model calls a tool. One lasts a turn, so it needs no way
/// back from a server session that's expired.
actor DocSearchClient: DocSearching {
    typealias Transport = IntelligenceClient.Transport

    nonisolated static let endpoint = URL(string: "https://mcp.algolia.com/1/docsearch/mcp")!
    private nonisolated static let timeout: TimeInterval = 30
    private nonisolated static let clientProtocolVersion = "2025-06-18"

    private struct Connection {
        var protocolVersion: String
        var sessionId: String?
    }

    private let transport: Transport
    private var connection: Connection?
    private var nextId = 1

    init(transport: @escaping Transport = IntelligenceClient.urlSessionTransport) {
        self.transport = transport
    }

    func call(tool: String, arguments: [String: JSONValue]) async -> MCPToolResult {
        do {
            let fields = try DocSearchTools.outgoing(tool: tool, arguments: arguments)
            let connection = try await connected()
            let (reply, _) = try await send("tools/call", params: ["name": .string(tool), "arguments": .object(fields)], connection: connection)
            return try DocSearchTools.result(from: reply)
        } catch let error as MCPToolInputError {
            return .failure(error.message)
        } catch is CancellationError {
            return .failure("The search was stopped.")
        } catch {
            return .failure(error.localizedDescription)
        }
    }

    private func connected() async throws -> Connection {
        if let connection { return connection }

        let (reply, response) = try await send("initialize", params: [
            "protocolVersion": .string(Self.clientProtocolVersion),
            "capabilities": [:],
            "clientInfo": ["name": "Relay", "version": .string(Self.appVersion)]
        ], connection: nil)
        if let error = reply["error"]?.objectValue {
            throw DocSearchError(error["message"]?.stringValue ?? "Algolia refused the connection.")
        }
        let connection = Connection(
            protocolVersion: reply["result"]?.objectValue?["protocolVersion"]?.stringValue ?? Self.clientProtocolVersion,
            sessionId: response.value(forHTTPHeaderField: "Mcp-Session-Id")
        )
        _ = try await post(["jsonrpc": "2.0", "method": "notifications/initialized"], connection: connection)
        self.connection = connection
        return connection
    }

    private func send(_ method: String, params: JSONValue, connection: Connection?) async throws -> ([String: JSONValue], HTTPURLResponse) {
        let id = nextId
        nextId += 1
        let (data, response) = try await post(["jsonrpc": "2.0", "id": .integer(Int64(id)), "method": .string(method), "params": params], connection: connection)
        return (try DocSearchTools.reply(in: data, contentType: response.value(forHTTPHeaderField: "Content-Type"), id: id), response)
    }

    private func post(_ message: JSONValue, connection: Connection?) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: Self.endpoint, timeoutInterval: Self.timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        if let connection {
            request.setValue(connection.protocolVersion, forHTTPHeaderField: "MCP-Protocol-Version")
            request.setValue(connection.sessionId, forHTTPHeaderField: "Mcp-Session-Id")
        }
        request.httpBody = Data(message.encodedString().utf8)

        let (data, response) = try await transport(request)
        guard (200..<300).contains(response.statusCode) else {
            throw DocSearchError("Algolia returned HTTP \(response.statusCode).")
        }
        return (data, response)
    }

    private static var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
    }
}

/// Docs search as a turn sees it: `isEnabled` is read each time, so switching it off in Settings
/// takes the tools away from a turn already running.
struct AgentDocSearch {
    var isEnabled: () -> Bool
    var client: DocSearching
}
