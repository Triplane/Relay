import Foundation

nonisolated enum AuthConfig: Hashable, Sendable {
    case none
    case bearer(token: String)
    case basic(username: String, password: String)
    case apiKey(APIKeyAuth)
    case jwt(JWTAuth)
    case awsSigV4(AWSSigV4Auth)
    case oauth1(OAuth1Auth)
    case hawk(HawkAuth)
    case digest(DigestAuth)
    case ntlm(NTLMAuth)
    case oauth2(OAuth2Auth)
    /// Auth of a type this build doesn't know, written by a newer Relay. It's kept as it was read
    /// so saving doesn't lose it, but it's never sent.
    case unsupported(UnsupportedAuth)

    var displayName: String {
        switch self {
        case .none: "No Auth"
        case .unsupported: "Unsupported Auth"
        default: kind?.displayName ?? ""
        }
    }

    var isUnsupported: Bool {
        if case .unsupported = self { return true }
        return false
    }

    /// The settings of a type stored as an `AuthPayload`; nil for none, bearer, basic and
    /// unsupported auth.
    var payload: (any AuthPayload)? {
        switch self {
        case .none, .bearer, .basic, .unsupported: nil
        case .apiKey(let auth): auth
        case .jwt(let auth): auth
        case .awsSigV4(let auth): auth
        case .oauth1(let auth): auth
        case .hawk(let auth): auth
        case .digest(let auth): auth
        case .ntlm(let auth): auth
        case .oauth2(let auth): auth
        }
    }

    /// The type, or nil for no auth and unsupported auth.
    var kind: Kind? {
        switch self {
        case .none, .unsupported: nil
        case .bearer: .bearer
        case .basic: .basic
        case .apiKey: .apiKey
        case .jwt: .jwt
        case .awsSigV4: .awsSigV4
        case .oauth1: .oauth1
        case .hawk: .hawk
        case .digest: .digest
        case .ntlm: .ntlm
        case .oauth2: .oauth2
        }
    }

    /// The auth types the editor offers.
    enum Kind: String, CaseIterable, Identifiable, Hashable, Sendable {
        case bearer
        case basic
        case apiKey
        case jwt
        case awsSigV4
        case oauth1
        case hawk
        case digest
        case ntlm
        case oauth2

        var id: String { rawValue }

        /// The groups the editor's menu shows, separated by dividers.
        static let menuGroups: [[Kind]] = [
            [.bearer, .basic, .apiKey],
            [.oauth2, .oauth1, .jwt],
            [.digest, .ntlm, .awsSigV4, .hawk]
        ]

        var displayName: String {
            switch self {
            case .bearer: "Bearer Token"
            case .basic: "Basic Auth"
            case .apiKey: "API Key"
            case .jwt: "JWT Bearer"
            case .awsSigV4: "AWS Signature"
            case .oauth1: "OAuth 1.0"
            case .hawk: "Hawk"
            case .digest: "Digest Auth"
            case .ntlm: "NTLM"
            case .oauth2: "OAuth 2.0"
            }
        }

        var systemImage: String {
            switch self {
            case .bearer: "key.fill"
            case .basic: "person.fill"
            case .apiKey: "key.horizontal.fill"
            case .jwt: "signature"
            case .awsSigV4: "cloud.fill"
            case .oauth1: "person.badge.key.fill"
            case .hawk: "checkmark.shield.fill"
            case .digest: "number.circle.fill"
            case .ntlm: "desktopcomputer"
            case .oauth2: "person.badge.shield.checkmark.fill"
            }
        }

        /// A config of this type with nothing filled in.
        var emptyConfig: AuthConfig {
            switch self {
            case .bearer: .bearer(token: "")
            case .basic: .basic(username: "", password: "")
            case .apiKey: .apiKey(APIKeyAuth())
            case .jwt: .jwt(JWTAuth())
            case .awsSigV4: .awsSigV4(AWSSigV4Auth())
            case .oauth2: .oauth2(OAuth2Auth())
            case .ntlm: .ntlm(NTLMAuth())
            case .digest: .digest(DigestAuth())
            case .hawk: .hawk(HawkAuth())
            case .oauth1: .oauth1(OAuth1Auth())
            }
        }
    }
}

/// Auth as a newer Relay wrote it: the type's key and its payload, verbatim.
nonisolated struct UnsupportedAuth: Hashable, Sendable {
    var type: String
    var payload: JSONValue
}

// MARK: - Fields

/// A string field of an auth config that the user types: what variables are resolved in, imports
/// rename and history seals. Secret fields are also sealed at rest.
nonisolated struct AuthField: Hashable, Sendable {
    enum Kind: Hashable, Sendable {
        case text
        case secret
    }

    var name: String
    var kind: Kind

    static func text(_ name: String) -> AuthField { AuthField(name: name, kind: .text) }
    static func secret(_ name: String) -> AuthField { AuthField(name: name, kind: .secret) }
}

