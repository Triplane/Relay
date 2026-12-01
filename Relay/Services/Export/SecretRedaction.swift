import Foundation

/// Takes secret values out of what an export writes, counting what it left out for the export's
/// warnings.
///
/// Secrets are the variables marked secret and the auth fields `AuthConfig.mapFields` marks
/// `.secret`. Unless secrets are included, each is written empty; a credential that's only
/// variable references (`{{token}}`, `{{user}}:{{pass}}`) isn't a secret itself and is kept, as a
/// workspace folder keeps it (`WorkspaceSecrets.isReference`). Whether or not secrets are included,
/// a value still sealed with another Mac's key, or a secret whose value isn't on this Mac, is
/// written empty: neither is something the user can share.
nonisolated struct SecretRedaction: Sendable {
    let includesSecrets: Bool
    /// Secret values written empty because secrets weren't included.
    private(set) var omittedCount = 0
    /// Values written empty because they're sealed or missing on this Mac.
    private(set) var unavailableCount = 0

    init(includesSecrets: Bool) {
        self.includesSecrets = includesSecrets
    }

    mutating func variables(_ rows: [KeyValuePair]) -> [KeyValuePair] {
        rows.map { row in
            guard row.secret || FieldCipher.isSealed(row.value) else { return row }
            var row = row
            if row.isValueMissing || FieldCipher.isSealed(row.value) {
                if row.isValueMissing || !row.value.isEmpty { unavailableCount += 1 }
                row.value = ""
            } else if !includesSecrets, !row.value.isEmpty {
                omittedCount += 1
                row.value = ""
            }
            row.isValueMissing = false
            return row
        }
    }

    mutating func auth(_ policy: AuthPolicy) -> AuthPolicy {
        policy.mapFields { field, value in
            if FieldCipher.isSealed(value) {
                unavailableCount += 1
                return ""
            }
            guard field.kind == .secret, !includesSecrets, !value.isEmpty, !WorkspaceSecrets.isReference(value) else { return value }
            omittedCount += 1
            return ""
        }
    }

    mutating func request(_ request: HTTPRequestModel) -> HTTPRequestModel {
        var request = request
        request.auth = auth(request.auth)
        return request
    }

    mutating func items(_ items: [CollectionItem]) -> [CollectionItem] {
        items.map { item in
            guard case .folder(var folder) = item else { return item }
            folder.variables = variables(folder.variables)
            folder.auth = auth(folder.auth)
            folder.children = self.items(folder.children)
            return .folder(folder)
        }
    }

    /// The warnings for what was left out.
    func addWarnings(to warnings: inout ConversionWarnings) {
        if omittedCount > 0 {
            warnings.warn(.emptiedSecretValues(count: omittedCount))
        }
        if unavailableCount > 0 {
            warnings.warn(.unavailableSecretValues(count: unavailableCount))
        }
    }
}
