import Foundation

/// A provider's models from its last successful check, and when that was.
nonisolated struct CachedModels: Codable, Equatable, Sendable {
    var fetchedAt: Date
    var models: [ProviderModel]
}

/// Keeps each provider's last model list between launches, so the Agent's model picker opens
/// full and refreshes in the background. It's a cache: anything in it can be fetched again.
nonisolated protocol IntelligenceModelCache: Sendable {
    func load() -> [UUID: CachedModels]
    func save(_ lists: [UUID: CachedModels])
}

/// The cache as `intelligence-models.json` in Relay's Caches directory. Writes happen in order on
/// a queue of their own; a file that can't be read is treated as empty.
nonisolated final class FileIntelligenceModelCache: IntelligenceModelCache, @unchecked Sendable {
    private let url: URL
    private let queue = DispatchQueue(label: "co.triplane.relay.intelligence-model-cache", qos: .utility)

    init(url: URL = FileIntelligenceModelCache.defaultURL) {
        self.url = url
    }

    static var defaultURL: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
            .appendingPathComponent("Relay", isDirectory: true)
            .appendingPathComponent("intelligence-models.json")
    }

    func load() -> [UUID: CachedModels] {
        queue.sync {
            guard let data = try? Data(contentsOf: url),
                  let stored = try? Self.decoder.decode([String: CachedModels].self, from: data) else { return [:] }
            return Dictionary(stored.compactMap { key, value in UUID(uuidString: key).map { ($0, value) } },
                              uniquingKeysWith: { first, _ in first })
        }
    }

    func save(_ lists: [UUID: CachedModels]) {
        let stored = Dictionary(uniqueKeysWithValues: lists.map { ($0.key.uuidString, $0.value) })
        let url = url
        queue.async {
            do {
                if stored.isEmpty {
                    try? FileManager.default.removeItem(at: url)
                    return
                }
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Self.encoder.encode(stored).write(to: url, options: .atomic)
            } catch {
                // A cache that can't be written only means the next launch fetches again.
            }
        }
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }()
}

/// The cache in memory only, for tests and the test host.
nonisolated final class InMemoryIntelligenceModelCache: IntelligenceModelCache, @unchecked Sendable {
    private let lock = NSLock()
    private var lists: [UUID: CachedModels]

    init(_ lists: [UUID: CachedModels] = [:]) {
        self.lists = lists
    }

    var stored: [UUID: CachedModels] { lock.withLock { lists } }

    func load() -> [UUID: CachedModels] { stored }

    func save(_ lists: [UUID: CachedModels]) {
        lock.withLock { self.lists = lists }
    }
}
