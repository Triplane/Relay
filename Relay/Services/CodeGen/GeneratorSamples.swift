import Foundation

/// The requests an unsaved generator is tested against when no request is named: one per body and
/// auth shape a generator has to handle, so each of its branches runs at least once. Pure.
///
/// The credentials are made up. Every built-in generator raises no warnings on any of them
/// (`GeneratorOutputCheckTests`), so a warning always points at the generator being tested.
nonisolated enum GeneratorSamples {
    struct Sample {
        var name: String
        var request: HTTPRequestModel
        var cookies: [StoredCookie] = []
        var settings: ResolvedRequestSettings?

        var export: ExportRequest? {
            ExportRequestBuilder.build(
                from: request,
                cookies: cookies,
                defaultUserAgent: RequestPreferences.fallbackUserAgent,
                settings: settings
            )
        }
    }

    static func samples(for kind: CodeGenerator.Kind) -> [Sample] {
        switch kind {
        case .http: http
        case .webSocket: webSocket
        }
    }

    private static let workspaceId = HTTPRequestModel.unassignedWorkspaceId

    private static func settings(timeout: Double = 30, followsRedirects: Bool = true, verifiesCertificates: Bool = true) -> ResolvedRequestSettings {
        ResolvedRequestSettings(
            timeout: timeout,
            followsRedirects: followsRedirects,
            maximumRedirects: 10,
            followsOriginalMethod: false,
            keepsAuthorizationAcrossOrigins: false,
            verifiesCertificates: verifiesCertificates,
            usesProxy: true
        )
    }

    /// The first is the JSON POST that `create_generator`'s preview has always shown.
    private static var http: [Sample] {
        [
            Sample(name: "JSON POST", request: HTTPRequestModel(
                name: "Create Item",
                method: .post,
                url: "https://api.example.com/v1/items",
                headers: [KeyValuePair(key: "Accept", value: "application/json")],
                queryParams: [KeyValuePair(key: "verbose", value: "true")],
                body: .json("{\"name\":\"Example\",\"count\":1}"),
                workspaceId: workspaceId
            )),
            Sample(name: "GET with bearer auth", request: HTTPRequestModel(
                name: "Get Item",
                method: .get,
                url: "https://api.example.com/v1/items/42",
                headers: [KeyValuePair(key: "If-None-Match", value: "\"etag-7\"")],
                queryParams: [KeyValuePair(key: "fields", value: "name,count")],
                auth: .custom(.bearer(token: "sample-token-123")),
                workspaceId: workspaceId
            ), settings: settings()),
            Sample(name: "Form with Basic auth", request: HTTPRequestModel(
                name: "Get Token",
                method: .post,
                url: "https://auth.example.com/oauth/token",
                body: .formURLEncoded([
                    KeyValuePair(key: "grant_type", value: "client_credentials"),
                    KeyValuePair(key: "note", value: "it's \"quoted\" & more"),
                ]),
                auth: .custom(.basic(username: "client", password: "sample-secret")),
                workspaceId: workspaceId
            ), settings: settings(timeout: 10, followsRedirects: false, verifiesCertificates: false)),
            Sample(name: "Multipart with cookies", request: HTTPRequestModel(
                name: "Upload Avatar",
                method: .put,
                url: "https://api.example.com/v1/avatar",
                body: .multipartFormData([
                    MultipartPart(name: "caption", value: "Hello"),
                    MultipartPart(name: "avatar", value: "/tmp/avatar.png", isFile: true, fileName: "avatar.png", contentType: "image/png"),
                ]),
                workspaceId: workspaceId
            ), cookies: [
                StoredCookie(domain: "api.example.com", path: "/", name: "session", value: "abc123"),
                StoredCookie(domain: "api.example.com", path: "/", name: "theme", value: "dark"),
            ], settings: settings()),
            Sample(name: "Custom method with a raw body", request: HTTPRequestModel(
                name: "List Files",
                method: HTTPMethod(rawValue: "PROPFIND") ?? .get,
                url: "https://dav.example.com/files/",
                headers: [KeyValuePair(key: "Depth", value: "1")],
                body: .raw("<propfind xmlns=\"DAV:\">\n\t<prop><displayname/></prop>\n</propfind>", contentType: "application/xml"),
                workspaceId: workspaceId
            ), settings: settings()),
        ]
    }

    private static var webSocket: [Sample] {
        let message = SavedMessage(name: "Subscribe", format: .json, body: "{\"type\":\"subscribe\",\"channel\":\"updates\"}")
        var bearer = HTTPRequestModel(
            name: "Live Updates",
            method: .get,
            url: "wss://api.example.com/v1/stream",
            headers: [KeyValuePair(key: "X-Client", value: "relay")],
            auth: .custom(.bearer(token: "sk-test-123")),
            workspaceId: workspaceId
        )
        bearer.webSocket = WebSocketConfig(
            subprotocols: ["graphql-transport-ws"],
            messages: [message, SavedMessage(name: "Bytes", format: .binary, body: "AAEC")],
            selectedMessageId: message.id,
            pingInterval: 30
        )

        var basic = HTTPRequestModel(
            name: "Chat",
            url: "ws://localhost:8080/chat",
            auth: .custom(.basic(username: "alice", password: "sample-secret")),
            workspaceId: workspaceId
        )
        basic.webSocket = WebSocketConfig()

        return [
            Sample(name: "Secure WebSocket with bearer auth", request: bearer),
            Sample(name: "Local WebSocket with Basic auth", request: basic, settings: settings()),
        ]
    }
}
