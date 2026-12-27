import Foundation

/// A document read from a workspace folder: anything with an `id`, which must be unique across the
/// workspace.
nonisolated protocol IdentifiedDocument: Decodable {
    var id: UUID { get }
}

/// Just enough of `relay-workspace.json` to check it: what Open Workspace… reads first.
nonisolated struct WorkspaceDocumentHeader: Decodable, Sendable {
    var formatVersion: Int
    var id: UUID
    var name: String
}

/// `relay-workspace.json`, which also marks a folder as a workspace. Empty values are left out.
nonisolated struct WorkspaceDocument: Codable, IdentifiedDocument {
    var formatVersion: Int
    var id: UUID
    var name: String
    var variables: [KeyValuePair]
    var auth: AuthPolicy
    var settings: RequestSettings
    var trustedCertificates: [TrustedCertificate]

    init(formatVersion: Int, id: UUID, name: String, variables: [KeyValuePair], auth: AuthPolicy, settings: RequestSettings, trustedCertificates: [TrustedCertificate]) {
        self.formatVersion = formatVersion
        self.id = id
        self.name = name
        self.variables = variables
        self.auth = auth
        self.settings = settings
        self.trustedCertificates = trustedCertificates
    }

    private enum CodingKeys: String, CodingKey {
        case formatVersion, id, name, variables, auth, settings, trustedCertificates
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        formatVersion = try container.decode(Int.self, forKey: .formatVersion)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        variables = try container.decodeIfPresent([KeyValuePair].self, forKey: .variables) ?? []
        auth = try container.decodeIfPresent(AuthPolicy.self, forKey: .auth) ?? .inherit
        settings = try container.decodeIfPresent(RequestSettings.self, forKey: .settings) ?? RequestSettings()
        trustedCertificates = try container.decodeIfPresent([TrustedCertificate].self, forKey: .trustedCertificates) ?? []
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(formatVersion, forKey: .formatVersion)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        if !variables.isEmpty { try container.encode(variables, forKey: .variables) }
        if auth != .inherit { try container.encode(auth, forKey: .auth) }
        if !settings.isEmpty { try container.encode(settings, forKey: .settings) }
        if !trustedCertificates.isEmpty { try container.encode(trustedCertificates, forKey: .trustedCertificates) }
    }
}

/// `environments/<slug>.json`.
nonisolated struct EnvironmentDocument: Codable, IdentifiedDocument {
    var id: UUID
    var order: Int?
    var name: String
    var variables: [KeyValuePair]

    init(id: UUID, order: Int?, name: String, variables: [KeyValuePair]) {
        self.id = id
        self.order = order
        self.name = name
        self.variables = variables
    }

    private enum CodingKeys: String, CodingKey {
        case id, order, name, variables
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        order = try container.decodeIfPresent(Int.self, forKey: .order)
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        variables = try container.decodeIfPresent([KeyValuePair].self, forKey: .variables) ?? []
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encodeIfPresent(order, forKey: .order)
        try container.encode(name, forKey: .name)
        if !variables.isEmpty { try container.encode(variables, forKey: .variables) }
    }
}

