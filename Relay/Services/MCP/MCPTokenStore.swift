import Foundation
import Security

/// Where the MCP server's bearer token is kept between launches.
nonisolated protocol MCPTokenStoring: Sendable {
    func load() throws -> String?
    func save(_ token: String) throws
}

/// Stores the token as a generic password in the login keychain.
nonisolated struct KeychainTokenStore: MCPTokenStoring {
    var service = "co.triplane.relay.mcp"
    var account = "bearer-token"

    private var item: KeychainItem {
        KeychainItem(service: service, account: account, label: "Relay MCP Server Token")
    }

    func load() throws -> String? {
        try item.load().flatMap { String(data: $0, encoding: .utf8) }
    }

    func save(_ token: String) throws {
        try item.save(Data(token.utf8))
    }
}

/// Keeps the token in memory only. For tests.
nonisolated final class InMemoryTokenStore: MCPTokenStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var token: String?

    init(token: String? = nil) {
        self.token = token
    }

    func load() throws -> String? {
        lock.withLock { token }
    }

    func save(_ token: String) throws {
        lock.withLock { self.token = token }
    }
}

nonisolated enum MCPToken {
    static let prefix = "relay_"

    /// `relay_` followed by 32 random bytes, base64url-encoded without padding.
    static func generate() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        if status != errSecSuccess {
            var generator = SystemRandomNumberGenerator()
            bytes = bytes.map { _ in UInt8.random(in: .min ... .max, using: &generator) }
        }
        let encoded = Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        return prefix + encoded
    }

    /// Compares tokens without exiting early on the first differing byte.
    static func constantTimeEquals(_ lhs: String, _ rhs: String) -> Bool {
        let lhsBytes = Array(lhs.utf8)
        let rhsBytes = Array(rhs.utf8)
        guard lhsBytes.count == rhsBytes.count else { return false }
        var difference: UInt8 = 0
        for index in lhsBytes.indices {
            difference |= lhsBytes[index] ^ rhsBytes[index]
        }
        return difference == 0
    }
}
