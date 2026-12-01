import Foundation
import Testing
@testable import Relay

struct AgentSpinnerPatternTests {
    private static let cycle = 0.65

    private func opacity(_ elapsed: TimeInterval, delay: TimeInterval? = 0) -> Double {
        AgentSpinnerPattern.opacity(elapsed: elapsed, delay: delay, cycle: Self.cycle)
    }

    @Test func cellFollowsTheKeyframes() {
        #expect(abs(opacity(0) - AgentSpinnerPattern.dimOpacity) < 0.001)
        #expect(abs(opacity(Self.cycle * 0.18) - 1) < 0.001)
        #expect(abs(opacity(Self.cycle * 0.30) - 1) < 0.001)
        #expect(abs(opacity(Self.cycle * 0.42) - 1) < 0.001)
        #expect(abs(opacity(Self.cycle * 0.62) - AgentSpinnerPattern.dimOpacity) < 0.001)
        #expect(abs(opacity(Self.cycle * 0.90) - AgentSpinnerPattern.dimOpacity) < 0.001)
    }

    @Test func cellRisesAndFallsBetweenKeyframes() {
        let rising = opacity(Self.cycle * 0.09)
        let falling = opacity(Self.cycle * 0.52)
        #expect(rising > AgentSpinnerPattern.dimOpacity && rising < 1)
        #expect(falling > AgentSpinnerPattern.dimOpacity && falling < 1)
    }

    @Test func cellRepeatsEachCycle() {
        #expect(abs(opacity(0.1) - opacity(0.1 + Self.cycle * 3)) < 0.001)
    }

    @Test func cellStaysDimUntilItsDelay() {
        #expect(opacity(0.1, delay: 0.27) == AgentSpinnerPattern.dimOpacity)
        #expect(opacity(0.27 + Self.cycle * 0.3, delay: 0.27) == 1)
    }

    @Test func orbitWalksTheEdgeAndSkipsTheCenter() {
        let delays = AgentSpinnerPattern.delays.map { $0.map { Int(($0 * 1000).rounded()) } }
        #expect(delays == [
            0, 110, 220,
            770, nil, 330,
            660, 550, 440,
        ])
    }

    @Test func patternHasNineCells() {
        #expect(AgentSpinnerPattern.delays.count == 9)
    }

    @Test func reduceMotionFreezesCellsDim() {
        #expect(AgentSpinnerPattern.frozenOpacity(delay: 0.1) == AgentSpinnerPattern.dimOpacity)
        #expect(AgentSpinnerPattern.frozenOpacity(delay: nil) == AgentSpinnerPattern.unusedOpacity)
    }
}

struct AgentSpinnerTextTests {
    @Test func elapsedShowsSecondsThenMinutes() {
        #expect(AgentSpinnerText.elapsed(0) == "0.0s")
        #expect(AgentSpinnerText.elapsed(4.26) == "4.2s")
        #expect(AgentSpinnerText.elapsed(60) == "1m 0.0s")
        #expect(AgentSpinnerText.elapsed(125.5) == "2m 5.5s")
    }

    @Test func elapsedNeverRoundsUpToSixtySeconds() {
        #expect(AgentSpinnerText.elapsed(59.99) == "59.9s")
        #expect(AgentSpinnerText.elapsed(119.99) == "1m 59.9s")
    }

    @Test func elapsedTreatsAClockChangeAsZero() {
        #expect(AgentSpinnerText.elapsed(-3) == "0.0s")
    }

    @Test func shimmerSweepsPastBothEndsOfTheLabel() {
        #expect(abs(AgentSpinnerText.shimmerCenter(elapsed: 0) - -0.5) < 0.001)
        #expect(abs(AgentSpinnerText.shimmerCenter(elapsed: 0.7) - 0.5) < 0.001)
        #expect(abs(AgentSpinnerText.shimmerCenter(elapsed: 1.399) - 1.5) < 0.01)
        #expect(abs(AgentSpinnerText.shimmerCenter(elapsed: 1.4) - -0.5) < 0.001)
    }
}

struct AgentCodeHighlighterTests {
    private typealias Token = AgentCodeHighlighter.Token

    @Test func colorsStringsKeywordsAndFunctionCalls() {
        #expect(AgentCodeHighlighter.tokens(in: #"  const flavor = await getFlavor("pistachio");"#) == [
            Token(text: "  ", kind: .plain),
            Token(text: "const", kind: .keyword),
            Token(text: " flavor = ", kind: .plain),
            Token(text: "await", kind: .keyword),
            Token(text: " ", kind: .plain),
            Token(text: "getFlavor", kind: .function),
            Token(text: "(", kind: .plain),
            Token(text: "\"pistachio\"", kind: .literal),
            Token(text: ");", kind: .plain),
        ])
    }

    @Test func numbersAreLiterals() {
        #expect(AgentCodeHighlighter.tokens(in: "x < 1000.5") == [
            Token(text: "x < ", kind: .plain),
            Token(text: "1000.5", kind: .literal),
        ])
    }

    @Test func aStringKeepsItsEscapedQuotes() {
        #expect(AgentCodeHighlighter.tokens(in: #"'it\'s' + `a ${b}`"#) == [
            Token(text: #"'it\'s'"#, kind: .literal),
            Token(text: " + ", kind: .plain),
            Token(text: "`a ${b}`", kind: .literal),
        ])
    }

    @Test func keywordsInsideLongerNamesAreNotKeywords() {
        #expect(AgentCodeHighlighter.tokens(in: "constant ifs") == [Token(text: "constant ifs", kind: .plain)])
    }

    @Test func aKeywordBeforeAParenthesisIsStillAKeyword() {
        #expect(AgentCodeHighlighter.tokens(in: "if (ok)").first == Token(text: "if", kind: .keyword))
    }

    @Test func spacingBeforeTheParenthesisStillMarksACall() {
        #expect(AgentCodeHighlighter.tokens(in: "test (x)").first == Token(text: "test", kind: .function))
    }

    @Test func emptyLineHasNoTokens() {
        #expect(AgentCodeHighlighter.tokens(in: "").isEmpty)
    }
}

