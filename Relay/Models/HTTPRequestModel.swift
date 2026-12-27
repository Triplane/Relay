import Foundation

nonisolated struct HTTPRequestModel: Codable, Identifiable, Hashable, Sendable {
    var id: UUID
    var name: String
    var method: HTTPMethod
    var url: String
    var headers: [KeyValuePair]
    var queryParams: [KeyValuePair]
    var body: RequestBody
    /// Bodies of other types, kept when the body type changes so that switching back restores
    /// them (see `switchBody(to:)`). At most one per type, never empty, and never the active type.
    var inactiveBodies: [RequestBody]
    var auth: AuthPolicy
    var documentation: RequestDocumentation
    /// JavaScript run before sending and after the response.
    var scripts: ScriptSet
    /// Timeout, redirect, certificate and proxy settings it overrides (`RequestSettings`).
    var settings: RequestSettings
    /// Set for a connection, such as a WebSocket; nil for an HTTP request. A connection is always a
    /// GET without a body (`enforceConnectionShape()`), as its handshake is.
    var connection: ConnectionConfig?
    /// The OpenAPI operation it was imported from and what the import made, for updating it from a
    /// newer spec (`ImportOrigin`). Nil for requests made by hand or by other importers. Copies drop it.
    var origin: ImportOrigin?
    /// The workspace whose variables, environment, auth and cookies the request uses. A draft may
    /// name no existing workspace (`unassignedWorkspaceId`, or a deleted one's id): it then uses
    /// the workspace of the window showing it, and joins it when edited or sent.
    var workspaceId: UUID
    var createdAt: Date
    var updatedAt: Date

    init(
        id: UUID = UUID(),
        name: String = "",
        method: HTTPMethod = .get,
        url: String = "",
        headers: [KeyValuePair] = [],
        queryParams: [KeyValuePair] = [],
        body: RequestBody = .none,
        inactiveBodies: [RequestBody] = [],
        auth: AuthPolicy = .inherit,
        documentation: RequestDocumentation = RequestDocumentation(),
        scripts: ScriptSet = ScriptSet(),
        settings: RequestSettings = RequestSettings(),
        connection: ConnectionConfig? = nil,
        origin: ImportOrigin? = nil,
        workspaceId: UUID,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.method = method
        self.url = url
        self.headers = headers
        self.queryParams = queryParams
        self.body = body
        self.inactiveBodies = inactiveBodies
        self.auth = auth
        self.documentation = documentation
        self.scripts = scripts
        self.settings = settings
        self.connection = connection
        self.origin = origin
        self.workspaceId = workspaceId
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        enforceMethodForBody()
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, method, url, headers, queryParams, body, inactiveBodies, auth, documentation, scripts, settings, connection, origin, workspaceId, createdAt, updatedAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(UUID.self, forKey: .id)
        self.name = try container.decode(String.self, forKey: .name)
        self.method = try container.decode(HTTPMethod.self, forKey: .method)
        self.url = try container.decode(String.self, forKey: .url)
        self.headers = try container.decode([KeyValuePair].self, forKey: .headers)
        self.queryParams = try container.decode([KeyValuePair].self, forKey: .queryParams)
        self.body = try container.decode(RequestBody.self, forKey: .body)
        // Only a convenience for switching back, so a body this build can't read is dropped
        // rather than failing the request.
        self.inactiveBodies = (try? container.decodeIfPresent([RequestBody].self, forKey: .inactiveBodies)) ?? []
        self.auth = try container.decodeIfPresent(AuthPolicy.self, forKey: .auth) ?? .inherit
        self.documentation = try container.decodeIfPresent(RequestDocumentation.self, forKey: .documentation) ?? RequestDocumentation()
        self.scripts = try container.decodeIfPresent(ScriptSet.self, forKey: .scripts) ?? ScriptSet()
        self.settings = try container.decodeIfPresent(RequestSettings.self, forKey: .settings) ?? RequestSettings()
        self.connection = try container.decodeIfPresent(ConnectionConfig.self, forKey: .connection)
        // Only what an update compares against: an origin this build can't read makes the request
        // count as made by hand rather than failing it.
        self.origin = try? container.decodeIfPresent(ImportOrigin.self, forKey: .origin)
        if decoder.isWorkspaceDocument {
            // A workspace folder's file: the folder it's in decides the workspace, and
            // timestamps aren't kept (`WorkspaceDocuments`).
            self.workspaceId = HTTPRequestModel.unassignedWorkspaceId
            self.createdAt = WorkspaceDocuments.undatedTimestamp
            self.updatedAt = WorkspaceDocuments.undatedTimestamp
        } else {
            self.workspaceId = try container.decode(UUID.self, forKey: .workspaceId)
            self.createdAt = try container.decode(Date.self, forKey: .createdAt)
            self.updatedAt = try container.decode(Date.self, forKey: .updatedAt)
        }
        enforceMethodForBody()
    }

    /// Inactive bodies, documentation, scripts and settings are left out while empty, inherited
    /// auth always, and the connection and origin while nil. In a workspace folder's document
    /// (`isWorkspaceDocument`) the workspace id and timestamps are left out too.
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(method, forKey: .method)
        try container.encode(url, forKey: .url)
        try container.encode(headers, forKey: .headers)
        try container.encode(queryParams, forKey: .queryParams)
        try container.encode(body, forKey: .body)
        if !inactiveBodies.isEmpty {
            try container.encode(inactiveBodies, forKey: .inactiveBodies)
        }
        if auth != .inherit { try container.encode(auth, forKey: .auth) }
        if !documentation.isEmpty {
            try container.encode(documentation, forKey: .documentation)
        }
        if !scripts.isEmpty {
            try container.encode(scripts, forKey: .scripts)
        }
        if !settings.isEmpty {
            try container.encode(settings, forKey: .settings)
        }
        try container.encodeIfPresent(connection, forKey: .connection)
        try container.encodeIfPresent(origin, forKey: .origin)
        guard !encoder.isWorkspaceDocument else { return }
        try container.encode(workspaceId, forKey: .workspaceId)
        try container.encode(createdAt, forKey: .createdAt)
        try container.encode(updatedAt, forKey: .updatedAt)
    }

    /// Changes the body to another type. The body being left is kept in `inactiveBodies` unless
    /// it's empty, and one kept earlier for the new type comes back. Without one, a GraphQL body
    /// becomes its payload as JSON, a JSON GraphQL payload is lifted into its parts, and other
    /// types start empty.
    mutating func switchBody(to type: RequestBody.BodyType) {
        guard type != body.bodyType else { return }
        let previous = body
        if let index = inactiveBodies.firstIndex(where: { $0.bodyType == type }) {
            body = inactiveBodies.remove(at: index)
        } else {
            body = RequestBody.converting(previous, to: type)
        }
        inactiveBodies.removeAll { $0.bodyType == previous.bodyType }
        if !previous.isEmpty {
            inactiveBodies.append(previous)
        }
    }

    mutating func enforceMethodForBody() {
        enforceConnectionShape()
        if body.hasRequestBody && !method.allowsRequestBody {
            method = .post
        }
    }

    /// A connection opens with a GET handshake and has no body. Called by `enforceMethodForBody()`,
    /// so every place that keeps the method and body consistent keeps this too.
    mutating func enforceConnectionShape() {
        guard connection != nil else { return }
        method = .get
        if body.bodyType != .none {
            body = .none
        }
    }
}