/// `collections/<slug>/collection.json`.
nonisolated struct CollectionDocument: Codable, IdentifiedDocument {
    var id: UUID
    var order: Int?
    var name: String
    var colorName: String?
    var iconName: String?
    var variables: [KeyValuePair]
    var auth: AuthPolicy
    var scripts: ScriptSet
    var settings: RequestSettings
    /// The OpenAPI spec the collection follows (`Collection.source`).
    var source: SpecSource?

    init(id: UUID, order: Int?, name: String, colorName: String?, iconName: String?, variables: [KeyValuePair], auth: AuthPolicy, scripts: ScriptSet, settings: RequestSettings, source: SpecSource? = nil) {
        self.id = id
        self.order = order
        self.name = name
        self.colorName = colorName
        self.iconName = iconName
        self.variables = variables
        self.auth = auth
        self.scripts = scripts
        self.settings = settings
        self.source = source
    }

    private enum CodingKeys: String, CodingKey {
        case id, order, name, colorName, iconName, variables, auth, scripts, settings, source
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        order = try container.decodeIfPresent(Int.self, forKey: .order)
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        colorName = try container.decodeIfPresent(String.self, forKey: .colorName)
        iconName = try container.decodeIfPresent(String.self, forKey: .iconName)
        variables = try container.decodeIfPresent([KeyValuePair].self, forKey: .variables) ?? []
        auth = try container.decodeIfPresent(AuthPolicy.self, forKey: .auth) ?? .inherit
        scripts = try container.decodeIfPresent(ScriptSet.self, forKey: .scripts) ?? ScriptSet()
        settings = try container.decodeIfPresent(RequestSettings.self, forKey: .settings) ?? RequestSettings()
        // A link this build can't read leaves the collection unlinked rather than unreadable.
        source = try? container.decodeIfPresent(SpecSource.self, forKey: .source)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encodeIfPresent(order, forKey: .order)
        try container.encode(name, forKey: .name)
        try container.encodeIfPresent(colorName, forKey: .colorName)
        try container.encodeIfPresent(iconName, forKey: .iconName)
        if !variables.isEmpty { try container.encode(variables, forKey: .variables) }
        if auth != .inherit { try container.encode(auth, forKey: .auth) }
        if !scripts.isEmpty { try container.encode(scripts, forKey: .scripts) }
        if !settings.isEmpty { try container.encode(settings, forKey: .settings) }
        try container.encodeIfPresent(source, forKey: .source)
    }
}

/// `<parent>/<slug>/folder.json`.
nonisolated struct FolderDocument: Codable, IdentifiedDocument {
    var id: UUID
    var order: Int?
    var name: String
    var variables: [KeyValuePair]
    var auth: AuthPolicy
    var scripts: ScriptSet
    var settings: RequestSettings

    init(id: UUID, order: Int?, name: String, variables: [KeyValuePair], auth: AuthPolicy, scripts: ScriptSet, settings: RequestSettings) {
        self.id = id
        self.order = order
        self.name = name
        self.variables = variables
        self.auth = auth
        self.scripts = scripts
        self.settings = settings
    }

    private enum CodingKeys: String, CodingKey {
        case id, order, name, variables, auth, scripts, settings
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        order = try container.decodeIfPresent(Int.self, forKey: .order)
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        variables = try container.decodeIfPresent([KeyValuePair].self, forKey: .variables) ?? []
        auth = try container.decodeIfPresent(AuthPolicy.self, forKey: .auth) ?? .inherit
        scripts = try container.decodeIfPresent(ScriptSet.self, forKey: .scripts) ?? ScriptSet()
        settings = try container.decodeIfPresent(RequestSettings.self, forKey: .settings) ?? RequestSettings()
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encodeIfPresent(order, forKey: .order)
        try container.encode(name, forKey: .name)
        if !variables.isEmpty { try container.encode(variables, forKey: .variables) }
        if auth != .inherit { try container.encode(auth, forKey: .auth) }
        if !scripts.isEmpty { try container.encode(scripts, forKey: .scripts) }
        if !settings.isEmpty { try container.encode(settings, forKey: .settings) }
    }
}

/// A request's `.json` file: the request's own fields (`HTTPRequestModel`, coded without its
/// workspace id and timestamps) plus its `order`, in one object.
nonisolated struct RequestDocument: Codable, IdentifiedDocument {
    var order: Int?
    var request: HTTPRequestModel

    var id: UUID { request.id }

    init(order: Int?, request: HTTPRequestModel) {
        self.order = order
        self.request = request
    }

    private enum CodingKeys: String, CodingKey {
        case order
    }

    init(from decoder: Decoder) throws {
        request = try HTTPRequestModel(from: decoder)
        order = try decoder.container(keyedBy: CodingKeys.self).decodeIfPresent(Int.self, forKey: .order)
    }

    func encode(to encoder: Encoder) throws {
        // Both containers write into the same JSON object.
        try request.encode(to: encoder)
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(order, forKey: .order)
    }
}
