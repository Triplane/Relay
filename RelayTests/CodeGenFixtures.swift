import Foundation
import Testing
@testable import Relay

/// Shared request fixtures for the code-generation tests, covering the four body/auth shapes that
/// exercise meaningfully different generator paths.
enum CodeGenFixtures {
    static let workspaceId = UUID()
    static let userAgent = "Relay"

    /// GET with query parameters, one disabled row and one the user left unnamed — both of which
    /// must be filtered out before a generator ever sees them.
    static var getWithQuery: HTTPRequestModel {
        HTTPRequestModel(
            name: "Search Issues",
            method: .get,
            url: "https://api.example.com/v1/issues",
            headers: [
                KeyValuePair(key: "Accept", value: "application/json"),
                KeyValuePair(key: "X-Disabled", value: "nope", enabled: false),
            ],
            queryParams: [
                KeyValuePair(key: "state", value: "open"),
                KeyValuePair(key: "q", value: "needs review"),
                KeyValuePair(key: "", value: "orphan"),
            ],
            workspaceId: workspaceId
        )
    }

    /// POST with a JSON body and bearer auth.
    static var postJSONBearer: HTTPRequestModel {
        HTTPRequestModel(
            name: "Create Issue",
            method: .post,
            url: "https://api.example.com/v1/issues",
            headers: [KeyValuePair(key: "Accept", value: "application/json")],
            body: .json("{\"title\":\"Bug\",\"count\":3}"),
            auth: .custom(.bearer(token: "sk-test-123")),
            workspaceId: workspaceId
        )
    }

    /// POST with a form-urlencoded body and basic auth. The value carries characters that must be
    /// percent-encoded and shell-escaped.
    static var postFormBasic: HTTPRequestModel {
        HTTPRequestModel(
            name: "Sign In",
            method: .post,
            url: "https://api.example.com/oauth/token",
            body: .formURLEncoded([
                KeyValuePair(key: "grant_type", value: "password"),
                KeyValuePair(key: "note", value: "it's a test & more"),
            ]),
            auth: .custom(.basic(username: "client", password: "s3cr3t")),
            workspaceId: workspaceId
        )
    }

    /// POST with a multipart body including a file part, plus cookies from the jar.
    static var postMultipart: HTTPRequestModel {
        HTTPRequestModel(
            name: "Upload Avatar",
            method: .post,
            url: "https://api.example.com/v1/avatar",
            body: .multipartFormData([
                MultipartPart(name: "caption", value: "Hello"),
                MultipartPart(
                    name: "file",
                    value: "/tmp/avatar.png",
                    isFile: true,
                    fileName: "avatar.png",
                    contentType: "image/png"
                ),
            ]),
            workspaceId: workspaceId
        )
    }

    /// A custom method with a raw body, for generators whose libraries only know the standard verbs.
    static var propfindRaw: HTTPRequestModel {
        HTTPRequestModel(
            name: "List Files",
            method: HTTPMethod(rawValue: "PROPFIND")!,
            url: "https://dav.example.com/files/",
            headers: [KeyValuePair(key: "Depth", value: "1")],
            body: .raw("<propfind xmlns=\"DAV:\"><allprop/></propfind>", contentType: "application/xml"),
            workspaceId: workspaceId
        )
    }

    static let cookies = [
        StoredCookie(domain: "api.example.com", path: "/", name: "session", value: "abc123"),
        StoredCookie(domain: "api.example.com", path: "/", name: "theme", value: "dark"),
    ]

    /// The fixtures, with the cookies that accompany each.
    static var all: [(name: String, request: HTTPRequestModel, cookies: [StoredCookie])] {
        [
            ("getWithQuery", getWithQuery, []),
            ("postJSONBearer", postJSONBearer, []),
            ("postFormBasic", postFormBasic, []),
            ("postMultipart", postMultipart, cookies),
            ("propfindRaw", propfindRaw, []),
        ]
    }

    // MARK: - WebSocket

    /// A secure WebSocket with subprotocols, bearer auth, pings and a message of each format.
    static var webSocketBearer: HTTPRequestModel {
        let subscribe = SavedMessage(name: "Subscribe", format: .json, body: "{\"channel\":\"updates\"}")
        var request = HTTPRequestModel(
            name: "Live Feed",
            url: "wss://stream.example.com/v1/feed",
            headers: [KeyValuePair(key: "X-Client", value: "relay")],
            queryParams: [KeyValuePair(key: "channel", value: "updates")],
            auth: .custom(.bearer(token: "sk-test-123")),
            workspaceId: workspaceId
        )
        request.webSocket = WebSocketConfig(
            subprotocols: ["graphql-transport-ws", " json ", ""],
            messages: [
                SavedMessage(name: "Hello", format: .text, body: "hello"),
                subscribe,
                SavedMessage(name: "Bytes", format: .binary, body: "AAEC"),
            ],
            selectedMessageId: subscribe.id,
            pingInterval: 30
        )
        return request
    }

    /// A local WebSocket typed without a scheme, whose subprotocol the user typed as a header,
    /// with basic auth and a small message limit.
    static var webSocketLocalTypedProtocol: HTTPRequestModel {
        var request = HTTPRequestModel(
            name: "Chat",
            url: "localhost:8080/chat",
            headers: [KeyValuePair(key: "Sec-WebSocket-Protocol", value: "chat")],
            auth: .custom(.basic(username: "alice", password: "s3cret")),
            workspaceId: workspaceId
        )
        request.webSocket = WebSocketConfig(subprotocols: ["ignored"], maximumMessageSize: 1_048_576)
        return request
    }

    /// A WebSocket whose URL is a variable, with nothing else set.
    static var webSocketTokenURL: HTTPRequestModel {
        var request = HTTPRequestModel(name: "Socket", url: "{{baseUrl}}/socket", workspaceId: workspaceId)
        request.webSocket = WebSocketConfig()
        return request
    }

    /// A WebSocket with Digest auth, which Relay can't connect with.
    static var webSocketDigest: HTTPRequestModel {
        var request = HTTPRequestModel(
            name: "Digest",
            url: "wss://stream.example.com/digest",
            auth: .custom(.digest(DigestAuth(username: "u", password: "p"))),
            workspaceId: workspaceId
        )
        request.webSocket = WebSocketConfig()
        return request
    }

    /// The WebSocket fixtures, with the cookies that accompany each.
    static var webSocketAll: [(name: String, request: HTTPRequestModel, cookies: [StoredCookie])] {
        [
            ("webSocketBearer", webSocketBearer, []),
            ("webSocketLocalTypedProtocol", webSocketLocalTypedProtocol, cookies),
            ("webSocketTokenURL", webSocketTokenURL, []),
            ("webSocketDigest", webSocketDigest, []),
        ]
    }

    static func exportRequest(
        for request: HTTPRequestModel,
        cookies: [StoredCookie] = [],
        defaultUserAgent: String? = userAgent
    ) throws -> ExportRequest {
        let export = ExportRequestBuilder.build(
            from: request,
            cookies: cookies,
            defaultUserAgent: defaultUserAgent
        )
        return try #require(export)
    }
}
