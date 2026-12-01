import Foundation
import Testing
@testable import Relay

struct DocumentValueYAMLTests {
    static let trickyStrings = [
        "", " ", "true", "False", "null", "~", "yes", "No", "on", "OFF", "y", "n", "1.0", "42", "-5", "+1",
        ".5", "0x1F", "0o17", ".inf", "-.Inf", ".NaN", "1_000", "2024-01-01", "12:30", "<<", "=", "#comment",
        "a #b", "a: b", "a:b", "- x", "-", "?", "? x", ":", "@at", "`tick", "!tag", "&anchor", "*alias", "|",
        ">", "%", "'quoted'", "\"double\"", "{a: 1}", "[1, 2]", "{{token}}", "  leading", "trailing  ",
        "tab\there", "line\nbreak", "two\n\nblank lines\n", "ends with newline\n", "crlf\r\nline",
        "trailing space \nline", " leading space\nline", "emoji 🚀 and ünïcödé", "control\u{01}char",
        String(repeating: "long ", count: 200),
    ]

    @Test func stringsReadBackUnchanged() throws {
        let value = DocumentValue.object(DocumentObject(Self.trickyStrings.enumerated().map { ("key\($0.offset)", .string($0.element)) }))

        let yaml = try value.yamlString()
        let (parsed, _) = try DocumentValue.parse(yaml)

        for (index, string) in Self.trickyStrings.enumerated() {
            #expect(parsed["key\(index)"] == .string(string), "\(string.debugDescription) came back as \(String(describing: parsed["key\(index)"]))")
        }
    }

    @Test func trickyKeysReadBackUnchanged() throws {
        let keys = ["true", "1", "a: b", "{{x}}", "- y", "", "multi\nline"]
        let value = DocumentValue.object(DocumentObject(keys.map { ($0, .string("v")) }))

        let (parsed, _) = try DocumentValue.parse(try value.yamlString())

        #expect(parsed.objectValue?.keys == keys)
    }

    @Test func keepsKeyOrderAndScalarTypes() throws {
        let value = DocumentValue.fields([
            ("zebra", .number("1")),
            ("apple", .bool(false)),
            ("nothing", .null),
            ("version", .number("1.10")),
            ("list", .array([.string("a"), .fields([("b", .string("c"))]), .array([])])),
            ("empty", .object(DocumentObject())),
        ])

        let (parsed, _) = try DocumentValue.parse(try value.yamlString())

        #expect(parsed == value)
    }

    @Test func multiLineStringsAreLiteralBlocks() throws {
        let yaml = try DocumentValue.fields([("code", .string("const a = 1;\nconsole.log(a);"))]).yamlString()

        #expect(yaml == "code: |-\n  const a = 1;\n  console.log(a);\n")
    }

    @Test func numericLookingStringsAreQuotedForOtherReaders() throws {
        let yaml = try DocumentValue.fields([("date", .string("2024-01-01")), ("word", .string("yes")), ("plain", .string("hello"))]).yamlString()

        #expect(yaml == "date: \"2024-01-01\"\nword: \"yes\"\nplain: hello\n")
    }
}