nonisolated extension AuthConfig {
    /// The config with `transform` applied to every field. Each auth type lists its fields here,
    /// and everything that reads or rewrites auth values goes through this, so a new field only
    /// needs adding in one place.
    func mapFields(_ transform: (AuthField, String) throws -> String) rethrows -> AuthConfig {
        switch self {
        case .none, .unsupported:
            self
        case .bearer(let token):
            .bearer(token: try transform(.secret("token"), token))
        case .basic(let username, let password):
            .basic(
                username: try transform(.text("username"), username),
                password: try transform(.secret("password"), password)
            )
        case .apiKey(let auth):
            .apiKey(try auth.mapFields(transform))
        case .jwt(let auth):
            .jwt(try auth.mapFields(transform))
        case .awsSigV4(let auth):
            .awsSigV4(try auth.mapFields(transform))
        case .oauth1(let auth):
            .oauth1(try auth.mapFields(transform))
        case .hawk(let auth):
            .hawk(try auth.mapFields(transform))
        case .digest(let auth):
            .digest(try auth.mapFields(transform))
        case .ntlm(let auth):
            .ntlm(try auth.mapFields(transform))
        case .oauth2(let auth):
            .oauth2(try auth.mapFields(transform))
        }
    }

    func forEachField(_ body: (AuthField, String) throws -> Void) rethrows {
        _ = try mapFields { field, value in
            try body(field, value)
            return value
        }
    }

    /// The config with `transform` applied to its secret fields only.
    func mapSecrets(_ transform: (String) throws -> String) rethrows -> AuthConfig {
        try mapFields { field, value in field.kind == .secret ? try transform(value) : value }
    }

    /// Whether a secret is still sealed — encrypted on another Mac — so the auth can't be sent.
    var isLocked: Bool {
        var locked = false
        forEachField { field, value in
            if field.kind == .secret, FieldCipher.isSealed(value) { locked = true }
        }
        return locked
    }
}

nonisolated extension AuthPolicy {
    /// The policy with `transform` applied to every field of its custom auth.
    func mapFields(_ transform: (AuthField, String) throws -> String) rethrows -> AuthPolicy {
        guard case .custom(let config) = self else { return self }
        return .custom(try config.mapFields(transform))
    }

    func forEachField(_ body: (AuthField, String) throws -> Void) rethrows {
        if case .custom(let config) = self { try config.forEachField(body) }
    }

    func mapSecrets(_ transform: (String) throws -> String) rethrows -> AuthPolicy {
        guard case .custom(let config) = self else { return self }
        return .custom(try config.mapSecrets(transform))
    }
}

// MARK: - Policy

nonisolated enum AuthPolicy: Hashable, Sendable {
    case inherit
    case none
    case custom(AuthConfig)

    enum Mode: String, CaseIterable, Identifiable, Codable {
        case inherit = "Inherit"
        case none = "No Auth"
        case custom = "Custom"

        var id: String { rawValue }
    }

    var mode: Mode {
        switch self {
        case .inherit: .inherit
        case .none: .none
        case .custom: .custom
        }
    }

    var customAuth: AuthConfig {
        switch self {
        case .custom(let auth): auth
        case .inherit, .none: .none
        }
    }

    var displayName: String {
        switch self {
        case .inherit: "Inherit"
        case .none: "No Auth"
        case .custom(let auth): auth.displayName
        }
    }

    static func bearer(token: String) -> AuthPolicy {
        .custom(.bearer(token: token))
    }

    static func basic(username: String, password: String) -> AuthPolicy {
        .custom(.basic(username: username, password: password))
    }
}

nonisolated struct EffectiveAuth: Hashable, Sendable {
    /// The kind of level the auth comes from. The raw values appear in accessibility identifiers.
    enum Source: String, Hashable, Sendable {
        case request = "Request"
        case folder = "Folder"
        case collection = "Collection"
        case workspace = "Workspace"
        case global = "Global"
        case none = "No Auth"
    }

    var auth: AuthConfig
    var source: Source
    /// The level whose policy decided the auth, including one that turned auth off; nil when every
    /// level inherits.
    var owner: Level? = nil

    var isAuthenticated: Bool {
        auth != .none
    }
}

// MARK: - Coding

