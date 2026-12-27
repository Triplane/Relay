import Foundation

/// A single request-to-code transformation: metadata plus the JavaScript that performs it.
///
/// Built-in and user-authored generators are the same type running in the same runtime. There is no
/// privileged native path, so any gap in the scripting API is one the built-ins hit first.
nonisolated struct CodeGenerator: Identifiable, Hashable, Sendable {
    var manifest: Manifest
    var source: String
    /// False for generators loaded from the user's `generators` directory.
    var isBuiltIn: Bool
    /// Where a user generator was loaded from. `nil` for built-ins.
    var fileURL: URL?
    /// The name of the file a user generator was loaded from, without `.js`, which saving and
    /// deleting go by: it stays put when the manifest's `id` is edited until the next save renames
    /// it. `nil` for built-ins.
    var storageId: String? = nil

    var id: String { manifest.id }

    /// The metadata a generator script declares, as a top-level `manifest` object.
    ///
    /// Keeping this inside the script rather than in a sibling file makes a generator a single
    /// self-describing file, so sharing one is a copy-paste or a drag.
    nonisolated struct Manifest: Codable, Hashable, Sendable, Identifiable {
        /// Stable identity. A user generator with the same `id` as a built-in shadows it.
        var id: String
        /// Shown in the picker, e.g. `"net/http"`.
        var name: String
        /// Picker section heading, e.g. `"Go"`. Empty string means the ungrouped top section.
        var group: String
        /// Syntax highlighting hint, mapped onto `CodeLanguage`.
        var language: String
        /// Used for the default filename when saving the snippet.
        var fileExtension: String
        /// Sorts generators within a group, and groups by their lowest member.
        var order: Int
        /// The requests the generator exports. HTTP generators and WebSocket generators are
        /// separate sets: the preview lists only those of the request's kind.
        var kind: Kind

        init(
            id: String,
            name: String,
            group: String = "",
            language: String = "plaintext",
            fileExtension: String = "txt",
            order: Int = 0,
            kind: Kind = .http
        ) {
            self.id = id
            self.name = name
            self.group = group
            self.language = language
            self.fileExtension = fileExtension
            self.order = order
            self.kind = kind
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            self.id = try container.decode(String.self, forKey: .id)
            self.name = try container.decode(String.self, forKey: .name)
            self.group = try container.decodeIfPresent(String.self, forKey: .group) ?? ""
            self.language = try container.decodeIfPresent(String.self, forKey: .language) ?? "plaintext"
            self.fileExtension = try container.decodeIfPresent(String.self, forKey: .fileExtension) ?? "txt"
            self.order = try container.decodeIfPresent(Int.self, forKey: .order) ?? 0
            // Written before kinds existed, a generator exports HTTP.
            if let rawKind = try container.decodeIfPresent(String.self, forKey: .kind) {
                guard let kind = Kind(rawValue: rawKind) else { throw UnknownKind(value: rawKind) }
                self.kind = kind
            } else {
                self.kind = .http
            }
        }
    }

    /// What a generator exports, declared as the manifest's `kind`.
    nonisolated enum Kind: String, Codable, CaseIterable, Hashable, Sendable {
        case http
        case webSocket = "websocket"

        /// The kind of generator that exports `request`, or nil for a connection type this build
        /// doesn't know.
        init?(_ request: HTTPRequestModel) {
            switch request.kind {
            case .http: self = .http
            case .webSocket: self = .webSocket
            case .unsupported: return nil
            }
        }

        var displayName: String {
            switch self {
            case .http: "HTTP"
            case .webSocket: "WebSocket"
            }
        }
    }

    /// A manifest `kind` other than `"http"` or `"websocket"`.
    nonisolated struct UnknownKind: Error, Hashable, Sendable {
        var value: String
    }
}

/// A failure while loading or running a generator. Always surfaced in the preview pane — a bad
/// generator, including one the user is midway through typing, must never take the app down.
nonisolated enum CodeGeneratorError: Error, Hashable, Sendable {
    /// The script threw, or failed to parse.
    case script(message: String, line: Int?)
    /// The script ran but declared no usable `manifest`.
    case invalidManifest(String)
    /// The script defines no top-level `generate` function.
    case missingEntryPoint
    /// `generate` returned something other than a string.
    case invalidResult(String)
    /// The script exceeded its execution time limit.
    case timedOut
    /// The request could not be resolved into an `ExportRequest` (typically an unparseable URL).
    case invalidRequest
    /// The generator exports one kind of request and was given another.
    case kindMismatch(generator: String, generatorKind: CodeGenerator.Kind, requestKind: CodeGenerator.Kind)

    var message: String {
        switch self {
        case .script(let message, let line):
            if let line { return "Line \(line): \(message)" }
            return message
        case .invalidManifest(let detail):
            return "Invalid manifest: \(detail)"
        case .missingEntryPoint:
            return "Script does not define a top-level generate(request, relay) function."
        case .invalidResult(let detail):
            return "generate() must return a string, but returned \(detail)."
        case .timedOut:
            return "Script timed out."
        case .invalidRequest:
            return "The request could not be resolved — check the URL."
        case .kindMismatch(let generator, let generatorKind, let requestKind):
            return "\(generator) is \(generatorKind.article) \(generatorKind.displayName) exporter; this is \(requestKind.article) \(requestKind.displayName) request."
        }
    }
}

private nonisolated extension CodeGenerator.Kind {
    var article: String {
        switch self {
        case .http: "an"
        case .webSocket: "a"
        }
    }
}

/// The outcome of a generation attempt: the code, plus anything the script logged.
nonisolated struct CodeGenerationResult: Hashable, Sendable {
    var code: String
    var logs: [String]

    /// The code as it's shown and copied, below a comment line for each log.
    var text: String {
        guard !logs.isEmpty else { return code }
        return logs.map { "// \($0)" }.joined(separator: "\n") + "\n\n" + code
    }
}
