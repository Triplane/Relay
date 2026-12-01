import AppKit
import SwiftUI
import Testing
@testable import Relay

/// Assertions compare colors with each other rather than naming them, so they hold for any theme.
@MainActor
struct CodeHighlightingTests {
    private func highlighted(_ text: String, _ language: CodeLanguage, appearance: CodeAppearance = .light) -> NSTextView {
        let editor = CodeEditorView(text: .constant(text), language: language, isEditable: false)
        let coordinator = editor.makeCoordinator()
        let textView = NSTextView()
        textView.string = text
        coordinator.applyHighlighting(to: textView, language: language, appearance: appearance)
        return textView
    }

    private func color(in textView: NSTextView, at substring: String) -> NSColor? {
        let range = (textView.string as NSString).range(of: substring)
        return textView.textStorage?.attribute(.foregroundColor, at: range.location, effectiveRange: nil) as? NSColor
    }

    private func colors(of storage: NSAttributedString) -> [NSColor] {
        var colors: [NSColor] = []
        storage.enumerateAttribute(.foregroundColor, in: NSRange(location: 0, length: storage.length)) { value, _, _ in
            if let color = value as? NSColor { colors.append(color) }
        }
        return colors
    }

    @Test func jsonTokensAreDistinct() {
        let view = highlighted(#"{"key": "value", "count": 42, "ok": true}"#, .json)
        let key = color(in: view, at: #""key""#)
        let value = color(in: view, at: #""value""#)
        let number = color(in: view, at: "42")
        let literal = color(in: view, at: "true")

        #expect(color(in: view, at: "{") == .labelColor)
        for token in [key, value, number, literal] {
            #expect(token != nil)
            #expect(token != .labelColor)
        }
        #expect(key != value)
        #expect(number != value)
    }

    @Test func stringsAndCommentsColorTheWordsInsideThem() {
        let view = highlighted("const s = \"return\"; // if\n", .javascript)
        let keyword = color(in: view, at: "const")
        let string = color(in: view, at: #""return""#)
        let comment = color(in: view, at: "// if")

        #expect(color(in: view, at: "return") == string)
        #expect(color(in: view, at: "if") == comment)
        #expect(keyword != string)
        #expect(keyword != comment)
        #expect(string != comment)
    }

    @Test func xmlAttributeValueRunCoversExactlyTheValue() {
        let view = highlighted(#"<a href="x">"#, .xml)
        let storage = view.textStorage!
        let valueRange = (view.string as NSString).range(of: #""x""#)
        var effective = NSRange()
        let value = storage.attribute(.foregroundColor, at: valueRange.location, effectiveRange: &effective) as? NSColor

        #expect(value != nil)
        #expect(value != .labelColor)
        #expect(effective == valueRange)
    }

    @Test(arguments: [CodeLanguage.plainText, .json])
    func appliesMonospacedFontAcrossTheText(language: CodeLanguage) {
        let view = highlighted(#"{"plain": "text"}"#, language)
        let storage = view.textStorage!
        storage.enumerateAttribute(.font, in: NSRange(location: 0, length: storage.length)) { value, _, _ in
            #expect(value as? NSFont == NSFont.monospacedSystemFont(ofSize: 12, weight: .regular))
        }
    }

    @Test(arguments: [CodeLanguage.xml, .json, .javascript])
    func textRoundTripsExactly(language: CodeLanguage) {
        let text = "<a href=\"x\" title='y'>&amp; &quot; &#x27; & < > 🙂\r\n\tend \"s\"\n"
        let highlighted = SyntaxHighlighter.shared.highlight(text, language: language, appearance: .light)

        #expect(highlighted?.string == text)
        // The result was highlighted, not the plain fallback for a failed round trip.
        #expect(colors(of: highlighted!).contains { $0 != .labelColor })
    }

    @Test func textOverTheSizeCapIsPlain() {
        let element = #"{"key": "value"},"#
        let count = SyntaxHighlighter.maximumHighlightedBytes / element.utf8.count + 1
        let text = "[" + String(repeating: element, count: count) + "]"
        let highlighted = SyntaxHighlighter.shared.highlight(text, language: .json, appearance: .light)

        #expect(highlighted?.string == text)
        #expect(colors(of: highlighted!).allSatisfy { $0 == .labelColor })
    }

    @Test func lightAndDarkThemesDiffer() {
        let text = #"let s = "value""#
        let light = highlighted(text, .javascript, appearance: .light)
        let dark = highlighted(text, .javascript, appearance: .dark)

        #expect(color(in: light, at: #""value""#) != color(in: dark, at: #""value""#))
    }

    @Test(arguments: CodeTheme.allCases, [false, true])
    func everyThemeVariantLoads(theme: CodeTheme, isDark: Bool) {
        let text = #"{"key": "value", "count": 1}"#
        let highlighted = SyntaxHighlighter.shared.highlight(
            text, language: .json, appearance: CodeAppearance(theme: theme, isDark: isDark)
        )

        // A stylesheet that fails to load falls back to plain text.
        #expect(colors(of: highlighted!).contains { $0 != .labelColor }, "\(theme) failed to load \(isDark ? "dark" : "light")")
    }

    @Test func everyGrammarIsKnownToHighlightJS() {
        let supported = Set(SyntaxHighlighter.shared.supportedLanguageNames())
        for language in CodeLanguage.allCases {
            guard let name = language.hljsName else { continue }
            #expect(supported.contains(name), "highlight.js has no grammar named \(name)")
        }
    }

    @Test func generatorLanguagesMapToGrammars() {
        let manifestLanguages = [
            "http", "shell", "javascript", "python", "go", "java", "csharp", "php", "ruby", "swift", "kotlin", "rust",
            "c", "powershell", "yaml", "typescript", "scala", "groovy", "clojure", "fsharp", "objectivec", "cpp",
            "dart", "perl", "lua", "r", "elixir", "ocaml", "crystal", "batch",
        ]
        for name in manifestLanguages {
            #expect(CodeLanguage.named(name) != .plainText, "\(name) has no grammar")
        }
        #expect(CodeLanguage.named("plaintext") == .plainText)
        #expect(CodeLanguage.named("cobol") == .plainText)
    }

    @Test func highlightingDoesNotAddAnUndoStep() {
        let undoManager = UndoManager()
        undoManager.groupsByEvent = false
        let delegate = UndoProvidingDelegate(undoManager: undoManager)
        let textView = NSTextView()
        textView.allowsUndo = true
        textView.delegate = delegate
        textView.string = #"{"a": 1}"#

        undoManager.beginUndoGrouping()
        textView.insertText(" ", replacementRange: NSRange(location: textView.string.utf16.count, length: 0))
        undoManager.endUndoGrouping()
        #expect(undoManager.canUndo)

        let coordinator = CodeEditorView(text: .constant(""), language: .json, isEditable: true).makeCoordinator()
        coordinator.applyHighlighting(to: textView, language: .json)
        #expect(textView.string == #"{"a": 1} "#)

        undoManager.undo()
        #expect(textView.string == #"{"a": 1}"#)
    }

    @Test func onlyIfIdleDeclinesLargeText() {
        let text = String(repeating: "x", count: SyntaxHighlighter.inlineByteLimit + 1)
        #expect(SyntaxHighlighter.shared.highlight(text, language: .json, appearance: .light, waiting: .onlyIfIdle) == nil)
    }
}

private final class UndoProvidingDelegate: NSObject, NSTextViewDelegate {
    let undoManager: UndoManager

    init(undoManager: UndoManager) {
        self.undoManager = undoManager
    }

    func undoManager(for view: NSTextView) -> UndoManager? {
        undoManager
    }
}

struct PreparedResponseBodyTests {
    private func response(_ body: String, mimeType: String? = "application/json") -> HTTPResponseModel {
        HTTPResponseModel(bodyData: Data(body.utf8), mimeType: mimeType, requestId: UUID())
    }

    private func text(of prepared: PreparedResponseBody?) -> String? {
        guard case .code(let code) = prepared?.content else { return nil }
        return code.attributedText.string
    }

    @Test func prettyModeFormatsAndHighlightsJSON() throws {
        let prepared = PreparedResponseBody.prepare(response(#"{"b":1,"a":true}"#), displayMode: .pretty, appearance: .light)
        guard case .code(let code) = prepared?.content else {
            Issue.record("expected code content")
            return
        }

        #expect(code.attributedText.string.contains("\n"))
        let keyRange = (code.attributedText.string as NSString).range(of: #""a""#)
        let color = code.attributedText.attribute(.foregroundColor, at: keyRange.location, effectiveRange: nil) as? NSColor
        #expect(color != nil)
        #expect(color != .labelColor)
        #expect(prepared?.isText == true)
    }

    @Test func rawModeKeepsTheBodyVerbatim() {
        let body = #"{"b":1,"a":true}"#
        #expect(text(of: PreparedResponseBody.prepare(response(body), displayMode: .raw, appearance: .light)) == body)
    }

    @Test func classifiesEmptyAndBinaryBodies() {
        guard case .empty = PreparedResponseBody.prepare(response(""), displayMode: .pretty, appearance: .light)?.content else {
            Issue.record("expected empty content")
            return
        }
        let binary = HTTPResponseModel(bodyData: Data([0xFF, 0xFE, 0x00, 0xC3]), mimeType: "application/octet-stream", requestId: UUID())
        let prepared = PreparedResponseBody.prepare(binary, displayMode: .pretty, appearance: .light)
        guard case .binary = prepared?.content else {
            Issue.record("expected binary content")
            return
        }
        #expect(prepared?.isText == false)
    }

    @MainActor @Test func prettyIsCalledPreviewForPicturesAndFiles() {
        #expect(ResponseBodyView.DisplayMode.pretty.title(showsPreview: true) == "Preview")
        #expect(ResponseBodyView.DisplayMode.pretty.title(showsPreview: false) == "Pretty")
        #expect(ResponseBodyView.DisplayMode.raw.title(showsPreview: true) == "Raw")

        for mimeType in ["image/png", "image/avif", "video/mp4", "audio/mpeg", "application/pdf", "application/zip", "font/woff2"] {
            #expect(response("x", mimeType: mimeType).hasPreviewableContentType, "\(mimeType)")
        }
        for mimeType in ["application/json", "text/html; charset=utf-8", "text/plain", "application/octet-stream"] {
            #expect(!response("x", mimeType: mimeType).hasPreviewableContentType, "\(mimeType)")
        }
        #expect(!response("x", mimeType: nil).hasPreviewableContentType)
    }

    @Test func cancelledPreparationReturnsNil() async {
        let large = "[" + Array(repeating: #"{"key": "value", "n": 1}"#, count: 50_000).joined(separator: ",") + "]"
        let task = Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            return PreparedResponseBody.prepare(
                HTTPResponseModel(bodyData: Data(large.utf8), mimeType: "application/json", requestId: UUID()),
                displayMode: .pretty,
                appearance: .light
            )
        }
        #expect(await task.value == nil)
    }
}
