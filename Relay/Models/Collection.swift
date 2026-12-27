import Foundation

/// A folder in a collection, with the variables and auth it defines for the requests inside it.
///
/// Code that changes a folder copies and mutates it (`var folder = folder; folder.children = …`)
/// rather than rebuilding it, so every field is carried across. On disk a folder is a directory
/// with a `folder.json` (`WorkspaceDocuments`); the directory its files are in decides their parent.
nonisolated struct CollectionFolder: Identifiable, Hashable, Sendable {
    var id: UUID
    var name: String
    var children: [CollectionItem]
    var variables: [KeyValuePair]
    /// Auth for the requests inside, unless a folder below or the request sets its own.
    var auth: AuthPolicy
    /// Scripts run for every request inside, after the collection's and before the request's.
    var scripts: ScriptSet
    /// Request settings for the requests inside, unless a folder below or the request sets its own.
    var settings: RequestSettings

    init(
        id: UUID = UUID(),
        name: String,
        children: [CollectionItem] = [],
        variables: [KeyValuePair] = [],
        auth: AuthPolicy = .inherit,
        scripts: ScriptSet = ScriptSet(),
        settings: RequestSettings = RequestSettings()
    ) {
        self.id = id
        self.name = name
        self.children = children
        self.variables = variables
        self.auth = auth
        self.scripts = scripts
        self.settings = settings
    }
}

nonisolated enum CollectionItem: Identifiable, Hashable, Sendable {
    case request(id: UUID)
    case folder(CollectionFolder)

    static func folder(
        id: UUID = UUID(),
        name: String,
        children: [CollectionItem] = [],
        variables: [KeyValuePair] = [],
        auth: AuthPolicy = .inherit,
        scripts: ScriptSet = ScriptSet(),
        settings: RequestSettings = RequestSettings()
    ) -> CollectionItem {
        .folder(CollectionFolder(id: id, name: name, children: children, variables: variables, auth: auth, scripts: scripts, settings: settings))
    }

    var id: UUID {
        switch self {
        case .request(let id): id
        case .folder(let folder): folder.id
        }
    }

    /// The folder, or nil for a request.
    var folder: CollectionFolder? {
        if case .folder(let folder) = self { return folder }
        return nil
    }

    var name: String? { folder?.name }

    /// A folder's variables; empty for a request.
    var variables: [KeyValuePair] { folder?.variables ?? [] }

    var isFolder: Bool { folder != nil }
}

nonisolated struct Collection: Identifiable, Hashable, Sendable {
    var id: UUID
    var name: String
    var items: [CollectionItem]

    /// Optional color name for the collection icon. `nil` means use the default system color.
    var colorName: String?

    /// Optional SF Symbol name for the collection icon. `nil` means use the default "folder" icon.
    var iconName: String?

    /// Variables for every request in the collection. Environments and folder variables shadow them;
    /// they shadow workspace and global variables.
    var variables: [KeyValuePair]

    /// Auth for every request in the collection, unless a folder or the request sets its own.
    var auth: AuthPolicy

    /// Scripts run for every request in the collection, before folder and request scripts.
    var scripts: ScriptSet

    /// Request settings for every request in the collection, unless a folder or the request sets its own.
    var settings: RequestSettings

    /// The OpenAPI spec the collection follows, once it's been imported or updated from one
    /// (`SpecSource`). Nil for any other collection.
    var source: SpecSource?

    init(
        id: UUID = UUID(),
        name: String = "New Collection",
        items: [CollectionItem] = [],
        colorName: String? = nil,
        iconName: String? = nil,
        variables: [KeyValuePair] = [],
        auth: AuthPolicy = .inherit,
        scripts: ScriptSet = ScriptSet(),
        settings: RequestSettings = RequestSettings(),
        source: SpecSource? = nil
    ) {
        self.id = id
        self.name = name
        self.items = items
        self.colorName = colorName
        self.iconName = iconName
        self.variables = variables
        self.auth = auth
        self.scripts = scripts
        self.settings = settings
        self.source = source
    }
}
