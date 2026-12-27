import Foundation

nonisolated enum RequestPreferences {
    static let usesDefaultUserAgentKey = "usesDefaultUserAgent"
    static let defaultUserAgentKey = "defaultUserAgent"
    static let fallbackUserAgent = "Relay"

    static let defaultMethodKey = "defaultMethod"
    static let defaultTimeoutKey = "defaultTimeout"
    static let fallbackTimeout: TimeInterval = 30
    static let validTimeouts: ClosedRange<TimeInterval> = 1...3600

    static func configuredDefaultUserAgent(in defaults: UserDefaults = .standard) -> String? {
        let usesDefaultUserAgent = defaults.object(forKey: usesDefaultUserAgentKey) as? Bool ?? true
        guard usesDefaultUserAgent else { return nil }
        return defaults.string(forKey: defaultUserAgentKey) ?? fallbackUserAgent
    }

    /// The method new requests and drafts start with. Only the standard methods are offered.
    static func configuredDefaultMethod(in defaults: UserDefaults = .standard) -> HTTPMethod {
        defaults.string(forKey: defaultMethodKey)
            .flatMap(HTTPMethod.init(rawValue:))
            .flatMap { $0.isStandard ? $0 : nil } ?? .get
    }

    /// The request timeout in seconds, clamped to `validTimeouts`.
    static func configuredTimeout(in defaults: UserDefaults = .standard) -> TimeInterval {
        guard let value = defaults.object(forKey: defaultTimeoutKey) as? Double, value.isFinite else {
            return fallbackTimeout
        }
        return min(max(value, validTimeouts.lowerBound), validTimeouts.upperBound)
    }

    /// How long an event stream may go without receiving anything before it ends. It replaces the
    /// request timeout once a response turns out to be an event stream.
    static let streamingTimeoutKey = "streamingTimeout"
    static let fallbackStreamingTimeout: TimeInterval = 300
    static let validStreamingTimeouts: ClosedRange<TimeInterval> = 1...86_400

    /// The streaming idle timeout in seconds, clamped to `validStreamingTimeouts`.
    static func configuredStreamingTimeout(in defaults: UserDefaults = .standard) -> TimeInterval {
        guard let value = defaults.object(forKey: streamingTimeoutKey) as? Double, value.isFinite else {
            return fallbackStreamingTimeout
        }
        return min(max(value, validStreamingTimeouts.lowerBound), validStreamingTimeouts.upperBound)
    }
}

/// Settings → Network's defaults for requests that don't set their own (`RequestSettings`).
nonisolated enum NetworkPreferences {
    static let followsRedirectsKey = "followsRedirects"
    static let maximumRedirectsKey = "maximumRedirects"
    static let fallbackMaximumRedirects = 10
    static let followsOriginalMethodKey = "followsOriginalRedirectMethod"
    static let keepsAuthorizationAcrossOriginsKey = "keepsAuthorizationAcrossOrigins"
    static let verifiesCertificatesKey = "verifiesCertificates"

    static func configuredFollowsRedirects(in defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: followsRedirectsKey) as? Bool ?? true
    }

    /// The redirect limit, clamped to `RequestSettings.validMaximumRedirects`.
    static func configuredMaximumRedirects(in defaults: UserDefaults = .standard) -> Int {
        guard let value = defaults.object(forKey: maximumRedirectsKey) as? Int else { return fallbackMaximumRedirects }
        return RequestSettings.clampedMaximumRedirects(value)
    }

    static func configuredFollowsOriginalMethod(in defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: followsOriginalMethodKey) as? Bool ?? false
    }

    static func configuredKeepsAuthorizationAcrossOrigins(in defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: keepsAuthorizationAcrossOriginsKey) as? Bool ?? false
    }

    static func configuredVerifiesCertificates(in defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: verifiesCertificatesKey) as? Bool ?? true
    }
}

