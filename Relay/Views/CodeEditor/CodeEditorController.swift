import AppKit

/// Lets SwiftUI code act on a `CodeEditorView`'s text view: insert text at the caret (going
/// through the text system, so undo and the binding stay correct) or reveal a line.
final class CodeEditorController {
    private weak var container: CodeEditorContainerView?
    var textView: NSTextView? { container?.textView }
    /// A line to reveal once the editor is laid out in its window.
    private var pendingLine: Int?

    /// Makes `container` the editor this controller acts on. A line still waiting to be revealed
    /// is revealed in it, since the editor it was asked of may have been replaced, such as by
    /// another phase's.
    func attach(_ container: CodeEditorContainerView) {
        self.container = container
        if pendingLine != nil { requestReveal(in: container) }
    }

    /// Stops acting on the attached editor, which is about to be replaced; a line asked for now is
    /// revealed in the next editor to attach.
    func detach() {
        container = nil
    }

    /// Selects a 1-based line and scrolls it into view once the editor has been laid out in its
    /// window, which an editor appearing in the same update hasn't yet. If another editor attaches
    /// first, it's revealed in that one.
    func reveal(line: Int) {
        pendingLine = line
        if let container { requestReveal(in: container) }
    }

    private func requestReveal(in container: CodeEditorContainerView) {
        container.pendingIntents.request(.revealLine, of: container) { [weak self, weak container] in
            guard let self, let container, container === self.container, let line = self.pendingLine else { return }
            self.pendingLine = nil
            self.revealNow(line: line)
        }
    }

    /// Inserts `text` at the caret, replacing any selection, and focuses the editor.
    func insert(_ text: String) {
        guard let textView, textView.isEditable else { return }
        textView.window?.makeFirstResponder(textView)
        var range = textView.selectedRange()
        // Snippets start on their own line.
        let string = textView.string as NSString
        var insertion = text
        if range.location > 0, range.location <= string.length,
           string.character(at: range.location - 1) != 0x0A {
            insertion = "\n" + insertion
        }
        range.location = min(range.location, string.length)
        if textView.shouldChangeText(in: range, replacementString: insertion) {
            textView.replaceCharacters(in: range, with: insertion)
            textView.didChangeText()
            textView.setSelectedRange(NSRange(location: range.location + (insertion as NSString).length, length: 0))
        }
    }

    private func revealNow(line: Int) {
        guard let textView else { return }
        let string = textView.string as NSString
        var location = 0
        var current = 1
        while current < line, location < string.length {
            let lineRange = string.lineRange(for: NSRange(location: location, length: 0))
            location = NSMaxRange(lineRange)
            current += 1
        }
        let lineRange = string.lineRange(for: NSRange(location: min(location, string.length), length: 0))
        var contentRange = lineRange
        if contentRange.length > 0, string.character(at: NSMaxRange(contentRange) - 1) == 0x0A {
            contentRange.length -= 1
        }
        textView.window?.makeFirstResponder(textView)
        textView.setSelectedRange(contentRange)
        textView.scrollRangeToVisible(contentRange)
        textView.showFindIndicator(for: contentRange)
    }
}
