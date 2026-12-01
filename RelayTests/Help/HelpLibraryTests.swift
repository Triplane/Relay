import AppKit
import CryptoKit
import Foundation
import Testing
import WebKit
@testable import Relay

/// The Help window's content is generated from the docs' pages in `Docs/` and committed. These catch a
/// page that was edited without rebuilding it, and check the content and how it's served.
struct HelpLibraryTests {
    private static let repository = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    private static let root = repository.appendingPathComponent("Docs")
    private static let docs = root.appendingPathComponent("content")

    private func bundled() throws -> HelpLibrary {
        try #require(HelpLibrary.bundled)
    }

    /// Files under `directory` as `/`-separated paths relative to it, without hidden files.
    private static func files(under directory: URL) throws -> [String] {
        let enumerator = try #require(FileManager.default.enumerator(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ))
        let prefix = directory.resolvingSymlinksInPath().path + "/"
        return try enumerator.compactMap { item -> String? in
            let url = try #require(item as? URL).resolvingSymlinksInPath()
            guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { return nil }
            return String(url.path.dropFirst(prefix.count))
        }
    }

    private static func allItems(in items: [HelpLibrary.Item]) -> [HelpLibrary.Item] {
        items.flatMap { [$0] + allItems(in: $0.children ?? []) }
    }

    // MARK: Generated content

    /// Mirrors `hashInputs` in `Docs/build-help.mjs`.
    @Test func libraryMatchesItsSources() throws {
        var paths = try Self.files(under: Self.docs).map { "content/\($0)" }
        paths.append("build-help.mjs")
        paths.sort { Array($0.utf8).lexicographicallyPrecedes(Array($1.utf8)) }

        var hash = SHA256()
        for path in paths {
            hash.update(data: Data(path.utf8))
            hash.update(data: Data([0]))
            hash.update(data: try Data(contentsOf: Self.root.appendingPathComponent(path)))
            hash.update(data: Data([0]))
        }
        let digest = hash.finalize().map { String(format: "%02x", $0) }.joined()
        #expect(digest == (try bundled().sourceHash), "relay-help.json is out of date; rebuild with `npm run build:help` in Docs")
    }

    @Test func everyDocsPageIsInTheLibrary() throws {
        let expected = try Self.files(under: Self.docs)
            .filter { $0.hasSuffix(".mdx") }
            .map { source -> String in
                var parts = String(source.dropLast(".mdx".count)).split(separator: "/").map(String.init)
                if parts.last == "index" { parts.removeLast() }
                return parts.isEmpty ? "index" : parts.joined(separator: "-")
            }
        #expect(try Set(expected) == Set(bundled().pages.map(\.id)))
    }

    @Test func sidebarListsEveryPageOnce() throws {
        let library = try bundled()
        let listed = library.sections.flatMap { Self.allItems(in: $0.items) }.map(\.page)
        #expect(listed.sorted() == library.pages.map(\.id).sorted())
    }

