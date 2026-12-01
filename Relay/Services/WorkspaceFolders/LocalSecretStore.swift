import Foundation

/// The secrets of one workspace (or of globals) that never go into its folder: secret variable
/// values, auth credentials and client certificates (`WorkspaceSecrets` names the keys).
///
/// Each is one file under `~/Library/Application Support/Relay/secrets/`, `<workspace-uuid>.json`
/// or `globals.json`, sealed whole with `FieldCipher`'s key. Without a usable key it's written in
/// plain text, with a logged warning, rather than losing the values. A sealed file this Mac can't
/// open is never overwritten.
nonisolated struct LocalSecretStore: Sendable {
    let directory: URL
    let cipher: FieldCipher

    enum Contents: Equatable, Sendable {
        case entries([String: String])
        /// Sealed with a key this Mac doesn't have. Its values are missing until it can be read,
        /// and it's left alone.
        case unreadable
    }

    private struct File: Codable {
        var entries: [String: String]
    }

    func url(for name: String) -> URL {
        directory.appendingPathComponent("\(name).json")
    }

    static func name(for workspaceId: UUID) -> String { workspaceId.uuidString }
    static let globalsName = "globals"

    func read(_ name: String) -> Contents {
        guard let data = try? Data(contentsOf: url(for: name)) else { return .entries([:]) }
        let text = String(decoding: data, as: UTF8.self)
        let json: String
        switch cipher.open(text.trimmingCharacters(in: .whitespacesAndNewlines)) {
        case .plaintext(let plain): json = plain
        case .decrypted(let plain): json = plain
        case .unreadable:
            NSLog("[Relay] Couldn't decrypt the secrets in \(name).json; leaving them untouched")
            return .unreadable
        }
        guard let file = try? JSONDecoder().decode(File.self, from: Data(json.utf8)) else {
            NSLog("[Relay] Couldn't read the secrets in \(name).json; leaving them untouched")
            return .unreadable
        }
        return .entries(file.entries)
    }

    /// Writes `entries`, or removes the file when there are none.
    func write(_ entries: [String: String], to name: String) throws {
        let url = url(for: name)
        guard !entries.isEmpty else {
            if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
            return
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let json = String(decoding: try encoder.encode(File(entries: entries)), as: UTF8.self)
        let text: String
        if let sealed = cipher.seal(json) {
            text = sealed
        } else {
            NSLog("[Relay] Couldn't encrypt secrets; writing \(name).json unencrypted")
            text = json
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url, options: .atomic)
    }

    func remove(_ name: String) {
        try? FileManager.default.removeItem(at: url(for: name))
    }
}