/// An auth config is an object with one key, its type: `{"none":{}}`, `{"bearer":{"token":…}}`,
/// `{"basic":{"password":…,"username":…}}` — the shape Swift synthesized when only those existed —
/// or `{"<typeKey>":{…}}` for an `AuthPayload`. An unknown type decodes as `.unsupported` and
/// encodes back unchanged.
extension AuthConfig: Codable {
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: AuthCodingKey.self)
        guard container.allKeys.count == 1, let key = container.allKeys.first else {
            throw DecodingError.dataCorrupted(DecodingError.Context(
                codingPath: decoder.codingPath,
                debugDescription: "Auth must have exactly one type, found \(container.allKeys.map(\.stringValue))."
            ))
        }
        switch key.stringValue {
        case "none":
            self = .none
        case "bearer":
            let fields = try container.nestedContainer(keyedBy: AuthCodingKey.self, forKey: key)
            self = .bearer(token: try fields.value("token", default: ""))
        case "basic":
            let fields = try container.nestedContainer(keyedBy: AuthCodingKey.self, forKey: key)
            self = .basic(username: try fields.value("username", default: ""), password: try fields.value("password", default: ""))
        case APIKeyAuth.typeKey:
            self = .apiKey(try container.decode(APIKeyAuth.self, forKey: key))
        case JWTAuth.typeKey:
            self = .jwt(try container.decode(JWTAuth.self, forKey: key))
        case AWSSigV4Auth.typeKey:
            self = .awsSigV4(try container.decode(AWSSigV4Auth.self, forKey: key))
        case OAuth1Auth.typeKey:
            self = .oauth1(try container.decode(OAuth1Auth.self, forKey: key))
        case HawkAuth.typeKey:
            self = .hawk(try container.decode(HawkAuth.self, forKey: key))
        case DigestAuth.typeKey:
            self = .digest(try container.decode(DigestAuth.self, forKey: key))
        case NTLMAuth.typeKey:
            self = .ntlm(try container.decode(NTLMAuth.self, forKey: key))
        case OAuth2Auth.typeKey:
            self = .oauth2(try container.decode(OAuth2Auth.self, forKey: key))
        default:
            self = .unsupported(UnsupportedAuth(
                type: key.stringValue,
                payload: try container.decode(JSONValue.self, forKey: key)
            ))
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: AuthCodingKey.self)
        switch self {
        case .none:
            _ = container.nestedContainer(keyedBy: AuthCodingKey.self, forKey: "none")
        case .bearer(let token):
            var fields = container.nestedContainer(keyedBy: AuthCodingKey.self, forKey: "bearer")
            try fields.encode(token, forKey: "token")
        case .basic(let username, let password):
            var fields = container.nestedContainer(keyedBy: AuthCodingKey.self, forKey: "basic")
            try fields.encode(username, forKey: "username")
            try fields.encode(password, forKey: "password")
        case .apiKey(let auth):
            try container.encode(auth, forKey: AuthCodingKey(APIKeyAuth.typeKey))
        case .jwt(let auth):
            try container.encode(auth, forKey: AuthCodingKey(JWTAuth.typeKey))
        case .awsSigV4(let auth):
            try container.encode(auth, forKey: AuthCodingKey(AWSSigV4Auth.typeKey))
        case .oauth1(let auth):
            try container.encode(auth, forKey: AuthCodingKey(OAuth1Auth.typeKey))
        case .hawk(let auth):
            try container.encode(auth, forKey: AuthCodingKey(HawkAuth.typeKey))
        case .digest(let auth):
            try container.encode(auth, forKey: AuthCodingKey(DigestAuth.typeKey))
        case .ntlm(let auth):
            try container.encode(auth, forKey: AuthCodingKey(NTLMAuth.typeKey))
        case .oauth2(let auth):
            try container.encode(auth, forKey: AuthCodingKey(OAuth2Auth.typeKey))
        case .unsupported(let auth):
            try container.encode(auth.payload, forKey: AuthCodingKey(auth.type))
        }
    }
}

/// `{"mode":"Inherit"}`, `{"mode":"No Auth"}` or `{"mode":"Custom","auth":{"<type>":{…}}}`.
extension AuthPolicy: Codable {
    private enum CodingKeys: String, CodingKey {
        case mode, auth
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        switch try container.decode(String.self, forKey: .mode) {
        case Mode.inherit.rawValue:
            self = .inherit
        case Mode.custom.rawValue:
            self = .custom(try container.decode(AuthConfig.self, forKey: .auth))
        default:
            // "No Auth", or a mode from a newer build: send nothing.
            self = .none
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .inherit:
            try container.encode(Mode.inherit, forKey: .mode)
        case .none:
            try container.encode(Mode.none, forKey: .mode)
        case .custom(let auth):
            try container.encode(Mode.custom, forKey: .mode)
            try container.encode(auth, forKey: .auth)
        }
    }
}
