import AppKit
import Testing
@testable import Relay

struct ResponseFilterTests {
    private func response(_ body: String, mimeType: String? = "application/json") -> HTTPResponseModel {
        HTTPResponseModel(bodyData: Data(body.utf8), mimeType: mimeType, requestId: UUID())
    }

    private func apply(_ expression: String, to body: String, kind: ResponseFilter.Kind = .jsonPath) throws -> ResponseFilter.Output {
        let result = try #require(ResponseFilter.apply(expression, kind: kind, to: Data(body.utf8)))
        return try result.get()
    }

    private func failure(_ expression: String, on body: String, kind: ResponseFilter.Kind = .jsonPath) -> String? {
        guard case .failure(let failure) = ResponseFilter.apply(expression, kind: kind, to: Data(body.utf8)) else { return nil }
        return failure.message
    }

    @Test func kindFollowsTheContentType() {
        #expect(ResponseFilter.kind(for: response("{}")) == .jsonPath)
        #expect(ResponseFilter.kind(for: response("<a/>", mimeType: "application/xml")) == .xPath(isHTML: false))
        #expect(ResponseFilter.kind(for: response("<p>", mimeType: "text/html")) == .xPath(isHTML: true))
        // JSON sent as plain text still starts like JSON.
        #expect(ResponseFilter.kind(for: response("  [1]", mimeType: "text/plain")) == .jsonPath)
        #expect(ResponseFilter.kind(for: response("hello", mimeType: "text/plain")) == nil)
        #expect(ResponseFilter.kind(for: response("", mimeType: "application/json")) == nil)
    }