// MARK: - Kinds

nonisolated extension HTTPRequestModel {
    /// What kind of request this is, which decides how it's sent and which editor tabs it has.
    nonisolated enum Kind: Hashable, Sendable {
        case http
        case webSocket
        /// A connection type written by a newer Relay; kept, but never connected.
        case unsupported
    }

    nonisolated var kind: Kind {
        switch connection {
        case nil: .http
        case .webSocket: .webSocket
        case .unsupported: .unsupported
        }
    }

    nonisolated var isConnection: Bool { connection != nil }

    /// A new, empty request of `kind`: HTTP with `method` (Settings → Requests' default, which the
    /// caller reads), or a WebSocket with one empty message to type into.
    static func new(_ kind: Kind, workspaceId: UUID, method: HTTPMethod) -> HTTPRequestModel {
        switch kind {
        case .webSocket:
            HTTPRequestModel(connection: .webSocket(.starter()), workspaceId: workspaceId)
        case .http, .unsupported:
            HTTPRequestModel(method: method, workspaceId: workspaceId)
        }
    }

    nonisolated var webSocket: WebSocketConfig? {
        get { connection?.webSocket }
        set { connection = newValue.map(ConnectionConfig.webSocket) }
    }

    /// Turns the request into `kind`, keeping its URL, headers, parameters, auth, scripts,
    /// documentation and settings. Into a WebSocket, the body is kept in `inactiveBodies` for
    /// switching back and an `http(s)` URL becomes `ws(s)`; back to HTTP, the connection's own
    /// settings and messages are dropped (undo keeps them) and the kept body returns.
    nonisolated mutating func switchKind(to kind: Kind) {
        guard kind != self.kind else { return }
        switch kind {
        case .webSocket:
            if !body.isEmpty {
                inactiveBodies.removeAll { $0.bodyType == body.bodyType }
                inactiveBodies.append(body)
            }
            body = .none
            url = RequestEncoding.replacingScheme(of: url, webSocket: true)
            connection = .webSocket(.starter())
        case .http:
            connection = nil
            url = RequestEncoding.replacingScheme(of: url, webSocket: false)
            // The body the request had before it became a connection, if there was one.
            if let index = inactiveBodies.lastIndex(where: { $0.hasRequestBody }) {
                body = inactiveBodies.remove(at: index)
            }
        case .unsupported:
            return
        }
        enforceMethodForBody()
    }
}

