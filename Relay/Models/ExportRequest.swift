import Foundation

/// A frozen, fully-resolved snapshot of a request, shaped for code generation.
///
/// This is the public contract that user-authored generator scripts see, so it is deliberately
/// separate from `HTTPRequestModel`. That model carries identity and bookkeeping a generator has no
/// use for (`id`, `workspaceId`, timestamps), rows that must be filtered (`enabled`, empty keys),
/// and `AuthPolicy.inherit`, which is meaningless until workspace/global precedence is applied.
///
/// It is equally deliberately not built from `URLRequest`: `allHTTPHeaderFields` is a dictionary
/// that loses header order and canonicalizes casing, and `httpBody` is opaque `Data`. A `fetch`
/// generator wants the JSON body as an object literal and a multipart generator wants the parts,
/// not an assembled boundary blob.
///
/// Everything here is JSON-representable so it can cross into JavaScriptCore unchanged.
nonisolated struct ExportRequest: Codable, Hashable, Sendable {
    /// `"http"`, or `"websocket"` for a WebSocket request, which only generators of that kind are
    /// given.
    var kind: CodeGenerator.Kind = .http
    var name: String
    /// Uppercased verb, e.g. `"POST"`. Always `"GET"` for a WebSocket's handshake.
    var method: String
    /// Absolute URL including the percent-encoded query string. `{{name}}` tokens left in it, all
    /// of them when variables aren't resolved, are kept as written, so a URL that starts with one
    /// (`{{baseUrl}}/graphql`) and no scheme isn't given one. A WebSocket's keeps its `ws(s)`
    /// scheme.
    var url: String
    /// `url` with the query string removed.
    var urlWithoutQuery: String
    var urlParts: URLParts
    /// Wire headers in author order, with casing as typed. Enabled and non-empty only.
    ///
    /// Excludes the `Authorization` header synthesized from `auth` and the `Cookie` header
    /// synthesized from `cookies` — both are exposed structurally instead, so a generator can emit
    /// `curl -u user:pass` rather than a hand-rolled header, and no generator can double-emit them.
    var headers: [Header]
    /// Enabled, non-empty query parameters, decoded. Already reflected in `url`.
    var queryParams: [Header]
    var body: Body
    /// Effective auth after request/workspace/global precedence has been applied.
    var auth: Auth
    /// Cookies the jar would attach. Empty when the request carries a manual `Cookie` header.
    var cookies: [Header]
    /// How the request is sent: the timeout, redirect handling and certificate verification its
    /// settings resolve to. Absent when the caller didn't resolve them. For a WebSocket the timeout
    /// is the handshake's, and the redirect fields don't apply.
    var settings: Settings?
    /// A WebSocket request's own settings and saved messages. Absent for HTTP.
    var webSocket: WebSocket?
    var meta: Meta

    nonisolated struct Header: Codable, Hashable, Sendable {
        var name: String
        var value: String

        init(name: String, value: String) {
            self.name = name
            self.value = value
        }
    }

    nonisolated struct URLParts: Codable, Hashable, Sendable {
        var scheme: String
        /// Ends in `:{{name}}` when the port is a variable token, which `port` can't hold.
        var host: String
        var port: Int?
        /// Always at least `"/"`.
        var path: String
        /// Percent-encoded, without the leading `?`. `nil` when there is no query.
        var query: String?
    }

    /// The request's auth, for generators to express in their own idiom.
    ///
    /// Auth that only adds headers or query parameters (API keys, JWTs, OAuth 2 tokens) isn't
    /// described here: it arrives already in `headers` or the URL, as any other row would.
    nonisolated struct Auth: Codable, Hashable, Sendable {
        /// What a generator reads as `auth.type`. Generators written before the last five kinds
        /// see them as auth they don't know; `relay.authHeaders` covers the signed ones.
        ///
        /// The raw values are the wire contract; case names match them.
        enum Kind: String, Codable, Hashable, Sendable {
            case none, bearer, basic, digest, ntlm, awsv4, oauth1, hawk
        }

        var type: Kind
        var token: String?
        /// For `basic`, `digest` and `ntlm` (as `DOMAIN\user` when there's a domain).
        var username: String?
        var password: String?
        /// For `awsv4`: the credentials and what they sign for.
        var accessKeyId: String?
        var secretAccessKey: String?
        var sessionToken: String?
        var region: String?
        var service: String?
        /// Headers the auth adds, computed when the code was generated: the signature for
        /// `awsv4`, `oauth1` and `hawk`, which servers only accept for a short time. Absent for
        /// the others; Digest and NTLM depend on the server's challenge, so there's nothing to
        /// compute ahead of it.
        var headers: [Header]?
        /// True when the credentials above have been replaced by `redactedValue`, so a generator
        /// can show them as-is rather than, say, base64-encoding a placeholder into something that
        /// looks like a real credential. Absent otherwise.
        var redacted: Bool?

        /// Stands in for each hidden credential.
        static let redactedValue = "••••••••"

        static let none = Auth(type: .none)

        /// A copy with every non-empty credential replaced by `redactedValue`. Empty values stay
        /// empty, so the output still shows which fields were never filled in.
        func redactingCredentials() -> Auth {
            guard type != .none else { return self }

            func redact(_ value: String?) -> String? {
                value.map { $0.isEmpty ? $0 : Auth.redactedValue }
            }
            var auth = self
            auth.token = redact(token)
            auth.username = redact(username)
            auth.password = redact(password)
            auth.secretAccessKey = redact(secretAccessKey)
            auth.sessionToken = redact(sessionToken)
            auth.headers = headers?.map { Header(name: $0.name, value: $0.value.isEmpty ? $0.value : Auth.redactedValue) }
            auth.redacted = true
            return auth
        }

        static func bearer(token: String) -> Auth {
            Auth(type: .bearer, token: token)
        }

        static func basic(username: String, password: String) -> Auth {
            Auth(type: .basic, username: username, password: password)
        }
    }

    nonisolated struct Part: Codable, Hashable, Sendable {
        var name: String
        /// The field value, or for a file part the path/URL as the user entered it.
        var value: String
        var isFile: Bool
        var fileName: String?
        var contentType: String?
    }

    nonisolated struct Body: Codable, Hashable, Sendable {
        /// What a generator reads as `body.type`. The raw values are the wire contract; case
        /// names match them.
        enum Kind: String, Codable, Hashable, Sendable {
            case none, json, form, multipart, raw
        }

        var type: Kind
        /// The serialized body, for generators that just want to drop it in a string literal.
        /// `nil` for `"none"`, and for `"multipart"` where the parts must be assembled by the
        /// target library.
        var text: String?
        /// Set when `type` is `"form"`.
        var params: [Header]?
        /// Set when `type` is `"multipart"`.
        var parts: [Part]?
        /// A stable multipart boundary. Set when `type` is `"multipart"`.
        var boundary: String?
        /// The `Content-Type` implied by the body, whether or not the user set the header
        /// explicitly. `nil` for `"none"`.
        var contentType: String?
        /// Set for a GraphQL body, which is otherwise a `"json"` body whose `text` is the payload,
        /// so generators that don't know GraphQL still send it correctly.
        var graphQL: GraphQL?

        static let none = Body(type: .none)
    }

    /// A GraphQL body's parts, for generators with a GraphQL idiom.
    nonisolated struct GraphQL: Codable, Hashable, Sendable {
        var query: String
        /// The variables' JSON text; absent when blank.
        var variables: String?
        /// Absent when empty.
        var operationName: String?
    }

    nonisolated struct Settings: Codable, Hashable, Sendable {
        /// Seconds Relay waits for the server before failing the request.
        var timeout: Double
        var followsRedirects: Bool
        /// The most redirects followed; the next one fails the request.
        var maximumRedirects: Int
        /// False when the server's TLS certificate isn't verified (`curl --insecure`).
        var verifiesCertificates: Bool

        init(_ settings: ResolvedRequestSettings) {
            timeout = settings.timeout
            followsRedirects = settings.followsRedirects
            maximumRedirects = settings.maximumRedirects
            verifiesCertificates = settings.verifiesCertificates
        }
    }

    nonisolated struct WebSocket: Codable, Hashable, Sendable {
        /// Sent as `Sec-WebSocket-Protocol`, in order, and resolved like the URL. Not in
        /// `headers`, so a generator can use its library's own option; empty when the user typed
        /// that header, which then stays in `headers` and wins, as it does when connecting.
        var subprotocols: [String]
        /// The saved messages, in order. Relay's own generators connect and listen without
        /// sending them.
        var messages: [Message]
        /// Which of `messages` the composer shows. Absent when there are none.
        var selectedMessageIndex: Int?
        /// Seconds between automatic pings. Absent when they're off.
        var pingInterval: Double?
        /// The largest message the connection accepts, in bytes.
        var maximumMessageSize: Int

        init(
            subprotocols: [String] = [],
            messages: [Message] = [],
            selectedMessageIndex: Int? = nil,
            pingInterval: Double? = nil,
            maximumMessageSize: Int = WebSocketConfig.defaultMaximumMessageSize
        ) {
            self.subprotocols = subprotocols
            self.messages = messages
            self.selectedMessageIndex = selectedMessageIndex
            self.pingInterval = pingInterval
            self.maximumMessageSize = maximumMessageSize
        }
    }

    nonisolated struct Message: Codable, Hashable, Sendable {
        var name: String
        /// `"text"`, `"json"` or `"binary"`.
        var format: String
        /// The message as sent, resolved like the URL for text and JSON; base64 for binary.
        var text: String
    }

    nonisolated struct Meta: Codable, Hashable, Sendable {
        /// Names of `{{tokens}}` that had no definition. Empty when `variablesResolved` is false.
        var missingVariables: [String]
        /// False when the caller asked for literal `{{token}}` text to be preserved.
        var variablesResolved: Bool
    }
}

// MARK: - JSON Bridging

nonisolated extension ExportRequest {
    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()

    /// A property-list-compatible object graph (`NSDictionary`/`NSArray`/`NSString`/`NSNumber`),
    /// which is what `JSValue(object:in:)` accepts.
    func jsonObject() throws -> Any {
        let data = try Self.encoder.encode(self)
        return try JSONSerialization.jsonObject(with: data)
    }
}
