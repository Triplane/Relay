import Foundation

/// Searches help pages. Every word has to appear somewhere in a page, and pages rank by where the
/// words appear, then in reading order. Runs off the main actor for the Help menu's search field.
nonisolated enum HelpSearch {
    private enum Score {
        static let exactTitle = 1000
        static let titlePrefix = 200
        static let title = 100
        static let heading = 30
        static let description = 20
        static let text = 1
    }

    static func results(for query: String, in library: HelpLibrary, limit: Int = 50) -> [HelpLibrary.Page] {
        let folded = fold(query)
        let words = folded.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return [] }

        let scored = library.pages.enumerated().compactMap { index, page -> (page: HelpLibrary.Page, score: Int, index: Int)? in
            score(page, words: words, query: folded).map { (page, $0, index) }
        }
        return scored
            .sorted { $0.score != $1.score ? $0.score > $1.score : $0.index < $1.index }
            .prefix(limit)
            .map(\.page)
    }

    private static func score(_ page: HelpLibrary.Page, words: [String], query: String) -> Int? {
        let title = fold(page.title)
        let description = fold(page.description)
        let headings = page.headings.map(fold)
        let text = fold(page.text)

        var total = title == query.trimmingCharacters(in: .whitespaces) ? Score.exactTitle : 0
        for word in words {
            var wordScore = 0
            if title.contains(word) { wordScore += title.hasPrefix(word) ? Score.titlePrefix : Score.title }
            if headings.contains(where: { $0.contains(word) }) { wordScore += Score.heading }
            if description.contains(word) { wordScore += Score.description }
            if text.contains(word) { wordScore += Score.text }
            guard wordScore > 0 else { return nil }
            total += wordScore
        }
        return total
    }

    private static func fold(_ string: String) -> String {
        string.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }
}