@MainActor
struct AgentCodeSnippetTests {
    private let rows = [
        AgentCodeDiffRow(oldLine: 3, newLine: 3, tone: .context, text: "a"),
        AgentCodeDiffRow(oldLine: 4, newLine: nil, tone: .removed, text: "b"),
        AgentCodeDiffRow(oldLine: nil, newLine: 4, tone: .added, text: "c"),
        AgentCodeDiffRow(oldLine: nil, newLine: 5, tone: .added, text: "d"),
    ]

    @Test func countsAddedAndRemovedRows() {
        let counts = AgentCodeDiffRow.counts(rows)
        #expect(counts.added == 2)
        #expect(counts.removed == 1)
    }

    @Test func removedRowsKeepTheirOldNumberAndOthersShowTheirNew() {
        #expect(rows.map(\.gutterNumber) == [3, 4, 4, 5])
    }

    @Test func rowTextJoinsItsPieces() {
        let row = AgentCodeDiffRow(oldLine: nil, newLine: 1, tone: .added, pieces: [
            .init(text: "a = "), .init(text: "1", isChanged: true), .init(text: ";"),
        ])
        #expect(row.text == "a = 1;")
    }

    @Test func linesDropOnlyTheEmptyLineAfterAFinalBreak() {
        #expect(AgentCodeBlock.lines(of: "a\nb\n") == ["a", "b"])
        #expect(AgentCodeBlock.lines(of: "a\n\nb") == ["a", "", "b"])
        #expect(AgentCodeBlock.lines(of: "") == [""])
    }

    @Test func indentationIsSplitOffTheFirstPiece() {
        let split = AgentCodeBlock.splittingIndentation([.init(text: "  \tlet a = "), .init(text: "1", isChanged: true)])
        #expect(split.columns == 6)
        #expect(split.pieces == [.init(text: "let a = "), .init(text: "1", isChanged: true)])
    }

    @Test func unindentedAndBlankLinesAreLeftAlone() {
        #expect(AgentCodeBlock.splittingIndentation([.init(text: "a  b")]).columns == 0)
        // A line of only spaces keeps them, so it still takes a line's height.
        #expect(AgentCodeBlock.splittingIndentation([.init(text: "   ")]).pieces == [.init(text: "   ")])
    }

    @Test func aChangedFirstPieceKeepsItsIndentationInsideTheHighlight() {
        let pieces: [AgentCodeDiffRow.Piece] = [.init(text: "  x", isChanged: true)]
        #expect(AgentCodeBlock.splittingIndentation(pieces).pieces == pieces)
    }
}

struct AgentHistorySearchTests {
    private static let now = Date(timeIntervalSince1970: 1_778_000_000) // A Tuesday, mid-afternoon UTC.

    private static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    private func chat(_ title: String, query: String = "", hoursAgo: Double = 0) -> AgentChatSummary {
        AgentChatSummary(AgentConversation(
            title: title,
            messages: [AgentChatMessage(content: .query(query))],
            updatedAt: Self.now.addingTimeInterval(-hoursAgo * 3_600)
        ))
    }

    private func label(daysAgo: Double) -> String {
        AgentHistorySearch.dateLabel(
            for: Self.now.addingTimeInterval(-daysAgo * 86_400),
            now: Self.now,
            calendar: Self.calendar,
            locale: Locale(identifier: "en_US")
        )
    }

    @Test func anEmptyQueryListsEverythingNewestFirst() {
        let old = chat("Old", hoursAgo: 48)
        let new = chat("New", hoursAgo: 1)
        #expect(AgentHistorySearch.results([old, new], matching: "  ").map(\.title) == ["New", "Old"])
    }

    @Test func everyWordHasToMatchTheTitleOrAMessage() {
        let chats = [
            chat("Paginate List Customers", query: "cursor please"),
            chat("Import the Stripe spec"),
        ]
        #expect(AgentHistorySearch.results(chats, matching: "customers CURSOR").map(\.title) == ["Paginate List Customers"])
        #expect(AgentHistorySearch.results(chats, matching: "stripe cursor").isEmpty)
    }

    @Test func matchingIgnoresDiacritics() {
        #expect(AgentHistorySearch.results([chat("Café orders")], matching: "cafe").count == 1)
    }

    @Test func toolRunsAndCodeArentSearched() {
        let conversation = AgentConversation(title: "Title", messages: [
            AgentChatMessage(content: .code(AgentCodeSnippet(title: "secret.json", content: .code("needle")))),
        ])
        #expect(AgentHistorySearch.results([AgentChatSummary(conversation)], matching: "needle").isEmpty)
    }

    @Test func tiesKeepTheirOrder() {
        let chats = [chat("A"), chat("B"), chat("C")]
        #expect(AgentHistorySearch.results(chats, matching: "").map(\.title) == ["A", "B", "C"])
    }

    @Test func datesNarrowWithAge() {
        #expect(label(daysAgo: 0).contains(":"))
        #expect(label(daysAgo: 1) == "Yesterday")
        #expect(label(daysAgo: 3) == "Saturday")
        #expect(label(daysAgo: 30) == "Apr 5")
        #expect(label(daysAgo: 400) == "Mar 31, 2025")
    }
}
