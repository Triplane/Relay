import Foundation

/// Materializes an `ExportRequest` — the snapshot generator scripts operate on — from a request
/// that `AppState.preparedRequest(for:)` has already resolved.
///
/// Deliberately non-executing, in the same spirit as `CurlCommandParser`: a file part contributes
/// its path and metadata, never its contents. Generating a snippet must not read the user's disk.
nonisolated enum ExportRequestBuilder {
    /// A fixed multipart boundary. The send path uses a fresh UUID per request, but generated code
    /// has to be stable enough to diff, copy and test.
    static let multipartBoundary = "RelayFormBoundary"

    static func build(
        from request: HTTPRequestModel,
        cookies: [StoredCookie] = [],
        defaultUserAgent: String?,
        missingVariables: [String] = [],
        variablesResolved: Bool = true,
        redactingFoldedAuth: Bool = false,
        credentials: AuthCredentials = .none,
        settings: ResolvedRequestSettings? = nil
    ) -> ExportRequest? {
        // Auth generators have no idiom for is exported as the headers and query parameters it
        // sends, the same way `buildURLRequest` applies it; with `redactingFoldedAuth`, with
        // placeholder values. Auth that can't be built (a JWT with a bad key) is left out.
        var request = request
        var signedHeaders: [ExportRequest.Header] = []
        if !exportsNatively(request.auth) {
            do {
                request = try AuthApplier.applyingMaterial(to: request, redacting: redactingFoldedAuth, credentials: credentials)
            } catch {
                request.auth = .none
            }
        } else if signsRequests(request.auth) {
            (request, signedHeaders) = signed(request, defaultUserAgent: defaultUserAgent, redacting: redactingFoldedAuth)
        }
        var tokens = URLTokenMask()
        guard let components = RequestEncoding.resolvedComponents(for: tokens.masking(request)),
              let url = components.url else { return nil }

        let body = makeBody(from: request.body)
        let headers = makeHeaders(
            from: request,
            body: body,
            defaultUserAgent: defaultUserAgent
        )

        // `buildURLRequest` writes the auth header first and lets user headers overwrite it, so an
        // explicitly typed `Authorization` header wins. Report auth as absent in that case rather
        // than handing generators two competing credentials.
        let auth = containsHeader("Authorization", in: headers)
            ? ExportRequest.Auth.none
            : makeAuth(from: request.auth, signedHeaders: signedHeaders)

        var path = tokens.unmasking(components.percentEncodedPath)
        if path.isEmpty { path = "/" }
        let (host, port) = tokens.hostAndPort(of: components)

        return ExportRequest(
            kind: request.isConnection ? .webSocket : .http,
            name: request.name,
            method: request.method.rawValue,
            url: tokens.unmasking(url.absoluteString, of: components),
            urlWithoutQuery: tokens.unmasking(urlWithoutQuery(components), of: components),
            urlParts: ExportRequest.URLParts(
                scheme: components.scheme ?? "https",
                host: host,
                port: port,
                path: path,
                query: components.percentEncodedQuery.map { tokens.unmasking($0) }
            ),
            headers: headers,
            queryParams: RequestEncoding.enabledPairs(request.queryParams)
                .map { ExportRequest.Header(name: $0.key, value: $0.value) },
            body: body,
            auth: auth,
            cookies: cookies.map { ExportRequest.Header(name: $0.name, value: $0.value) },
            settings: settings.map(ExportRequest.Settings.init),
            webSocket: request.webSocket.map { makeWebSocket(from: $0, headers: headers) },
            meta: ExportRequest.Meta(
                missingVariables: variablesResolved ? missingVariables : [],
                variablesResolved: variablesResolved
            )
        )
    }

    // MARK: - Headers

    /// Wire headers in author order, with the same precedence `buildURLRequest` applies: the user's
    /// own headers first, then a default `User-Agent`, the body's `Content-Type` and a GraphQL
    /// body's `Accept` only where the user has not already supplied one.
    ///
    /// The `Authorization` and `Cookie` headers Relay synthesizes are omitted — they are exposed as
    /// `ExportRequest.auth` and `.cookies` so generators can express them idiomatically.
    private static func makeHeaders(
        from request: HTTPRequestModel,
        body: ExportRequest.Body,
        defaultUserAgent: String?
    ) -> [ExportRequest.Header] {
        var headers = RequestEncoding.enabledPairs(request.headers)
            .map { ExportRequest.Header(name: $0.key, value: $0.value) }

        if !containsHeader("User-Agent", in: headers),
           let defaultUserAgent,
           !defaultUserAgent.isEmpty {
            headers.append(ExportRequest.Header(name: "User-Agent", value: defaultUserAgent))
        }

        if !containsHeader("Content-Type", in: headers), let contentType = body.contentType {
            headers.append(ExportRequest.Header(name: "Content-Type", value: contentType))
        }

        if body.graphQL != nil, !containsHeader("Accept", in: headers) {
            headers.append(ExportRequest.Header(name: "Accept", value: RequestEncoding.graphQLAccept))
        }

        return headers
    }

    private static func containsHeader(_ name: String, in headers: [ExportRequest.Header]) -> Bool {
        headers.contains { $0.name.caseInsensitiveCompare(name) == .orderedSame }
    }

    // MARK: - Body

    private static func makeBody(from body: RequestBody) -> ExportRequest.Body {
        let contentType = RequestEncoding.defaultContentType(
            for: body,
            multipartBoundary: multipartBoundary
        )

        switch body {
        case .none:
            return ExportRequest.Body.none

        case .json(let text):
            // Left as text on purpose. Generators that want a native object literal call
            // `relay.parseJSON` instead, because JavaScript objects preserve key order and a Swift
            // dictionary would silently reorder the body the user wrote.
            return ExportRequest.Body(type: .json, text: text, contentType: contentType)

        case .formURLEncoded(let pairs):
            return ExportRequest.Body(
                type: .form,
                text: RequestEncoding.formURLEncodedBody(pairs),
                params: RequestEncoding.enabledPairs(pairs)
                    .map { ExportRequest.Header(name: $0.key, value: $0.value) },
                contentType: contentType
            )

        case .multipartFormData(let parts):
            // No `text`: the assembled payload depends on file contents we refuse to read, and
            // every target library builds multipart bodies itself.
            return ExportRequest.Body(
                type: .multipart,
                parts: RequestEncoding.enabledParts(parts)
                    .map {
                        ExportRequest.Part(
                            name: $0.name,
                            value: $0.value,
                            isFile: $0.isFile,
                            fileName: $0.fileName ?? ($0.isFile ? $0.fileURL?.lastPathComponent : nil),
                            contentType: $0.contentType ?? ($0.isFile ? "application/octet-stream" : nil)
                        )
                    },
                boundary: multipartBoundary,
                contentType: contentType
            )

        case .raw(let text, _):
            return ExportRequest.Body(type: .raw, text: text, contentType: contentType)

        case .graphQL(let graphQL):
            return ExportRequest.Body(
                type: .json,
                text: graphQL.payload,
                contentType: contentType,
                graphQL: ExportRequest.GraphQL(
                    query: graphQL.query,
                    variables: graphQL.hasVariables ? graphQL.variables : nil,
                    operationName: graphQL.operationName.isEmpty ? nil : graphQL.operationName
                )
            )
        }
    }

    // MARK: - WebSocket

    /// A WebSocket's settings and messages as `request.webSocket` holds them, so already resolved
    /// when the caller resolved them. Subprotocols go in the handshake the way `AppState.connect`
    /// sends them: trimmed, blank ones dropped, and none when the user typed the header.
    private static func makeWebSocket(from config: WebSocketConfig, headers: [ExportRequest.Header]) -> ExportRequest.WebSocket {
        let subprotocols = containsHeader("Sec-WebSocket-Protocol", in: headers)
            ? []
            : config.subprotocols
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        return ExportRequest.WebSocket(
            subprotocols: subprotocols,
            messages: config.messages.map {
                ExportRequest.Message(name: $0.name, format: $0.format.rawValue, text: $0.body)
            },
            selectedMessageIndex: config.selectedMessage.flatMap { selected in
                config.messages.firstIndex { $0.id == selected.id }
            },
            pingInterval: config.pingInterval,
            maximumMessageSize: config.maximumMessageSize
        )
    }

    // MARK: - Auth

    /// Whether `ExportRequest.Auth` can describe `policy`, so generators can express it in their
    /// own idiom (curl's `-u`, a client library's auth option) rather than as a header.
    static func exportsNatively(_ policy: AuthPolicy) -> Bool {
        switch policy {
        case .custom(.bearer), .custom(.basic), .custom(.none), .custom(.digest), .custom(.ntlm),
             .custom(.awsSigV4), .custom(.oauth1), .custom(.hawk), .inherit, .none: true
        default: false
        }
    }

    private static func signsRequests(_ policy: AuthPolicy) -> Bool {
        switch policy {
        case .custom(.awsSigV4), .custom(.oauth1), .custom(.hawk): true
        default: false
        }
    }

    /// `request` signed now, as sending it would be, without reading file bodies: the URL the
    /// signature covers (a signer may reorder the query or add its own parameters) and the headers
    /// it added. A signature in the URL leaves no auth to describe; with `redacting`, the
    /// parameters it added are placeholders there. Unsignable auth is left out.
    ///
    /// A WebSocket's handshake is signed as its `http(s)` URL, as `NetworkService.buildHandshake`
    /// signs it, and a signed URL takes its `ws(s)` scheme back.
    private static func signed(_ request: HTTPRequestModel, defaultUserAgent: String?, redacting: Bool) -> (HTTPRequestModel, [ExportRequest.Header]) {
        var signing = request
        if request.isConnection {
            signing.url = RequestEncoding.handshakeURL(for: request.url)
        }
        // A form body carries the same parameters as the header, signed the same way.
        if case .custom(.oauth1(var oauth1)) = signing.auth, oauth1.placement == .body {
            oauth1.placement = .header
            signing.auth = .custom(.oauth1(oauth1))
        }
        var unsigned = signing
        unsigned.auth = .none
        let network = NetworkService.shared
        let defaults = RequestBuildDefaults(userAgent: defaultUserAgent, timeout: RequestPreferences.fallbackTimeout)
        guard let signedRequest = try? network.buildRequest(from: signing, defaults: defaults, fileBodies: .placeholder).urlRequest,
              let unsignedRequest = try? network.buildRequest(from: unsigned, defaults: defaults, fileBodies: .placeholder).urlRequest else {
            var withoutAuth = request
            withoutAuth.auth = .none
            return (withoutAuth, [])
        }

        var result = signing
        result.url = request.url
        if let signedURL = signedRequest.url, signedURL != unsignedRequest.url,
           var components = URLComponents(url: signedURL, resolvingAgainstBaseURL: false) {
            if redacting {
                let original = Set(RFC3986.decodedPairs(ofQuery: unsignedRequest.url?.query(percentEncoded: true)).map(\.name))
                components.percentEncodedQuery = RFC3986.decodedPairs(ofQuery: components.percentEncodedQuery)
                    .map { pair in
                        let value = original.contains(pair.name) ? pair.value : ExportRequest.Auth.redactedValue
                        return "\(RFC3986.encode(pair.name))=\(RFC3986.encode(value))"
                    }
                    .joined(separator: "&")
            }
            let url = components.url?.absoluteString ?? signedURL.absoluteString
            result.url = request.isConnection ? RequestEncoding.replacingScheme(of: url, webSocket: true) : url
            result.queryParams = []
        }
        let before = unsignedRequest.allHTTPHeaderFields ?? [:]
        let added = (signedRequest.allHTTPHeaderFields ?? [:])
            .filter { name, value in before.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value != value }
            .map { ExportRequest.Header(name: $0.key, value: $0.value) }
            .sorted { $0.name.lowercased() < $1.name.lowercased() }
        if added.isEmpty {
            result.auth = .none
        }
        return (result, added)
    }

    private static func makeAuth(from policy: AuthPolicy, signedHeaders: [ExportRequest.Header]) -> ExportRequest.Auth {
        switch policy {
        case .custom(.bearer(let token)):
            return .bearer(token: token)
        case .custom(.basic(let username, let password)):
            return .basic(username: username, password: password)
        case .custom(.digest(let digest)):
            return ExportRequest.Auth(type: .digest, username: digest.username, password: digest.password)
        case .custom(.ntlm(let ntlm)):
            return ExportRequest.Auth(type: .ntlm, username: ntlm.qualifiedUsername, password: ntlm.password)
        case .custom(.awsSigV4(let aws)):
            return ExportRequest.Auth(
                type: .awsv4,
                accessKeyId: aws.accessKeyId,
                secretAccessKey: aws.secretAccessKey,
                sessionToken: aws.sessionToken.isEmpty ? nil : aws.sessionToken,
                region: aws.region,
                service: aws.service,
                headers: signedHeaders
            )
        case .custom(.oauth1):
            return ExportRequest.Auth(type: .oauth1, headers: signedHeaders)
        case .custom(.hawk):
            return ExportRequest.Auth(type: .hawk, headers: signedHeaders)
        default:
            return ExportRequest.Auth.none
        }
    }

    // MARK: - URL

    private static func urlWithoutQuery(_ components: URLComponents) -> String {
        var stripped = components
        stripped.percentEncodedQuery = nil
        stripped.fragment = nil
        return stripped.url?.absoluteString ?? ""
    }

    /// The `{{name}}` tokens still in a request's URL and query parameters (all of them with
    /// variables unresolved, missing ones otherwise) swapped for placeholders `URLComponents` keeps
    /// as they are, then put back in what the export reports. As written, a token standing for the
    /// host (`{{baseUrl}}/graphql`) or the port doesn't parse, and anywhere else it comes out
    /// percent-encoded.
    private struct URLTokenMask {
        /// Letters and digits only, valid unencoded in a host, path or query.
        private var placeholders: [(placeholder: String, token: String)] = []
        /// A port can only be digits; at most one token is one.
        private var port: (placeholder: Int, token: String)?
        private let salt = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        /// Whether the URL starts with a token and no scheme, as `{{baseUrl}}/graphql` does. The
        /// token most likely holds the scheme, so the default one is left out again.
        private var startsWithToken = false

        mutating func masking(_ request: HTTPRequestModel) -> HTTPRequestModel {
            var masked = request
            let url = request.url.trimmingCharacters(in: .whitespacesAndNewlines)
            let first = VariableResolver.pattern.firstMatch(in: url, range: NSRange(location: 0, length: (url as NSString).length))
            startsWithToken = !RequestEncoding.hasScheme(url) && first?.range.location == 0
            masked.url = mask(url, allowingPort: true)
            masked.queryParams = request.queryParams.map { pair in
                var pair = pair
                pair.key = mask(pair.key)
                pair.value = mask(pair.value)
                return pair
            }
            return masked
        }

        func unmasking(_ text: String) -> String {
            var text = text
            if let port {
                text = text.replacingOccurrences(of: ":\(port.placeholder)", with: ":\(port.token)")
            }
            for (placeholder, token) in placeholders {
                text = text.replacingOccurrences(of: placeholder, with: token)
            }
            return text
        }

        /// A whole URL built from `components`, without the default scheme `URLComponents` needed
        /// when the URL starts with a token.
        func unmasking(_ url: String, of components: URLComponents) -> String {
            let url = unmasking(url)
            guard startsWithToken, let scheme = components.scheme, url.hasPrefix("\(scheme)://") else { return url }
            return String(url.dropFirst(scheme.count + 3))
        }

        /// A port token can't be an `Int`, so it stays on the host; generators join the two.
        func hostAndPort(of components: URLComponents) -> (host: String, port: Int?) {
            let host = unmasking(components.host ?? "")
            guard let port, components.port == port.placeholder else { return (host, components.port) }
            return ("\(host):\(port.token)", nil)
        }

        private mutating func mask(_ text: String, allowingPort: Bool = false) -> String {
            guard text.contains("{{") else { return text }
            let original = text as NSString
            let masked = NSMutableString(string: text)
            let matches = VariableResolver.pattern.matches(in: text, range: NSRange(location: 0, length: original.length))
            // Back to front, so the ranges of earlier matches still apply.
            for match in matches.reversed() {
                let token = original.substring(with: match.range)
                let replacement: String
                if allowingPort, port == nil, Self.isPort(match.range, in: original) {
                    let placeholder = Int.random(in: 10_000_000...99_999_999)
                    port = (placeholder, token)
                    replacement = String(placeholder)
                } else {
                    replacement = "relayvar\(placeholders.count)x\(salt)"
                    placeholders.append((replacement, token))
                }
                masked.replaceCharacters(in: match.range, with: replacement)
            }
            return masked as String
        }

        /// Whether the token at `range` is the port: after a colon in the authority, and ending it.
        private static func isPort(_ range: NSRange, in url: NSString) -> Bool {
            let before = url.substring(to: range.location)
            let after = url.substring(from: NSMaxRange(range))
            guard before.hasSuffix(":"), after.first.map({ "/?#".contains($0) }) ?? true else { return false }
            let authority = before.range(of: "://").map { before[$0.upperBound...] } ?? before[...]
            return authority.count > 1 && !authority.contains { "/?#".contains($0) }
        }
    }
}
