import Foundation
import Testing
@testable import Relay

struct JSONPathCompletionTests {
    private static let body = """
    {
      "store": {
        "name": "Corner Books",
        "book": [
          {"title": "Sayings", "price": 8.95, "content-type": "text", "a b": 1},
          {"title": "Moby Dick", "isbn": "0-553", "price": 8.99}
        ],
        "bicycle": {"color": "red", "price": 19.95}
      },
      "status": "ok"
    }
    """

    private func items(_ text: String, caret: Int? = nil, body: String = Self.body) throws -> [FilterCompletion.Item] {
        let document = try JSONDocument(data: Data(body.utf8))
        return JSONPathCompletion.items(for: text, caret: caret ?? text.utf16.count, document: document)
    }

    private func labels(_ text: String, body: String = Self.body) throws -> [String] {
        try items(text, body: body).map(\.label)
    }

    /// The text after accepting `label`.
    private func accepting(_ label: String, in text: String) throws -> String {
        let item = try #require(try items(text).first { $0.label == label })
        return (text as NSString).replacingCharacters(in: item.replacementRange, with: item.insertText)
    }

    @Test func membersFollowADot() throws {
        #expect(try labels("$.") == ["store", "status"])
        #expect(try labels("$.store.") == ["name", "book", "bicycle"])
        #expect(try labels("$.store.b") == ["book", "bicycle"])
        // Values show as sent, and containers by their kind.
        let bicycle = try #require(try items("$.store.bicycle.").first { $0.label == "price" })
        #expect(bicycle.detail == "19.95")
        #expect(try items("$.").first?.detail == "object")
    }

    @Test func matchesRankPrefixesFirstAndLeaveOutWhatsTyped() throws {
        #expect(try labels("$.store.B") == ["book", "bicycle"])
        #expect(try labels("$.store.ic") == ["bicycle"])
        #expect(try labels("$.store.book") == [])
        #expect(try labels("$.st") == ["store", "status"])
    }

    @Test func aQueryWithoutItsRootCompletes() throws {
        #expect(try labels("sto") == ["store"])
        #expect(try labels("store.bi") == ["bicycle"])
        #expect(try accepting("store", in: "sto") == "store")
        // An empty field offers whole paths.
        #expect(try labels("").prefix(2) == ["$.store", "$.status"])
    }

    @Test func arrayElementsMembersFollowAnArray() throws {
        #expect(try labels("$.store.book[*].") == ["title", "price", "content-type", "a b", "isbn"])
        #expect(try labels("$.store.book[0].").contains("a b"))
        // A name after an array selects nothing, so its elements' members are offered through `[*]`.
        let afterArray = try labels("$.store.book.ti")
        #expect(afterArray == ["[*].title"])
        #expect(try accepting("[*].title", in: "$.store.book.ti") == "$.store.book[*].title")
    }

    @Test func namesThatCantFollowADotAreBracketed() throws {
        #expect(try accepting("a b", in: "$.store.book[0].a") == "$.store.book[0]['a b']")
        // Dashes are allowed after a dot.
        #expect(try accepting("content-type", in: "$.store.book[0].con") == "$.store.book[0].content-type")
    }

    @Test func quotedNamesCloseTheirBracket() throws {
        #expect(try accepting("bicycle", in: "$.store['bi") == "$.store['bicycle']")
        #expect(try accepting("bicycle", in: #"$.store["bi"#) == #"$.store["bicycle"]"#)
        #expect(JSONPathCompletion.escaped("it's \\", quote: "'") == #"it\'s \\"#)
    }

    @Test func aWholeSegmentOffersWhatCanFollowIt() throws {
        #expect(try labels("$.store") == [])
        #expect(try labels("$").prefix(2) == [".store", ".status"])
        #expect(try labels("$.store.book[0]").prefix(2) == [".title", ".price"])
        #expect(try labels("$.store.book[0]").contains(".['a b']") == false)
        #expect(try labels("$.store.book[0]").contains("['a b']"))
        // An array offers its selectors.
        let selectors = try items("$.store.book[*]")
        #expect(selectors.isEmpty == false)
        let arrayLabels = try labels("$.store.book")
        #expect(arrayLabels.isEmpty)
        #expect(try labels("$.store.book[").contains("[*]"))
        #expect(try accepting("[*]", in: "$.store.book[") == "$.store.book[*]")
        #expect(try accepting("[?…]", in: "$.store.book[") == "$.store.book[?@.")
    }

