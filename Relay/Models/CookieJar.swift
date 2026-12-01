import Foundation

/// A per-workspace collection of cookies plus the workspace's automatic-cookie toggle.
/// Stored separately from the `Workspace` (in its own file) because cookies churn on
/// every response and embedding them would force a full workspace rewrite each time.
nonisolated struct CookieJar: Codable, Hashable, Sendable {
    var workspaceId: UUID
    /// Whether Relay automatically captures `Set-Cookie` and re-sends matching cookies
    /// for this workspace. Defaults to `true` (on by default).
    var enabled: Bool
    var cookies: [StoredCookie]

    init(workspaceId: UUID, enabled: Bool = true, cookies: [StoredCookie] = []) {
        self.workspaceId = workspaceId
        self.enabled = enabled
        self.cookies = cookies
    }

    private enum CodingKeys: String, CodingKey {
        case workspaceId, enabled, cookies
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.workspaceId = try container.decode(UUID.self, forKey: .workspaceId)
        self.enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        self.cookies = try container.decodeIfPresent([StoredCookie].self, forKey: .cookies) ?? []
    }

    // MARK: - Mutation

    /// Upsert incoming cookies by their RFC 6265 identity `(domain, path, name)`.
    /// A past-dated incoming cookie is treated as a deletion. Existing entries keep
    /// their stable `id`/`createdAt` so the UI and equality stay stable across captures.
    mutating func merge(_ incoming: [StoredCookie]) {
        for cookie in incoming {
            let matchIndex = cookies.firstIndex {
                $0.domain == cookie.domain && $0.path == cookie.path && $0.name == cookie.name
            }
            if cookie.isExpired {
                if let matchIndex { cookies.remove(at: matchIndex) }
            } else if let matchIndex {
                var updated = cookie
                updated.id = cookies[matchIndex].id
                updated.createdAt = cookies[matchIndex].createdAt
                cookies[matchIndex] = updated
            } else {
                cookies.append(cookie)
            }
        }
    }

    mutating func pruneExpired() {
        cookies.removeAll { $0.isExpired }
    }

    // MARK: - Matching

    /// Whether the request already carries an explicit (enabled) `Cookie` header. When it
    /// does, the jar must not inject — the user's manual header wins (Postman parity).
    func hasManualCookieHeader(_ request: HTTPRequestModel) -> Bool {
        request.headers.contains {
            $0.enabled && $0.key.caseInsensitiveCompare("Cookie") == .orderedSame
        }
    }
}
