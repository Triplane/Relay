import CryptoKit
import Foundation

/// Where an imported request came from: the OpenAPI operation it was made from, and a digest of
/// what the import made, so an update from a newer spec can tell whether the user has changed it
/// (`OpenAPISync`).
///
/// Only the fields a spec owns count (`specOwnedFields`): name, method, URL, headers, query
/// parameters, body, auth and documentation. Settings, scripts, inactive bodies and the connection
/// are the user's, and an update never touches them.
///
/// Copies drop it (`duplicateRequest`, `copyItem`, a history entry made into a draft), so no two
/// requests claim one operation; moving keeps it.
nonisolated struct ImportOrigin: Codable, Hashable, Sendable {
    /// The prefix of every digest this build writes. A digest with another prefix never matches,
    /// so the request counts as edited and nothing is overwritten. Bump it when the encoding of the
    /// spec-owned fields changes on purpose.
    static let digestVersion = "v1"

    /// The operation it was imported from: the method and path template with parameter names
    /// removed, such as `GET /pets/{}` (`operationKey(method:path:)`).
    var operation: String
    /// Digest of the request's spec-owned fields as the import (or the last update or reset)
    /// produced them, such as `v1:3f9a…` (`digest(of:)`).
    var digest: String

    init(operation: String, digest: String) {
        self.operation = operation
        self.digest = digest
    }

    /// The origin of `request`, as made from the operation `operation`.
    init(operation: String, request: HTTPRequestModel) {
        self.init(operation: operation, digest: Self.digest(of: request))
    }

    /// `GET /pets/{}` for `get` and `/pets/{petId}`: the method uppercased and each `{name}` in the
    /// path emptied, so renaming a path parameter doesn't make it another operation.
    static func operationKey(method: HTTPMethod, path: String) -> String {
        var normalized = ""
        var isInParameter = false
        for character in path {
            switch character {
            case "{":
                isInParameter = true
                normalized.append("{")
            case "}" where isInParameter:
                isInParameter = false
                normalized.append("}")
            default:
                if !isInParameter { normalized.append(character) }
            }
        }
        return "\(method.rawValue.uppercased()) \(normalized)"
    }

    /// The SHA-256 of `request`'s spec-owned fields encoded with sorted keys, its first 16 bytes
    /// as hex, after `v1:`. `KeyValuePair` never encodes its `id`, so a reload doesn't change it.
    static func digest(of request: HTTPRequestModel) -> String {
        let fields = SpecOwnedFields(request)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        // The fields are plain values; encoding can't fail, but a failure must never match.
        guard let data = try? encoder.encode(fields) else { return "\(digestVersion):unencodable" }
        let hash = SHA256.hash(data: data).prefix(16).map { String(format: "%02x", $0) }.joined()
        return "\(digestVersion):\(hash)"
    }

    /// The fields a spec owns, in the order they're declared on `HTTPRequestModel`. Encoded only
    /// for the digest.
    private struct SpecOwnedFields: Encodable {
        var name: String
        var method: HTTPMethod
        var url: String
        var headers: [KeyValuePair]
        var queryParams: [KeyValuePair]
        var body: RequestBody
        var auth: AuthPolicy
        var documentation: RequestDocumentation

        init(_ request: HTTPRequestModel) {
            name = request.name
            method = request.method
            url = request.url
            headers = request.headers
            queryParams = request.queryParams
            body = request.body
            auth = request.auth
            documentation = request.documentation
        }
    }
}

nonisolated extension HTTPRequestModel {
    /// Whether the request is exactly as the import (or the last update or reset) made it. False
    /// for a request with no `origin`.
    var isUnchangedSinceImport: Bool {
        guard let origin else { return false }
        return origin.digest == ImportOrigin.digest(of: self)
    }

    /// Takes `spec`'s spec-owned fields (name, method, URL, headers, query parameters, body, auth
    /// and documentation) and its origin, keeping the id, settings, scripts, inactive bodies,
    /// connection, workspace and creation date.
    mutating func replaceSpecOwnedFields(with spec: HTTPRequestModel) {
        name = spec.name
        method = spec.method
        url = spec.url
        headers = spec.headers
        queryParams = spec.queryParams
        body = spec.body
        inactiveBodies.removeAll { $0.bodyType == spec.body.bodyType }
        auth = spec.auth
        documentation = spec.documentation
        origin = spec.origin
        enforceMethodForBody()
    }
}

/// The OpenAPI spec a collection follows: where to find it and which version was last applied.
/// Written to `collection.json` as `"source"`, so it's shared through Git; whether this Mac may
/// read the file or check the URL is decided per Mac (`AppState.specURLChecks`,
/// `AppState.specFileRecords`).
nonisolated struct SpecSource: Codable, Hashable, Sendable {
    /// The spec's path relative to the workspace folder, for a folder workspace. Set only without
    /// `url`.
    var path: String?
    /// The URL the spec was imported or last updated from. Set only without `path`.
    var url: String?
    /// SHA-256 of the spec text last applied (`digest(ofSpecText:)`).
    var digest: String

    init(path: String? = nil, url: String? = nil, digest: String) {
        self.path = path
        self.url = url
        self.digest = digest
    }

    /// Whether it names somewhere to update from.
    var isLinked: Bool { path != nil || url != nil }

    /// The lowercase hex SHA-256 of a spec's text as read, which is what tells whether a spec
    /// changed since it was last applied.
    static func digest(ofSpecText text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private enum CodingKeys: String, CodingKey {
        case path, url, digest
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        path = try container.decodeIfPresent(String.self, forKey: .path)
        url = try container.decodeIfPresent(String.self, forKey: .url)
        digest = try container.decodeIfPresent(String.self, forKey: .digest) ?? ""
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(path, forKey: .path)
        try container.encodeIfPresent(url, forKey: .url)
        try container.encode(digest, forKey: .digest)
    }
}

nonisolated extension UUID {
    /// A name-based (version 5, SHA-1) UUID: the same namespace and name always give the same id,
    /// so two Macs applying the same spec update write the same files.
    init(namespace: UUID, name: String) {
        var bytes = withUnsafeBytes(of: namespace.uuid) { Array($0) }
        bytes.append(contentsOf: Array(name.utf8))
        var hash = Array(Insecure.SHA1.hash(data: bytes).prefix(16))
        hash[6] = (hash[6] & 0x0F) | 0x50
        hash[8] = (hash[8] & 0x3F) | 0x80
        self.init(uuid: (
            hash[0], hash[1], hash[2], hash[3], hash[4], hash[5], hash[6], hash[7],
            hash[8], hash[9], hash[10], hash[11], hash[12], hash[13], hash[14], hash[15]
        ))
    }
}
