import Foundation
import Network
import Observation

/// Owns the MCP server's lifecycle and settings for the Settings pane: whether it's enabled, its
/// port, its bearer token and its current status.
@Observable
final class MCPServerController {
    enum Status: Equatable {
        case stopped
        case starting
        case running(port: UInt16)
        case failed(String)
    }

    private(set) var status: Status = .stopped
    private(set) var isEnabled: Bool
    private(set) var port: Int
    /// Whether external clients' `generate_code` holds real credentials (Settings → MCP's Reveal
    /// Credentials in Generated Code). Off by default.
    private(set) var revealsCredentialsInCode: Bool
    /// Loaded lazily so people who never use the server never touch the Keychain.
    private(set) var token: String?
    /// Set when the Keychain couldn't be used and the token only lasts until Relay quits.
    private(set) var tokenStorageWarning: String?

    @ObservationIgnored private let toolHost: MCPToolHost
    @ObservationIgnored private let tokenStore: MCPTokenStoring
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var server: MCPHTTPServer?
    /// Bumped per server so late events from a stopped server are ignored.
    @ObservationIgnored private var generation = 0

    init(
        toolHost: MCPToolHost,
        tokenStore: MCPTokenStoring = KeychainTokenStore(),
        defaults: UserDefaults = .standard
    ) {
        self.toolHost = toolHost
        self.tokenStore = tokenStore
        self.defaults = defaults
        self.isEnabled = defaults.bool(forKey: MCPPreferences.enabledKey)
        let storedPort = defaults.integer(forKey: MCPPreferences.portKey)
        self.port = MCPPreferences.validPorts.contains(storedPort) ? storedPort : MCPPreferences.defaultPort
        self.revealsCredentialsInCode = defaults.bool(forKey: MCPPreferences.revealsCredentialsInCodeKey)
        toolHost.context.revealsCredentialsInCode = revealsCredentialsInCode
    }

    var isRunning: Bool {
        if case .running = status { return true }
        return false
    }

    // MARK: - Lifecycle

    /// Starts the server at launch when the user left it enabled. Safe to call repeatedly.
    func startIfEnabled() {
        guard isEnabled, server == nil, !RunEnvironment.isolatesUserData else { return }
        start()
    }

    func setEnabled(_ enabled: Bool) {
        guard enabled != isEnabled else { return }
        isEnabled = enabled
        defaults.set(enabled, forKey: MCPPreferences.enabledKey)
        if enabled {
            start()
        } else {
            stop()
        }
    }

    func start() {
        stopServer()
        generation += 1
        let generation = generation
        status = .starting

        let server = MCPHTTPServer(
            port: UInt16(port),
            router: makeRouter(port: UInt16(port)),
            onEvent: { [weak self] event in
                Task { @MainActor in
                    self?.handle(event, generation: generation)
                }
            }
        )
        do {
            try server.start()
            self.server = server
        } catch {
            status = .failed(Self.message(for: error, port: port))
        }
    }

    func stop() {
        stopServer()
        generation += 1
        status = .stopped
    }

    func restart() {
        start()
    }

    private func stopServer() {
        server?.stop()
        server = nil
    }

    private func handle(_ event: MCPHTTPServer.Event, generation: Int) {
        guard generation == self.generation else { return }
        switch event {
        case .ready(let port):
            status = .running(port: port)
        case .failed(let error):
            status = .failed(Self.message(for: error, port: port))
            stopServer()
        case .cancelled:
            if case .running = status {
                status = .stopped
            }
        }
    }

    /// Changes the port, restarting the server if it's enabled. Returns false for an invalid port.
    @discardableResult
    func applyPort(_ newPort: Int) -> Bool {
        guard MCPPreferences.validPorts.contains(newPort) else { return false }
        port = newPort
        defaults.set(newPort, forKey: MCPPreferences.portKey)
        if isEnabled {
            start()
        }
        return true
    }

