import Foundation

/// Names that usually hold a secret: headers, query parameters, form fields and JSON keys such as
/// `Authorization`, `api_key` or `session`. Shared by MCP's redaction and by what a spec's URL may
/// carry before a collection links to it (`SpecURLPolicy`).
nonisolated enum SensitiveNames {
    static func contains(_ name: String) -> Bool {
        let lowered = name.lowercased()
        return FieldCipher.isSensitiveHeader(lowered)
            || fragments.contains { lowered.contains($0) }
    }

    private static let fragments = [
        "token", "secret", "api-key", "api_key", "apikey", "authorization", "x-auth", "auth-",
        "cookie", "session", "signature", "password",
    ]
}
