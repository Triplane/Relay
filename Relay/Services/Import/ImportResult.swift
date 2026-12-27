import Foundation

nonisolated enum ImportFormat: String, Hashable, Sendable {
    case openAPI = "openapi"
    case postman
    /// Bruno's YAML collection format, as a folder or a single (bundled) file.
    case openCollection = "opencollection"

    /// "an OpenAPI spec", "a Postman collection" or "an OpenCollection", for messages.
    var documentName: String {
        switch self {
        case .openAPI: "an OpenAPI spec"
        case .postman: "a Postman collection"
        case .openCollection: "an OpenCollection"
        }
    }
}

/// An imported OpenAPI spec, Postman collection or OpenCollection mapped onto Relay's model, before
/// it is placed in a workspace.
nonisolated struct ImportResult: Hashable, Sendable {
    static let largeImportThreshold = 500

    var format: ImportFormat
    /// The source format's version: the OpenAPI version ("3.1.0"), Postman schema ("2.1") or
    /// OpenCollection version ("1.0.0").
    var formatVersion: String
    var title: String
    var apiVersion: String?
    /// The resolved root server URL, or nil when the source names none (always nil for Postman).
    var baseURL: String?
    /// The request tree.
    var collection: Collection
    /// Every request in the collection, in tree order.
    var requests: [HTTPRequestModel]
    /// Variables to add to the destination workspace.
    var variables: [KeyValuePair]
    /// Auth for the whole import. Requests that follow it use `.inherit`.
    var rootAuth: AuthPolicy
    var folderCount: Int
    var skippedRequestCount: Int
    var warnings: [ImportWarning]
    /// Environments that came with the collection (OpenCollection only).
    var environments: [WorkspaceEnvironment] = []
    /// The environment to make active, if the destination workspace has none active.
    var activeEnvironmentId: UUID? = nil
    /// Where the document was read from: a file or an http(s) URL. OpenAPI only.
    var sourceURL: URL? = nil
    /// SHA-256 of the spec's text as read (`SpecSource.digest(ofSpecText:)`), which an update
    /// compares with a collection's `source`. OpenAPI only; nil when imported from a parsed tree.
    var specDigest: String? = nil

    /// What the imported collection records about its spec: the digest of the text, and the URL it
    /// came from when that can be linked (`SpecURLPolicy`). Nil for anything but an OpenAPI spec
    /// read as text.
    var specSource: SpecSource? {
        guard format == .openAPI, let specDigest else { return nil }
        return SpecSource(url: SpecURLPolicy.link(for: sourceURL), digest: specDigest)
    }

    /// Whether the collection, a folder or a request came with scripts.
    var hasScripts: Bool {
        !collection.scripts.isEmpty || collection.items.containsFolderScripts() || requests.contains { !$0.scripts.isEmpty }
    }

    /// "OpenAPI 3.1.0", "Postman Collection v2.1" or "OpenCollection 1.0.0".
    var formatDescription: String {
        switch format {
        case .openAPI: "OpenAPI \(formatVersion)"
        case .postman: "Postman Collection v\(formatVersion)"
        case .openCollection: "OpenCollection \(formatVersion)"
        }
    }

    /// The undo action name for importing this result.
    var actionName: String {
        switch format {
        case .openAPI: "Import OpenAPI"
        case .postman: "Import Postman Collection"
        case .openCollection: "Import OpenCollection"
        }
    }
}

/// What an imported document turned out to be: a collection (from OpenAPI, Postman or
/// OpenCollection) or a Postman environment.
nonisolated enum ImportedDocument: Hashable, Sendable {
    case collection(ImportResult)
    case environment(EnvironmentImport)

    var format: ImportFormat {
        switch self {
        case .collection(let result): result.format
        case .environment: .postman
        }
    }

    var warnings: [ImportWarning] {
        switch self {
        case .collection(let result): result.warnings
        case .environment(let environment): environment.warnings
        }
    }
}

/// A non-fatal problem found while importing or exporting, shown in the import and export sheets
/// and returned by MCP.
nonisolated struct ImportWarning: Hashable, Sendable, CustomStringConvertible {
    let kind: ConversionWarning

    init(_ kind: ConversionWarning) {
        self.kind = kind
    }

    var message: String { kind.message }
    var description: String { message }
}

nonisolated enum ImportError: Error, Equatable, LocalizedError, Sendable {
    case invalid(String)
    /// The document is a recognised format, but not the one the caller asked for.
    case formatMismatch(found: ImportFormat, expected: ImportFormat)

    var errorDescription: String? {
        switch self {
        case .invalid(let message): message
        case .formatMismatch(let found, let expected): "This is \(found.documentName), not \(expected.documentName)."
        }
    }
}
