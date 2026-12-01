import CryptoKit
import Foundation

/// Builds OAuth 2.0 authorization and token requests and reads token responses (RFC 6749, with
/// PKCE from RFC 7636). The network goes through `Transport`, so tests can answer for a server.
nonisolated enum OAuth2Client {
    /// Sends a token request the way the auth's owner sends requests: its proxy, certificate
    /// verification, redirect policy and timeout.
    typealias Transport = @Sendable (URLRequest, TransportOptions) async throws -> (Data, HTTPURLResponse)

    static let urlSessionTransport: Transport = { request, options in
        try await NetworkService.shared.load(request, transport: options)
    }

    // MARK: - Requests

    /// The URL to open for the user to authorize.
    static func authorizationURL(for auth: OAuth2Auth, state: String, codeChallenge: String?) throws -> URL {
        guard var components = URLComponents(string: auth.authorizationURL.trimmingCharacters(in: .whitespaces)),
              components.scheme != nil, components.host != nil else {
            throw AuthError("The authorization URL isn't a valid URL.")
        }
        var items = components.queryItems ?? []
        items.append(URLQueryItem(name: "response_type", value: "code"))
        items.append(URLQueryItem(name: "client_id", value: auth.clientId))
        if !auth.redirectURI.isEmpty { items.append(URLQueryItem(name: "redirect_uri", value: auth.redirectURI)) }
        if !auth.scope.isEmpty { items.append(URLQueryItem(name: "scope", value: auth.scope)) }
        items.append(URLQueryItem(name: "state", value: state))
        if let codeChallenge {
            items.append(URLQueryItem(name: "code_challenge", value: codeChallenge))
            items.append(URLQueryItem(name: "code_challenge_method", value: auth.pkceMethod.rawValue))
        }
        if !auth.audience.isEmpty { items.append(URLQueryItem(name: "audience", value: auth.audience)) }
        if !auth.resource.isEmpty { items.append(URLQueryItem(name: "resource", value: auth.resource)) }
        for pair in auth.authorizationParams where pair.enabled && !pair.key.isEmpty {
            items.append(URLQueryItem(name: pair.key, value: pair.value))
        }
        components.percentEncodedQueryItems = items.map {
            URLQueryItem(name: RFC3986.encode($0.name), value: $0.value.map(RFC3986.encode))
        }
        guard let url = components.url else { throw AuthError("The authorization URL isn't a valid URL.") }
        return url
    }

    static func clientCredentialsRequest(for auth: OAuth2Auth) throws -> URLRequest {
        var form = [("grant_type", "client_credentials")]
        if !auth.scope.isEmpty { form.append(("scope", auth.scope)) }
        return try tokenRequest(url: auth.tokenURL, form: form, auth: auth)
    }

    static func authorizationCodeRequest(for auth: OAuth2Auth, code: String, codeVerifier: String?) throws -> URLRequest {
        var form = [("grant_type", "authorization_code"), ("code", code)]
        if !auth.redirectURI.isEmpty { form.append(("redirect_uri", auth.redirectURI)) }
        if let codeVerifier { form.append(("code_verifier", codeVerifier)) }
        return try tokenRequest(url: auth.tokenURL, form: form, auth: auth)
    }

    static func refreshRequest(for auth: OAuth2Auth, refreshToken: String) throws -> URLRequest {
        var form = [("grant_type", "refresh_token"), ("refresh_token", refreshToken)]
        if !auth.scope.isEmpty { form.append(("scope", auth.scope)) }
        let url = auth.refreshURL.trimmingCharacters(in: .whitespaces).isEmpty ? auth.tokenURL : auth.refreshURL
        return try tokenRequest(url: url, form: form, auth: auth)
    }

    /// A form-encoded POST to the token endpoint, with the client's credentials as `auth` asks.
    /// A client without a secret is public and identifies itself with `client_id` in the body.
    private static func tokenRequest(url: String, form: [(String, String)], auth: OAuth2Auth) throws -> URLRequest {
        guard let url = URL(string: url.trimmingCharacters(in: .whitespaces)), url.scheme != nil, url.host != nil else {
            throw AuthError("The token URL isn't a valid URL.")
        }
        var form = form
        if !auth.audience.isEmpty { form.append(("audience", auth.audience)) }
        if !auth.resource.isEmpty { form.append(("resource", auth.resource)) }
        for pair in auth.tokenParams where pair.enabled && !pair.key.isEmpty {
            form.append((pair.key, pair.value))
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if auth.clientSecret.isEmpty || auth.clientAuthentication == .body {
            form.append(("client_id", auth.clientId))
            if !auth.clientSecret.isEmpty { form.append(("client_secret", auth.clientSecret)) }
        } else {
            // RFC 6749 §2.3.1: the id and secret are form-encoded before they're joined.
            let credentials = "\(formEncode(auth.clientId)):\(formEncode(auth.clientSecret))"
            request.setValue("Basic \(Data(credentials.utf8).base64EncodedString())", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = Data(form.map { "\(formEncode($0.0))=\(formEncode($0.1))" }.joined(separator: "&").utf8)
        return request
    }

    static func formEncode(_ text: String) -> String {
        RequestEncoding.formURLEncodedComponent(text)
    }

    // MARK: - Responses

    /// Sends a token request and reads the token, keeping `previousRefreshToken` when a refresh
    /// response doesn't include a new one.
    static func fetchToken(
        _ request: URLRequest,
        transport: Transport,
        options: TransportOptions = TransportOptions(),
        now: Date,
        previousRefreshToken: String? = nil
    ) async throws -> OAuth2Token {
        let (data, response) = try await transport(request, options)
        var token = try parseTokenResponse(data, statusCode: response.statusCode, contentType: response.value(forHTTPHeaderField: "Content-Type"), now: now)
        if token.refreshToken == nil { token.refreshToken = previousRefreshToken }
        return token
    }

    static func parseTokenResponse(_ data: Data, statusCode: Int, contentType: String?, now: Date) throws -> OAuth2Token {
        let fields = parseFields(data, contentType: contentType)
        if let error = fields["error"]?.stringValue {
            let description = fields["error_description"]?.stringValue.map { ": \($0)" } ?? ""
            throw AuthError("The token endpoint returned \(error)\(description)")
        }
        guard (200..<300).contains(statusCode) else {
            throw AuthError("The token endpoint returned HTTP \(statusCode).")
        }
        guard let accessToken = fields["access_token"]?.stringValue, !accessToken.isEmpty else {
            throw AuthError("The token endpoint's response has no access_token.")
        }
        let expiresIn: Double? = switch fields["expires_in"] {
        case .integer(let seconds): Double(seconds)
        case .double(let seconds): seconds
        case .string(let text): Double(text)
        default: nil
        }
        return OAuth2Token(
            accessToken: accessToken,
            tokenType: fields["token_type"]?.stringValue,
            refreshToken: fields["refresh_token"]?.stringValue,
            idToken: fields["id_token"]?.stringValue,
            expiresAt: expiresIn.map { now.addingTimeInterval($0) },
            scope: fields["scope"]?.stringValue,
            obtainedAt: now
        )
    }

    /// A JSON object, or a form-encoded body as some older servers send.
    private static func parseFields(_ data: Data, contentType: String?) -> [String: JSONValue] {
        if let object = try? JSONDecoder().decode([String: JSONValue].self, from: data) {
            return object
        }
        var fields: [String: JSONValue] = [:]
        for (name, value) in OAuth1Signer.formPairs(data) {
            fields[name] = .string(value)
        }
        return fields
    }

    // MARK: - Token identity

    /// What identifies the token a resolved config gets: two configs with the same fingerprint
    /// share a token. Secrets, PKCE and where the token is sent don't change which token it is.
    static func fingerprint(of auth: OAuth2Auth) -> String {
        let scopes = auth.scope.split(whereSeparator: \.isWhitespace).map(String.init).sorted().joined(separator: " ")
        let parts = [
            auth.grantType.rawValue,
            auth.authorizationURL.trimmingCharacters(in: .whitespaces),
            auth.tokenURL.trimmingCharacters(in: .whitespaces),
            auth.clientId,
            scopes,
            auth.audience,
            auth.resource
        ]
        let canonical = parts.map { "\($0.utf8.count):\($0)" }.joined()
        return SHA256.hash(data: Data(canonical.utf8)).hexString
    }
}

/// PKCE (RFC 7636) code verifiers and challenges.
nonisolated enum PKCE {
    /// A verifier of 43 base64url characters from 32 random bytes.
    static func makeVerifier(randomBytes: (Int) -> Data) -> String {
        randomBytes(32).base64URLEncodedString()
    }

    static func challenge(for verifier: String, method: OAuth2Auth.PKCEMethod) -> String {
        switch method {
        case .s256: Data(SHA256.hash(data: Data(verifier.utf8))).base64URLEncodedString()
        case .plain: verifier
        }
    }
}

/// Recognizes the authorization server's redirect back to the client and reads its result.
nonisolated enum OAuth2Redirect {
    enum Outcome: Equatable {
        case code(String)
        case failure(String)
    }

    /// Whether `url` is the redirect URI: the same scheme, host, port and path, whatever the query.
    /// Comparing whole components, not prefixes, keeps `https://cb.example.com.evil.com` and
    /// `https://cb.example.com/callback-other` from matching.
    static func matches(_ url: URL, redirectURI: String) -> Bool {
        guard let expected = URLComponents(string: redirectURI.trimmingCharacters(in: .whitespaces)),
              let actual = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let expectedScheme = expected.scheme?.lowercased(),
              expectedScheme == actual.scheme?.lowercased() else { return false }
        func port(_ components: URLComponents) -> Int? {
            components.port ?? URLOrigin.defaultPort(forScheme: components.scheme)
        }
        func path(_ components: URLComponents) -> String {
            components.percentEncodedPath.isEmpty ? "/" : components.percentEncodedPath
        }
        return expected.host?.lowercased() == actual.host?.lowercased()
            && port(expected) == port(actual)
            && path(expected) == path(actual)
    }

    /// The code from a redirect, after checking its `state` matches the one sent.
    static func outcome(of url: URL, expectedState: String) -> Outcome {
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        var parameters: [String: String] = [:]
        for item in components?.queryItems ?? [] { parameters[item.name] = item.value ?? "" }
        if let fragment = components?.fragment {
            for (name, value) in RFC3986.decodedPairs(ofQuery: fragment) where parameters[name] == nil { parameters[name] = value }
        }
        if let error = parameters["error"] {
            let description = parameters["error_description"].map { ": \($0)" } ?? ""
            return .failure("The authorization server returned \(error)\(description)")
        }
        guard parameters["state"] == expectedState else {
            return .failure("The authorization response's state doesn't match the request, so it was rejected.")
        }
        guard let code = parameters["code"], !code.isEmpty else {
            return .failure("The authorization server redirected without a code.")
        }
        return .code(code)
    }
}
