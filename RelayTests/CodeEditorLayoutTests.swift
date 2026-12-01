import AppKit
import Testing
@testable import Relay

@MainActor
struct CodeEditorLayoutTests {
    /// An editor in a window, laid out with `text`.
    private func editor(_ text: String, size: NSSize = NSSize(width: 320, height: 200)) -> (CodeEditorContainerView, NSWindow) {
        let container = CodeEditorContainerView()
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = container
        container.textView.textStorage?.setAttributedString(SyntaxHighlighter.plain(text))
        container.layoutSubtreeIfNeeded()
        if let layoutManager = container.textView.layoutManager, let textContainer = container.textView.textContainer {
            layoutManager.ensureLayout(for: textContainer)
        }
        return (container, window)
    }

    @Test func lineStartsFollowLineBreaks() {
        #expect(LineNumberGutterView.lineStarts(in: "") == [0])
        #expect(LineNumberGutterView.lineStarts(in: "abc") == [0])
        #expect(LineNumberGutterView.lineStarts(in: "abc\n") == [0, 4])
        #expect(LineNumberGutterView.lineStarts(in: "a\nb") == [0, 2])
        #expect(LineNumberGutterView.lineStarts(in: "a\r\nb\rc") == [0, 3, 5])
        #expect(LineNumberGutterView.lineStarts(in: "\n\n") == [0, 1, 2])
        #expect(LineNumberGutterView.lineStarts(in: "a\u{2028}b") == [0, 2])
    }

    @Test func lineContainingIndex() {
        let starts = LineNumberGutterView.lineStarts(in: "ab\ncd\n\nef")
        #expect(starts == [0, 3, 6, 7])
        let lines = (0...9).map { LineNumberGutterView.line(containing: $0, lineStarts: starts) }
        #expect(lines == [0, 0, 0, 1, 1, 1, 2, 3, 3, 3])
    }

    @Test func wrappedLineIsNumberedOnItsFirstRow() throws {
        let long = String(repeating: "wrapping words ", count: 20)
        let (container, window) = editor("first\n\(long)\nlast\n")
        defer { window.close() }

        let rows = container.gutterView.visibleRows()
        #expect(rows.map(\.line) == [0, 1, 2, 3])
        let first = try #require(rows.first)
        for row in rows {
            // Each number sits on one row of text, its first, rather than the middle of the line.
            #expect(row.rect.height == first.rect.height)
            #expect(row.baseline - row.rect.minY == first.baseline - first.rect.minY)
        }
        #expect(rows[1].rect.minY == first.rect.maxY)
        // The long line wraps onto several rows before the next line starts.
        #expect(rows[2].rect.minY >= rows[1].rect.maxY + 2 * first.rect.height)
    }

    @Test(arguments: ["hello\n\n", "\n\n", "a\n\nb\n\n\nc"])
    func numbersSitAtTheSamePlaceOnEmptyAndFilledLines(text: String) throws {
        let (container, window) = editor(text)
        defer { window.close() }

        let rows = container.gutterView.visibleRows()
        #expect(rows.map(\.line) == Array(0..<LineNumberGutterView.lineStarts(in: text as NSString).count))
        let first = try #require(rows.first)
        for (index, row) in rows.enumerated() {
            #expect(row.rect.height == first.rect.height)
            #expect(row.rect.minY == first.rect.minY + CGFloat(index) * first.rect.height)
            #expect(row.baseline - row.rect.minY == first.baseline - first.rect.minY)
        }
    }

    @Test func longSingleLineCanScrollToItsEnd() throws {
        let line = String(repeating: "<link rel=\"preload\" href=\"https://example.com/a/b/c\"/>", count: 2_000)
        let (container, window) = editor(line)
        defer { window.close() }

        let textView = container.textView
        let layoutManager = try #require(textView.layoutManager)
        let textContainer = try #require(textView.textContainer)
        let textHeight = layoutManager.usedRect(for: textContainer).height
        #expect(textHeight > 10 * container.bounds.height)
        #expect(textView.frame.height >= textHeight)

        textView.scrollToEndOfDocument(nil)
        let clipView = container.scrollView.contentView
        #expect(clipView.bounds.maxY >= textHeight)
    }
}
