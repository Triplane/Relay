import Foundation

/// Hawk: each request carries a MAC of its method, URL and timestamp, keyed with a shared secret.
nonisolated struct HawkAuth: AuthPayload {
    enum Algorithm: String, CaseIterable, Identifiable, Hashable, Sendable {
        case sha256
        case sha1

        var id: String { rawValue }
    }

    static let typeKey = "hawk"

    var config: AuthConfig { .hawk(self) }

    /// The key identifier.
    var id = ""
    var key = ""
    var algorithm: Algorithm = .sha256
    /// Application data sent in `ext`.
    var ext = ""
    /// For delegated (Oz) credentials.
    var app = ""
    var dlg = ""
    /// Fixed values; empty to generate them per request.
    var timestamp = ""
    var nonce = ""
    /// Whether to send and sign a hash of the body and its content type.
    var includesPayloadHash = false

    init() {}

    func mapFields(_ transform: (AuthField, String) throws -> String) rethrows -> HawkAuth {
        var copy = self
        copy.id = try transform(.text("id"), id)
        copy.key = try transform(.secret("key"), key)
        copy.ext = try transform(.text("ext"), ext)
        copy.app = try transform(.text("app"), app)
        copy.dlg = try transform(.text("dlg"), dlg)
        copy.timestamp = try transform(.text("timestamp"), timestamp)
        copy.nonce = try transform(.text("nonce"), nonce)
        return copy
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: AuthCodingKey.self)
        id = try container.value("id", default: "")
        key = try container.value("key", default: "")
        algorithm = try container.option("algorithm", default: .sha256)
        ext = try container.value("ext", default: "")
        app = try container.value("app", default: "")
        dlg = try container.value("dlg", default: "")
        timestamp = try container.value("timestamp", default: "")
        nonce = try container.value("nonce", default: "")
        includesPayloadHash = try container.value("includesPayloadHash", default: false)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: AuthCodingKey.self)
        try container.encode(id, forKey: "id")
        try container.encode(key, forKey: "key")
        try container.encode(algorithm.rawValue, forKey: "algorithm")
        try container.encode(ext, forKey: "ext")
        try container.encode(app, forKey: "app")
        try container.encode(dlg, forKey: "dlg")
        try container.encode(timestamp, forKey: "timestamp")
        try container.encode(nonce, forKey: "nonce")
        try container.encode(includesPayloadHash, forKey: "includesPayloadHash")
    }
}
