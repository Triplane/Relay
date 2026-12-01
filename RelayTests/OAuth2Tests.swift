import Foundation
import Testing
@testable import Relay

/// Answers token requests from a queue and records them.
final class FakeTokenServer: @unchecked Sendable {
    private let lock = NSLock()
    private var queued: [(status: Int, body: String)]
    private(set) var requests: [URLRequest] = []
    private var options: [TransportOptions] = []
    /// Held before answering, so tests can overlap two fetches.
    var delay: Duration = .zero

    init(_ responses: [(status: Int, body: String)]) {
        queued = responses
    }

    var requestCount: Int { lock.withLock { requests.count } }

    func form(of index: Int) -> [String: String] {
        // Out of range when the request never came, so the test fails rather than the host crashing.
        let body = lock.withLock { requests.indices.contains(index) ? requests[index].httpBody : nil } ?? Data()
        return Dictionary(OAuth1Signer.formPairs(body).map { ($0.name, $0.value) }, uniquingKeysWith: { $1 })
    }

    /// How the last token request was to be sent.
    var lastOptions: TransportOptions? { lock.withLock { options.last } }

    var transport: OAuth2Client.Transport {
        { request, options in
            try await Task.sleep(for: self.delay)
            let next = self.lock.withLock { () -> (Int, String) in
                self.requests.append(request)
                self.options.append(options)
                return self.queued.isEmpty ? (500, "") : self.queued.removeFirst()
            }
            let response = HTTPURLResponse(url: request.url!, statusCode: next.0, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
            return (Data(next.1.utf8), response)
        }
    }
}

private func clientCredentials() -> OAuth2Auth {
    var auth = OAuth2Auth()
    auth.grantType = .clientCredentials
    auth.tokenURL = "https://auth.example.com/token"
    auth.clientId = "my client"
    auth.clientSecret = "s3:cr3t"
    auth.scope = "read write"
    return auth
}

struct OAuth2ClientTests {
    @Test func authorizationURLCarriesTheParametersEncoded() throws {
        var auth = OAuth2Auth()
        auth.authorizationURL = "https://auth.example.com/authorize?prompt=login"
        auth.clientId = "abc"
        auth.redirectURI = "https://localhost/callback"
        auth.scope = "openid profile"
        auth.audience = "https://api.example.com"
        auth.authorizationParams = [KeyValuePair(key: "login_hint", value: "a+b@example.com")]

        let url = try OAuth2Client.authorizationURL(for: auth, state: "xyz", codeChallenge: "CH")

        #expect(url.absoluteString == "https://auth.example.com/authorize?prompt=login&response_type=code&client_id=abc&redirect_uri=https%3A%2F%2Flocalhost%2Fcallback&scope=openid%20profile&state=xyz&code_challenge=CH&code_challenge_method=S256&audience=https%3A%2F%2Fapi.example.com&login_hint=a%2Bb%40example.com")
    }

    @Test func confidentialClientsUseABasicHeaderWithFormEncodedCredentials() throws {
        let request = try OAuth2Client.clientCredentialsRequest(for: clientCredentials())

        // RFC 6749 §2.3.1: "my client" and "s3:cr3t" are form-encoded before base64.
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Basic " + Data("my+client:s3%3Acr3t".utf8).base64EncodedString())
        #expect(request.httpMethod == "POST")
        #expect(String(decoding: request.httpBody ?? Data(), as: UTF8.self) == "grant_type=client_credentials&scope=read+write")
    }

    @Test func publicClientsAndBodyAuthenticationSendTheIdInTheBody() throws {
        var auth = clientCredentials()
        auth.clientAuthentication = .body
        var body = String(decoding: try OAuth2Client.clientCredentialsRequest(for: auth).httpBody ?? Data(), as: UTF8.self)
        #expect(body.hasSuffix("&client_id=my+client&client_secret=s3%3Acr3t"))

        auth.clientSecret = ""
        auth.clientAuthentication = .basicHeader
        let request = try OAuth2Client.clientCredentialsRequest(for: auth)
        body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
        #expect(body.hasSuffix("&client_id=my+client"))
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
    }

