import Foundation
import Observation

/// Identifies a stored OAuth 2 token: the level whose auth fetched it, and the fingerprint of the
/// resolved config (`OAuth2Client.fingerprint`), so switching environment or client uses another.
nonisolated struct OAuth2TokenKey: Hashable, Sendable {
    var owner: Level
    var fingerprint: String
}

/// A token as written to `oauth-tokens.json`.
nonisolated struct StoredOAuth2Token: Codable, Equatable, Sendable {
    var owner: String
    var fingerprint: String
    var token: OAuth2Token

    init(key: OAuth2TokenKey, token: OAuth2Token) {
        self.owner = key.owner.storageKey
        self.fingerprint = key.fingerprint
        self.token = token
    }

    var key: OAuth2TokenKey? {
        Level(storageKey: owner).map { OAuth2TokenKey(owner: $0, fingerprint: fingerprint) }
    }
}

/// The OAuth 2 tokens Relay holds. Tokens are runtime state rather than settings: they aren't
/// part of any request or workspace file, and changing them isn't undoable.
@MainActor
@Observable
final class OAuth2TokenStore {
    private(set) var tokens: [OAuth2TokenKey: OAuth2Token] = [:]

    subscript(key: OAuth2TokenKey) -> OAuth2Token? {
        tokens[key]
    }

    func set(_ token: OAuth2Token?, for key: OAuth2TokenKey) {
        tokens[key] = token
    }

    func replaceAll(_ tokens: [OAuth2TokenKey: OAuth2Token]) {
        self.tokens = tokens
    }

    var stored: [StoredOAuth2Token] {
        tokens.map { StoredOAuth2Token(key: $0.key, token: $0.value) }
            .sorted { ($0.owner, $0.fingerprint) < ($1.owner, $1.fingerprint) }
    }
}