nonisolated extension HTTPRequestModel {
    /// The workspace id of a draft that isn't tied to a workspace, such as one an MCP client adds
    /// without naming a workspace. It names no workspace, so older builds read it as an orphan.
    nonisolated static let unassignedWorkspaceId = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))

    static let untitledDraftDisplayName = "Untitled Draft"
    static let untitledRequestDisplayName = "Untitled Request"

    /// The sidebar's title: the name, else the URL without its scheme, else "Untitled Draft" or
    /// "Untitled Request".
    func sidebarTitle(isDraft: Bool) -> String {
        if !name.isEmpty {
            return name
        }
        if !url.isEmpty {
            return Self.sidebarURLTitle(for: url)
        }
        return isDraft ? Self.untitledDraftDisplayName : Self.untitledRequestDisplayName
    }

    var draftToolbarTitle: String {
        name.isEmpty ? Self.untitledDraftDisplayName : name
    }

    var requestToolbarTitle: String {
        name.isEmpty ? Self.untitledRequestDisplayName : name
    }

    /// The URL without its scheme or a leading `www.`. While the host is still being typed as far
    /// as `www.` (`w`, `ww`, `www`, `www.`, or `www.` and a symbol) the URL shows as written, so
    /// the title doesn't jump about.
    private static func sidebarURLTitle(for url: String) -> String {
        let url = redactedSidebarURL(url)
        let host = url.range(of: "://").map { String(url[$0.upperBound...]) } ?? url
        guard !host.isEmpty else { return url }

        let prefix = "www."
        let lowercased = host.lowercased()
        if prefix.hasPrefix(lowercased) { return url }
        guard lowercased.hasPrefix(prefix) else { return host }
        let rest = host.dropFirst(prefix.count)
        guard let first = rest.first, first.isLetter || first.isNumber else { return url }
        return String(rest)
    }

    /// The URL without credentials, query or fragment, otherwise exactly as written. This works on
    /// the text rather than going through `URLComponents`, which percent-encodes characters such as
    /// the braces of `{{variable}}` tokens.
    private static func redactedSidebarURL(_ value: String) -> String {
        let endpointEnd = value.firstIndex(where: { $0 == "?" || $0 == "#" }) ?? value.endIndex
        var endpoint = String(value[..<endpointEnd])
        let authorityStart = endpoint.range(of: "://")?.upperBound ?? endpoint.startIndex
        let authorityEnd = endpoint[authorityStart...].firstIndex(of: "/") ?? endpoint.endIndex
        if let atSign = endpoint[authorityStart..<authorityEnd].lastIndex(of: "@") {
            endpoint.removeSubrange(authorityStart...atSign)
        }
        return endpoint
    }
}
