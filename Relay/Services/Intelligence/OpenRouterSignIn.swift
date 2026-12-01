import Foundation

/// Signs in to OpenRouter in the browser with its PKCE flow, which ends in a new API key owned by
/// the user (https://openrouter.ai/docs/use-cases/oauth-pkce).
///
/// The browser part runs in `ASWebAuthenticationSession`, which catches the redirect to
/// `callbackURL` without a registered URL scheme or a listening socket, so it works in the App
/// Sandbox. If OpenRouter ever stops accepting a custom scheme, switch `callbackURL` to an https
/// URL on Relay's site and the session's callback to `.https(host:path:)` (that needs the
/// associated-domains entitlement and an apple-app-site-association file).
nonisolated enum OpenRouterSignIn {
    static let callbackScheme = "relay"
    static let callbackURL = "relay://intelligence/openrouter"
    static let authorizeEndpoint = URL(string: "https://openrouter.ai/auth")!
    static let keyEndpoint = URL(string: "https://openrouter.ai/api/v1/auth/keys")!

    /// One sign-in: the page to open, and the state and verifier to check the result against.
    struct Attempt: Sendable {
        let url: URL
        let state: String
        let verifier: String
    }

    static func begin(randomBytes: (Int) -> Data) -> Attempt {
        let verifier = PKCE.makeVerifier(randomBytes: randomBytes)
        let state = randomBytes(16).base64URLEncodedString()
        let challenge = PKCE.challenge(for: verifier, method: .s256)
        return Attempt(url: authorizeURL(challenge: challenge, state: state), state: state, verifier: verifier)
    }

    static func authorizeURL(challenge: String, state: String) -> URL {
        var components = URLComponents(url: authorizeEndpoint, resolvingAgainstBaseURL: false)!
        components.percentEncodedQueryItems = [
            ("callback_url", callbackURL),
            ("code_challenge", challenge),
            ("code_challenge_method", "S256"),
            ("state", state),
            ("key_label", "Relay"),
        ].map { URLQueryItem(name: $0.0, value: RFC3986.encode($0.1)) }
        return components.url!
    }

    /// The authorization code in the redirect back to `callbackURL`. A redirect from an earlier
    /// attempt (another state) is refused.
    static func code(from callback: URL, expectedState: String) throws -> String {
        let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }

        if let error = value("error") {
            throw IntelligenceError.signInFailed(value("error_description") ?? error)
        }
        // OpenRouter returns `state` when it was sent; a reply without it can't be checked.
        guard value("state") == expectedState else { throw IntelligenceError.signInRejected }
        guard let code = value("code"), !code.isEmpty else { throw IntelligenceError.signInRejected }
        return code
    }

    static func keyRequest(code: String, verifier: String) throws -> URLRequest {
        var request = URLRequest(url: keyEndpoint, timeoutInterval: IntelligenceClient.timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        IntelligenceClient.addAttribution(to: &request, for: .openRouter)
        let body: JSONValue = ["code": .string(code), "code_verifier": .string(verifier), "code_challenge_method": "S256"]
        request.httpBody = try body.encodedData()
        return request
    }

    /// The key in the exchange's reply. A refused code or verifier is `signInRejected`.
    static func parseKey(_ data: Data, _ response: HTTPURLResponse) throws -> String {
        let status = response.statusCode
        if (400..<500).contains(status) { throw IntelligenceError.signInRejected }
        try IntelligenceClient.checkStatus(data, response)
        guard let key = (try? JSONValue.decode(data))?["key"]?.stringValue, !key.isEmpty else {
            throw IntelligenceError.unreadable
        }
        return key
    }

    static func exchange(code: String, verifier: String, transport: IntelligenceClient.Transport) async throws -> String {
        let (data, response) = try await transport(try keyRequest(code: code, verifier: verifier))
        return try parseKey(data, response)
    }
}
