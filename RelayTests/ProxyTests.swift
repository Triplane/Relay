import Foundation
import Network
import Testing
@testable import Relay

struct ProxyRouteTests {
    private func defaults(_ values: [String: Any]) throws -> UserDefaults {
        let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
        for (key, value) in values { defaults.set(value, forKey: key) }
        return defaults
    }

    @Test func theSystemProxyIsTheDefaultAndARequestCanConnectDirectly() throws {
        let fresh = try defaults([:])
        #expect(ProxyPreferences.route(usesProxy: true, in: fresh, password: { nil }) == .system)
        #expect(ProxyPreferences.route(usesProxy: false, in: fresh, password: { nil }) == .direct)

        let none = try defaults([ProxyPreferences.modeKey: "none"])
        #expect(ProxyPreferences.route(usesProxy: true, in: none, password: { nil }) == .direct)
    }

    @Test func aCustomProxyCarriesItsCredentialsAndBypassList() throws {
        let custom = try defaults([
            ProxyPreferences.modeKey: "custom",
            ProxyPreferences.kindKey: "socks5",
            ProxyPreferences.hostKey: " proxy.test ",
            ProxyPreferences.portKey: 1080,
            ProxyPreferences.usernameKey: "me",
            ProxyPreferences.bypassKey: "localhost, *.internal.test\nexample.com",
        ])
        let route = ProxyPreferences.route(usesProxy: true, in: custom, password: { "pw" })

        #expect(route == .custom(ProxyServer(
            kind: .socks5,
            host: "proxy.test",
            port: 1080,
            username: "me",
            password: "pw",
            bypass: ["localhost", "*.internal.test", "example.com"]
        )))
        #expect(route.displayName == "SOCKS5 proxy proxy.test:1080")
        // Still direct for a request that asks.
        #expect(ProxyPreferences.route(usesProxy: false, in: custom, password: { "pw" }) == .direct)
    }

    @Test func thePasswordIsOnlyReadForAProxyWithAUsername() throws {
        let custom = try defaults([ProxyPreferences.modeKey: "custom", ProxyPreferences.hostKey: "proxy.test"])
        var reads = 0
        let route = ProxyPreferences.route(usesProxy: true, in: custom, password: { reads += 1; return "pw" })

        #expect(reads == 0)
        guard case .custom(let server) = route else {
            Issue.record("expected a custom proxy")
            return
        }
        #expect(server.port == ProxyPreferences.fallbackPort)
        #expect(server.kind == .http)
        #expect(server.password.isEmpty)
    }

    @Test func aCustomProxyWithoutAHostFailsTheSend() async throws {
        let custom = try defaults([ProxyPreferences.modeKey: "custom", ProxyPreferences.hostKey: "  "])
        let route = ProxyPreferences.route(usesProxy: true, in: custom, password: { nil })
        guard case .misconfigured = route else {
            Issue.record("expected a misconfigured proxy, got \(route)")
            return
        }

        let response = await NetworkService().send(
            HTTPRequestModel(url: "https://example.com", workspaceId: UUID()),
            context: NetworkService.SendContext(
                transport: TransportOptions(proxy: route)
            )
        ).response
        #expect(response.statusCode == 0)
        #expect(response.statusText.contains("Settings → Network"))
    }

    @Test func routesConfigureTheSession() {
        let system = TransportOptions().sessionConfiguration()
        #expect(system.connectionProxyDictionary == nil)
        #expect(system.proxyConfigurations.isEmpty)

        let direct = TransportOptions(proxy: .direct).sessionConfiguration()
        #expect(direct.connectionProxyDictionary?[kCFNetworkProxiesHTTPEnable as String] as? Int == 0)
        #expect(direct.connectionProxyDictionary?[kCFNetworkProxiesProxyAutoConfigEnable as String] as? Int == 0)

        let server = ProxyServer(kind: .http, host: "proxy.test", port: 8080, bypass: ["example.com"])
        let custom = TransportOptions(proxy: .custom(server)).sessionConfiguration()
        // `ProxyConfiguration.excludedDomains` doesn't read back what was set, though sessions
        // apply it, so the bypass list can't be checked here.
        #expect(custom.proxyConfigurations.count == 1)
    }

    @Test func bypassListsSplitOnCommasAndWhitespace() {
        #expect(ProxyServer.bypassHosts(in: " a.test,b.test ;c.test\n\n d.test ") == ["a.test", "b.test", "c.test", "d.test"])
        #expect(ProxyServer.bypassHosts(in: "").isEmpty)
    }

    @Test func thePasswordStoreForgetsAnEmptyPassword() throws {
        let store = InMemoryProxyPasswordStore("old")
        try store.save("")
        #expect(store.load() == nil)
        try store.save("new")
        #expect(store.load() == "new")
    }
}

/// The proxy and request settings reach sends and token requests.
@MainActor
struct TransportOptionsAppStateTests {
    @Test func aRequestThatConnectsDirectlyGetsTheDirectRoute() {
        let appState = AppState(persistsChanges: false)
        let server = ProxyServer(kind: .http, host: "proxy.test", port: 8080)
        appState.environment.proxyRoute = { $0 ? .custom(server) : .direct }
        let workspace = Workspace(name: "W")
        appState.workspaces = [workspace]

        let proxied = HTTPRequestModel(url: "https://example.com", workspaceId: workspace.id)
        #expect(appState.transportOptions(for: proxied).proxy == .custom(server))

        let direct = HTTPRequestModel(url: "https://example.com", settings: RequestSettings(usesProxy: false), workspaceId: workspace.id)
        #expect(appState.transportOptions(for: direct).proxy == .direct)
    }

    @Test func tokenRequestsAreSentWithTheirOwnersSettings() async throws {
        let server = FakeTokenServer([(200, #"{"access_token":"a","token_type":"Bearer"}"#)])
        let appState = AppState(persistsChanges: false, environment: .test(oauth2Transport: server.transport))
        appState.environment.proxyRoute = { _ in .direct }
        let workspace = Workspace(name: "W", settings: RequestSettings(verifiesCertificates: false))
        appState.workspaces = [workspace]

        var auth = OAuth2Auth()
        auth.grantType = .clientCredentials
        auth.tokenURL = "https://auth.example.com/token"
        auth.clientId = "id"
        _ = try await appState.oauth2TokenForSending(auth, owner: .workspace(workspace.id), keyedBy: nil)

        #expect(server.lastOptions?.verifiesCertificates == false)
        #expect(server.lastOptions?.proxy == .direct)
    }
}
