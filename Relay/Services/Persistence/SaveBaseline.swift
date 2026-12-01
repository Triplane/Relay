import Foundation

/// What the last successful save wrote, so the next save writes only what changed since. Each
/// entry is recorded after its own write succeeds and dropped when its file is deleted, so a
/// failed write is retried and anything restored later (by undo, say) is written again.
///
/// Changes are found by comparing models, not by marking them dirty where they're made: a
/// mutation that forgets to mark would be lost, a comparison can't miss one. Comparing values
/// costs far less than projecting and encoding them, and drafts are re-sealed with fresh nonces on
/// every write, so their bytes can't tell an edit from a rewrite.
struct SaveBaseline {
    /// What a workspace save depends on: the workspace, its requests in tree order, and where and
    /// from which load it's written.
    struct WorkspaceState: Equatable {
        var workspace: Workspace
        var requests: [HTTPRequestModel]
        var root: URL
        var isRelayStored: Bool
        var generation: Int
    }

    var workspaces: [UUID: WorkspaceState] = [:]
    var drafts: [UUID: HTTPRequestModel] = [:]
    var cookieJars: [UUID: CookieJar] = [:]
    var appState: StorageService.PersistedAppState?
    var globals: GlobalSettings?
    var oauth2Tokens: [StoredOAuth2Token]?
    var scriptApprovals: [String: [String]]?
}
