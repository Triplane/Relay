import Foundation
import Testing
@testable import Relay

/// The script editor's live syntax errors: JavaScriptCore's message, and the token it's about,
/// found by checking prefixes since JavaScriptCore doesn't report a column.
struct ScriptSyntaxDiagnosticsTests {
    /// The single diagnostic for `source`, as the underlined text and the message.
    private func diagnose(_ source: String) throws -> (text: String, message: String, range: NSRange) {
        let diagnostics = ScriptSyntaxDiagnostics.diagnose(source)
        try #require(diagnostics.count == 1)
        let diagnostic = diagnostics[0]
        return ((source as NSString).substring(with: diagnostic.range), diagnostic.message, diagnostic.range)
    }

    @Test func validAndEmptyScriptsHaveNone() {
        #expect(ScriptSyntaxDiagnostics.diagnose("").isEmpty)
        #expect(ScriptSyntaxDiagnostics.diagnose("  \n\t\n").isEmpty)
        #expect(ScriptSyntaxDiagnostics.diagnose("const a = await relay.sendRequest('x');\nreturn a;").isEmpty)
        // An undeclared name is a runtime error, not a syntax error.
        #expect(ScriptSyntaxDiagnostics.diagnose("sdfsdfdsfs;").isEmpty)
    }

    @Test func marksTheUnexpectedToken() throws {
        let result = try diagnose("const a = 1;\nlet x = ;\n")
        #expect(result.text == ";")
        #expect(result.range == NSRange(location: 21, length: 1))
        #expect(result.message == "Unexpected token ';'")
    }

    @Test func marksTheQuotedNameRatherThanWhereParsingStopped() throws {
        #expect(try diagnose("const a = {\n  b: 1\n  c: 2 }").text == "c")
        let redeclared = try diagnose("const x = 1;\nconst x = 2;")
        #expect(redeclared.text == "x")
        #expect(redeclared.range.location == 19)
        #expect(redeclared.message.contains("twice"))
    }

    @Test func firstLineIsNotOffsetByTheWrapper() throws {
        let result = try diagnose("  if (x { }")
        #expect(result.text == "{")
        #expect(result.range == NSRange(location: 8, length: 1))
        #expect(try diagnose("const response = await relay.sendRequest({ url: 'x' );").text == ")")
    }

    @Test func anErrorAtTheEndMarksTheLastToken() throws {
        let result = try diagnose("relay.test('x', () => {\n  foo(\n\n")
        #expect(result.text == "(")
        #expect(result.message == "Unexpected end of script")
    }

    @Test func windowsLineEndingsCountAsOneLine() throws {
        let result = try diagnose("const a = 1;\r\nlet x = ;\r\n")
        #expect(result.text == ";")
        #expect(result.range.location == 22)
    }

    @Test func rangesAreInUTF16Units() throws {
        let result = try diagnose("const s = '🙂🙂'; let y = ;")
        #expect(result.text == ";")
        #expect(result.range.location == ("const s = '🙂🙂'; let y = " as NSString).length)
    }

    @Test func linesSplitOnEveryJavaScriptTerminator() {
        let units = Array("a\nb\r\nc\rd\u{2028}e".utf16)
        let lines = ScriptSyntaxDiagnostics.lineRanges(in: units)
        #expect(lines.map(\.location) == [0, 2, 5, 7, 9])
        #expect(lines.allSatisfy { $0.length == 1 })
    }
}

/// Markers follow edits elsewhere in the text and go away where the text they mark is edited.
struct CodeDiagnosticAdjustmentTests {
    private let diagnostic = CodeDiagnostic(range: NSRange(location: 10, length: 3), message: "m")

    @Test func editsBeforeShiftIt() {
        let inserted = diagnostic.adjusted(forEditIn: NSRange(location: 2, length: 0), replacementLength: 4)
        #expect(inserted?.range == NSRange(location: 14, length: 3))
        let deleted = diagnostic.adjusted(forEditIn: NSRange(location: 2, length: 5), replacementLength: 0)
        #expect(deleted?.range == NSRange(location: 5, length: 3))
    }

    @Test func editsAfterLeaveIt() {
        #expect(diagnostic.adjusted(forEditIn: NSRange(location: 20, length: 2), replacementLength: 0) == diagnostic)
    }

    @Test func editsTouchingOrInsideDropIt() {
        #expect(diagnostic.adjusted(forEditIn: NSRange(location: 11, length: 1), replacementLength: 1) == nil)
        #expect(diagnostic.adjusted(forEditIn: NSRange(location: 13, length: 0), replacementLength: 1) == nil)
        #expect(diagnostic.adjusted(forEditIn: NSRange(location: 10, length: 0), replacementLength: 1) == nil)
        #expect(diagnostic.adjusted(forEditIn: NSRange(location: 5, length: 5), replacementLength: 0) == nil)
    }
}
