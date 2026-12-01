import Foundation

/// The JavaScript libraries scripts can use, bundled under `Relay/Resources/Scripting` (built from
/// `ThirdParty/ScriptLibraries`). Sources are read once per process and evaluated lazily in each
/// context, on first use of the library's global or `require`.
nonisolated final class ScriptLibraryLoader: @unchecked Sendable {
    static let bundled = ScriptLibraryLoader(bundle: .main)

    /// `require` names, with the bundled resource each loads from.
    static let modules: [String: String] = [
        "chai": "relay-vendor-chai",
        "lodash": "relay-vendor-lodash",
        "crypto-js": "relay-vendor-crypto-js",
        "moment": "relay-vendor-moment",
        "uuid": "relay-vendor-uuid",
        "ajv": "relay-vendor-ajv",
        "xml2js": "relay-vendor-xml2js",
        "cheerio": "relay-vendor-cheerio"
    ]

    static var moduleNames: [String] { modules.keys.sorted() }

    /// The internal scripts that build `relay`, `pm`, `bru` and the test helpers, in load order.
    static let preludeResources = [
        "relay-script-prelude",
        "relay-script-api",
        "relay-script-tests",
        "relay-script-bru"
    ]

    private let bundle: Bundle
    private let lock = NSLock()
    private var cache: [String: String] = [:]
    private var preludeCache: String?
    private var loads: [String: Int] = [:]

    init(bundle: Bundle) {
        self.bundle = bundle
    }

    /// The library's source, or nil for a module that isn't bundled.
    func source(forModule name: String) -> String? {
        guard let resource = Self.modules[name] else { return nil }
        return lock.withLock {
            loads[name, default: 0] += 1
            if let cached = cache[name] { return cached }
            guard let url = bundle.url(forResource: resource, withExtension: "js"),
                  let source = try? String(contentsOf: url, encoding: .utf8) else { return nil }
            cache[name] = source
            return source
        }
    }

    /// How many times a module has been loaded into a context, for tests of lazy loading.
    func loadCount(forModule name: String) -> Int {
        lock.withLock { loads[name] ?? 0 }
    }

    /// The internal scripts concatenated into the body of `function (host) { … return internal; }`.
    func preludeSource() -> String {
        lock.withLock {
            if let preludeCache { return preludeCache }
            let parts = Self.preludeResources.map { resource -> String in
                guard let url = bundle.url(forResource: resource, withExtension: "js"),
                      let source = try? String(contentsOf: url, encoding: .utf8) else {
                    assertionFailure("\(resource).js is missing from the app bundle")
                    return ""
                }
                return "// MARK: \(resource).js\n" + source
            }
            let source = parts.joined(separator: "\n;\n")
            preludeCache = source
            return source
        }
    }
}
