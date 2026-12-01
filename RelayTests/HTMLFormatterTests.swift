import Foundation
import Testing
@testable import Relay

struct HTMLFormatterTests {
    private func format(_ html: String) -> String? {
        HTMLFormatter.format(html)
    }

    private func withoutWhitespace(_ text: String) -> String {
        String(text.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) }.map(Character.init))
    }

    @Test func indentsAMinifiedDocument() {
        let html = #"<!DOCTYPE html><html><head><meta charset="utf-8"><title>Hi</title></head><body><div class="a"><p>Hello <b>world</b>!</p><ul><li>One<li>Two</ul></div></body></html>"#
        #expect(format(html) == """
            <!DOCTYPE html>
            <html>
              <head>
                <meta charset="utf-8">
                <title>Hi</title>
              </head>
              <body>
                <div class="a">
                  <p>Hello <b>world</b>!</p>
                  <ul>
                    <li>One
                    <li>Two
                  </ul>
                </div>
              </body>
            </html>
            """)
    }

    @Test func keepsEveryCharacterButWhitespace() throws {
        let html = #"<html><body><table><tr><td>a<td>b<tr><td>c</table><select><option>x<option>y</select><p>one<p>two<div>three</div><!-- c --><img src="i.png" alt="An image"><br/></body></html>"#
        let formatted = try #require(format(html))
        #expect(withoutWhitespace(formatted) == withoutWhitespace(html))
        #expect(formatted.contains("\n      <tr>\n        <td>a\n        <td>b\n      <tr>\n"))
        #expect(formatted.contains("\n    <p>one\n    <p>two\n    <div>three</div>\n"))
    }

    @Test func breaksLongInlineContentOntoItsOwnLine() {
        let text = String(repeating: "word ", count: 30).trimmingCharacters(in: .whitespaces)
        #expect(format("<div><p>\(text) <a href=\"x\">link</a></p></div>") == """
            <div>
              <p>
                \(text) <a href="x">link</a>
              </p>
            </div>
            """)
    }

    @Test func collapsesWhitespaceOutsideQuotedValues() {
        #expect(format("<a   href=\"x   y\"\n   class=c\ttitle='t'>  some\n\n text </a>") == #"<a href="x   y" class=c title='t'> some text </a>"#)
        #expect(format("<div><svg><path d=\"M0 0\"   /></svg></div>") == """
            <div>
              <svg>
                <path d="M0 0" />
              </svg>
            </div>
            """)
    }

    @Test func keepsPreformattedElementsVerbatim() {
        let pre = "<PRE class=x>  a\n    <b>b</b>\n</pre>"
        #expect(format("<div>\(pre)<textarea>  x\n  y</textarea></div>") == "<div>\n  \(pre)\n  <textarea>  x\n  y</textarea>\n</div>")
    }

    @Test func reindentsScriptsWithoutParsingTheirContent() {
        #expect(format("<body><script>if (a) {\n        b(\"</div>\");\n    }</script><style>p{color:red}</style></body>") == """
            <body>
              <script>
                if (a) {
                        b("</div>");
                    }
              </script>
              <style>p{color:red}</style>
            </body>
            """)
        #expect(format("<head><script>\n\n    run()\n\n</script></head>") == "<head>\n  <script>run()</script>\n</head>")
    }

    @Test func keepsMalformedMarkupVisible() {
        #expect(format("<div><!-- note --></span>text a < b</div>") == """
            <div>
              <!-- note -->
              </span>
              text a < b
            </div>
            """)
        #expect(format(#"<div><a href="x"#) == "<div>\n  <a href=\"x")
        #expect(format("<script>never closed") == "<script>never closed")
    }

    @Test func leavesDeeplyNestedDocumentsAlone() {
        let depth = HTMLFormatter.maximumDepth + 10
        let html = String(repeating: "<div>", count: depth) + String(repeating: "</div>", count: depth)
        #expect(format(html) == nil)
    }

    @Test func cancelledFormattingReturnsNil() async {
        let html = String(repeating: "<div><p>Hello <b>world</b></p></div>", count: 50_000)
        let task = Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            return HTMLFormatter.format(html)
        }
        #expect(await task.value == nil)
    }

    @Test func prettyModeFormatsHTMLResponses() throws {
        let html = "<html><body><p>Hi</p></body></html>"
        let response = HTTPResponseModel(bodyData: Data(html.utf8), mimeType: "text/html; charset=utf-8", requestId: UUID())

        let pretty = PreparedResponseBody.prepare(response, displayMode: .pretty, appearance: .light)
        guard case .code(let code) = pretty?.content else {
            Issue.record("expected code content")
            return
        }
        #expect(code.attributedText.string == "<html>\n  <body>\n    <p>Hi</p>\n  </body>\n</html>")

        let raw = PreparedResponseBody.prepare(response, displayMode: .raw, appearance: .light)
        guard case .code(let rawCode) = raw?.content else {
            Issue.record("expected code content")
            return
        }
        #expect(rawCode.attributedText.string == html)
    }

    @Test func inlinePreparationLeavesLargeHTMLToTheBackground() {
        let html = "<div>" + String(repeating: "<p>Hello</p>", count: 500) + "</div>"
        let response = HTTPResponseModel(bodyData: Data(html.utf8), mimeType: "text/html", requestId: UUID())
        #expect(PreparedResponseBody.prepare(response, displayMode: .pretty, appearance: .light, waiting: .onlyIfIdle) == nil)
    }
}