    /// Applies to the next tool call; the server keeps running.
    func setRevealsCredentialsInCode(_ reveals: Bool) {
        revealsCredentialsInCode = reveals
        defaults.set(reveals, forKey: MCPPreferences.revealsCredentialsInCodeKey)
        toolHost.context.revealsCredentialsInCode = reveals
    }

    // MARK: - Token

    /// The bearer token, loading it from the Keychain (or creating one) the first time.
    @discardableResult
    func ensureToken() -> String {
        if let token { return token }
        do {
            if let stored = try tokenStore.load(), !stored.isEmpty {
                token = stored
                return stored
            }
        } catch {
            tokenStorageWarning = storageWarning(for: error)
        }
        let created = MCPToken.generate()
        store(created)
        token = created
        return created
    }

    /// Replaces the token. Clients using the old one get 401 from their next request.
    func regenerateToken() {
        let created = MCPToken.generate()
        store(created)
        token = created
        if let server {
            server.router = makeRouter(port: server.router.port)
        }
    }

    private func store(_ token: String) {
        do {
            try tokenStore.save(token)
            tokenStorageWarning = nil
        } catch {
            tokenStorageWarning = storageWarning(for: error)
        }
    }

    private func storageWarning(for error: Error) -> String {
        "The token couldn't be saved to the Keychain (\(error.localizedDescription)), so it will change when Relay quits."
    }

    private func makeRouter(port: UInt16) -> MCPHTTPRouter {
        let toolHost = toolHost
        let dispatcher = MCPDispatcher { name, arguments in
            await toolHost.call(name: name, arguments: arguments)
        }
        return MCPHTTPRouter(token: ensureToken(), port: port, dispatcher: dispatcher)
    }

    // MARK: - Client configuration

    var endpointURL: String {
        "http://127.0.0.1:\(port)\(MCPHTTPRouter.endpointPath)"
    }

    var claudeCommand: String {
        "claude mcp add --transport http relay \(endpointURL) --header \"Authorization: Bearer \(token ?? "<token>")\""
    }

    var jsonConfig: String {
        let config: JSONValue = [
            "mcpServers": [
                "relay": [
                    "type": "http",
                    "url": .string(endpointURL),
                    "headers": ["Authorization": .string("Bearer \(token ?? "<token>")")]
                ]
            ]
        ]
        return config.encodedString(pretty: true)
    }

    /// Instructions to paste into any coding agent so it can add Relay's server to its own MCP
    /// configuration. Includes the token, so call `ensureToken()` first.
    var agentInstructions: String {
        let token = token ?? "<token>"
        return """
        Please connect to Relay's MCP server.

        Relay is a macOS HTTP client running on this Mac. Its local MCP server lets you list my saved \
        requests, add draft requests, import OpenAPI specs and Postman collections, and generate code \
        for requests.

        Server details:
        - Name: relay
        - Transport: Streamable HTTP
        - URL: \(endpointURL)
        - Authentication: send the header "Authorization: Bearer \(token)" with every request

        Add the server to your MCP configuration in whatever way your client supports. For example:

        Claude Code:
        \(claudeCommand)

        JSON configuration (Claude Desktop, Cursor and others):
        \(jsonConfig)

        The bearer token is a secret that gives access to my requests, including their credentials. \
        Store it in user-level configuration, not in project files that might be committed or shared.

        Once it's configured, confirm the connection by calling the list_requests tool. The server \
        only accepts connections from this Mac and only while Relay is open with the server enabled.
        """
    }

    // MARK: - Errors

    static func message(for error: Error, port: Int) -> String {
        if let error = error as? NWError, case .posix(let code) = error {
            switch code {
            case .EADDRINUSE:
                return "Port \(port) is already in use by another app. Choose a different port."
            case .EACCES, .EPERM:
                return "macOS didn't allow Relay to listen on port \(port)."
            default:
                break
            }
        }
        return error.localizedDescription
    }
}
