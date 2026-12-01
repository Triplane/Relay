import Foundation

/// A row of a header, query, form or variable table.
///
/// Row ids exist in memory only, for SwiftUI identity and undo: nothing persisted refers to them,
/// so they aren't encoded and each load assigns fresh ones. `enabled` is written only while off
/// and `description` only while set, so files stay small and their diffs readable.
nonisolated struct KeyValuePair: Codable, Identifiable, Hashable, Sendable {
    var id: UUID
    var key: String
    /// Setting it (as editing does) supplies the value a secret was missing.
    var value: String {
        didSet { isValueMissing = false }
    }
    var enabled: Bool
    var description: String
    /// A variable whose value stays on this Mac: a workspace folder keeps only its key, and the
    /// value lives in the local secret store (`LocalSecretStore`). Encoded only while true, and
    /// then without a value.
    var secret: Bool
    /// A secret whose value isn't stored on this Mac. Never encoded. `VariableResolver` treats it as
    /// missing, though it still shadows lower layers.
    var isValueMissing: Bool

    init(
        id: UUID = UUID(),
        key: String = "",
        value: String = "",
        enabled: Bool = true,
        description: String = "",
        secret: Bool = false,
        isValueMissing: Bool = false
    ) {
        self.id = id
        self.key = key
        self.value = value
        self.enabled = enabled
        self.description = description
        self.secret = secret
        self.isValueMissing = isValueMissing
    }

    private enum CodingKeys: String, CodingKey {
        case key, value, enabled, description, secret
    }

    /// Rows are equal when their contents are: `id` is assigned afresh on every load, so comparing
    /// it would make a workspace read again from unchanged files look changed everywhere. SwiftUI
    /// and undo match rows by `id` explicitly.
    static func == (lhs: KeyValuePair, rhs: KeyValuePair) -> Bool {
        lhs.key == rhs.key
            && lhs.value == rhs.value
            && lhs.enabled == rhs.enabled
            && lhs.description == rhs.description
            && lhs.secret == rhs.secret
            && lhs.isValueMissing == rhs.isValueMissing
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(key)
        hasher.combine(value)
        hasher.combine(enabled)
        hasher.combine(description)
        hasher.combine(secret)
        hasher.combine(isValueMissing)
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = UUID()
        key = try container.decodeIfPresent(String.self, forKey: .key) ?? ""
        value = try container.decodeIfPresent(String.self, forKey: .value) ?? ""
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        description = try container.decodeIfPresent(String.self, forKey: .description) ?? ""
        secret = try container.decodeIfPresent(Bool.self, forKey: .secret) ?? false
        isValueMissing = false
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(key, forKey: .key)
        if secret {
            try container.encode(true, forKey: .secret)
        } else {
            try container.encode(value, forKey: .value)
        }
        if !enabled { try container.encode(false, forKey: .enabled) }
        if !description.isEmpty { try container.encode(description, forKey: .description) }
    }
}
