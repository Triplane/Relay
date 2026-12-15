import Foundation
import Testing
@testable import Relay

struct JSONDocumentTests {
    @Test func keepsEachValuesSourceText() throws {
        let source = #"{ "a": 1.40, "b": [true, null, "x\/y"], "c": {"é": -2e3} }"#
        let document = try JSONDocument(data: Data(source.utf8))
        guard case .object(let members) = document.root.value else {
            Issue.record("expected an object")
            return
        }
        #expect(members.map(\.key) == ["a", "b", "c"])
        #expect(document.text(of: members[0].node) == "1.40")
        #expect(document.text(of: members[1].node) == #"[true, null, "x\/y"]"#)
        #expect(document.text(of: members[2].node) == #"{"é": -2e3}"#)
        guard case .number(let number) = members[0].node.value else {
            Issue.record("expected a number")
            return
        }
        #expect(number == 1.4)
    }

    @Test func decodesStringEscapes() throws {
        let document = try JSONDocument(data: Data(#"["a\"b\\c\/d\né😀"]"#.utf8))
        guard case .array(let elements) = document.root.value, case .string(let string) = elements[0].value else {
            Issue.record("expected a string in an array")
            return
        }
        #expect(string == "a\"b\\c/d\né😀")
    }

    @Test func skipsAByteOrderMark() throws {
        let document = try JSONDocument(data: Data([0xEF, 0xBB, 0xBF] + Array("[1]".utf8)))
        #expect(document.text(of: document.root) == "[1]")
    }

    @Test(arguments: ["", "{", "[1,]", #"{"a" 1}"#, "01", "[1] 2", "tru", "\"\u{01}\"", "1."])
    func refusesInvalidJSON(source: String) {
        #expect(throws: JSONDocument.ParseError.invalid) {
            try JSONDocument(data: Data(source.utf8))
        }
    }

    @Test func refusesTooDeepDocuments() {
        let deep = String(repeating: "[", count: JSONDocument.maximumDepth + 2)
            + String(repeating: "]", count: JSONDocument.maximumDepth + 2)
        #expect(throws: JSONDocument.ParseError.tooDeep) {
            try JSONDocument(data: Data(deep.utf8))
        }
    }
}

struct JSONPathTests {
    /// RFC 9535's example document.
    static let store = #"""
    { "store": {
        "book": [
          { "category": "reference", "author": "Nigel Rees", "title": "Sayings of the Century", "price": 8.95 },
          { "category": "fiction", "author": "Evelyn Waugh", "title": "Sword of Honour", "price": 12.99 },
          { "category": "fiction", "author": "Herman Melville", "title": "Moby Dick", "isbn": "0-553-21311-3", "price": 8.99 },
          { "category": "fiction", "author": "J. R. R. Tolkien", "title": "The Lord of the Rings", "isbn": "0-395-19395-8", "price": 22.99 }
        ],
        "bicycle": { "color": "red", "price": 399 }
      }
    }
    """#

    /// The texts of what `expression` selects from `source`.
    private func select(_ expression: String, in source: String = store) throws -> [String] {
        let document = try JSONDocument(data: Data(source.utf8))
        return try JSONPath(expression).evaluate(document.root).map(document.text(of:))
    }

    @Test func rfcExamples() throws {
        #expect(try select("$.store.book[*].author") == [#""Nigel Rees""#, #""Evelyn Waugh""#, #""Herman Melville""#, #""J. R. R. Tolkien""#])
        #expect(try select("$..author").count == 4)
        #expect(try select("$.store.*").count == 2)
        #expect(try select("$.store..price") == ["8.95", "12.99", "8.99", "22.99", "399"])
        #expect(try select("$..book[2].author") == [#""Herman Melville""#])
        #expect(try select("$..book[2].publisher") == [])
        #expect(try select("$..book[-1].title") == [#""The Lord of the Rings""#])
        #expect(try select("$..book[0,1].price") == ["8.95", "12.99"])
        #expect(try select("$..book[:2].price") == ["8.95", "12.99"])
        #expect(try select("$..book[?@.isbn].price") == ["8.99", "22.99"])
        #expect(try select("$..book[?@.price<10].title") == [#""Sayings of the Century""#, #""Moby Dick""#])
        #expect(try select("$..*").count == 27)
    }

    @Test func bracketedNamesAndStrings() throws {
        let source = #"{"content-type": "json", "a b": 1, "it's": 2, "é": 3}"#
        #expect(try select(#"$["a b"]"#, in: source) == ["1"])
        #expect(try select(#"$['it\'s']"#, in: source) == ["2"])
        #expect(try select("$['é']", in: source) == ["3"])
        // Lenient: a dashed name in dot notation.
        #expect(try select("$.content-type", in: source) == [#""json""#])
    }

    @Test(arguments: [
        ("$[1:3]", ["1", "2"]),
        ("$[5:]", ["5", "6"]),
        ("$[:-5]", ["0", "1"]),
        ("$[::2]", ["0", "2", "4", "6"]),
        ("$[::-1]", ["6", "5", "4", "3", "2", "1", "0"]),
        ("$[5:1:-2]", ["5", "3"]),
        ("$[1:5:0]", []),
        ("$[-1]", ["6"]),
        ("$[7]", []),
    ])
    func slicesAndIndexes(expression: String, expected: [String]) throws {
        #expect(try select(expression, in: "[0, 1, 2, 3, 4, 5, 6]") == expected)
    }

    @Test func filtersCompareAndCombine() throws {
        let source = #"[{"a": 1, "b": "x"}, {"a": 2, "b": "y"}, {"a": 3}, {"a": [1, 2]}, {"a": {"k": true}}]"#
        #expect(try select("$[?@.a > 1 && @.a <= 3].a", in: source) == ["2", "3"])
        #expect(try select("$[?@.a == 1 || @.b == 'y'].a", in: source) == ["1", "2"])
        #expect(try select("$[?!@.b].a", in: source) == ["3", "[1, 2]", #"{"k": true}"#])
        #expect(try select("$[?@.b != 'x'].a", in: source) == ["2", "3", "[1, 2]", #"{"k": true}"#])
        #expect(try select("$[?@.missing == @.alsoMissing]", in: source).count == 5)
        // Older implementations' parenthesized filters.
        #expect(try select("$[?(@.a == 2)].b", in: source) == [#""y""#])
        // An absolute query in a filter.
        #expect(try select("$[?@.a == $[0].a].b", in: source) == [#""x""#])
        // Arrays and objects compare by value.
        #expect(try select("$[?@.a == @.c].b", in: #"[{"a": [1, {"k": 2}], "c": [1, {"k": 2}], "b": 1}, {"a": [1], "c": [2], "b": 2}]"#) == ["1"])
    }

    @Test func functions() throws {
        let source = #"[{"n": "apple", "t": [1, 2, 3]}, {"n": "kiwi", "t": []}, {"n": "banana", "t": [1]}]"#
        #expect(try select("$[?length(@.n) > 4].n", in: source) == [#""apple""#, #""banana""#])
        #expect(try select("$[?length(@.t) == 0].n", in: source) == [#""kiwi""#])
        #expect(try select("$[?count(@.t[*]) == 1].n", in: source) == [#""banana""#])
        #expect(try select("$[?match(@.n, 'a.*e')].n", in: source) == [#""apple""#])
        #expect(try select("$[?search(@.n, 'an')].n", in: source) == [#""banana""#])
        #expect(try select("$[?value(@.t[0]) == 1].n", in: source) == [#""apple""#, #""banana""#])
    }

    @Test func descendantsComeInDocumentOrder() throws {
        let source = #"{"a": {"id": 1, "b": {"id": 2}}, "c": [{"id": 3}]}"#
        #expect(try select("$..id", in: source) == ["1", "2", "3"])
        #expect(try select("$..[0].id", in: source) == ["3"])
    }

    @Test func rootCanBeLeftOut() throws {
        #expect(try select("store.bicycle.color") == [#""red""#])
        #expect(try select(".store.bicycle.price") == ["399"])
        #expect(try select("['store']['bicycle']['price']") == ["399"])
    }

    @Test func singularQueries() throws {
        #expect(try JSONPath("$.a[0]['b']").isSingular)
        #expect(try JSONPath("$").isSingular)
        #expect(try !JSONPath("$.a[*]").isSingular)
        #expect(try !JSONPath("$..a").isSingular)
        #expect(try !JSONPath("$.a[0,1]").isSingular)
        #expect(try !JSONPath("$.a[0:1]").isSingular)
    }

    @Test(arguments: ["$.", "$[", "$[1", "$['a", "$[?@.a ==]", "$[?1]", "$[?foo(@)]", "$[?length(@, 1)]", "$.a b", "$[?@.a == 'x' &&]"])
    func refusesInvalidExpressions(expression: String) {
        #expect(throws: JSONPath.ParseError.self) {
            try JSONPath(expression)
        }
    }

    @Test func errorsSayWhere() {
        #expect(throws: JSONPath.ParseError(message: "Expected “,” or “]”", column: 5)) {
            try JSONPath("$[1 2]")
        }
        // Counted in what was typed, not the root put in front of it.
        #expect(throws: JSONPath.ParseError(message: "Expected “,” or “]”", column: 4)) {
            try JSONPath("[1 2]")
        }
    }

    @Test(arguments: ["events.", "$.a..", "$[", "$['a", "$[1:", "$[?@.a ==", "$[?@.a == 'x' &&", "$[?lengt", "$[?length(@.a", "$[?@.a == 1e"])
    func anExpressionCutShortIsIncomplete(expression: String) {
        #expect(throws: JSONPath.ParseError.self) { try JSONPath(expression) }
        #expect(parseError(expression)?.isIncomplete == true)
    }

    @Test(arguments: ["$[1 2]", "$.a b", "$[?1]", "$[?foo(@)]", "$[?length(@, 1)]", "$[?@.a ==]", "$..[."])
    func aMistakeBeforeTheEndIsntIncomplete(expression: String) {
        #expect(parseError(expression)?.isIncomplete == false)
    }

    private func parseError(_ expression: String) -> JSONPath.ParseError? {
        do {
            _ = try JSONPath(expression)
            return nil
        } catch {
            return error
        }
    }
}
