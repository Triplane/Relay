import Foundation

/// A workspace kept in a folder the user chose, as `app-state.json` remembers it. A workspace
/// without one is Relay-stored.
nonisolated struct WorkspaceFolderRecord: Codable, Hashable, Sendable {
    /// A security-scoped bookmark to the folder.
    var bookmark: Data
    /// Where the folder was when last seen, to show while it can't be found.
    var path: String
    /// The workspace's name when last seen, for the same reason.
    var name: String
}

/// Where a workspace lives, for the Storage section and MCP.
nonisolated enum WorkspaceLocation: Hashable, Sendable {
    case relay
    case folder(path: String)

    var isFolder: Bool {
        if case .folder = self { return true }
        return false
    }
}

/// Makes and resolves the bookmarks that keep access to workspace folders across launches. Tests
/// use `PathBookmarks`, since a security-scoped bookmark needs a folder the user picked.
nonisolated protocol WorkspaceBookmarking: Sendable {
    func bookmark(for url: URL) throws -> Data
    /// The bookmarked folder, and whether the bookmark should be made again.
    func resolve(_ bookmark: Data) throws -> (url: URL, isStale: Bool)
    func startAccessing(_ url: URL) -> Bool
    func stopAccessing(_ url: URL)
}

nonisolated struct SecurityScopedBookmarks: WorkspaceBookmarking {
    func bookmark(for url: URL) throws -> Data {
        try url.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    func resolve(_ bookmark: Data) throws -> (url: URL, isStale: Bool) {
        var isStale = false
        let url = try URL(resolvingBookmarkData: bookmark, options: [.withSecurityScope], relativeTo: nil, bookmarkDataIsStale: &isStale)
        return (url, isStale)
    }

    func startAccessing(_ url: URL) -> Bool {
        url.startAccessingSecurityScopedResource()
    }

    func stopAccessing(_ url: URL) {
        url.stopAccessingSecurityScopedResource()
    }
}

/// Bookmarks that are just the folder's path: for tests, whose folders are always reachable.
nonisolated struct PathBookmarks: WorkspaceBookmarking {
    struct Missing: Error {}

    func bookmark(for url: URL) throws -> Data {
        Data(url.standardizedFileURL.path.utf8)
    }

    func resolve(_ bookmark: Data) throws -> (url: URL, isStale: Bool) {
        let path = String(decoding: bookmark, as: UTF8.self)
        guard FileManager.default.fileExists(atPath: path) else { throw Missing() }
        return (URL(fileURLWithPath: path, isDirectory: true), false)
    }

    func startAccessing(_ url: URL) -> Bool { true }
    func stopAccessing(_ url: URL) {}
}

nonisolated extension URL {
    /// Whether this file URL is `other` or inside it, comparing resolved paths.
    func isSameOrInside(_ other: URL) -> Bool {
        let path = standardizedFileURL.resolvingSymlinksInPath().path
        let otherPath = other.standardizedFileURL.resolvingSymlinksInPath().path
        return path == otherPath || path.hasPrefix(otherPath.hasSuffix("/") ? otherPath : otherPath + "/")
    }
}
