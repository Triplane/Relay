import Foundation

/// Which spec URLs a collection may link to. `source.url` is written to `collection.json`, which is
/// often committed, so a URL carrying credentials (a user name or password, or a query parameter
/// whose name usually holds a secret, `SensitiveNames`) is never linked. Pure.
nonisolated enum SpecURLPolicy {
    enum Refusal: Error, Hashable, Sendable {
        /// Not an absolute http or https URL with a host.
        case notHTTP
        case holdsCredentials

        var message: String {
            switch self {
            case .notHTTP: "Enter an http or https URL."
            case .holdsCredentials: "This URL holds credentials. Use one without them."
            }
        }
    }

    /// The URL as a collection keeps it (without its fragment), or why it can't be linked.
    static func linkableURL(_ text: String) -> Result<String, Refusal> {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = components.host, !host.isEmpty else {
            return .failure(.notHTTP)
        }
        if components.user != nil || components.password != nil {
            return .failure(.holdsCredentials)
        }
        if components.queryItems?.contains(where: { SensitiveNames.contains($0.name) }) == true {
            return .failure(.holdsCredentials)
        }
        components.fragment = nil
        guard let url = components.string else { return .failure(.notHTTP) }
        return .success(url)
    }

    /// The URL a collection imported from `url` links to: nil for a file, or for a URL that can't
    /// be linked.
    static func link(for url: URL?) -> String? {
        guard let url, !url.isFileURL, case .success(let linked) = linkableURL(url.absoluteString) else { return nil }
        return linked
    }

    /// Whether `url` was downloaded but can't be linked, which the import warns about.
    static func isRefusedRemoteURL(_ url: URL?) -> Bool {
        guard let url, let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return false }
        return link(for: url) == nil
    }
}