    @Test func linksBetweenPagesResolve() throws {
        let library = try bundled()
        let href = try Regex(#"href="([^"]*)""#)
        for page in library.pages {
            for match in page.html.matches(of: href) {
                let link = String(try #require(match.output[1].substring))
                if link.hasPrefix("http") || link.hasPrefix("mailto:") { continue }
                let parts = link.split(separator: "#", omittingEmptySubsequences: false).map(String.init)
                let target = parts[0].isEmpty ? page : library.page(id: parts[0])
                #expect(target != nil, "\(page.id) links to \(link)")
                if parts.count > 1, let target {
                    #expect(target.html.contains(#"id="\#(parts[1])""#), "\(page.id) links to \(link)")
                }
            }
        }
    }

    // MARK: Search

    private func page(_ id: String, title: String, description: String = "", headings: [String] = [], text: String = "") -> HelpLibrary.Page {
        HelpLibrary.Page(id: id, title: title, description: description, headings: headings, text: text, html: "")
    }

    @Test func searchRanksWhereTheWordsAppear() {
        let library = HelpLibrary(sections: [], pages: [
            page("text", title: "Other", text: "a proxy in passing"),
            page("heading", title: "Other", headings: ["Choose a proxy"]),
            page("title", title: "Routing through a proxy"),
            page("prefix", title: "Proxy settings"),
            page("exact", title: "Proxy"),
        ])
        #expect(HelpSearch.results(for: "proxy", in: library).map(\.id) == ["exact", "prefix", "title", "heading", "text"])
    }

    @Test func searchNeedsEveryWordAndIgnoresCaseAndAccents() {
        let library = HelpLibrary(sections: [], pages: [
            page("both", title: "OAuth tokens", text: "Refresh a café token"),
            page("one", title: "OAuth"),
        ])
        #expect(HelpSearch.results(for: "oauth TOKENS", in: library).map(\.id) == ["both"])
        #expect(HelpSearch.results(for: "cafe", in: library).map(\.id) == ["both"])
        #expect(HelpSearch.results(for: "   ", in: library).isEmpty)
        #expect(HelpSearch.results(for: "oauth", in: library, limit: 1).count == 1)
    }

    @Test func searchFindsRealPages() throws {
        let library = try bundled()
        #expect(HelpSearch.results(for: "proxy", in: library).first?.id == "networking-routing-requests-through-a-proxy")
        #expect(HelpSearch.results(for: "add_draft", in: library).first?.id == "reference-mcp-add_draft")
    }

    // MARK: Sidebar

    @Test func expandsTheRowsAboveAPageAndAFoldersOwnRow() throws {
        let library = try bundled()
        #expect(library.rowsToExpand(for: "reference-mcp-add_draft") == ["reference-mcp"])
        #expect(library.rowsToExpand(for: "requests") == ["requests"])
        #expect(library.rowsToExpand(for: "index").isEmpty)
        #expect(library.rowsToExpand(for: "no-such-page").isEmpty)
    }

    // MARK: Serving

    @Test func pageURLsRoundTrip() throws {
        let url = try #require(HelpDocument.url(forPage: "reference-mcp-add_draft"))
        #expect(url.absoluteString == "relay-help://help/reference-mcp-add_draft")
        #expect(HelpDocument.pageID(from: url) == "reference-mcp-add_draft")
        #expect(HelpDocument.pageID(from: try #require(URL(string: "relay-help://help/requests#overview"))) == "requests")
        #expect(HelpDocument.pageID(from: try #require(URL(string: "relay-help://help/relay-help.css"))) == nil)
        #expect(HelpDocument.pageID(from: try #require(URL(string: "https://help/requests"))) == nil)
    }

    @Test func servesPagesAndTheStylesheetOnly() throws {
        let library = HelpLibrary(sections: [], pages: [page("a", title: "A & <B>")])
        let stylesheet = Data("body{}".utf8)
        func resource(_ url: String) throws -> HelpDocument.Resource? {
            HelpDocument.resource(for: try #require(URL(string: url)), in: library, stylesheet: stylesheet)
        }
        let document = try #require(try resource("relay-help://help/a"))
        #expect(document.mimeType == "text/html")
        let html = String(decoding: document.data, as: UTF8.self)
        #expect(html.contains("<title>A &amp; &lt;B&gt;</title>"))
        #expect(html.contains("default-src 'none'"))
        #expect(try resource("relay-help://help/relay-help.css") == HelpDocument.Resource(data: stylesheet, mimeType: "text/css"))
        #expect(try resource("relay-help://help/missing") == nil)
        #expect(try resource("relay-help://other/a") == nil)
    }

    @Test func bundleHasTheStylesheet() {
        #expect(HelpDocument.bundledStylesheet != nil)
    }

    /// Scrolling past a page's edge shows this color, so it has to match the page's in both appearances.
    @Test func pageBackgroundMatchesTheStylesheet() throws {
        let css = String(decoding: try #require(HelpDocument.bundledStylesheet), as: UTF8.self)
        let darkStart = try #require(css.range(of: "prefers-color-scheme: dark"))
        func background(in text: Substring) throws -> String {
            let match = try #require(text.firstMatch(of: /--background: (#[0-9a-f]{6});/))
            return String(match.output.1)
        }
        func hex(_ color: NSColor) throws -> String {
            let rgb = try #require(color.usingColorSpace(.sRGB))
            let parts = [rgb.redComponent, rgb.greenComponent, rgb.blueComponent]
            return "#" + parts.map { String(format: "%02x", Int(($0 * 255).rounded())) }.joined()
        }
        #expect(try hex(HelpDocument.pageBackground(isDark: false)) == background(in: css[..<darkStart.lowerBound]))
        #expect(try hex(HelpDocument.pageBackground(isDark: true)) == background(in: css[darkStart.upperBound...]))
    }

    /// The color follows the window's appearance, which is Relay's setting, whatever the system's is.
    @MainActor
    @Test func overscrollFollowsTheWindowsAppearance() throws {
        let controller = HelpWebController(library: try bundled())
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 200), styleMask: [], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = controller.webView

        for (name, isDark) in [(NSAppearance.Name.darkAqua, true), (.aqua, false), (.darkAqua, true)] {
            window.appearance = NSAppearance(named: name)
            let color = try #require(controller.webView.underPageBackgroundColor.usingColorSpace(.sRGB))
            let expected = try #require(HelpDocument.pageBackground(isDark: isDark).usingColorSpace(.sRGB))
            #expect(abs(color.redComponent - expected.redComponent) < 0.01, "\(name.rawValue)")
        }
    }

    /// The real path: a web view with the scheme handler loading a bundled page.
    @MainActor
    @Test func webViewLoadsABundledPage() async throws {
        let controller = HelpWebController(library: try bundled())
        controller.show(page: "requests-adding-headers")
        #expect(controller.currentPageID == "requests-adding-headers")

        for _ in 0..<100 where controller.webView.title != "Adding headers" {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(controller.webView.title == "Adding headers")
        #expect(!controller.canGoBack)

        controller.show(page: "requests")
        for _ in 0..<100 where controller.webView.title != "Requests" {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(controller.webView.title == "Requests")
        #expect(controller.canGoBack)
    }
}