    @Test func aSingularQueryShowsItsValueAsSent() throws {
        let output = try apply("$.data", to: #"{"data": {"b": 1.40, "a": "x\/y"}, "other": 1}"#)
        #expect(output.text == "{\n  \"b\": 1.40,\n  \"a\": \"x\\/y\"\n}")
        #expect(output.count == 1)
        #expect(output.language == .json)

        let scalar = try apply("$.data.b", to: #"{"data": {"b": 1.40}}"#)
        #expect(scalar.text == "1.40")
    }

    @Test func otherQueriesShowAList() throws {
        let output = try apply("$.items[*].id", to: #"{"items": [{"id": 3}, {"id": 1}]}"#)
        #expect(output.text == "[\n  3,\n  1\n]")
        #expect(output.count == 2)

        let none = try apply("$.items[*].missing", to: #"{"items": [{"id": 3}]}"#)
        #expect(none.text == "[]")
        #expect(none.count == 0)

        // A singular query that finds nothing.
        #expect(try apply("$.missing", to: "{}").text == "[]")
    }

    @Test func failuresSayWhy() {
        #expect(failure("$[", on: "[]")?.hasPrefix("Unexpected end") == true)
        #expect(failure("$.a", on: "{not json") == "The body isn’t valid JSON.")
        #expect(failure("//a[", on: "<a/>", kind: .xPath(isHTML: false))?.hasPrefix("Invalid XPath") == true)
        #expect(failure("//a", on: "<a>", kind: .xPath(isHTML: false)) == "The body isn’t valid XML.")
    }

    @Test func incompleteExpressionsAreMarked() {
        func isIncomplete(_ expression: String, kind: ResponseFilter.Kind = .jsonPath) -> Bool? {
            let body = kind == .jsonPath ? "{}" : "<a/>"
            guard case .failure(let failure) = ResponseFilter.apply(expression, kind: kind, to: Data(body.utf8)) else { return nil }
            return failure.isIncomplete
        }
        #expect(isIncomplete("events.") == true)
        #expect(isIncomplete("$.a b") == false)
        let xPath = ResponseFilter.Kind.xPath(isHTML: false)
        for expression in ["//a[", "//a/", "//a/@", "//a[@b='x", "count(//a", "//a[@b and", "//a[@b ="] {
            #expect(isIncomplete(expression, kind: xPath) == true, "\(expression)")
        }
        for expression in ["//a]", "//a[@b]]", "))"] {
            #expect(isIncomplete(expression, kind: xPath) == false, "\(expression)")
        }
    }

    @Test func xPathSelectsElementsAttributesAndValues() throws {
        let xml = #"<catalog><book id="1"><title>Moby Dick</title></book><book id="2"><title>Emma</title></book></catalog>"#
        let kind = ResponseFilter.Kind.xPath(isHTML: false)

        let titles = try apply("//title", to: xml, kind: kind)
        #expect(titles.text == "<title>Moby Dick</title>\n<title>Emma</title>")
        #expect(titles.count == 2)
        #expect(titles.language == .xml)

        let ids = try apply("//book/@id", to: xml, kind: kind)
        #expect(ids.text == "1\n2")
        #expect(ids.language == .plainText)

        #expect(try apply("count(//book)", to: xml, kind: kind).text == "2")
        #expect(try apply("//book[@id='2']/title/text()", to: xml, kind: kind).text == "Emma")
    }

    @Test func xPathReadsHTML() throws {
        let html = "<html><body><ul><li>One<li>Two</ul></body></html>"
        let items = try apply("//li/text()", to: html, kind: .xPath(isHTML: true))
        #expect(items.text == "One\nTwo")
    }

    @Test func preparedBodyShowsTheFilteredResult() throws {
        let body = #"{"a": [1, 2], "b": true}"#
        let prepared = try #require(PreparedResponseBody.prepare(response(body), displayMode: .pretty, filter: "$.a", appearance: .light))
        #expect(prepared.filterOutcome == .matched(1))
        guard case .code(let code) = prepared.content else {
            Issue.record("expected code")
            return
        }
        #expect(code.attributedText.string == "[\n  1,\n  2\n]")
    }

    @Test func aFailedFilterShowsTheWholeBody() throws {
        let body = #"{"a":1}"#
        let prepared = try #require(PreparedResponseBody.prepare(response(body), displayMode: .raw, filter: "$[", appearance: .light))
        guard case .failed = prepared.filterOutcome, case .code(let code) = prepared.content else {
            Issue.record("expected a failure and the whole body")
            return
        }
        #expect(code.attributedText.string == body)
    }

    @Test func resultCounts() {
        #expect(ResponseBodyView.resultCount(0) == "No Results")
        #expect(ResponseBodyView.resultCount(1) == "1 Result")
        #expect(ResponseBodyView.resultCount(1_200) == "\(1_200.formatted()) Results")
    }
}

struct TextSearchOptionsTests {
    private func found(_ query: String, in text: String, _ options: TextSearch.Options) throws -> [String] {
        let result = try #require(TextSearch.matches(of: query, in: text, options: options))
        return result.ranges.map { (text as NSString).substring(with: $0) }
    }

    @Test func matchCase() throws {
        let text = "Name name NAME"
        #expect(try found("name", in: text, .init()).count == 3)
        #expect(try found("name", in: text, .init(matchesCase: true)) == ["name"])
    }

    @Test func wholeWord() throws {
        let options = TextSearch.Options(matchesWholeWord: true)
        #expect(try found("id", in: "id, userId, id_x, (id)", options) == ["id", "id"])
        // A word inside a longer one doesn't hide the whole word after it.
        #expect(try found("aa", in: "aaa aa", options) == ["aa"])
        // Punctuation at the edge of the query counts as a boundary.
        #expect(try found("-x", in: "a-x b", options) == ["-x"])
        #expect(try found("é", in: "café é", options) == ["é"])
    }

    @Test func regularExpression() throws {
        let options = TextSearch.Options(usesRegularExpression: true)
        #expect(try found(#""id": \d+"#, in: #"{"id": 12, "ID": 3, "id": "x"}"#, options) == [#""id": 12"#, #""ID": 3"#])
        #expect(try found(#""id": \d+"#, in: #"{"id": 12, "ID": 3}"#, .init(matchesCase: true, usesRegularExpression: true)) == [#""id": 12"#])
        #expect(try found("^b", in: "a\nb\nb", options) == ["b", "b"])
        #expect(try found(#"\bid\b"#, in: "id userId", options) == ["id"])
        #expect(try found("i.", in: "id userId", .init(matchesWholeWord: true, usesRegularExpression: true)) == ["id"])
    }

    @Test func emptyRegexMatchesAreSkipped() throws {
        #expect(try found("x*", in: "axxb", .init(usesRegularExpression: true)) == ["xx"])
    }

    @Test func invalidRegex() throws {
        let result = try #require(TextSearch.matches(of: "(", in: "text", options: .init(usesRegularExpression: true)))
        #expect(result.isInvalidPattern)
        #expect(result.ranges.isEmpty)
        #expect(TextSearch.status(matchCount: 0, isTruncated: false, currentIndex: nil, isInvalidPattern: true) == "Invalid Regex")
    }

    @Test func regexStopsAtTheLimit() throws {
        let result = try #require(TextSearch.matches(of: "x", in: "xxxxx", options: .init(usesRegularExpression: true), limit: 3))
        #expect(result.ranges.count == 3)
        #expect(result.isTruncated)
    }
}

@MainActor
struct SearchMarkerTests {
    @Test func markersShareARowPerPoint() {
        let origins = SearchMarkerStripView.markerOrigins(for: [0, 0.001, 0.5, 0.5001, 1, 1.5], height: 102)
        #expect(origins == [0, 50, 100])
    }

    @Test func markersFollowWhereMatchesAreLaidOut() throws {
        let container = CodeEditorContainerView()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 200),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = container
        let text = (0..<100).map { "line \($0)" }.joined(separator: "\n")
        container.textView.textStorage?.setAttributedString(SyntaxHighlighter.plain(text))
        container.layoutSubtreeIfNeeded()

        let ns = text as NSString
        let first = ns.range(of: "line 0")
        let last = ns.range(of: "line 99")
        container.showSearchMatches([first, last], current: 0)
        let positions = container.searchMarkerStrip.positions
        #expect(positions.count == 2)
        #expect(positions[0] < 0.05)
        #expect(positions[1] > 0.95)
        #expect(!container.searchMarkerStrip.isHidden)

        container.showSearchMatches([], current: nil)
        #expect(container.searchMarkerStrip.positions.isEmpty)
        #expect(container.searchMarkerStrip.isHidden)
    }
}