/// Settings → Network's proxy. The password lives in the Keychain (`ProxyPasswordStoring`).
nonisolated enum ProxyPreferences {
    enum Mode: String, CaseIterable, Identifiable {
        /// System Settings → Network's proxy, which is what URLSession uses by default.
        case system
        case none
        case custom

        var id: String { rawValue }
    }

    static let modeKey = "proxyMode"
    static let kindKey = "proxyKind"
    static let hostKey = "proxyHost"
    static let portKey = "proxyPort"
    static let fallbackPort = 8080
    static let usernameKey = "proxyUsername"
    static let bypassKey = "proxyBypass"

    static func configuredMode(in defaults: UserDefaults = .standard) -> Mode {
        defaults.string(forKey: modeKey).flatMap(Mode.init(rawValue:)) ?? .system
    }

    /// How a send reaches the network: the configured proxy, unless the request's settings
    /// connect directly. `password` is read only for a custom proxy with a username.
    static func route(
        usesProxy: Bool,
        in defaults: UserDefaults = .standard,
        password: () -> String?
    ) -> ProxyRoute {
        guard usesProxy else { return .direct }
        switch configuredMode(in: defaults) {
        case .system:
            return .system
        case .none:
            return .direct
        case .custom:
            let host = defaults.string(forKey: hostKey)?.trimmingCharacters(in: .whitespaces) ?? ""
            let port = defaults.object(forKey: portKey) as? Int ?? fallbackPort
            guard !host.isEmpty, ProxyServer.validPorts.contains(port) else {
                return .misconfigured("The proxy in Settings → Network needs a host and a port.")
            }
            let username = defaults.string(forKey: usernameKey) ?? ""
            return .custom(ProxyServer(
                kind: defaults.string(forKey: kindKey).flatMap(ProxyServer.Kind.init(rawValue:)) ?? .http,
                host: host,
                port: port,
                username: username,
                password: username.isEmpty ? "" : password() ?? "",
                bypass: ProxyServer.bypassHosts(in: defaults.string(forKey: bypassKey) ?? "")
            ))
        }
    }
}

/// How long a request script phase may run.
nonisolated enum ScriptPreferences {
    static let timeoutKey = "scriptTimeout"
    static let fallbackTimeout: TimeInterval = 30
    static let validTimeouts: ClosedRange<TimeInterval> = 1...300

    /// The per-phase script timeout in seconds, clamped to `validTimeouts`.
    static func configuredTimeout(in defaults: UserDefaults = .standard) -> TimeInterval {
        guard let value = defaults.object(forKey: timeoutKey) as? Double, value.isFinite else {
            return fallbackTimeout
        }
        return min(max(value, validTimeouts.lowerBound), validTimeouts.upperBound)
    }
}

/// The Settings → Requests values a built request carries: the default `User-Agent` and the
/// timeout. Read at the edges (`configured()`, through `AppState.preferences`) and passed to
/// `NetworkService.buildRequest`, which never reads preferences itself.
nonisolated struct RequestBuildDefaults: Sendable, Equatable {
    /// Added when the request has no `User-Agent` of its own; nil adds none.
    var userAgent: String?
    var timeout: TimeInterval

    /// Relay's own defaults, whatever Settings say: for tests and anything that mustn't depend on
    /// them.
    static let standard = RequestBuildDefaults(userAgent: RequestPreferences.fallbackUserAgent, timeout: RequestPreferences.fallbackTimeout)

    static func configured(in defaults: UserDefaults = .standard) -> RequestBuildDefaults {
        RequestBuildDefaults(
            userAgent: RequestPreferences.configuredDefaultUserAgent(in: defaults),
            timeout: RequestPreferences.configuredTimeout(in: defaults)
        )
    }
}

nonisolated enum HistoryPreferences {
    static let maxEntriesKey = "maxHistoryEntries"
    static let fallbackMaxEntries = 100
    static let validMaxEntries = 10...500

    /// How many history entries are kept, in memory and on disk, clamped to `validMaxEntries`.
    static func configuredMaxEntries(in defaults: UserDefaults = .standard) -> Int {
        guard let value = defaults.object(forKey: maxEntriesKey) as? Int else { return fallbackMaxEntries }
        return min(max(value, validMaxEntries.lowerBound), validMaxEntries.upperBound)
    }
}