    @Test func descendantSegmentsOfferEveryNameBelow() throws {
        let names = try labels("$..")
        #expect(names.prefix(2) == ["store", "status"])
        #expect(names.contains("isbn"))
        #expect(try labels("$..pr") == ["price"])
        #expect(try accepting("a b", in: "$..a") == "$..['a b']")
    }

    @Test func filtersCompleteTheTestedElementsMembers() throws {
        #expect(try labels("$.store.book[?@.") == ["title", "price", "content-type", "a b", "isbn"])
        #expect(try labels("$.store.book[?(@.is") == ["isbn"])
        #expect(try labels("$.store.book[?@.price < 9 && @.ti") == ["title"])
        // Where an expression starts: members as `@.name`, then the functions.
        let started = try labels("$.store.book[?")
        #expect(started.first == "@.title")
        #expect(started.contains("length"))
        #expect(try labels("$.store.book[?le") == ["@.title", "length"])
        let length = try #require(try items("$.store.book[?len").first)
        #expect(length.insertText == "length()")
        #expect(length.caretOffset == 1)
        #expect(length.parameters == "(value)")
        // Not after a string literal that's been closed.
        #expect(try labels("$.store.book[?@.title == 'x'") == [])
        // Nor inside one.
        #expect(try labels("$.store.book[?@.title == 'Sa") == [])
    }

    @Test func nestedFiltersTestTheirOwnElements() throws {
        let body = #"{"users": [{"name": "a", "roles": [{"id": 1, "scope": "x"}]}]}"#
        #expect(try labels("$.users[?@.roles[?@.", body: body) == ["id", "scope"])
    }

    @Test func theFunctionsAreTheOnesJSONPathKnows() {
        #expect(Set(JSONPathCompletion.functions.map(\.name)) == JSONPath.functionNames)
    }

    @Test func anInvalidPathOrNoDocumentOffersNoNames() throws {
        #expect(try labels("$.store[?@.price <").isEmpty == false) // functions and members still apply
        #expect(try labels("$.store..[.") == [])
        #expect(JSONPathCompletion.items(for: "$.", caret: 2, document: nil) == [])
        #expect(JSONPathCompletion.items(for: "$.a[?le", caret: 7, document: nil).map(\.label) == ["length"])
    }

    @Test func completesAtTheCaretRatherThanTheEnd() throws {
        let text = "$.store.bi.name"
        let caret = "$.store.bi".utf16.count
        let found = try items(text, caret: caret)
        #expect(found.map(\.label) == ["bicycle"])
        #expect(found.first?.replacementRange == NSRange(location: 8, length: 2))
    }
}

struct XPathCompletionTests {
    private static let xml = """
    <catalog>
      <book id="b1" lang="en"><title>Sayings</title><price>8.95</price></book>
      <book id="b2"><title>Moby Dick</title><author>Melville</author></book>
      <magazine issue="4"><title>Monthly</title></magazine>
    </catalog>
    """

    private func labels(_ text: String, body: String = Self.xml, isHTML: Bool = false) throws -> [String] {
        let completer = try #require(FilterCompleter(kind: .xPath(isHTML: isHTML), body: Data(body.utf8)))
        return completer.items(for: text, caret: text.utf16.count).map(\.label)
    }

    @Test func childElementsFollowASlash() throws {
        #expect(try labels("/").first == "catalog")
        #expect(try labels("/catalog/").prefix(2) == ["book", "magazine"])
        #expect(try labels("/catalog/book/") == ["title", "price", "author", "text", "node"])
        #expect(try labels("/catalog/ma") == ["magazine"])
    }

    @Test func descendantsFollowTwoSlashes() throws {
        let names = try labels("//")
        #expect(names.prefix(4) == ["catalog", "book", "magazine", "title"])
        #expect(try labels("//au") == ["author"])
        #expect(try labels("//book//").prefix(3) == ["title", "price", "author"])
    }

