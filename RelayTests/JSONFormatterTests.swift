import Foundation
import Testing
@testable import Relay

struct JSONFormatterTests {
    @Test func indentsAMinifiedDocument() {
        let json = #"{"name":"Kit","tags":["a","b"],"size":{"w":2,"h":3},"none":null,"ok":true}"#
        #expect(JSONFormatter.format(json) == """
            {
              "name": "Kit",
              "tags": [
                "a",
                "b"
              ],
              "size": {
                "w": 2,
                "h": 3
              },
              "none": null,
              "ok": true
            }
            """)
    }

    /// `JSONSerialization` sorts keys, writes doubles to 17 digits and escapes slashes; the
    /// formatter keeps what the server sent.
    @Test func keepsValuesAndOrderAsWritten() throws {
        let json = #"{"weightKg":1.4,"amount":22.89,"big":12345678901234567890,"exp":1E+10,"negativeZero":-0.0,"url":"\/v1\/shipments","name":"José","b":1,"a":2}"#
        let pretty = try #require(JSONFormatter.format(json))
        for fragment in [#""weightKg": 1.4,"#, #""amount": 22.89,"#, #""big": 12345678901234567890,"#, #""exp": 1E+10,"#,
                         #""negativeZero": -0.0,"#, #""url": "\/v1\/shipments","#, #""name": "José","#] {
            #expect(pretty.contains(fragment), "\(fragment)")
        }
        #expect(try #require(pretty.range(of: "\"b\"")).lowerBound < pretty.range(of: "\"a\"")!.lowerBound)
    }

    @Test func leavesStringsAlone() throws {
        let json = #"{"text":"a, b: {c} [d] \"quoted\" \\","spaced":"  two  spaces  ","emoji":"📦"}"#
        let pretty = try #require(JSONFormatter.format(json))
        #expect(pretty.contains(#""text": "a, b: {c} [d] \"quoted\" \\","#))
        #expect(pretty.contains(#""spaced": "  two  spaces  ","#))
        #expect(pretty.contains(#""emoji": "📦""#))
    }

    @Test func keepsEmptyContainersOnOneLine() {
        #expect(JSONFormatter.format("{ \"a\": [ ], \"b\": {\n} }") == "{\n  \"a\": [],\n  \"b\": {}\n}")
        #expect(JSONFormatter.format("[]") == "[]")
    }

    @Test func replacesExistingIndentation() {
        let json = "{\n    \"a\" :   [1,\n2],\r\n\t\"b\":{}}"
        #expect(JSONFormatter.format(json) == "{\n  \"a\": [\n    1,\n    2\n  ],\n  \"b\": {}\n}")
        #expect(JSONFormatter.format(JSONFormatter.format(json)!) == JSONFormatter.format(json))
    }

    @Test func refusesWhatIsntAJSONObjectOrArray() {
        #expect(JSONFormatter.format("") == nil)
        #expect(JSONFormatter.format("42") == nil)
        #expect(JSONFormatter.format("\"text\"") == nil)
        #expect(JSONFormatter.format("{\"a\": }") == nil)
        #expect(JSONFormatter.format("{\"a\": {{token}}}") == nil)
        #expect(JSONFormatter.format("<html></html>") == nil)
    }

    @Test func leavesVeryDeepDocumentsAlone() {
        let depth = JSONFormatter.maximumDepth + 1
        let json = String(repeating: "[", count: depth) + "1" + String(repeating: "]", count: depth)
        #expect(JSONFormatter.format(json) == nil)
        let shallow = String(repeating: "[", count: 3) + "1" + String(repeating: "]", count: 3)
        #expect(JSONFormatter.format(shallow) != nil)
    }

    @Test func responsesUseIt() {
        var response = HTTPResponseModel(bodyData: Data(#"{"amount":22.89,"z":1,"a":2}"#.utf8), requestId: UUID())
        #expect(response.prettyPrintedJSON == "{\n  \"amount\": 22.89,\n  \"z\": 1,\n  \"a\": 2\n}")
        response.bodyData = Data("not json".utf8)
        #expect(response.prettyPrintedJSON == nil)
    }
}