/// Preferences for the request preview's code generators.
nonisolated enum CodeGeneratorPreferences {
    /// The HTTP generator last chosen in the preview panel.
    static let selectedGeneratorKey = "previewGeneratorId"
    /// The WebSocket generator last chosen there; each kind remembers its own.
    static let selectedWebSocketGeneratorKey = "previewWebSocketGeneratorId"
    /// Whether generated code carries resolved variable values or the literal `{{token}}` text.
    static let resolvesVariablesKey = "previewResolvesVariables"
    /// Whether generated code carries auth credentials or `ExportRequest.Auth.redactedValue`.
    static let revealsCredentialsKey = "previewRevealsCredentials"

    /// Reveal Variables, on until turned off.
    static func resolvesVariables(in defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: resolvesVariablesKey) as? Bool ?? true
    }

    /// Reveal Credentials, on until turned off.
    static func revealsCredentials(in defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: revealsCredentialsKey) as? Bool ?? true
    }

    static let defaultGeneratorId = "raw"
    static let defaultWebSocketGeneratorId = "ws-raw"

    static func defaultGeneratorId(for kind: CodeGenerator.Kind) -> String {
        switch kind {
        case .http: defaultGeneratorId
        case .webSocket: defaultWebSocketGeneratorId
        }
    }
}

/// Whether the onboarding sheet has been finished. Settings → General → Reset Onboarding clears it,
/// so the sheet shows again on the next launch.
nonisolated enum OnboardingPreferences {
    static let hasCompletedKey = "hasCompletedOnboarding"
}

/// Settings → General → Show Developer Menu, off by default. Also turns on recording each chat's
/// last model request for the menu's Copy Last Model Request.
nonisolated enum DeveloperPreferences {
    static let showsMenuKey = "showsDeveloperMenu"
}

/// Preferences for the local MCP server. The bearer token lives in the Keychain, not here.
nonisolated enum MCPPreferences {
    static let enabledKey = "mcpServerEnabled"
    static let portKey = "mcpServerPort"
    /// Whether `generate_code` gives external clients real credentials and resolved variables.
    /// Off by default: they get placeholders, as the sidebar Agent does.
    static let revealsCredentialsInCodeKey = "mcpRevealsCredentialsInCode"
    static let defaultPort = 47823
    static let validPorts = 1024...65535
}

/// Settings → Intelligence: the AI providers Relay can call and which one is the default. Each
/// provider's API key lives in the Keychain (service `IntelligencePreferences.keychainService`,
/// account the provider's id), never here.
nonisolated enum IntelligencePreferences {
    /// JSON array of `IntelligenceProvider`s, written by `IntelligenceProviderStorage`.
    static let providersKey = "intelligenceProviders"
    /// The default provider's id, as a UUID string.
    static let defaultProviderKey = "intelligenceDefaultProvider"
    /// The Agent's model, as a JSON `AgentModelSelection`.
    static let agentModelKey = "intelligenceAgentModel"
    /// Models recently chosen for the Agent, as a JSON array of `AgentModelSelection`s.
    static let agentRecentModelsKey = "intelligenceAgentRecentModels"
    /// Which providers the user has agreed the Agent may send data to, as a JSON array of UUIDs.
    static let agentConsentKey = "intelligenceAgentConsent"
    /// Whether the Agent has Algolia's documentation search. Off by default.
    static let agentDocSearchKey = "intelligenceAgentDocSearch"
    /// Whether the Agent uses its provider's own web search, where it has one. Off by default.
    static let agentWebSearchKey = "intelligenceAgentWebSearch"
    static let keychainService = "co.triplane.relay.intelligence"
    static let keychainLabel = "Relay AI Provider Key"
}

/// Settings that apply across all workspaces. Stored separately from any individual `Workspace`.
nonisolated struct GlobalSettings: Codable, Hashable, Sendable {
    var variables: [KeyValuePair]
    var auth: AuthPolicy
    /// Client and CA certificates for every workspace's requests, after the workspace's own.
    var certificates: CertificateSettings

    init(variables: [KeyValuePair] = [], auth: AuthPolicy = .none, certificates: CertificateSettings = CertificateSettings()) {
        self.variables = variables
        self.auth = auth
        self.certificates = certificates
    }

    private enum CodingKeys: String, CodingKey {
        case variables, auth, certificates
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.variables = try container.decodeIfPresent([KeyValuePair].self, forKey: .variables) ?? []
        self.auth = try container.decodeIfPresent(AuthPolicy.self, forKey: .auth) ?? .none
        self.certificates = try container.decodeIfPresent(CertificateSettings.self, forKey: .certificates) ?? CertificateSettings()
    }

    /// Empty certificates are left out, so the file keeps its shape until they're used.
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(variables, forKey: .variables)
        try container.encode(auth, forKey: .auth)
        if !certificates.isEmpty {
            try container.encode(certificates, forKey: .certificates)
        }
    }
}
