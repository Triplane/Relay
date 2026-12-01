import Foundation

/// A place settings can be set and inherited from: a request, a folder, a collection, a workspace
/// or globals. Auth, request settings, scripts, variables and certificates are each set at some of
/// these (`LevelProperty`).
nonisolated enum Level: Hashable, Codable, Sendable {
    case request(UUID)
    case folder(UUID)
    case collection(UUID)
    case workspace(UUID)
    case globals

    var source: EffectiveAuth.Source {
        switch self {
        case .request: .request
        case .folder: .folder
        case .collection: .collection
        case .workspace: .workspace
        case .globals: .global
        }
    }

    /// `kind:uuid`, or `globals`, for keys in stored files.
    var storageKey: String {
        switch self {
        case .request(let id): "request:\(id.uuidString)"
        case .folder(let id): "folder:\(id.uuidString)"
        case .collection(let id): "collection:\(id.uuidString)"
        case .workspace(let id): "workspace:\(id.uuidString)"
        case .globals: "globals"
        }
    }

    init?(storageKey: String) {
        if storageKey == "globals" {
            self = .globals
            return
        }
        let parts = storageKey.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2, let id = UUID(uuidString: parts[1]) else { return nil }
        switch parts[0] {
        case "request": self = .request(id)
        case "folder": self = .folder(id)
        case "collection": self = .collection(id)
        case "workspace": self = .workspace(id)
        default: return nil
        }
    }
}

/// One level of the chain an item inherits auth through.
nonisolated struct AuthInheritanceLevel: Hashable, Sendable {
    var owner: Level
    /// The workspace, collection or folder's name; empty for globals and requests.
    var name: String
    var policy: AuthPolicy
    /// A collection's icon and color, for showing it as the sidebar does.
    var iconName: String? = nil
    var colorName: String? = nil

    var source: EffectiveAuth.Source { owner.source }
}

nonisolated extension Array where Element == AuthInheritanceLevel {
    /// The auth these levels (outermost first) produce: the innermost level that doesn't inherit
    /// decides. Globals can't inherit, so `.inherit` there means no auth.
    var effectiveAuth: EffectiveAuth {
        for level in reversed() {
            switch level.policy {
            case .inherit:
                continue
            case .none:
                return EffectiveAuth(auth: .none, source: .none, owner: level.owner)
            case .custom(let auth):
                return EffectiveAuth(auth: auth, source: auth == .none ? .none : level.source, owner: level.owner)
            }
        }
        return EffectiveAuth(auth: .none, source: .none)
    }
}

/// What the inheritance view shows: the levels an item inherits through, outermost first and ending
/// with the item itself, and the level its inherited auth is read from.
nonisolated struct AuthInheritanceContext: Hashable, Sendable {
    var levels: [AuthInheritanceLevel]
    /// The level the inherited auth comes from, which may be one that turns auth off.
    var activeOwner: Level

    init(levels: [AuthInheritanceLevel]) {
        self.levels = levels
        self.activeOwner = Array(levels.dropLast()).effectiveAuth.owner ?? .globals
    }

    var activeLevel: AuthInheritanceLevel? {
        levels.first { $0.owner == activeOwner }
    }
}
