import AppKit

/// Turns the Help window's `relay-help://help/<page>` URLs into what its web view loads. Pages link to
/// each other by id and to the stylesheet by name, so relative links resolve against these URLs.
nonisolated enum HelpDocument {
    static let scheme = "relay-help"
    private static let host = "help"
    private static let stylesheetName = "relay-help.css"

    struct Resource: Equatable {
        let data: Data
        let mimeType: String
    }

    static func url(forPage id: String) -> URL? {
        var components = URLComponents()
        components.scheme = scheme
        components.host = host
        components.path = "/\(id)"
        return components.url
    }

    /// The page a URL shows, or nil for anything that isn't a page's URL.
    static func pageID(from url: URL) -> String? {
        guard url.scheme == scheme, url.host == host else { return nil }
        let id = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return id.isEmpty || id == stylesheetName ? nil : id
    }

    /// What to serve for a URL, or nil when there's nothing there.
    static func resource(for url: URL, in library: HelpLibrary, stylesheet: Data?) -> Resource? {
        guard url.scheme == scheme, url.host == host else { return nil }
        if url.lastPathComponent == stylesheetName {
            return stylesheet.map { Resource(data: $0, mimeType: "text/css") }
        }
        guard let id = pageID(from: url), let page = library.page(id: id) else { return nil }
        return Resource(data: Data(html(for: page).utf8), mimeType: "text/html")
    }

    /// The page's background color, `--background` in `relay-help.css`.
    static func pageBackground(isDark: Bool) -> NSColor {
        isDark
            ? NSColor(srgbRed: 0x1E / 255, green: 0x1E / 255, blue: 0x1E / 255, alpha: 1)
            : NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
    }

    /// The bundled stylesheet.
    static let bundledStylesheet: Data? = Bundle.main
        .url(forResource: "relay-help", withExtension: "css")
        .flatMap { try? Data(contentsOf: $0) }

    /// A complete document. Pages come from the app's own bundle, and the policy keeps them that way:
    /// nothing loads from the network. Inline styles carry the code colors.
    static func html(for page: HelpLibrary.Page) -> String {
        """
        <!doctype html>
        <html lang="en">
        <head>
        <meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src \(scheme): 'unsafe-inline'">
        <meta name="color-scheme" content="light dark">
        <title>\(escaped(page.title))</title>
        <link rel="stylesheet" href="\(stylesheetName)">
        </head>
        <body>
        \(page.html)
        </body>
        </html>
        """
    }

    private static func escaped(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }
}
