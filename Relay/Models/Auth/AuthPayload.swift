import Foundation

/// The settings of an auth type beyond bearer and basic, stored under `typeKey` in an auth config
/// (`{"<typeKey>":{…}}`).
///
/// Payloads decode every field with a default, so fields can be added without breaking files
/// written before them.
nonisolated protocol AuthPayload: Codable, Hashable, Sendable {
    static var typeKey: String { get }

    /// The config holding this payload.
    var config: AuthConfig { get }

    /// The payload with `transform` applied to every string field the user types. See
    /// `AuthConfig.mapFields`.
    func mapFields(_ transform: (AuthField, String) throws -> String) rethrows -> Self
}

/// A coding key from a string, for payloads whose field names are listed inline.
nonisolated struct AuthCodingKey: CodingKey, ExpressibleByStringLiteral {
    var stringValue: String
    var intValue: Int? { nil }

    init(_ stringValue: String) { self.stringValue = stringValue }
    init(stringLiteral value: String) { self.stringValue = value }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
}

nonisolated extension KeyedDecodingContainer where Key == AuthCodingKey {
    /// The value for `key`, or `fallback` when it's missing.
    func value<T: Decodable>(_ key: AuthCodingKey, default fallback: T) throws -> T {
        try decodeIfPresent(T.self, forKey: key) ?? fallback
    }

    /// An enum stored by raw value, or `fallback` when it's missing or unknown — such as a value
    /// added by a newer Relay.
    func option<T: RawRepresentable>(_ key: AuthCodingKey, default fallback: T) throws -> T where T.RawValue == String {
        guard let raw = try decodeIfPresent(String.self, forKey: key) else { return fallback }
        return T(rawValue: raw) ?? fallback
    }
}

nonisolated extension Array where Element == KeyValuePair {
    /// The pairs with `transform` applied to each key and value, named `<name>[<index>].key` and
    /// `.value`, for payloads holding extra parameters.
    func mapAuthFields(_ name: String, kind: AuthField.Kind = .text, _ transform: (AuthField, String) throws -> String) rethrows -> [KeyValuePair] {
        try enumerated().map { index, pair in
            var pair = pair
            pair.key = try transform(AuthField(name: "\(name)[\(index)].key", kind: .text), pair.key)
            pair.value = try transform(AuthField(name: "\(name)[\(index)].value", kind: kind), pair.value)
            return pair
        }
    }
}

// MARK: - API Key

/// A key sent as a header or a query parameter.
nonisolated struct APIKeyAuth: AuthPayload {
    enum Placement: String, CaseIterable, Hashable, Sendable {
        case header
        case query
    }

    static let typeKey = "apiKey"

    var config: AuthConfig { .apiKey(self) }

    /// The header or query parameter name.
    var key: String = ""
    var value: String = ""
    var placement: Placement = .header

    init(key: String = "", value: String = "", placement: Placement = .header) {
        self.key = key
        self.value = value
        self.placement = placement
    }

    func mapFields(_ transform: (AuthField, String) throws -> String) rethrows -> APIKeyAuth {
        var copy = self
        copy.key = try transform(.text("key"), key)
        copy.value = try transform(.secret("value"), value)
        return copy
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: AuthCodingKey.self)
        key = try container.value("key", default: "")
        value = try container.value("value", default: "")
        placement = try container.option("in", default: .header)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: AuthCodingKey.self)
        try container.encode(key, forKey: "key")
        try container.encode(value, forKey: "value")
        try container.encode(placement.rawValue, forKey: "in")
    }
}
