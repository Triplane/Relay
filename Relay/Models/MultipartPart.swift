import Foundation

nonisolated struct MultipartPart: Codable, Identifiable, Hashable, Sendable {
    var id: UUID
    var name: String
    /// The text value, or for a file part the file's path (a plain path or a `file://` URL).
    var value: String
    var isFile: Bool
    /// Disabled parts stay in the editor but are left out when the request is sent or exported.
    var enabled: Bool
    var fileName: String?
    var contentType: String?
    /// A security-scoped bookmark for a file chosen with the open panel. The sandbox only grants
    /// access to user-selected files for the session, so this is what lets the file be read again
    /// after a relaunch. `nil` for typed paths and for parts saved before bookmarks existed.
    var bookmark: Data?

    init(
        id: UUID = UUID(),
        name: String = "",
        value: String = "",
        isFile: Bool = false,
        enabled: Bool = true,
        fileName: String? = nil,
        contentType: String? = nil,
        bookmark: Data? = nil
    ) {
        self.id = id
        self.name = name
        self.value = value
        self.isFile = isFile
        self.enabled = enabled
        self.fileName = fileName
        self.contentType = contentType
        self.bookmark = bookmark
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, value, isFile, enabled, fileName, contentType, bookmark
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(UUID.self, forKey: .id)
        self.name = try container.decode(String.self, forKey: .name)
        self.value = try container.decode(String.self, forKey: .value)
        self.isFile = try container.decode(Bool.self, forKey: .isFile)
        // Backward compatibility: parts saved before parts could be disabled have no `enabled`.
        self.enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        self.fileName = try container.decodeIfPresent(String.self, forKey: .fileName)
        self.contentType = try container.decodeIfPresent(String.self, forKey: .contentType)
        self.bookmark = try container.decodeIfPresent(Data.self, forKey: .bookmark)
    }
}

nonisolated extension MultipartPart {
    /// The file a file part points at. `value` is normally a plain path (what the open panel and
    /// the MCP tools store), but a `file://` URL is accepted too.
    var fileURL: URL? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("file://") {
            return URL(string: trimmed)
        }
        return URL(fileURLWithPath: (trimmed as NSString).expandingTildeInPath)
    }

    /// Reads a file part's contents, going through its security-scoped bookmark when it has one.
    func readFileData() throws -> Data {
        if let bookmark {
            var isStale = false
            if let url = try? URL(
                resolvingBookmarkData: bookmark,
                options: .withSecurityScope,
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            ) {
                let isAccessing = url.startAccessingSecurityScopedResource()
                defer {
                    if isAccessing { url.stopAccessingSecurityScopedResource() }
                }
                if let data = try? Data(contentsOf: url) {
                    return data
                }
            }
        }

        guard let fileURL else { throw CocoaError(.fileNoSuchFile) }
        return try Data(contentsOf: fileURL)
    }

    /// A bookmark for a file the user just chose, or `nil` if one can't be made.
    static func securityScopedBookmark(for url: URL) -> Data? {
        try? url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
    }
}
