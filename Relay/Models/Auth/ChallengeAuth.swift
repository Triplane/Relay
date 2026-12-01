import Foundation

/// HTTP Digest (RFC 7616): the first request is sent without credentials, and Relay answers the
/// server's 401 challenge.
nonisolated struct DigestAuth: AuthPayload {
    static let typeKey = "digest"

    var config: AuthConfig { .digest(self) }

    var username = ""
    var password = ""

    init(username: String = "", password: String = "") {
        self.username = username
        self.password = password
    }

    func mapFields(_ transform: (AuthField, String) throws -> String) rethrows -> DigestAuth {
        DigestAuth(username: try transform(.text("username"), username), password: try transform(.secret("password"), password))
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: AuthCodingKey.self)
        username = try container.value("username", default: "")
        password = try container.value("password", default: "")
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: AuthCodingKey.self)
        try container.encode(username, forKey: "username")
        try container.encode(password, forKey: "password")
    }
}

/// NTLM: Windows integrated auth, negotiated by the system's URL loading after the server's 401.
nonisolated struct NTLMAuth: AuthPayload {
    static let typeKey = "ntlm"

    var config: AuthConfig { .ntlm(self) }

    var username = ""
    var password = ""
    /// The Windows domain, if the account needs one.
    var domain = ""

    init(username: String = "", password: String = "", domain: String = "") {
        self.username = username
        self.password = password
        self.domain = domain
    }

    /// The user name as NTLM sends it: `DOMAIN\user`, or just the user without a domain.
    var qualifiedUsername: String {
        domain.isEmpty ? username : "\(domain)\\\(username)"
    }

    func mapFields(_ transform: (AuthField, String) throws -> String) rethrows -> NTLMAuth {
        NTLMAuth(
            username: try transform(.text("username"), username),
            password: try transform(.secret("password"), password),
            domain: try transform(.text("domain"), domain)
        )
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: AuthCodingKey.self)
        username = try container.value("username", default: "")
        password = try container.value("password", default: "")
        domain = try container.value("domain", default: "")
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: AuthCodingKey.self)
        try container.encode(username, forKey: "username")
        try container.encode(password, forKey: "password")
        try container.encode(domain, forKey: "domain")
    }
}