    @Test func codeExchangeAndRefreshRequests() throws {
        var auth = clientCredentials()
        auth.redirectURI = "https://localhost/cb"
        auth.refreshURL = "https://auth.example.com/refresh"
        auth.tokenParams = [KeyValuePair(key: "tenant", value: "t1")]

        let exchange = String(decoding: try OAuth2Client.authorizationCodeRequest(for: auth, code: "c0de", codeVerifier: "v").httpBody ?? Data(), as: UTF8.self)
        #expect(exchange == "grant_type=authorization_code&code=c0de&redirect_uri=https%3A%2F%2Flocalhost%2Fcb&code_verifier=v&tenant=t1")

        let refresh = try OAuth2Client.refreshRequest(for: auth, refreshToken: "r1")
        #expect(refresh.url?.absoluteString == "https://auth.example.com/refresh")
        #expect(String(decoding: refresh.httpBody ?? Data(), as: UTF8.self).hasPrefix("grant_type=refresh_token&refresh_token=r1&"))
    }

    @Test func parsesTokenResponses() throws {
        let now = Date(timeIntervalSince1970: 1_000)
        let json = try OAuth2Client.parseTokenResponse(
            Data(#"{"access_token":"a","token_type":"Bearer","expires_in":"3600","refresh_token":"r","scope":"read"}"#.utf8),
            statusCode: 200, contentType: "application/json", now: now
        )
        #expect(json == OAuth2Token(accessToken: "a", tokenType: "Bearer", refreshToken: "r", idToken: nil, expiresAt: Date(timeIntervalSince1970: 4_600), scope: "read", obtainedAt: now))

        let form = try OAuth2Client.parseTokenResponse(Data("access_token=b&token_type=bearer&expires_in=60".utf8), statusCode: 200, contentType: "application/x-www-form-urlencoded", now: now)
        #expect(form.accessToken == "b")
        #expect(form.expiresAt == Date(timeIntervalSince1970: 1_060))
    }

    @Test func reportsErrors() {
        #expect(throws: AuthError("The token endpoint returned invalid_client: Client authentication failed")) {
            try OAuth2Client.parseTokenResponse(Data(#"{"error":"invalid_client","error_description":"Client authentication failed"}"#.utf8), statusCode: 401, contentType: nil, now: Date())
        }
        #expect(throws: AuthError("The token endpoint returned HTTP 502.")) {
            try OAuth2Client.parseTokenResponse(Data("Bad Gateway".utf8), statusCode: 502, contentType: nil, now: Date())
        }
        #expect(throws: AuthError("The token endpoint's response has no access_token.")) {
            try OAuth2Client.parseTokenResponse(Data("{}".utf8), statusCode: 200, contentType: nil, now: Date())
        }
    }

