import Foundation

/// A format a collection or folder can be exported to.
nonisolated enum ExportFormat: String, CaseIterable, Identifiable, Hashable, Sendable {
    /// Postman Collection v2.1 JSON.
    case postman
    /// OpenCollection 1.0.0 (Bruno's YAML format), as one bundled file.
    case openCollection = "opencollection"

    var id: String { rawValue }

    /// "Postman Collection" or "OpenCollection", for the format picker.
    var displayName: String {
        switch self {
        case .postman: "Postman Collection"
        case .openCollection: "OpenCollection"
        }
    }

    /// The file a document named `name` is saved as by default: `orders.postman_collection.json`
    /// or `orders.yml`.
    func defaultFileName(for name: String) -> String {
        let slug = WorkspaceFileLayout.slug(name, fallback: "collection")
        switch self {
        case .postman: return "\(slug).postman_collection.json"
        case .openCollection: return "\(slug).yml"
        }
    }
}

/// What is exported: a whole collection, or one folder of it with what it inherits.
nonisolated enum ExportTarget: Hashable, Sendable {
    case collection(UUID)
    case folder(UUID)

    var id: UUID {
        switch self {
        case .collection(let id), .folder(let id): id
        }
    }
}

nonisolated struct ExportOptions: Hashable, Sendable {
    /// Whether secret variables and credentials keep their values. Off by default: exports are
    /// for sharing, and both Postman and Bruno leave secrets out of the files they write.
    var includesSecrets = false
    /// The environment whose variables a Postman collection carries; nil for none. A Postman
    /// collection has no environments of its own. An OpenCollection carries every environment, so
    /// it ignores this.
    var environmentId: UUID? = nil
}

/// An exported document and what was lost on the way.
nonisolated struct ExportResult: Hashable, Sendable {
    var format: ExportFormat
    var text: String
    var fileName: String
    var requestCount: Int
    var folderCount: Int
    /// Requests the format can't hold, such as WebSocket requests in a Postman collection.
    var skippedCount: Int
    var warnings: [ImportWarning]
}

/// The settings, variables, auth and scripts of one level of the tree an export inherits from or
/// starts at: a collection or folder, without its children.
nonisolated struct ExportLevel: Hashable, Sendable {
    var name: String
    var variables: [KeyValuePair] = []
    var auth: AuthPolicy = .inherit
    var scripts = ScriptSet()
    var settings = RequestSettings()
}

/// Everything an export reads, copied out of `AppState` (`exportSource(for:)`) so that exporting
/// runs off the main actor.
nonisolated struct ExportSource: Hashable, Sendable {
    /// The exported collection's or folder's id, which Postman keeps as the collection id.
    var id: UUID
    var isFolder: Bool
    /// The exported collection or folder itself.
    var root: ExportLevel
    var items: [CollectionItem]
    /// The requests in `items`, by id.
    var requests: [UUID: HTTPRequestModel]
    /// For a folder: its collection, then the folders above it, outermost first. Empty for a
    /// collection.
    var ancestors: [ExportLevel] = []
    var workspaceName: String = ""
    var workspaceVariables: [KeyValuePair] = []
    var workspaceAuth: AuthPolicy = .inherit
    var workspaceSettings = RequestSettings()
    var environments: [WorkspaceEnvironment] = []
    var activeEnvironmentId: UUID? = nil
    var globalVariables: [KeyValuePair] = []
    var globalAuth: AuthPolicy = .none
    /// Whether the exported collection follows an OpenAPI spec (`Collection.source`).
    var hasSpecSource = false
}
