import Foundation

/// A URL's scheme, host and port, lowercased and with the scheme's default port filled in, for
/// comparing origins, building `Host`-style values and recognising this Mac. The one place the
/// default ports live.
nonisolated struct URLOrigin: Hashable, Sendable {
    let scheme: String
    let host: String
    /// The explicit port, or the scheme's default; nil for an unknown scheme without one.
    let port: Int?

    init?(url: URL) {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        self.init(components: components)
    }

    init?(string: String) {
        guard let components = URLComponents(string: string.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        self.init(components: components)
    }

    /// Nil without a scheme or host.
    init?(components: URLComponents) {
        guard let scheme = components.scheme?.lowercased(), let host = components.host?.lowercased(), !host.isEmpty else { return nil }
        self.scheme = scheme
        self.host = host
        self.port = components.port ?? Self.defaultPort(forScheme: scheme)
    }

    /// 80 for `http` and `ws`, 443 for `https` and `wss`, nil for anything else.
    static func defaultPort(forScheme scheme: String?) -> Int? {
        switch scheme?.lowercased() {
        case "http", "ws": 80
        case "https", "wss": 443
        default: nil
        }
    }

    /// Whether `port` is the scheme's default, so it's left out of a host or origin.
    static func isDefault(port: Int, forScheme scheme: String?) -> Bool {
        defaultPort(forScheme: scheme) == port
    }

    /// The port a TLS or TCP connection to `url` uses: its own, the scheme's default, else 443.
    static func connectionPort(of url: URL) -> Int {
        url.port ?? defaultPort(forScheme: url.scheme) ?? 443
    }

    /// `scheme://host`, with `:port` only when it isn't the scheme's default.
    var serialized: String {
        guard let port, !Self.isDefault(port: port, forScheme: scheme) else { return "\(scheme)://\(host)" }
        return "\(scheme)://\(host):\(port)"
    }

    /// Whether the host is this Mac: `localhost`, an IPv4 loopback literal (`127.0.0.0/8`) or `::1`.
    var isLoopback: Bool { Self.isLoopback(host: host) }

    /// `isLoopback` for a bare host. A name that merely starts with `127.`, such as
    /// `127.example.com`, isn't one.
    static func isLoopback(host: String) -> Bool {
        let host = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if host == "localhost" || host == "::1" { return true }
        let octets = host.split(separator: ".", omittingEmptySubsequences: false)
        guard octets.count == 4, octets.allSatisfy({ !$0.isEmpty && $0.count <= 3 && $0.allSatisfy(\.isASCII) && UInt8($0) != nil }) else { return false }
        return octets[0] == "127"
    }
}
