import AppKit
import Testing
@testable import Relay

struct TextSearchTests {
    @Test func matchesIgnoreCase() throws {
        let text = #"{"id": 1, "ID": 2, "paid": true}"#
        let result = try #require(TextSearch.matches(of: "id", in: text))
        #expect(result.ranges.map { (text as NSString).substring(with: $0) } == ["id", "ID", "id"])
        #expect(result.ranges.map(\.location) == result.ranges.map(\.location).sorted())
        #expect(!result.isTruncated)
    }

    @Test func matchesDontOverlap() throws {
        let result = try #require(TextSearch.matches(of: "aa", in: "aaaaa"))
        #expect(result.ranges == [NSRange(location: 0, length: 2), NSRange(location: 2, length: 2)])
    }

    @Test func emptyQueryOrTextMatchesNothing() {
        #expect(TextSearch.matches(of: "", in: "anything") == .empty)
        #expect(TextSearch.matches(of: "x", in: "") == .empty)
        #expect(TextSearch.matches(of: "missing", in: "nothing here") == .empty)
    }

    @Test func rangesAreUTF16() throws {
        let text = "😀 name 😀 Name"
        let result = try #require(TextSearch.matches(of: "name", in: text))
        let ns = text as NSString
        #expect(result.ranges.map { ns.substring(with: $0) } == ["name", "Name"])
    }

    @Test func matchingStopsAtTheLimit() throws {
        let result = try #require(TextSearch.matches(of: "x", in: String(repeating: "x", count: 10), limit: 4))
        #expect(result.ranges.count == 4)
        #expect(result.isTruncated)

        let exact = try #require(TextSearch.matches(of: "x", in: "xxxx", limit: 4))
        #expect(exact.ranges.count == 4)
        #expect(!exact.isTruncated)
    }

    @Test func indexAtOrAfterWrapsRound() {
        let ranges = [0, 10, 20].map { NSRange(location: $0, length: 2) }
        #expect(TextSearch.index(in: ranges, atOrAfter: 0) == 0)
        #expect(TextSearch.index(in: ranges, atOrAfter: 5) == 1)
        #expect(TextSearch.index(in: ranges, atOrAfter: 10) == 1)
        #expect(TextSearch.index(in: ranges, atOrAfter: 20) == 2)
        #expect(TextSearch.index(in: ranges, atOrAfter: 21) == 0)
        #expect(TextSearch.index(in: [], atOrAfter: 0) == nil)
    }

    @Test func status() {
        #expect(TextSearch.status(matchCount: 0, isTruncated: false, currentIndex: nil) == "No Matches")
        #expect(TextSearch.status(matchCount: 12, isTruncated: false, currentIndex: 2) == "3 of 12")
        #expect(TextSearch.status(matchCount: 10_000, isTruncated: true, currentIndex: 0) == "1 of \(10_000.formatted())+")
    }
}