    @Test func aRefreshWithoutANewRefreshTokenKeepsTheOldOne() async throws {
        let server = FakeTokenServer([(200, #"{"access_token":"new"}"#)])
        let request = try OAuth2Client.refreshRequest(for: clientCredentials(), refreshToken: "old-refresh")

        let token = try await OAuth2Client.fetchToken(request, transport: server.transport, now: Date(), previousRefreshToken: "old-refresh")

        #expect(token.accessToken == "new")
        #expect(token.refreshToken == "old-refresh")
    }

    @Test func fingerprintFollowsIdentityNotSecrets() {
        let base = clientCredentials()
        var otherSecret = base
        otherSecret.clientSecret = "different"
        otherSecret.placement = .query
        var reorderedScopes = base
        reorderedScopes.scope = "write  read"
        var otherClient = base
        otherClient.clientId = "someone else"

        #expect(OAuth2Client.fingerprint(of: base) == OAuth2Client.fingerprint(of: otherSecret))
        #expect(OAuth2Client.fingerprint(of: base) == OAuth2Client.fingerprint(of: reorderedScopes))
        #expect(OAuth2Client.fingerprint(of: base) != OAuth2Client.fingerprint(of: otherClient))
    }

    @Test func pkceMatchesRFC7636AppendixB() {
        #expect(PKCE.challenge(for: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk", method: .s256) == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
        #expect(PKCE.challenge(for: "abc", method: .plain) == "abc")
        #expect(PKCE.makeVerifier { Data(repeating: 1, count: $0) }.count == 43)
    }
}

@MainActor
struct OAuth2RedirectTests {
    @Test func matchesOnlyTheRedirectURIItself() {
        let redirect = "https://cb.example.com/callback"
        #expect(OAuth2Redirect.matches(URL(string: "https://cb.example.com/callback?code=1&state=s")!, redirectURI: redirect))
        #expect(OAuth2Redirect.matches(URL(string: "HTTPS://CB.example.com:443/callback")!, redirectURI: redirect))
        #expect(!OAuth2Redirect.matches(URL(string: "https://cb.example.com.evil.com/callback")!, redirectURI: redirect))
        #expect(!OAuth2Redirect.matches(URL(string: "https://cb.example.com/callback-other")!, redirectURI: redirect))
        #expect(!OAuth2Redirect.matches(URL(string: "https://cb.example.com:8443/callback")!, redirectURI: redirect))
        #expect(!OAuth2Redirect.matches(URL(string: "http://cb.example.com/callback")!, redirectURI: redirect))
        #expect(OAuth2Redirect.matches(URL(string: "relay-test://oauth?code=1")!, redirectURI: "relay-test://oauth"))
    }

    @Test func readsTheCodeOnlyWhenTheStateMatches() {
        #expect(OAuth2Redirect.outcome(of: URL(string: "https://cb/x?code=abc&state=s1")!, expectedState: "s1") == .code("abc"))
        #expect(OAuth2Redirect.outcome(of: URL(string: "https://cb/x?code=abc&state=forged")!, expectedState: "s1")
            == .failure("The authorization response's state doesn't match the request, so it was rejected."))
        #expect(OAuth2Redirect.outcome(of: URL(string: "https://cb/x?error=access_denied&error_description=No%20thanks&state=s1")!, expectedState: "s1")
            == .failure("The authorization server returned access_denied: No thanks"))
        #expect(OAuth2Redirect.outcome(of: URL(string: "https://cb/x#code=frag&state=s1")!, expectedState: "s1") == .code("frag"))
    }

    @Test func authorizationNeedsARedirectURIAndUsesPKCE() throws {
        var auth = OAuth2Auth()
        auth.authorizationURL = "https://auth.example.com/authorize"
        #expect(throws: AuthError("Set the redirect URI registered with the provider before signing in.")) {
            try OAuth2Authorization(auth: auth, randomBytes: { Data(repeating: 7, count: $0) })
        }

        auth.redirectURI = "https://localhost/cb"
        let authorization = try OAuth2Authorization(auth: auth, randomBytes: { Data(repeating: 7, count: $0) })
        let verifier = try #require(authorization.codeVerifier)
        #expect(authorization.url.query?.contains("code_challenge=\(PKCE.challenge(for: verifier, method: .s256))") == true)
        #expect(authorization.url.query?.contains("state=\(authorization.state)") == true)
    }
}

// MARK: - Tokens in AppState

@MainActor
struct OAuth2BrokerTests {
    private let now = Date(timeIntervalSince1970: 1_700_000_000)

    private func appState(_ server: FakeTokenServer, sender: AppState.RequestSender? = nil) -> AppState {
        let appState = AppState(persistsChanges: false, environment: .test(sender: sender, oauth2Transport: server.transport))
        appState.environment.authSigning = .fixed(now)
        return appState
    }

