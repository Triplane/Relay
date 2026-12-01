import Foundation
import Testing
@testable import Relay

struct DocumentValueTests {
    @Test func yamlKeepsKeyOrder() throws {
        let (value, warnings) = try DocumentValue.parse("""
        zebra: 1
        apple: 2
        mango: 3
        """)

        #expect(value.objectValue?.keys == ["zebra", "apple", "mango"])
        #expect(warnings.isEmpty)
    }

    @Test func jsonKeepsKeyOrder() throws {
        let (value, warnings) = try DocumentValue.parse(#"{"zebra": 1, "apple": {"b": true, "a": null}, "mango": "x"}"#)

        #expect(value.objectValue?.keys == ["zebra", "apple", "mango"])
        #expect(value["apple"]?.objectValue?.keys == ["b", "a"])
        #expect(warnings.isEmpty)
    }

    @Test func plainScalarsUseYAML12CoreTyping() throws {
        let (value, _) = try DocumentValue.parse("""
        openapi: 3.0
        enabled: true
        quotedBool: "true"
        yaml11Bool: yes
        onWord: on
        nothing: ~
        count: 42
        hex: 0x1F
        version: 1.10
        literal: |
          line
        """)

        #expect(value["openapi"] == .number("3.0"))
        #expect(value["openapi"]?.scalarText == "3.0")
        #expect(value["enabled"] == .bool(true))
        #expect(value["quotedBool"] == .string("true"))
        #expect(value["yaml11Bool"] == .string("yes"))
        #expect(value["onWord"] == .string("on"))
        #expect(value["nothing"] == .null)
        #expect(value["count"] == .number("42"))
        #expect(value["hex"]?.doubleValue == 31)
        #expect(value["version"]?.scalarText == "1.10")
        #expect(value["literal"] == .string("line"))
    }

    @Test func mergeKeysSupplyDefaults() throws {
        let (value, _) = try DocumentValue.parse("""
        base: &base
          a: 1
          b: 2
        derived:
          <<: *base
          b: 3
          c: 4
        """)

        #expect(value["derived"]?.objectValue?.keys == ["a", "b", "c"])
        #expect(value["derived"]?["b"] == .number("3"))
    }

    @Test func jsonThatYAMLRejectsFallsBackWithWarning() throws {
        // libyaml rejects tab indentation and UTF-16 surrogate-pair escapes, both legal in JSON.
        let json = "{\n\t\"b\": \"\\ud83d\\ude00\",\n\t\"a\": 1\n}"

        let (value, warnings) = try DocumentValue.parse(json)

        #expect(value["b"] == .string("😀"))
        #expect(value["a"] == .number("1"))
        #expect(value.objectValue?.keys == ["a", "b"])
        #expect(warnings == [.unorderedJSONKeys])
    }

    @Test func rejectsDeepNesting() {
        let deep = String(repeating: "[", count: 10_000) + String(repeating: "]", count: 10_000)

        #expect(throws: DocumentValue.ParseError.tooDeep) {
            try DocumentValue.parse(deep)
        }
    }

    @Test func rejectsAliasExpansionBombs() {
        var yaml = "a: &a [x, x, x, x, x, x, x, x, x, x]\n"
        var previous = "a"
        for name in ["b", "c", "d", "e", "f", "g", "h"] {
            yaml += "\(name): &\(name) [" + Array(repeating: "*\(previous)", count: 10).joined(separator: ", ") + "]\n"
            previous = name
        }

        #expect(throws: DocumentValue.ParseError.tooManyNodes) {
            try DocumentValue.parse(yaml)
        }
    }

    @Test func reportsSyntaxErrors() {
        #expect(throws: DocumentValue.ParseError.self) {
            try DocumentValue.parse("a: [unclosed")
        }
        #expect(throws: DocumentValue.ParseError.empty) {
            try DocumentValue.parse("   \n")
        }
    }

    @Test func writesOrderedPrettyJSON() throws {
        let (value, _) = try DocumentValue.parse("""
        name: "Rex \\"the\\" dog"
        tags: [a, b]
        empty: {}
        size: .5
        infinite: .inf
        """)

        #expect(value.jsonString() == """
        {
          "name": "Rex \\"the\\" dog",
          "tags": [
            "a",
            "b"
          ],
          "empty": {},
          "size": 0.5,
          "infinite": ".inf"
        }
        """)
        #expect(value["tags"]?.jsonString(pretty: false) == #"["a","b"]"#)
    }

    @Test func objectSubscriptReplacesInPlaceAndRemoves() {
        var object = DocumentObject([("a", .number("1")), ("b", .number("2")), ("c", .number("3"))])

        object["a"] = .number("9")
        object["b"] = nil
        object["d"] = .null

        #expect(object.keys == ["a", "c", "d"])
        #expect(object["a"] == .number("9"))
        #expect(object["c"] == .number("3"))
    }
}
