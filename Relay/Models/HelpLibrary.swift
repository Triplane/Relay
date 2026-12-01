import Foundation

/// The content of the Help window, generated from the docs site's pages by
/// `Docs/build-help.mjs` (`relay-help.json`).
nonisolated struct HelpLibrary: Decodable, Sendable {
    /// A run of sidebar rows, under a heading unless it's the first.
    struct Section: Decodable, Sendable, Identifiable {
        let title: String?
        let items: [Item]

        var id: String { title ?? "" }
    }

    /// A sidebar row. A row with children is a folder whose own page is its index.
    struct Item: Decodable, Sendable, Identifiable {
        let title: String
        let page: String
        let children: [Item]?

        var id: String { page }
    }

    struct Page: Decodable, Sendable, Identifiable {
        let id: String
        let title: String
        let description: String
        let headings: [String]
        /// The page's text, for search.
        let text: String
        /// An HTML fragment; `HelpDocument` wraps it in a document.
        let html: String
    }

    /// The hash of the sources this was built from, which `HelpLibraryTests` checks.
    let sourceHash: String
    let sections: [Section]
    /// Every page, in reading order.
    let pages: [Page]

    private let pagesByID: [String: Page]

    private enum CodingKeys: String, CodingKey {
        case sourceHash, sections, pages
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let pages = try container.decode([Page].self, forKey: .pages)
        self.init(
            sourceHash: try container.decode(String.self, forKey: .sourceHash),
            sections: try container.decode([Section].self, forKey: .sections),
            pages: pages
        )
    }

    init(sourceHash: String = "", sections: [Section], pages: [Page]) {
        self.sourceHash = sourceHash
        self.sections = sections
        self.pages = pages
        pagesByID = Dictionary(pages.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// The app's library, or nil if the resource is missing or doesn't decode.
    static let bundled: HelpLibrary? = {
        guard let url = Bundle.main.url(forResource: "relay-help", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(HelpLibrary.self, from: data)
    }()

    func page(id: String) -> Page? {
        pagesByID[id]
    }

    /// The rows above `pageID`, outermost first, and the row itself when it's a folder: the rows
    /// that have to be expanded to show it.
    func rowsToExpand(for pageID: String) -> [String] {
        for section in sections {
            if let path = Self.path(to: pageID, in: section.items) { return path }
        }
        return []
    }

    private static func path(to pageID: String, in items: [Item]) -> [String]? {
        for item in items {
            if item.page == pageID { return item.children == nil ? [] : [item.page] }
            if let path = path(to: pageID, in: item.children ?? []) { return [item.page] + path }
        }
        return nil
    }
}