    @Test func clientCredentialsAreFetchedOnceAndReused() async throws {
        let server = FakeTokenServer([(200, #"{"access_token":"t1","expires_in":3600}"#)])
        let appState = appState(server)

        let first = try await appState.oauth2TokenForSending(clientCredentials(), owner: .globals)
        let second = try await appState.oauth2TokenForSending(clientCredentials(), owner: .globals)

        #expect(first.accessToken == "t1")
        #expect(second == first)
        #expect(server.requestCount == 1)
        #expect(server.form(of: 0)["grant_type"] == "client_credentials")
    }

    @Test func concurrentSendsShareOneFetch() async throws {
        let server = FakeTokenServer([(200, #"{"access_token":"t1"}"#), (200, #"{"access_token":"t2"}"#)])
        server.delay = .milliseconds(50)
        let appState = appState(server)

        async let first = appState.oauth2TokenForSending(clientCredentials(), owner: .globals)
        async let second = appState.oauth2TokenForSending(clientCredentials(), owner: .globals)
        let tokens = try await [first, second]

        #expect(tokens.map(\.accessToken) == ["t1", "t1"])
        #expect(server.requestCount == 1)
    }

    @Test func anExpiringTokenIsRefreshed() async throws {
        let server = FakeTokenServer([(200, #"{"access_token":"fresh","expires_in":3600}"#)])
        let appState = appState(server)
        var auth = clientCredentials()
        auth.grantType = .authorizationCode
        let key = appState.oauth2TokenKey(for: auth, owner: .globals)
        appState.oauth2Tokens.set(OAuth2Token(accessToken: "stale", refreshToken: "r1", expiresAt: now.addingTimeInterval(30), obtainedAt: now), for: key)

        let token = try await appState.oauth2TokenForSending(auth, owner: .globals)

        #expect(token.accessToken == "fresh")
        #expect(token.refreshToken == "r1")
        #expect(server.form(of: 0)["grant_type"] == "refresh_token")
        #expect(appState.oauth2Tokens[key]?.accessToken == "fresh")
    }

    @Test func authorizationCodeWithoutATokenSaysWhatToDo() async {
        let appState = appState(FakeTokenServer([]))
        var auth = clientCredentials()
        auth.grantType = .authorizationCode

        await #expect(throws: AuthError("There's no OAuth 2.0 access token. Get one in the Auth tab.")) {
            try await appState.oauth2TokenForSending(auth, owner: .globals)
        }
    }

    @Test func tokensBelongToTheirOwnerAndResolvedConfig() async throws {
        let server = FakeTokenServer([(200, #"{"access_token":"a"}"#), (200, #"{"access_token":"b"}"#)])
        let appState = appState(server)
        var staging = clientCredentials()
        staging.tokenURL = "https://staging.example.com/token"

        _ = try await appState.oauth2TokenForSending(clientCredentials(), owner: .globals)
        _ = try await appState.oauth2TokenForSending(staging, owner: .globals)

        #expect(appState.storedOAuth2Token(for: clientCredentials(), owner: .globals)?.accessToken == "a")
        #expect(appState.storedOAuth2Token(for: staging, owner: .globals)?.accessToken == "b")
        #expect(appState.storedOAuth2Token(for: clientCredentials(), owner: .workspace(UUID())) == nil)
    }

    @Test func sendingInheritedOAuth2PutsTheTokenOnTheWire() async throws {
        let server = FakeTokenServer([(200, #"{"access_token":"wire-token"}"#)])
        let captured = CapturedSends()
        let appState = appState(server) { request, context in
            captured.record(context.credentials.oauth2Token)
            let built = try? NetworkService.shared.buildRequest(from: request, defaults: .standard, fileBodies: .placeholder, credentials: context.credentials).urlRequest
            captured.recordHeader(built?.value(forHTTPHeaderField: "Authorization"))
            return NetworkService.SendOutcome.received(NetworkService.SendResult(response: HTTPResponseModel(statusCode: 200, requestId: request.id), setCookies: []))
        }
        var auth = clientCredentials()
        auth.tokenURL = "{{tokenUrl}}"
        let workspace = Workspace(
            name: "W",
            variables: [KeyValuePair(key: "tokenUrl", value: "https://auth.example.com/token")],
            auth: .custom(.oauth2(auth))
        )
        appState.workspaces = [workspace]
        let draftId = appState.createDraft(in: workspace.id)
        appState.requests[draftId]?.url = "https://api.example.com/items"

        appState.sendRequest(draftId)
        for _ in 0..<100 where appState.responses[draftId] == nil {
            try await Task.sleep(for: .milliseconds(10))
        }

        #expect(appState.responses[draftId]?.statusCode == 200)
        #expect(captured.header == "Bearer wire-token")
        #expect(server.requests.first?.url?.absoluteString == "https://auth.example.com/token")
        // Stored under the workspace, the level whose auth it is.
        var resolved = clientCredentials()
        resolved.tokenURL = "https://auth.example.com/token"
        #expect(appState.storedOAuth2Token(for: resolved, owner: .workspace(workspace.id))?.accessToken == "wire-token")
    }

    @Test func aFailedFetchBecomesTheResponse() async throws {
        let server = FakeTokenServer([(401, #"{"error":"invalid_client"}"#)])
        let appState = appState(server) { request, _ in
            NetworkService.SendOutcome.received(NetworkService.SendResult(response: HTTPResponseModel(statusCode: 200, requestId: request.id), setCookies: []))
        }
        let workspace = Workspace(name: "W", auth: .custom(.oauth2(clientCredentials())))
        appState.workspaces = [workspace]
        let draftId = appState.createDraft(in: workspace.id)
        appState.requests[draftId]?.url = "https://api.example.com/items"

        appState.sendRequest(draftId)
        for _ in 0..<100 where appState.responses[draftId] == nil {
            try await Task.sleep(for: .milliseconds(10))
        }

        #expect(appState.responses[draftId]?.statusCode == 0)
        #expect(appState.responses[draftId]?.statusText == "The token endpoint returned invalid_client")
    }

    @Test func exportsCarryTheStoredToken() throws {
        let appState = appState(FakeTokenServer([]))
        let workspace = Workspace(name: "W", auth: .custom(.oauth2(clientCredentials())))
        appState.workspaces = [workspace]
        appState.oauth2Tokens.set(
            OAuth2Token(accessToken: "stored", obtainedAt: now),
            for: appState.oauth2TokenKey(for: clientCredentials(), owner: .workspace(workspace.id))
        )
        let request = HTTPRequestModel(url: "https://api.example.com", workspaceId: workspace.id)

        let export = try #require(appState.exportRequest(for: request))
        #expect(export.headers.contains { $0.name == "Authorization" && $0.value == "Bearer stored" })

        let hidden = try #require(appState.exportRequest(for: request, revealingCredentials: false))
        #expect(hidden.headers.contains { $0.name == "Authorization" && $0.value == ExportRequest.Auth.redactedValue })
    }

    @Test func loadingDropsTokensWhoseOwnerIsGone() {
        let appState = appState(FakeTokenServer([]))
        let workspace = Workspace(name: "W")
        appState.workspaces = [workspace]
        let token = OAuth2Token(accessToken: "t", obtainedAt: now)

        appState.loadOAuth2Tokens([
            StoredOAuth2Token(key: OAuth2TokenKey(owner: .workspace(workspace.id), fingerprint: "f"), token: token),
            StoredOAuth2Token(key: OAuth2TokenKey(owner: .workspace(UUID()), fingerprint: "f"), token: token),
            StoredOAuth2Token(key: OAuth2TokenKey(owner: .globals, fingerprint: "g"), token: token)
        ])

        #expect(Set(appState.oauth2Tokens.tokens.keys.map(\.owner)) == [.workspace(workspace.id), .globals])
    }
}

private final class CapturedSends: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var tokens: [String?] = []
    private var storedHeader: String?

    var header: String? { lock.withLock { storedHeader } }

    func record(_ token: String?) { lock.withLock { tokens.append(token) } }
    func recordHeader(_ header: String?) { lock.withLock { storedHeader = header } }
}

struct OAuth2TokenStorageTests {
    @Test func tokensAreSealedAndReload() async throws {
        let baseURL = FileManager.default.temporaryDirectory.appendingPathComponent("RelayOAuth2Tests-\(UUID().uuidString)")
        let keys = InMemorySecretStore()
        let storage = StorageService(baseURL: baseURL, dataKeyStore: keys)
        let stored = StoredOAuth2Token(
            key: OAuth2TokenKey(owner: .collection(UUID()), fingerprint: "fp"),
            token: OAuth2Token(accessToken: "access-secret", refreshToken: "refresh-secret", obtainedAt: Date(timeIntervalSince1970: 0))
        )

        try await storage.saveOAuth2Tokens([stored])

        let text = try String(contentsOf: baseURL.appendingPathComponent("oauth-tokens.json"), encoding: .utf8)
        #expect(!text.contains("access-secret"))
        #expect(!text.contains("refresh-secret"))
        let relaunched = StorageService(baseURL: baseURL, dataKeyStore: keys)
        #expect(await relaunched.loadOAuth2Tokens() == [stored])

        let elsewhere = StorageService(baseURL: baseURL, dataKeyStore: InMemorySecretStore())
        #expect(await elsewhere.loadOAuth2Tokens().isEmpty)
    }

    @Test func ownerKeysRoundTrip() {
        for owner in [Level.request(UUID()), .folder(UUID()), .collection(UUID()), .workspace(UUID()), .globals] {
            #expect(Level(storageKey: owner.storageKey) == owner)
        }
        #expect(Level(storageKey: "team:\(UUID().uuidString)") == nil)
    }
}
