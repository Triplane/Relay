import Foundation

// OAuth 2 tokens. A token belongs to the level whose auth fetched it (`Level`) and to the
// fingerprint of that auth once its variables are resolved, so every request inheriting one
// workspace's OAuth 2 auth shares its token, and switching environment switches token.
//
// Values are resolved with the variables of the request being sent, as all inherited auth is. The
// editors at a folder, collection or workspace resolve with that level's own variables
// (`variableLayers(forScope:)`), which give the same values unless a folder below redefines them.
extension AppState {
    /// `auth` with its `{{variables}}` resolved against `layers`.
    func resolvedOAuth2(_ auth: OAuth2Auth, layers: [VariableResolver.Layer]) -> OAuth2Auth {
        let resolver = VariableResolver(layers: layers)
        return auth.mapFields { _, value in resolver.resolve(value).output }
    }

    func oauth2TokenKey(for resolved: OAuth2Auth, owner: Level) -> OAuth2TokenKey {
        OAuth2TokenKey(owner: owner, fingerprint: OAuth2Client.fingerprint(of: resolved))
    }

    /// The stored token for a resolved config, usable or not.
    func storedOAuth2Token(for resolved: OAuth2Auth, owner: Level) -> OAuth2Token? {
        oauth2Tokens[oauth2TokenKey(for: resolved, owner: owner)]
    }

    /// A token to send for a resolved config: the stored one while it's valid, otherwise a
    /// refreshed one, or for client credentials a new one. Authorization code tokens can only be
    /// got interactively, so without one this throws a message saying how.
    ///
    /// `keyConfig` is the config the token is stored under when it differs from the one sent: a
    /// send generates dynamic variables (`{{$guid}}`) afresh, but stores and finds its token under
    /// the config with them left as written, as the Auth tab does.
    func oauth2TokenForSending(_ resolved: OAuth2Auth, owner: Level, keyedBy keyConfig: OAuth2Auth? = nil) async throws -> OAuth2Token {
        let key = oauth2TokenKey(for: keyConfig ?? resolved, owner: owner)
        let now = environment.authSigning.now()
        if let token = oauth2Tokens[key], token.isUsable(at: now) {
            return token
        }
        if let refreshToken = oauth2Tokens[key]?.refreshToken, resolved.refreshesAutomatically {
            do {
                return try await refreshOAuth2Token(resolved, owner: owner, refreshToken: refreshToken, keyedBy: keyConfig)
            } catch where resolved.grantType == .clientCredentials {
                // Fall through and fetch a new one.
            } catch {
                throw AuthError("Refreshing the OAuth 2.0 access token failed. \(error.localizedDescription) Get a new token in the Auth tab.")
            }
        }
        switch resolved.grantType {
        case .clientCredentials where resolved.fetchesAutomatically:
            return try await fetchOAuth2Token(resolved, owner: owner, keyedBy: keyConfig)
        case .clientCredentials:
            throw AuthError("There's no OAuth 2.0 access token. Get one in the Auth tab.")
        case .authorizationCode:
            throw AuthError(oauth2Tokens[key] == nil
                ? "There's no OAuth 2.0 access token. Get one in the Auth tab."
                : "The OAuth 2.0 access token has expired. Get a new one in the Auth tab.")
        }
    }

    /// Fetches a new client credentials token and stores it.
    @discardableResult
    func fetchOAuth2Token(_ resolved: OAuth2Auth, owner: Level, keyedBy keyConfig: OAuth2Auth? = nil) async throws -> OAuth2Token {
        let request = try OAuth2Client.clientCredentialsRequest(for: resolved)
        return try await runTokenRequest(request, for: keyConfig ?? resolved, owner: owner)
    }

    /// Exchanges an authorization code for a token and stores it.
    @discardableResult
    func exchangeOAuth2Code(_ code: String, codeVerifier: String?, for resolved: OAuth2Auth, owner: Level) async throws -> OAuth2Token {
        let request = try OAuth2Client.authorizationCodeRequest(for: resolved, code: code, codeVerifier: codeVerifier)
        return try await runTokenRequest(request, for: resolved, owner: owner)
    }

    /// Refreshes the stored token and stores the result.
    @discardableResult
    func refreshOAuth2Token(_ resolved: OAuth2Auth, owner: Level, refreshToken: String, keyedBy keyConfig: OAuth2Auth? = nil) async throws -> OAuth2Token {
        let request = try OAuth2Client.refreshRequest(for: resolved, refreshToken: refreshToken)
        return try await runTokenRequest(request, for: keyConfig ?? resolved, owner: owner, previousRefreshToken: refreshToken)
    }

    func clearOAuth2Token(for resolved: OAuth2Auth, owner: Level) {
        let key = oauth2TokenKey(for: resolved, owner: owner)
        guard oauth2Tokens[key] != nil else { return }
        oauth2Tokens.set(nil, for: key)
        scheduleSave()
    }

    /// Sends a token request, one per key at a time: a second caller waits for the first
    /// rather than spending another grant or refresh token.
    private func runTokenRequest(
        _ request: URLRequest,
        for resolved: OAuth2Auth,
        owner: Level,
        previousRefreshToken: String? = nil
    ) async throws -> OAuth2Token {
        let key = oauth2TokenKey(for: resolved, owner: owner)
        if let running = oauth2Fetches[key] {
            return try await running.value
        }
        let transport = environment.oauth2Transport
        let options = transportOptions(forOwner: owner)
        let now = environment.authSigning.now()
        let task = Task {
            try await OAuth2Client.fetchToken(request, transport: transport, options: options, now: now, previousRefreshToken: previousRefreshToken)
        }
        oauth2Fetches[key] = task
        defer { oauth2Fetches[key] = nil }
        let token = try await task.value
        oauth2Tokens.set(token, for: key)
        scheduleSave()
        return token
    }

    // MARK: - Persistence

    /// Loads stored tokens, dropping those whose owner no longer exists. Pruning only happens
    /// here, so a token survives an undone delete within a session.
    func loadOAuth2Tokens(_ stored: [StoredOAuth2Token]) {
        var tokens: [OAuth2TokenKey: OAuth2Token] = [:]
        for entry in stored {
            guard let key = entry.key, authOwnerExists(key.owner) else { continue }
            tokens[key] = entry.token
        }
        oauth2Tokens.replaceAll(tokens)
    }

    private func authOwnerExists(_ owner: Level) -> Bool {
        switch owner {
        case .request(let id): requests[id] != nil
        case .folder(let id): collectionItem(withId: id)?.isFolder == true
        case .collection(let id): collection(withId: id) != nil
        case .workspace(let id): workspaces.contains { $0.id == id }
        case .globals: true
        }
    }
}
