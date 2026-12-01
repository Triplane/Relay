import Foundation
import Network

/// The proxy set in Settings → Network: its address, credentials and the hosts that bypass it.
nonisolated struct ProxyServer: Hashable, Sendable {
    enum Kind: String, CaseIterable, Identifiable, Sendable {
        /// HTTP CONNECT, which tunnels both `http://` and `https://` requests.
        case http
        case socks5

        var id: String { rawValue }

        var displayName: String {
            switch self {
            case .http: "HTTP"
            case .socks5: "SOCKS5"
            }
        }
    }

    var kind: Kind
    var host: String
    var port: Int
    var username = ""
    var password = ""
    /// Hosts that connect directly, each with its subdomains.
    var bypass: [String] = []

    static let validPorts = 1...65535

    /// "HTTP proxy 127.0.0.1:8080", for the response.
    var displayName: String {
        "\(kind.displayName) proxy \(host):\(port)"
    }

    /// The hosts in a bypass list, which may be separated by commas, spaces or new lines.
    static func bypassHosts(in text: String) -> [String] {
        text.components(separatedBy: CharacterSet(charactersIn: ",;").union(.whitespacesAndNewlines))
            .filter { !$0.isEmpty }
    }

    /// The Network framework configuration a session uses for it. Requests to loopback addresses
    /// always connect directly.
    var configuration: ProxyConfiguration {
        let endpoint = NWEndpoint.hostPort(
            host: NWEndpoint.Host(host),
            port: NWEndpoint.Port(rawValue: UInt16(clamping: port)) ?? .http
        )
        var configuration = switch kind {
        case .http: ProxyConfiguration(httpCONNECTProxy: endpoint, tlsOptions: nil)
        case .socks5: ProxyConfiguration(socksv5Proxy: endpoint)
        }
        if !username.isEmpty {
            configuration.applyCredential(username: username, password: password)
        }
        configuration.excludedDomains = bypass
        return configuration
    }
}

/// How a send reaches the network.
nonisolated enum ProxyRoute: Hashable, Sendable {
    /// Whatever System Settings → Network sets, including automatic proxy configuration.
    case system
    /// No proxy, even one System Settings sets.
    case direct
    case custom(ProxyServer)
    /// A custom proxy that can't be used, such as one without a host. The send fails with this.
    case misconfigured(String)

    /// Applies the route to a session's configuration.
    func apply(to configuration: URLSessionConfiguration) {
        switch self {
        case .system, .misconfigured:
            break
        case .direct:
            configuration.connectionProxyDictionary = [
                kCFNetworkProxiesHTTPEnable as String: 0,
                kCFNetworkProxiesHTTPSEnable as String: 0,
                kCFNetworkProxiesSOCKSEnable as String: 0,
                kCFNetworkProxiesProxyAutoConfigEnable as String: 0,
                kCFNetworkProxiesProxyAutoDiscoveryEnable as String: 0,
            ]
        case .custom(let server):
            configuration.proxyConfigurations = [server.configuration]
        }
    }

    /// The proxy a response says it went through, or nil when there's nothing to say.
    var displayName: String? {
        if case .custom(let server) = self { server.displayName } else { nil }
    }
}

/// Where the proxy's password is kept between launches.
nonisolated protocol ProxyPasswordStoring: Sendable {
    func load() -> String?
    func save(_ password: String) throws
}

/// Stores the password as a generic password in the login keychain; an empty one is deleted.
nonisolated struct KeychainProxyPasswordStore: ProxyPasswordStoring {
    var service = "co.triplane.relay.proxy"
    var account = "password"

    private var item: KeychainItem {
        KeychainItem(service: service, account: account, label: "Relay Proxy Password")
    }

    func load() -> String? {
        (try? item.load()).flatMap { $0 }.flatMap { String(data: $0, encoding: .utf8) }
    }

    func save(_ password: String) throws {
        if password.isEmpty {
            try item.delete()
        } else {
            try item.save(Data(password.utf8))
        }
    }
}

/// Keeps the password in memory only. For tests.
nonisolated final class InMemoryProxyPasswordStore: ProxyPasswordStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var password: String?

    init(_ password: String? = nil) {
        self.password = password
    }

    func load() -> String? {
        lock.withLock { password }
    }

    func save(_ password: String) throws {
        lock.withLock { self.password = password.isEmpty ? nil : password }
    }
}
