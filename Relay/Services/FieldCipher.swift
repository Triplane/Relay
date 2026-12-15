import CryptoKit
import Foundation

/// Encrypts individual string values inside Relay's JSON files.
///
/// A sealed value is `relay-enc:v1:<base64 AES-GCM box>`, written in place of the plain string, so
/// a file keeps its shape and everything that isn't secret stays readable. The one 256-bit key
/// lives in the Keychain, since a key stored beside the files would protect nothing. That also
/// means sealed values can only be opened on this Mac.
///
/// Shared by `StorageService` and `WorkspaceFolderStore`, so the key is read from the Keychain once
/// (at most one access prompt); the cached key is behind a lock.
nonisolated final class FieldCipher: @unchecked Sendable {
    static let prefix = "relay-enc:v1:"
    /// The key's Keychain account, under the `co.triplane.relay.data-key` service.
    static let keyAccount = "data-key"

    enum Opened: Equatable {
        /// The value wasn't sealed.
        case plaintext(String)
        case decrypted(String)
        /// Sealed, but it can't be opened here (a lost or different key). Carries the original
        /// sealed string so callers can keep it rather than lose it.
        case unreadable(String)
    }

    private let keyStore: SecretStoring
    private let lock = NSLock()
    private var cachedKey: SymmetricKey?

    init(keyStore: SecretStoring) {
        self.keyStore = keyStore
    }

    static func isSealed(_ value: String) -> Bool {
        value.hasPrefix(prefix)
    }

    /// `value` sealed, or `nil` if there's no usable key. Empty and already-sealed values are
    /// returned unchanged.
    func seal(_ value: String) -> String? {
        guard !value.isEmpty, !Self.isSealed(value) else { return value }
        guard let key = try? encryptionKey(createIfMissing: true),
              let combined = try? AES.GCM.seal(Data(value.utf8), using: key).combined else {
            return nil
        }
        return Self.prefix + combined.base64EncodedString()
    }

    func open(_ value: String) -> Opened {
        guard Self.isSealed(value) else { return .plaintext(value) }
        guard let key = try? encryptionKey(createIfMissing: false),
              let combined = Data(base64Encoded: String(value.dropFirst(Self.prefix.count))),
              let box = try? AES.GCM.SealedBox(combined: combined),
              let plain = try? AES.GCM.open(box, using: key),
              let string = String(data: plain, encoding: .utf8) else {
            return .unreadable(value)
        }
        return .decrypted(string)
    }

    private func encryptionKey(createIfMissing: Bool) throws -> SymmetricKey? {
        lock.lock()
        defer { lock.unlock() }
        if let cachedKey { return cachedKey }
        if let data = try keyStore.load(account: Self.keyAccount), data.count == 32 {
            let key = SymmetricKey(data: data)
            cachedKey = key
            return key
        }
        guard createIfMissing else { return nil }
        let key = SymmetricKey(size: .bits256)
        try keyStore.save(key.withUnsafeBytes { Data($0) }, account: Self.keyAccount)
        cachedKey = key
        return key
    }
}

// MARK: - History

/// History files keep the request as the user wrote it plus what was actually sent, so they carry
/// credentials and resolved variable values. History is always sealed: it never needs to move
/// between Macs, and losing it is cheap.
nonisolated extension FieldCipher {
    /// Shown in place of a history value that can't be decrypted.
    static let unreadableHistoryPlaceholder = "••••••"
    static let sensitiveHeaders: Set<String> = ["authorization", "proxy-authorization", "cookie", "set-cookie"]

    static func isSensitiveHeader(_ name: String) -> Bool {
        sensitiveHeaders.contains(name.lowercased())
    }

    /// `entry` with its sensitive values sealed. Without a usable key they're replaced with the
    /// placeholder rather than written in plain text.
    func sealed(_ entry: HistoryEntry) -> HistoryEntry {
        Self.transformHistoryValues(in: entry) { value in
            seal(value) ?? Self.unreadableHistoryPlaceholder
        }
    }

    /// `entry` with its sensitive values opened.
    func opened(_ entry: HistoryEntry) -> HistoryEntry {
        Self.transformHistoryValues(in: entry) { value in
            switch open(value) {
            case .plaintext(let plain), .decrypted(let plain):
                plain
            case .unreadable:
                Self.unreadableHistoryPlaceholder
            }
        }
    }

    /// Applies `transform` to every value in `entry` that could hold a secret:
    /// - the stored request's auth credential and its `Authorization`/`Cookie`-style headers
    ///   (the rest of it is what the user typed, `{{tokens}}` and all);
    /// - everything resolved in the sent-request snapshot — URL, every header, every query
    ///   value and the body's text — since any of them may carry a substituted variable;
    /// - `Set-Cookie`-style response headers;
    /// - the script report's console output and test and error messages, which often print the
    ///   values scripts handle (a logged token, say);
    /// - a streamed response's or connection's transcript: message texts (binary frames are kept
    ///   as base64 text) and attribute values, since event data often carries tokens or personal
    ///   data;
    /// - a WebSocket request's saved message bodies and subprotocols;
    /// - each redirect's URL, target and `Location` header, and its `Set-Cookie`-style headers.
    static func transformHistoryValues(
        in entry: HistoryEntry,
        _ transform: (String) -> String
    ) -> HistoryEntry {
        var entry = entry

        entry.request.auth = entry.request.auth.mapSecrets(transform)

        func transformValues(_ pairs: [KeyValuePair], where include: (KeyValuePair) -> Bool) -> [KeyValuePair] {
            pairs.map { pair in
                guard include(pair) else { return pair }
                var pair = pair
                pair.value = transform(pair.value)
                return pair
            }
        }

        entry.request.headers = transformValues(entry.request.headers) { isSensitiveHeader($0.key) }
        // A WebSocket's saved messages and subprotocols can carry tokens.
        if var webSocket = entry.request.webSocket {
            webSocket.subprotocols = webSocket.subprotocols.map(transform)
            webSocket.messages = webSocket.messages.map { message in
                var message = message
                message.body = transform(message.body)
                return message
            }
            entry.request.webSocket = webSocket
        }
        if var response = entry.response {
            response.headers = transformValues(response.headers) { isSensitiveHeader($0.key) }
            if var snapshot = response.requestSnapshot {
                snapshot.url = transform(snapshot.url)
                snapshot.headers = transformValues(snapshot.headers) { _ in true }
                snapshot.queryParams = transformValues(snapshot.queryParams) { _ in true }
                snapshot.body = snapshot.body?.mapTexts(transform)
                response.requestSnapshot = snapshot
            }
            response.scriptReport = response.scriptReport?.mapTexts(transform)
            response.transcript = response.transcript?.mapTexts(transform)
            // A redirect's URLs can carry the sent request's resolved values or an issued code or
            // token, and its Location header repeats the next one.
            response.redirects = response.redirects?.map { hop in
                var hop = hop
                hop.url = transform(hop.url)
                hop.location = transform(hop.location)
                hop.headers = transformValues(hop.headers) {
                    isSensitiveHeader($0.key) || $0.key.caseInsensitiveCompare("Location") == .orderedSame
                }
                return hop
            }
            entry.response = response
        }
        return entry
    }
}
