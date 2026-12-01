import Foundation

/// OAuth 2.0: Relay gets an access token from the authorization server and sends it. Tokens are
/// kept outside the config, in `OAuth2TokenStore`.
nonisolated struct OAuth2Auth: AuthPayload {
    enum GrantType: String, CaseIterable, Identifiable, Hashable, Sendable {
        case authorizationCode = "authorization_code"
        case clientCredentials = "client_credentials"

        var id: String { rawValue }

        var displayName: String {
            switch self {
            case .authorizationCode: "Authorization Code"
            case .clientCredentials: "Client Credentials"
            }
        }
    }

    enum PKCEMethod: String, CaseIterable, Identifiable, Hashable, Sendable {
        case s256 = "S256"
        case plain

        var id: String { rawValue }
    }

    /// How the client authenticates to the token endpoint.
    enum ClientAuthentication: String, CaseIterable, Identifiable, Hashable, Sendable {
        /// `client_secret_basic`: an `Authorization: Basic` header.
        case basicHeader = "basic"
        /// `client_secret_post`: `client_id` and `client_secret` in the body.
        case body

        var id: String { rawValue }
    }

    enum Placement: String, CaseIterable, Hashable, Sendable {
        case header
        case query
    }

    static let typeKey = "oauth2"

    var config: AuthConfig { .oauth2(self) }

    var grantType: GrantType = .authorizationCode
    var authorizationURL = ""
    var tokenURL = ""
    /// Where refresh requests go; empty for `tokenURL`.
    var refreshURL = ""
    var redirectURI = ""
    var clientId = ""
    var clientSecret = ""
    /// Space-separated scopes.
    var scope = ""
    var audience = ""
    var resource = ""
    /// A fixed `state`; empty to generate one for each authorization.
    var state = ""
    var usesPKCE = true
    var pkceMethod: PKCEMethod = .s256
    var clientAuthentication: ClientAuthentication = .basicHeader
    /// Extra parameters for the authorization URL.
    var authorizationParams: [KeyValuePair] = []
    /// Extra parameters for token requests.
    var tokenParams: [KeyValuePair] = []
    var placement: Placement = .header
    var headerPrefix = "Bearer"
    var queryParamName = "access_token"
    /// Whether to send the ID token rather than the access token.
    var sendsIDToken = false
    /// Whether to refresh an expired token before sending, when there's a refresh token.
    var refreshesAutomatically = true
    /// Whether a client credentials token is fetched before sending when there's none.
    var fetchesAutomatically = true

    init() {}

    func mapFields(_ transform: (AuthField, String) throws -> String) rethrows -> OAuth2Auth {
        var copy = self
        copy.authorizationURL = try transform(.text("authorizationURL"), authorizationURL)
        copy.tokenURL = try transform(.text("tokenURL"), tokenURL)
        copy.refreshURL = try transform(.text("refreshURL"), refreshURL)
        copy.redirectURI = try transform(.text("redirectURI"), redirectURI)
        copy.clientId = try transform(.text("clientId"), clientId)
        copy.clientSecret = try transform(.secret("clientSecret"), clientSecret)
        copy.scope = try transform(.text("scope"), scope)
        copy.audience = try transform(.text("audience"), audience)
        copy.resource = try transform(.text("resource"), resource)
        copy.state = try transform(.text("state"), state)
        copy.authorizationParams = try authorizationParams.mapAuthFields("authorizationParams", transform)
        copy.tokenParams = try tokenParams.mapAuthFields("tokenParams", transform)
        copy.headerPrefix = try transform(.text("headerPrefix"), headerPrefix)
        copy.queryParamName = try transform(.text("queryParamName"), queryParamName)
        return copy
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: AuthCodingKey.self)
        grantType = try container.option("grantType", default: .authorizationCode)
        authorizationURL = try container.value("authorizationURL", default: "")
        tokenURL = try container.value("tokenURL", default: "")
        refreshURL = try container.value("refreshURL", default: "")
        redirectURI = try container.value("redirectURI", default: "")
        clientId = try container.value("clientId", default: "")
        clientSecret = try container.value("clientSecret", default: "")
        scope = try container.value("scope", default: "")
        audience = try container.value("audience", default: "")
        resource = try container.value("resource", default: "")
        state = try container.value("state", default: "")
        usesPKCE = try container.value("usesPKCE", default: true)
        pkceMethod = try container.option("pkceMethod", default: .s256)
        clientAuthentication = try container.option("clientAuthentication", default: .basicHeader)
        authorizationParams = try container.value("authorizationParams", default: [])
        tokenParams = try container.value("tokenParams", default: [])
        placement = try container.option("in", default: .header)
        headerPrefix = try container.value("headerPrefix", default: "Bearer")
        queryParamName = try container.value("queryParamName", default: "access_token")
        sendsIDToken = try container.value("sendsIDToken", default: false)
        refreshesAutomatically = try container.value("refreshesAutomatically", default: true)
        fetchesAutomatically = try container.value("fetchesAutomatically", default: true)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: AuthCodingKey.self)
        try container.encode(grantType.rawValue, forKey: "grantType")
        try container.encode(authorizationURL, forKey: "authorizationURL")
        try container.encode(tokenURL, forKey: "tokenURL")
        try container.encode(refreshURL, forKey: "refreshURL")
        try container.encode(redirectURI, forKey: "redirectURI")
        try container.encode(clientId, forKey: "clientId")
        try container.encode(clientSecret, forKey: "clientSecret")
        try container.encode(scope, forKey: "scope")
        try container.encode(audience, forKey: "audience")
        try container.encode(resource, forKey: "resource")
        try container.encode(state, forKey: "state")
        try container.encode(usesPKCE, forKey: "usesPKCE")
        try container.encode(pkceMethod.rawValue, forKey: "pkceMethod")
        try container.encode(clientAuthentication.rawValue, forKey: "clientAuthentication")
        try container.encode(authorizationParams, forKey: "authorizationParams")
        try container.encode(tokenParams, forKey: "tokenParams")
        try container.encode(placement.rawValue, forKey: "in")
        try container.encode(headerPrefix, forKey: "headerPrefix")
        try container.encode(queryParamName, forKey: "queryParamName")
        try container.encode(sendsIDToken, forKey: "sendsIDToken")
        try container.encode(refreshesAutomatically, forKey: "refreshesAutomatically")
        try container.encode(fetchesAutomatically, forKey: "fetchesAutomatically")
    }
}

/// A token from an authorization server.
nonisolated struct OAuth2Token: Codable, Hashable, Sendable {
    var accessToken: String
    var tokenType: String?
    var refreshToken: String?
    var idToken: String?
    var expiresAt: Date?
    /// The scopes granted, when the server says.
    var scope: String?
    var obtainedAt: Date

    /// Whether it can still be sent at `now`, allowing `margin` for the request to arrive.
    func isUsable(at now: Date, margin: TimeInterval = 60) -> Bool {
        guard let expiresAt else { return true }
        return expiresAt.timeIntervalSince(now) > margin
    }

    /// The token `auth` sends: the ID token or the access token.
    func value(for auth: OAuth2Auth) -> String? {
        auth.sendsIDToken ? idToken : accessToken
    }
}

/// Tokens fetched at send time rather than typed, which the applier needs to build auth.
nonisolated struct AuthCredentials: Hashable, Sendable {
    /// The OAuth 2 token value to send.
    var oauth2Token: String?

    static let none = AuthCredentials()
}