@MainActor
struct CodeSearchTests {
    /// A read-only code view in a window, showing `text`.
    private func container(_ text: String) -> (CodeEditorContainerView, NSWindow) {
        let container = CodeEditorContainerView()
        container.textView.isEditable = false
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 200),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = container
        container.textView.textStorage?.setAttributedString(SyntaxHighlighter.plain(text))
        container.layoutSubtreeIfNeeded()
        return (container, window)
    }

    private func temporaryBackground(in container: CodeEditorContainerView, at index: Int) -> NSColor? {
        container.textView.layoutManager?.temporaryAttribute(.backgroundColor, atCharacterIndex: index, effectiveRange: nil) as? NSColor
    }

    /// How long to wait for a search off the main actor; generous, since other suites can keep
    /// the thread pool busy for seconds.
    private static let searchTimeout: TimeInterval = 30

    /// Waits for the search's matches to land, which they always do asynchronously.
    private func waitForSearch(_ search: CodeSearch, query: String) async -> Bool {
        let deadline = Date().addingTimeInterval(Self.searchTimeout)
        while search.searchedQuery != query {
            if Date() > deadline { return false }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return true
    }

    @Test func marksMatchesAndTheCurrentOneMoreStrongly() {
        let (container, window) = container("one two one two one")
        defer { window.close() }
        let matches = [0, 8, 16].map { NSRange(location: $0, length: 3) }

        container.showSearchMatches(matches, current: 1)
        #expect(temporaryBackground(in: container, at: 0) == CodeEditorContainerView.searchMatchColor)
        #expect(temporaryBackground(in: container, at: 8) == CodeEditorContainerView.currentSearchMatchColor)
        #expect(temporaryBackground(in: container, at: 4) == nil)

        container.setCurrentSearchMatch(2)
        #expect(temporaryBackground(in: container, at: 8) == CodeEditorContainerView.searchMatchColor)
        #expect(temporaryBackground(in: container, at: 16) == CodeEditorContainerView.currentSearchMatchColor)
        let layoutManager = container.textView.layoutManager
        #expect(layoutManager?.temporaryAttribute(.foregroundColor, atCharacterIndex: 8, effectiveRange: nil) == nil)

        container.showSearchMatches([], current: nil)
        #expect(temporaryBackground(in: container, at: 16) == nil)
        #expect(layoutManager?.temporaryAttribute(.foregroundColor, atCharacterIndex: 16, effectiveRange: nil) == nil)
    }

    @Test func marksSurviveRecoloring() throws {
        let text = #"{"name": "relay"}"#
        let (container, window) = container(text)
        defer { window.close() }
        container.showSearchMatches([NSRange(location: 10, length: 5)], current: 0)

        // An appearance change recolors the same text in place.
        let recolored = try #require(SyntaxHighlighter.shared.highlight(text, language: .json, appearance: .dark))
        CodeEditorView.Coordinator.apply(recolored, to: container.textView)
        #expect(temporaryBackground(in: container, at: 10) == CodeEditorContainerView.currentSearchMatchColor)
    }

    @Test func searchesStepsAndDismisses() async throws {
        let (container, window) = container("alpha beta Alpha gamma ALPHA")
        defer { window.close() }
        let search = CodeSearch()
        search.attach(container)

        search.present()
        #expect(search.isPresented)
        #expect(search.focusRequest)
        search.query = "alpha"
        #expect(await waitForSearch(search, query: "alpha"))
        #expect(search.matchCount == 3)
        #expect(search.currentIndex == 0)
        #expect(search.status == "1 of 3")
        #expect(container.searchMatches.count == 3)

        search.next()
        search.next()
        #expect(search.currentIndex == 2)
        search.next()
        #expect(search.currentIndex == 0)
        search.previous()
        #expect(search.currentIndex == 2)
        #expect(container.currentSearchMatch == 2)

        // Narrowing the query keeps to the match the reader was on.
        search.query = "alpha"
        search.query = "ALPHA"
        #expect(await waitForSearch(search, query: "ALPHA"))
        #expect(search.currentIndex == 2)

        search.dismiss()
        #expect(!search.isPresented)
        #expect(search.status == nil)
        #expect(container.searchMatches.isEmpty)
        #expect(container.textView.selectedRange() == NSRange(location: 23, length: 5))
        // The query stays for the next time the field opens.
        #expect(search.query == "ALPHA")
    }

    @Test func searchesAgainWhenTheTextChanges() async throws {
        let (container, window) = container("one match")
        defer { window.close() }
        let search = CodeSearch()
        search.attach(container)
        search.present()
        search.query = "match"
        #expect(await waitForSearch(search, query: "match"))
        #expect(search.matchCount == 1)

        container.textView.textStorage?.setAttributedString(SyntaxHighlighter.plain("match, match, match"))
        search.textDidChange()
        let deadline = Date().addingTimeInterval(Self.searchTimeout)
        while search.matchCount != 3, Date() < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(search.matchCount == 3)
        #expect(container.searchMatches.count == 3)
    }

    @Test func nothingIsMarkedWhileTheFieldIsHidden() async throws {
        let (container, window) = container("hidden hidden")
        defer { window.close() }
        let search = CodeSearch()
        search.attach(container)
        search.query = "hidden"
        try? await Task.sleep(for: .milliseconds(100))
        #expect(search.matchCount == 0)
        #expect(container.searchMatches.isEmpty)

        search.present()
        #expect(await waitForSearch(search, query: "hidden"))
        #expect(search.matchCount == 2)
    }
}
