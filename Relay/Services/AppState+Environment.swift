import Foundation

extension AppState {
    /// What `AppState` reaches outside itself for: the network, token endpoints, script engines,
    /// connection transports, clocks and randomness, Keychain, and the Settings values it would
    /// otherwise read. The app uses `.live`; tests replace what they need, at init or later
    /// through `appState.environment`.
    struct Environment {
        /// Sends a resolved request; tests answer for the network.
        var sender: RequestSender = Environment.networkSender
        /// How token requests reach the authorization server.
        var oauth2Transport: OAuth2Client.Transport = OAuth2Client.urlSessionTransport
        /// Runs pre-request and post-response scripts.
        var scriptRunner: RequestScriptRunner = .shared
        /// Makes each connection's transport.
        var connectionDriver: ConnectionDriverFactory = { _ in WebSocketDriver() }
        /// The clock and randomness auth uses.
        var authSigning: AuthSigningEnvironment = .system
        /// The clock and randomness dynamic variables (`{{$guid}}`) are generated with.
        var dynamicVariables: DynamicVariableEnvironment = .system
        /// Replaces Settings → Requests' and History's values (`AppState.preferences`).
        var preferences: Preferences?
        /// Replaces Settings → Network's defaults under request settings.
        var requestSettingsDefaults: ResolvedRequestSettings?
        /// Replaces Settings → Network's proxy.
        var proxyRoute: ((_ usesProxy: Bool) -> ProxyRoute)?
        /// Where Settings → Network's proxy password is kept.
        var proxyPasswords: ProxyPasswordStoring = KeychainProxyPasswordStore()
        /// Downloads a linked spec, conditionally when given validators; tests answer for the network.
        var specFetcher: SpecFetching = { url, etag, lastModified in
            try await ImportLoader.fetchSpec(url, etag: etag, lastModified: lastModified)
        }
        /// The clock background spec checks are spaced by.
        var now: @Sendable () -> Date = { Date() }

        static var live: Environment { Environment() }

        static let networkSender: RequestSender = { request, context in
            await NetworkService.shared.send(request, context: context)
        }
    }
}