    @Test func attributesFollowAnAt() throws {
        #expect(try labels("//book/@") == ["id", "lang"])
        #expect(try labels("//magazine/@") == ["issue"])
        #expect(try labels("//@").contains("issue"))
        #expect(try labels("//book[@") == ["id", "lang"])
        #expect(try labels("//book[@id='b1' and @l") == ["lang"])
    }

    @Test func predicatesOfferChildrenAttributesAndFunctions() throws {
        let names = try labels("//book[")
        #expect(names.prefix(5) == ["title", "price", "author", "@id", "@lang"])
        #expect(names.contains("contains"))
        #expect(try labels("//book[co") == ["count", "contains", "concat"])
        // A relative path in a predicate starts at the tested element.
        #expect(try labels("//book[title/") == ["text", "node"])
    }

    @Test func anExpressionStartsWithTheRootOrAFunction() throws {
        #expect(try labels("catal") == ["catalog"])
        #expect(try labels("count(/catalog/") == ["book", "magazine", "text", "node"])
        #expect(try labels("st").prefix(2) == ["starts-with", "string-length"])
    }

    @Test func leafElementsShowTheirText() throws {
        let completer = try #require(FilterCompleter(kind: .xPath(isHTML: false), body: Data(Self.xml.utf8)))
        let items = completer.items(for: "//book/", caret: 7)
        #expect(items.first { $0.label == "title" }?.detail == "Sayings")
        let attributes = completer.items(for: "//book/@", caret: 8)
        #expect(attributes.first?.detail == "\"b1\"")
    }

    @Test func htmlIsReadAsTidiedXHTML() throws {
        let html = "<html><body><div class='x'><a href='/'>Home</a></div></body></html>"
        #expect(try labels("//div/", body: html, isHTML: true).first == "a")
        #expect(try labels("//a/@", body: html, isHTML: true) == ["href"])
    }

    @Test func nothingInsideAString() throws {
        #expect(try labels("//book[@id='b") == [])
    }
}

struct FilterCompletionTests {
    private func item(_ insert: String, replacing range: NSRange) -> FilterCompletion.Item {
        FilterCompletion.Item(label: insert, insertText: insert, replacementRange: range)
    }

    @Test func ghostTextIsWhatsLeftToType() {
        #expect(FilterCompletion.ghostText(for: item("store", replacing: NSRange(location: 2, length: 2)), in: "$.st", caret: 4) == "ore")
        // Only at the end of the text.
        #expect(FilterCompletion.ghostText(for: item("store", replacing: NSRange(location: 2, length: 2)), in: "$.st.x", caret: 4) == nil)
        // Only when the item continues what's typed, as typed.
        #expect(FilterCompletion.ghostText(for: item("Store", replacing: NSRange(location: 2, length: 2)), in: "$.st", caret: 4) == nil)
        #expect(FilterCompletion.ghostText(for: item("['a b']", replacing: NSRange(location: 1, length: 2)), in: "$.a", caret: 3) == nil)
        // An insertion at the caret is all ghost.
        #expect(FilterCompletion.ghostText(for: item(".id", replacing: NSRange(location: 4, length: 0)), in: "$[0]", caret: 4) == ".id")
        #expect(FilterCompletion.ghostText(for: item(".id", replacing: NSRange(location: 0, length: 0)), in: "", caret: 0) == nil)
    }

    @Test func previewsAreOneShortLine() {
        #expect(FilterCompletion.preview("  hello  ") == "hello")
        #expect(FilterCompletion.preview("one\ntwo") == "one…")
        #expect(FilterCompletion.preview(String(repeating: "a", count: 50)) == String(repeating: "a", count: 40) + "…")
    }

    @Test func aBodyTooLargeOrInvalidOffersOnlyFunctions() throws {
        let invalid = try #require(FilterCompleter(kind: .jsonPath, body: Data("{".utf8)))
        #expect(invalid.items(for: "$.", caret: 2) == [])
        #expect(invalid.items(for: "$[?co", caret: 5).map(\.label) == ["count"])
    }
}
