import Foundation

/// When a script runs: before the request is sent, or after its response arrives.
nonisolated enum ScriptPhase: String, Codable, Hashable, Sendable, CaseIterable, Identifiable {
    case preRequest
    case postResponse

    var id: String { rawValue }

    var title: String {
        switch self {
        case .preRequest: "Before Request"
        case .postResponse: "After Response"
        }
    }

    /// The phase's name in Postman's `pm.info.eventName`.
    var postmanEventName: String {
        switch self {
        case .preRequest: "prerequest"
        case .postResponse: "test"
        }
    }

    /// Lowercase label used in the Console and in error messages.
    var label: String {
        switch self {
        case .preRequest: "pre-request"
        case .postResponse: "post-response"
        }
    }
}

/// The item a script belongs to. Scripts run collection first, then folders from the outermost,
/// then the request, mirroring auth and variable inheritance.
nonisolated enum ScriptOwner: Hashable, Codable, Sendable {
    case request(UUID)
    case folder(UUID)
    case collection(UUID)

    var id: UUID {
        switch self {
        case .request(let id), .folder(let id), .collection(let id): id
        }
    }

    /// The same item as a `Level`.
    var level: Level {
        switch self {
        case .request(let id): .request(id)
        case .folder(let id): .folder(id)
        case .collection(let id): .collection(id)
        }
    }

    var kindLabel: String {
        switch self {
        case .request: "Request"
        case .folder: "Folder"
        case .collection: "Collection"
        }
    }

    /// A stable key for poisoning and source URLs, such as `folder/3F2…`.
    var storageKey: String {
        switch self {
        case .request(let id): "request/\(id.uuidString)"
        case .folder(let id): "folder/\(id.uuidString)"
        case .collection(let id): "collection/\(id.uuidString)"
        }
    }

    private enum CodingKeys: String, CodingKey {
        case kind, id
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let id = try container.decode(UUID.self, forKey: .id)
        switch try container.decode(String.self, forKey: .kind) {
        case "folder": self = .folder(id)
        case "collection": self = .collection(id)
        default: self = .request(id)
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .request: try container.encode("request", forKey: .kind)
        case .folder: try container.encode("folder", forKey: .kind)
        case .collection: try container.encode("collection", forKey: .kind)
        }
        try container.encode(id, forKey: .id)
    }
}

/// The JavaScript a request, folder or collection runs before sending and after the response.
nonisolated struct ScriptSet: Codable, Hashable, Sendable {
    var preRequest: String
    var postResponse: String
    /// The Scripts tab's Enabled switch, for both phases: the user's own on/off switch, kept in the
    /// workspace folder. Whether a script may run on this Mac at all is `ScriptApprovals`.
    var isEnabled: Bool

    init(preRequest: String = "", postResponse: String = "", isEnabled: Bool = true) {
        self.preRequest = preRequest
        self.postResponse = postResponse
        self.isEnabled = isEnabled
    }

    /// No script text. A set without any is left out of the JSON whether or not it's enabled.
    var isEmpty: Bool {
        preRequest.isEmpty && postResponse.isEmpty
    }

    func source(for phase: ScriptPhase) -> String {
        switch phase {
        case .preRequest: preRequest
        case .postResponse: postResponse
        }
    }

    mutating func setSource(_ source: String, for phase: ScriptPhase) {
        switch phase {
        case .preRequest: preRequest = source
        case .postResponse: postResponse = source
        }
    }

    /// Whether the phase has anything other than whitespace to run.
    func hasRunnableScript(_ phase: ScriptPhase) -> Bool {
        !source(for: phase).allSatisfy(\.isWhitespace)
    }

    var hasRunnableScript: Bool {
        ScriptPhase.allCases.contains { hasRunnableScript($0) }
    }

    /// Whether the phase runs: there's a script and the switch is on.
    func runs(_ phase: ScriptPhase) -> Bool {
        isEnabled && hasRunnableScript(phase)
    }

    // Empty fields are left out of the JSON, missing ones decode as empty, and `enabled` is only
    // written when it's off.

    private enum CodingKeys: String, CodingKey {
        case preRequest, postResponse, enabled
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        preRequest = try container.decodeIfPresent(String.self, forKey: .preRequest) ?? ""
        postResponse = try container.decodeIfPresent(String.self, forKey: .postResponse) ?? ""
        isEnabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        if !preRequest.isEmpty { try container.encode(preRequest, forKey: .preRequest) }
        if !postResponse.isEmpty { try container.encode(postResponse, forKey: .postResponse) }
        if !isEnabled { try container.encode(false, forKey: .enabled) }
    }
}
