import Foundation

/// Splits secrets out of what's written to a workspace folder, and puts them back on load.
///
/// - A secret variable (`KeyValuePair.secret`) is written with its key and no value; the value is
///   stored on this Mac under `variable/<owner>/<key>`.
/// - Every auth credential (a `.secret` field of `AuthConfig.mapFields`) is stored under
///   `auth/<Level.storageKey>/<field>` and left empty in the file, unless the whole value is
///   variable references (`{{token}}`, `{{user}}:{{pass}}`): a reference isn't a secret, and
///   teammates need the same wiring.
/// - Client certificates are stored whole under `certificate/<id>`.
///
/// Values come back from the store on load. A secret variable without one has no value on this
/// Mac (`KeyValuePair.isValueMissing`); an empty credential stays empty, and a reference in the
/// file wins over a stored value, which the next save then drops.
nonisolated enum WorkspaceSecrets {
    /// A variable table's owner, as it appears in secret store keys.
    enum VariableOwner: Hashable, Sendable {
        case workspace
        case environment(UUID)
        case collection(UUID)
        case folder(UUID)
        case globals

        var keyPrefix: String {
            switch self {
            case .workspace: "variable/workspace"
            case .environment(let id): "variable/environment/\(id.uuidString)"
            case .collection(let id): "variable/collection/\(id.uuidString)"
            case .folder(let id): "variable/folder/\(id.uuidString)"
            case .globals: "variable/globals"
            }
        }
    }

    static func variableKey(_ owner: VariableOwner, name: String) -> String {
        "\(owner.keyPrefix)/\(name)"
    }

    static func authKey(_ owner: Level, field: String) -> String {
        "auth/\(owner.storageKey)/\(field)"
    }

    static let certificatePrefix = "certificate/"

    static func certificateKey(_ id: UUID) -> String {
        certificatePrefix + id.uuidString
    }

    // MARK: - References

    /// Whether a credential is nothing but variable references, perhaps joined by punctuation or
    /// spaces (`{{user}}:{{pass}}`), and so safe to write to the folder. Any letter or digit outside
    /// a reference (`Bearer {{x}}`) keeps the whole value local.
    static func isReference(_ value: String) -> Bool {
        let range = NSRange(value.startIndex..., in: value)
        let matches = VariableResolver.pattern.matches(in: value, range: range)
        guard !matches.isEmpty else { return false }
        let remainder = VariableResolver.pattern.stringByReplacingMatches(in: value, range: range, withTemplate: "")
        return !remainder.unicodeScalars.contains { CharacterSet.alphanumerics.contains($0) }
    }

    // MARK: - Writing

    /// `rows` as written to a file, collecting secret values into `secrets`.
    static func strippingVariables(_ rows: [KeyValuePair], owner: VariableOwner, into secrets: inout [String: String]) -> [KeyValuePair] {
        for row in rows where row.secret && !row.isValueMissing {
            let key = row.key.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty else { continue }
            secrets[variableKey(owner, name: key)] = row.value
        }
        // `KeyValuePair` leaves a secret's value out when encoded.
        return rows
    }

    /// `policy` as written to a file: each credential that isn't a reference emptied, and its value
    /// collected into `secrets`.
    static func strippingAuth(_ policy: AuthPolicy, owner: Level, into secrets: inout [String: String]) -> AuthPolicy {
        policy.mapFields { field, value in
            guard field.kind == .secret, !value.isEmpty, !isReference(value) else { return value }
            secrets[authKey(owner, field: field.name)] = value
            return ""
        }
    }

    static func storingCertificates(_ certificates: [ClientCertificate], into secrets: inout [String: String], encoder: JSONEncoder) {
        for certificate in certificates {
            guard let data = try? encoder.encode(certificate) else { continue }
            secrets[certificateKey(certificate.id)] = String(decoding: data, as: UTF8.self)
        }
    }

    // MARK: - Loading

    /// `rows` as loaded: secret rows take their stored values, or are marked missing. A value a
    /// secret row still carries in its file (written by hand) is used when nothing is stored.
    static func fillingVariables(_ rows: [KeyValuePair], owner: VariableOwner, from secrets: [String: String]) -> [KeyValuePair] {
        rows.map { row in
            guard row.secret else { return row }
            var row = row
            let key = row.key.trimmingCharacters(in: .whitespacesAndNewlines)
            if let stored = secrets[variableKey(owner, name: key)] {
                row.value = stored
            } else if row.value.isEmpty {
                row.isValueMissing = true
            }
            return row
        }
    }

    /// `policy` as loaded: empty credentials take their stored values.
    static func fillingAuth(_ policy: AuthPolicy, owner: Level, from secrets: [String: String]) -> AuthPolicy {
        policy.mapFields { field, value in
            guard field.kind == .secret, value.isEmpty else { return value }
            return secrets[authKey(owner, field: field.name)] ?? value
        }
    }

    /// The stored client certificates, by name.
    static func certificates(from secrets: [String: String], decoder: JSONDecoder) -> [ClientCertificate] {
        secrets
            .filter { $0.key.hasPrefix(certificatePrefix) }
            .compactMap { try? decoder.decode(ClientCertificate.self, from: Data($0.value.utf8)) }
            .sorted { ($0.name, $0.id.uuidString) < ($1.name, $1.id.uuidString) }
    }
}
