import Foundation

/// OAuth 1.0a (RFC 5849): each request is signed with consumer and token credentials.
nonisolated struct OAuth1Auth: AuthPayload {
    enum SignatureMethod: String, CaseIterable, Identifiable, Hashable, Sendable {
        case hmacSHA1 = "HMAC-SHA1"
        case hmacSHA256 = "HMAC-SHA256"
        case hmacSHA512 = "HMAC-SHA512"
        case rsaSHA1 = "RSA-SHA1"
        case rsaSHA256 = "RSA-SHA256"
        case rsaSHA512 = "RSA-SHA512"
        case plaintext = "PLAINTEXT"

        var id: String { rawValue }

        var usesPrivateKey: Bool { rawValue.hasPrefix("RSA") }
    }

    enum Placement: String, CaseIterable, Hashable, Sendable {
        case header
        case query
        /// Form-encoded body parameters; requests with another body use the header instead.
        case body
    }

    static let typeKey = "oauth1"

    var config: AuthConfig { .oauth1(self) }

    var consumerKey = ""
    var consumerSecret = ""
    /// The access token (`oauth_token`).
    var token = ""
    var tokenSecret = ""
    var signatureMethod: SignatureMethod = .hmacSHA1
    /// A PEM RSA private key for the RSA methods.
    var privateKey = ""
    var callback = ""
    var verifier = ""
    /// Sent in the `Authorization` header only; not signed.
    var realm = ""
    var includesVersion = true
    /// Fixed values for the timestamp and nonce; empty to generate them per request.
    var timestamp = ""
    var nonce = ""
    var placement: Placement = .header
    /// Whether to add `oauth_body_hash` for requests whose body isn't form-encoded.
    var includesBodyHash = false
    /// Whether empty optional parameters (`oauth_token`, `oauth_callback`, `oauth_verifier`) are
    /// still sent and signed.
    var includesEmptyParameters = false

    init() {}

    func mapFields(_ transform: (AuthField, String) throws -> String) rethrows -> OAuth1Auth {
        var copy = self
        copy.consumerKey = try transform(.text("consumerKey"), consumerKey)
        copy.consumerSecret = try transform(.secret("consumerSecret"), consumerSecret)
        copy.token = try transform(.text("token"), token)
        copy.tokenSecret = try transform(.secret("tokenSecret"), tokenSecret)
        copy.privateKey = try transform(.secret("privateKey"), privateKey)
        copy.callback = try transform(.text("callback"), callback)
        copy.verifier = try transform(.text("verifier"), verifier)
        copy.realm = try transform(.text("realm"), realm)
        copy.timestamp = try transform(.text("timestamp"), timestamp)
        copy.nonce = try transform(.text("nonce"), nonce)
        return copy
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: AuthCodingKey.self)
        consumerKey = try container.value("consumerKey", default: "")
        consumerSecret = try container.value("consumerSecret", default: "")
        token = try container.value("token", default: "")
        tokenSecret = try container.value("tokenSecret", default: "")
        signatureMethod = try container.option("signatureMethod", default: .hmacSHA1)
        privateKey = try container.value("privateKey", default: "")
        callback = try container.value("callback", default: "")
        verifier = try container.value("verifier", default: "")
        realm = try container.value("realm", default: "")
        includesVersion = try container.value("includesVersion", default: true)
        timestamp = try container.value("timestamp", default: "")
        nonce = try container.value("nonce", default: "")
        placement = try container.option("in", default: .header)
        includesBodyHash = try container.value("includesBodyHash", default: false)
        includesEmptyParameters = try container.value("includesEmptyParameters", default: false)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: AuthCodingKey.self)
        try container.encode(consumerKey, forKey: "consumerKey")
        try container.encode(consumerSecret, forKey: "consumerSecret")
        try container.encode(token, forKey: "token")
        try container.encode(tokenSecret, forKey: "tokenSecret")
        try container.encode(signatureMethod.rawValue, forKey: "signatureMethod")
        try container.encode(privateKey, forKey: "privateKey")
        try container.encode(callback, forKey: "callback")
        try container.encode(verifier, forKey: "verifier")
        try container.encode(realm, forKey: "realm")
        try container.encode(includesVersion, forKey: "includesVersion")
        try container.encode(timestamp, forKey: "timestamp")
        try container.encode(nonce, forKey: "nonce")
        try container.encode(placement.rawValue, forKey: "in")
        try container.encode(includesBodyHash, forKey: "includesBodyHash")
        try container.encode(includesEmptyParameters, forKey: "includesEmptyParameters")
    }
}
