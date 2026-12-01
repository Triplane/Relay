import Foundation

/// Where secrets are kept, by account name. The Keychain in the app; memory in tests.
nonisolated protocol SecretStoring: Sendable {
    func load(account: String) throws -> Data?
    func save(_ data: Data, account: String) throws
    func delete(account: String) throws
    func allAccounts() throws -> [String]
}

nonisolated struct KeychainSecretStore: SecretStoring {
    var service: String
    var label: String

    private func item(_ account: String) -> KeychainItem {
        KeychainItem(service: service, account: account, label: label)
    }

    func load(account: String) throws -> Data? {
        try item(account).load()
    }

    func save(_ data: Data, account: String) throws {
        try item(account).save(data)
    }

    func delete(account: String) throws {
        try item(account).delete()
    }

    func allAccounts() throws -> [String] {
        try KeychainItem.accounts(service: service)
    }
}

/// Keeps secrets in memory only. For tests; counts writes so tests can check caching.
nonisolated final class InMemorySecretStore: SecretStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String: Data] = [:]
    private var writes = 0

    init(items: [String: Data] = [:]) {
        self.items = items
    }

    var writeCount: Int { lock.withLock { writes } }
    var accounts: Set<String> { lock.withLock { Set(items.keys) } }

    func load(account: String) throws -> Data? {
        lock.withLock { items[account] }
    }

    func save(_ data: Data, account: String) throws {
        lock.withLock {
            items[account] = data
            writes += 1
        }
    }

    func delete(account: String) throws {
        lock.withLock {
            items[account] = nil
            writes += 1
        }
    }

    func allAccounts() throws -> [String] {
        lock.withLock { Array(items.keys) }
    }
}
