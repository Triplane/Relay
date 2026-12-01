import CryptoKit
import Foundation
import Observation

/// The scripts the user has allowed to run on this Mac, kept in `script-approvals.json`.
///
/// Scripts in a workspace folder can come from someone else (a pull, a teammate's clone), so
/// whether one runs is decided here, not in the folder. A level runs only if its current source is
/// approved: an entry is the owner (`ScriptOwner.storageKey`), the phase and the SHA-256 of the
/// source. (`hashValue` won't do: it's randomised per process.) Editing a script in Relay approves
/// what's typed; anything that arrived another way (a reload, an import, MCP) waits for Allow.
///
/// Each owner and phase keeps its last few approved sources, so switching between git branches
/// doesn't ask again for a script already allowed. Typing replaces the source it approved last
/// rather than adding one per keystroke.
@Observable
final class ScriptApprovals {
    static let sourcesPerKey = 16

    /// Approved digests by `key(owner:phase:)`, newest last.
    private(set) var approved: [String: [String]] = [:]
    /// The digest each key's last edit approved this session, which the next edit replaces.
    @ObservationIgnored private var lastEdited: [String: String] = [:]

    nonisolated static func key(owner: ScriptOwner, phase: ScriptPhase) -> String {
        "\(owner.storageKey)/\(phase.rawValue)"
    }

    nonisolated static func digest(_ source: String) -> String {
        SHA256.hash(data: Data(source.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    func isApproved(_ source: String, owner: ScriptOwner, phase: ScriptPhase) -> Bool {
        approved[Self.key(owner: owner, phase: phase)]?.contains(Self.digest(source)) == true
    }

    /// Approves a source. An edit replaces the source the previous edit approved.
    func approve(_ source: String, owner: ScriptOwner, phase: ScriptPhase, byEditing: Bool = false) {
        let key = Self.key(owner: owner, phase: phase)
        let digest = Self.digest(source)
        var list = approved[key] ?? []
        if byEditing, let previous = lastEdited[key], previous != digest {
            list.removeAll { $0 == previous }
        }
        guard list.last != digest else {
            if byEditing { lastEdited[key] = digest }
            return
        }
        list.removeAll { $0 == digest }
        list.append(digest)
        if list.count > Self.sourcesPerKey { list.removeFirst(list.count - Self.sourcesPerKey) }
        approved[key] = list
        lastEdited[key] = byEditing ? digest : nil
    }

    var persisted: [String: [String]] { approved }

    func load(_ entries: [String: [String]]) {
        approved = entries
        lastEdited = [:]
    }

    /// Drops entries whose owner no longer exists.
    func prune(keepingOwners owners: Set<String>) {
        let pruned = approved.filter { key, _ in
            guard let slash = key.lastIndex(of: "/") else { return false }
            return owners.contains(String(key[..<slash]))
        }
        if pruned != approved { approved = pruned }
    }
}
