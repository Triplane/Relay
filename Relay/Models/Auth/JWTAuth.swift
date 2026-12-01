import Foundation

/// A JSON Web Token Relay signs for each request, sent as a bearer token or a query parameter.
nonisolated struct JWTAuth: AuthPayload {
    enum Algorithm: String, CaseIterable, Identifiable, Hashable, Sendable {
        case hs256 = "HS256", hs384 = "HS384", hs512 = "HS512"
        case rs256 = "RS256", rs384 = "RS384", rs512 = "RS512"
        case ps256 = "PS256", ps384 = "PS384", ps512 = "PS512"
        case es256 = "ES256", es384 = "ES384", es512 = "ES512"

        var id: String { rawValue }

        /// HMAC algorithms sign with a shared secret; the others with a private key.
        var usesSecret: Bool { rawValue.hasPrefix("HS") }
    }

    enum Placement: String, CaseIterable, Hashable, Sendable {
        case header
        case query
    }

    static let typeKey = "jwt"

    var config: AuthConfig { .jwt(self) }

    var algorithm: Algorithm = .hs256
    /// The HMAC secret.
    var secret = ""
    /// Whether `secret` is base64 (or base64url) for raw key bytes, rather than text.
    var secretIsBase64 = false
    /// A PEM private key (PKCS#1, SEC1 or PKCS#8) for RS, PS and ES algorithms.
    var privateKey = ""
    /// The claims, as a JSON object.
    var payload = "{}"
    /// Header fields to add, such as `kid`, as a JSON object. `alg` and `typ` are set by Relay.
    var extraHeader = "{}"
    var placement: Placement = .header
    /// What goes before the token in the `Authorization` header.
    var headerPrefix = "Bearer"
    var queryParamName = "token"
    /// Whether to set `iat` to the time of sending.
    var addsIssuedAt = false
    /// Seconds until `exp`, counted from the time of sending; empty for none.
    var expiresIn = ""

    init() {}

    func mapFields(_ transform: (AuthField, String) throws -> String) rethrows -> JWTAuth {
        var copy = self
        copy.secret = try transform(.secret("secret"), secret)
        copy.privateKey = try transform(.secret("privateKey"), privateKey)
        copy.payload = try transform(.text("payload"), payload)
        copy.extraHeader = try transform(.text("extraHeader"), extraHeader)
        copy.headerPrefix = try transform(.text("headerPrefix"), headerPrefix)
        copy.queryParamName = try transform(.text("queryParamName"), queryParamName)
        copy.expiresIn = try transform(.text("expiresIn"), expiresIn)
        return copy
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: AuthCodingKey.self)
        algorithm = try container.option("algorithm", default: .hs256)
        secret = try container.value("secret", default: "")
        secretIsBase64 = try container.value("secretIsBase64", default: false)
        privateKey = try container.value("privateKey", default: "")
        payload = try container.value("payload", default: "{}")
        extraHeader = try container.value("extraHeader", default: "{}")
        placement = try container.option("in", default: .header)
        headerPrefix = try container.value("headerPrefix", default: "Bearer")
        queryParamName = try container.value("queryParamName", default: "token")
        addsIssuedAt = try container.value("addsIssuedAt", default: false)
        expiresIn = try container.value("expiresIn", default: "")
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: AuthCodingKey.self)
        try container.encode(algorithm.rawValue, forKey: "algorithm")
        try container.encode(secret, forKey: "secret")
        try container.encode(secretIsBase64, forKey: "secretIsBase64")
        try container.encode(privateKey, forKey: "privateKey")
        try container.encode(payload, forKey: "payload")
        try container.encode(extraHeader, forKey: "extraHeader")
        try container.encode(placement.rawValue, forKey: "in")
        try container.encode(headerPrefix, forKey: "headerPrefix")
        try container.encode(queryParamName, forKey: "queryParamName")
        try container.encode(addsIssuedAt, forKey: "addsIssuedAt")
        try container.encode(expiresIn, forKey: "expiresIn")
    }
}
