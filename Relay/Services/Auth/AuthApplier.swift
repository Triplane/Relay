import Foundation

/// The headers and query parameters an auth config adds to a request.
nonisolated struct AuthMaterial: Equatable, Sendable {
    var headers: [KeyValuePair] = []
    var queryParams: [KeyValuePair] = []

    /// The same names with every value replaced by a placeholder, for exports with credentials
    /// hidden.
    var redacted: AuthMaterial {
        func redact(_ pairs: [KeyValuePair]) -> [KeyValuePair] {
            pairs.map { pair in
                var pair = pair
                if !pair.value.isEmpty { pair.value = ExportRequest.Auth.redactedValue }
                return pair
            }
        }
        return AuthMaterial(headers: redact(headers), queryParams: redact(queryParams))
    }
}

/// The clock and randomness auth uses for timestamps, nonces and token claims, so tests can fix
/// them.
nonisolated struct AuthSigningEnvironment: Sendable {
    var now: @Sendable () -> Date
    var randomBytes: @Sendable (Int) -> Data

    static let system = AuthSigningEnvironment(
        now: { Date() },
        randomBytes: { count in
            var bytes = [UInt8](repeating: 0, count: count)
            if SecRandomCopyBytes(kSecRandomDefault, count, &bytes) != errSecSuccess {
                for index in bytes.indices { bytes[index] = UInt8.random(in: .min ... .max) }
            }
            return Data(bytes)
        }
    )

    /// A fixed time and repeating bytes.
    static func fixed(_ date: Date, byte: UInt8 = 0xA5) -> AuthSigningEnvironment {
        AuthSigningEnvironment(now: { date }, randomBytes: { Data(repeating: byte, count: $0) })
    }
}

/// Turns a request's resolved auth into what goes on the wire.
///
/// Auth that only adds headers or query parameters is folded into the request model, ahead of the
/// user's own rows so a header or parameter the user typed wins. Every path that builds a
/// `URLRequest` goes through `NetworkService.buildURLRequest`, which does this first, so sending,
/// previews and the sent-request snapshot agree.
nonisolated enum AuthApplier {
    /// What `auth` adds, given its values are already resolved. Throws when a token can't be
    /// built, such as a JWT whose key doesn't read.
    static func material(
        for auth: AuthPolicy,
        environment: AuthSigningEnvironment = .system,
        credentials: AuthCredentials = .none
    ) throws -> AuthMaterial {
        guard case .custom(let config) = auth else { return AuthMaterial() }
        switch config {
        case .none, .unsupported, .awsSigV4, .oauth1, .hawk, .digest, .ntlm:
            return AuthMaterial()
        case .bearer(let token):
            return AuthMaterial(headers: [KeyValuePair(key: "Authorization", value: "Bearer \(token)")])
        case .basic(let username, let password):
            let credentials = Data("\(username):\(password)".utf8).base64EncodedString()
            return AuthMaterial(headers: [KeyValuePair(key: "Authorization", value: "Basic \(credentials)")])
        case .apiKey(let apiKey):
            guard !apiKey.key.isEmpty else { return AuthMaterial() }
            let pair = KeyValuePair(key: apiKey.key, value: apiKey.value)
            return switch apiKey.placement {
            case .header: AuthMaterial(headers: [pair])
            case .query: AuthMaterial(queryParams: [pair])
            }
        case .oauth2(let oauth2):
            guard let token = credentials.oauth2Token else {
                throw AuthError("There's no OAuth 2.0 access token yet. Get one in the Auth tab.")
            }
            switch oauth2.placement {
            case .header:
                let prefix = oauth2.headerPrefix.trimmingCharacters(in: .whitespaces)
                return AuthMaterial(headers: [KeyValuePair(key: "Authorization", value: prefix.isEmpty ? token : "\(prefix) \(token)")])
            case .query:
                return AuthMaterial(queryParams: [KeyValuePair(key: oauth2.queryParamName.isEmpty ? "access_token" : oauth2.queryParamName, value: token)])
            }
        case .jwt(let jwt):
            let token = try JWTSigner.token(for: jwt, now: environment.now())
            switch jwt.placement {
            case .header:
                let prefix = jwt.headerPrefix.trimmingCharacters(in: .whitespaces)
                return AuthMaterial(headers: [KeyValuePair(key: "Authorization", value: prefix.isEmpty ? token : "\(prefix) \(token)")])
            case .query:
                return AuthMaterial(queryParams: [KeyValuePair(key: jwt.queryParamName.isEmpty ? "token" : jwt.queryParamName, value: token)])
            }
        }
    }

    /// Whether `material(for:)` is all of what `config` does to a request.
    static func isMaterialOnly(_ config: AuthConfig) -> Bool {
        switch config {
        case .none, .unsupported, .bearer, .basic, .apiKey, .jwt, .oauth2: true
        // Digest and NTLM answer the server's challenge in `NetworkService.send`.
        case .awsSigV4, .oauth1, .hawk, .digest, .ntlm: false
        }
    }

    /// Signs the finished `request` for auth that covers the whole request — its URL, headers and
    /// body — so it runs once the body is built. A signature in a header is skipped when the user
    /// typed their own `Authorization` header, which would replace it.
    static func sign(_ request: inout URLRequest, auth: AuthPolicy, environment: AuthSigningEnvironment = .system) throws {
        guard case .custom(let config) = auth else { return }
        switch config {
        case .awsSigV4(let aws):
            if aws.placement == .header, request.value(forHTTPHeaderField: "Authorization") != nil { return }
            try AWSSigV4Signer.sign(&request, auth: aws, now: environment.now())
        case .oauth1(let oauth1):
            if oauth1.placement != .query, request.value(forHTTPHeaderField: "Authorization") != nil { return }
            try OAuth1Signer.sign(&request, auth: oauth1, environment: environment)
        case .hawk(let hawk):
            if request.value(forHTTPHeaderField: "Authorization") != nil { return }
            try HawkSigner.sign(&request, auth: hawk, environment: environment)
        default:
            break
        }
    }

    /// `request` with its auth's headers and query parameters folded in and, when that's all the
    /// auth does, its auth cleared. Headers go before the user's, so the user's win; a query
    /// parameter the user already sends (enabled, same name) is left alone. With `redacting`, the
    /// values folded in are placeholders.
    static func applyingMaterial(
        to request: HTTPRequestModel,
        redacting: Bool = false,
        environment: AuthSigningEnvironment = .system,
        credentials: AuthCredentials = .none
    ) throws -> HTTPRequestModel {
        guard case .custom(let config) = request.auth else { return request }
        var material = try material(for: request.auth, environment: environment, credentials: credentials)
        if redacting { material = material.redacted }
        var request = request
        request.headers = material.headers + request.headers
        let userParams = Set(request.queryParams.filter(\.enabled).map(\.key))
        request.queryParams += material.queryParams.filter { !userParams.contains($0.key) }
        if isMaterialOnly(config) {
            request.auth = .none
        }
        return request
    }
}
