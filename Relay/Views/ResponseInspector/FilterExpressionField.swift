import AppKit
import SwiftUI

/// The response filter's expression field: a `.plain` `InsetTextField` that completes the
/// expression from the body (`FilterCompleter`). The selected suggestion's rest is ghost text after
/// the caret, and every suggestion is in a list at the caret. Tab, or Right Arrow at the end, takes
/// the suggestion; Return applies the filter unless a suggestion was chosen with the arrow keys,
/// and Escape closes the list before it closes the filter.
struct FilterExpressionField: NSViewRepresentable {
    @Binding var text: String
    let prompt: String
    let label: String
    /// Nil while the body is being read, or once the filter bar has closed.
    let completer: FilterCompleter?
    let focusRequest: Bool
    let onFocusRequestFulfilled: () -> Void
    let onSubmit: () -> Void
    /// Escape, when there are no suggestions to close.
    let onCancel: () -> Void

    func makeNSView(context: Context) -> FilterExpressionNSTextField {
        let textField = FilterExpressionNSTextField()
        InsetTextFieldSupport.configure(textField)
        textField.stringValue = text
        textField.delegate = context.coordinator
        textField.target = context.coordinator
        textField.action = #selector(Coordinator.submit(_:))
        textField.ghostEditor.onMouseDown = { [weak coordinator = context.coordinator] in
            coordinator?.dismissSuggestions()
        }
        context.coordinator.textField = textField
        return textField
    }

    func updateNSView(_ textField: FilterExpressionNSTextField, context: Context) {
        if context.coordinator.parent.completer !== completer {
            context.coordinator.dismissSuggestions()
        }
        context.coordinator.parent = self
        if textField.stringValue != text {
            textField.stringValue = text
        }
        textField.placeholderString = prompt
        textField.setAccessibilityLabel(label)
        InsetTextFieldSupport.requestFocus(focusRequest, in: textField, then: onFocusRequestFulfilled)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: FilterExpressionNSTextField, context: Context) -> CGSize? {
        InsetTextFieldSupport.size(for: proposal, style: .plain, textField: nsView)
    }

    static func dismantleNSView(_ textField: FilterExpressionNSTextField, coordinator: Coordinator) {
        coordinator.dismissSuggestions()
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: FilterExpressionField
        weak var textField: FilterExpressionNSTextField?

        private let panel = KeyCompletionPanel()
        private var items: [FilterCompletion.Item] = []
        /// The text and caret `items` were made for.
        private var itemsContext = (text: "", caret: 0)
        /// Set while a suggestion is inserted, so the edit doesn't ask for completions itself.
        private var isAccepting = false
        private var completionTask: Task<Void, Never>?
        private var observers: [NSObjectProtocol] = []

        /// The list is wider than a header name's, for paths and function signatures.
        private static let panelWidth: CGFloat = 320

        init(parent: FilterExpressionField) {
            self.parent = parent
            super.init()
            panel.usesMonospacedTitles = true
            panel.onSelect = { [weak self] _ in
                self?.acceptSelection()
            }
        }

        isolated deinit {
            completionTask?.cancel()
            stopObserving()
        }

        private var editor: GhostTextFieldEditor? {
            textField?.ghostEditor
        }

        /// The selected suggestion, fitted to the text: typing on at the end before new suggestions
        /// arrive extends what it replaces, as long as it's still what the suggestion inserts.
        private var selectedItem: FilterCompletion.Item? {
            guard panel.isVisible, let editor, let index = panel.selectedSuggestionIndex, items.indices.contains(index) else { return nil }
            var item = items[index]
            let text = editor.string
            guard text != itemsContext.text else { return item }
            let length = (text as NSString).length
            guard text.hasPrefix(itemsContext.text),
                  NSMaxRange(item.replacementRange) == itemsContext.caret,
                  itemsContext.caret == (itemsContext.text as NSString).length,
                  editor.selectedRange() == NSRange(location: length, length: 0) else { return nil }
            item.replacementRange.length = length - item.replacementRange.location
            let typed = (text as NSString).substring(with: item.replacementRange)
            return item.insertText.hasPrefix(typed) ? item : nil
        }

        // MARK: Editing

        func controlTextDidChange(_ notification: Notification) {
            guard let textField else { return }
            parent.text = textField.stringValue
            guard !isAccepting else { return }
            requestCompletions(explicit: false)
        }

        func controlTextDidEndEditing(_ notification: Notification) {
            dismissSuggestions()
        }

        @objc func submit(_ sender: Any?) {
            parent.onSubmit()
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            switch commandSelector {
            case #selector(NSResponder.moveDown(_:)):
                if panel.isVisible {
                    panel.selectNext()
                    updateGhost()
                } else {
                    requestCompletions(explicit: true)
                }
                return true
            case #selector(NSResponder.moveUp(_:)):
                guard panel.isVisible else { return false }
                panel.selectPrevious()
                updateGhost()
                return true
            case #selector(NSResponder.insertTab(_:)):
                guard selectedItem != nil else {
                    dismissSuggestions()
                    return false
                }
                acceptSelection()
                return true
            case #selector(NSResponder.moveRight(_:)):
                guard editor?.isShowingGhost == true else {
                    dismissSuggestions()
                    return false
                }
                acceptSelection()
                return true
            case #selector(NSResponder.insertNewline(_:)):
                // Return takes the highlighted suggestion, as Tab does, and otherwise applies the
                // filter without ending editing, which would select the whole expression.
                if selectedItem != nil {
                    acceptSelection()
                } else {
                    dismissSuggestions()
                    parent.onSubmit()
                }
                return true
            case #selector(NSResponder.cancelOperation(_:)):
                if panel.isVisible {
                    dismissSuggestions()
                } else {
                    parent.onCancel()
                }
                return true
            case #selector(NSResponder.complete(_:)):
                requestCompletions(explicit: true)
                return true
            default:
                // Moving the caret leaves the suggestions behind; deleting asks for new ones.
                if !NSStringFromSelector(commandSelector).hasPrefix("delete") {
                    dismissSuggestions()
                }
                return false
            }
        }

        // MARK: Suggestions

        /// Asks the completer for suggestions at the caret, off the main actor, and shows them if
        /// the text and caret haven't changed by the time they arrive. `explicit` is true when the
        /// user asked (Down Arrow, ⌥⎋), which offers suggestions in an empty field too.
        private func requestCompletions(explicit: Bool) {
            guard let completer = parent.completer, let editor, let textField, textField.currentEditor() === editor else {
                dismissSuggestions()
                return
            }
            let text = editor.string
            let selection = editor.selectedRange()
            guard selection.length == 0, explicit || !text.isEmpty else {
                dismissSuggestions()
                return
            }
            completionTask?.cancel()
            completionTask = Task { [weak self] in
                let items = await Task.detached(priority: .userInitiated) {
                    completer.items(for: text, caret: selection.location)
                }.value
                guard !Task.isCancelled else { return }
                self?.show(items, for: text, caret: selection.location)
            }
        }

        private func show(_ items: [FilterCompletion.Item], for text: String, caret: Int) {
            guard let editor, let textField, let window = textField.window,
                  textField.currentEditor() === editor,
                  editor.string == text,
                  editor.selectedRange() == NSRange(location: caret, length: 0) else { return }
            guard let first = items.first else {
                dismissSuggestions()
                return
            }
            self.items = items
            itemsContext = (text, caret)
            panel.update(suggestions: items.map(Self.suggestion))

            // At the replaced text's start, but spanning the field's height so the list clears it.
            let caretRect = editor.firstRect(forCharacterRange: NSRange(location: first.replacementRange.location, length: 0), actualRange: nil)
            let fieldRect = window.convertToScreen(textField.convert(textField.bounds, to: nil))
            let anchor = NSRect(x: caretRect.minX, y: fieldRect.minY, width: 0, height: fieldRect.height)
            panel.show(
                anchoredTo: anchor,
                in: window,
                appearance: textField.effectiveAppearance,
                width: Self.panelWidth,
                gap: 2,
                preferringAbove: true
            )
            updateGhost()
            observe(window)
        }

        private static func suggestion(for item: FilterCompletion.Item) -> KeyCompletionSuggestion {
            KeyCompletionSuggestion(
                displayText: item.label,
                insertionText: item.insertText,
                detail: item.parameters == nil ? item.detail : nil,
                parameters: item.parameters,
                documentation: item.summary.map {
                    KeyCompletionDocumentation(name: item.label, parameters: item.parameters, summary: $0)
                }
            )
        }

        private func updateGhost() {
            guard let editor else { return }
            let caret = editor.selectedRange().location
            let ghost = selectedItem.flatMap { FilterCompletion.ghostText(for: $0, in: editor.string, caret: caret) }
            editor.showGhost(ghost, following: editor.string)
        }

        /// Inserts the selected suggestion, then offers what can follow it.
        private func acceptSelection() {
            guard let item = selectedItem, let editor, let textField, textField.currentEditor() === editor else {
                dismissSuggestions()
                return
            }
            isAccepting = true
            editor.insertText(item.insertText, replacementRange: item.replacementRange)
            let end = item.replacementRange.location + (item.insertText as NSString).length - item.caretOffset
            editor.setSelectedRange(NSRange(location: end, length: 0))
            isAccepting = false
            parent.text = textField.stringValue
            dismissSuggestions()
            requestCompletions(explicit: false)
        }

        func dismissSuggestions() {
            completionTask?.cancel()
            completionTask = nil
            panel.dismiss()
            items = []
            editor?.showGhost(nil, following: "")
            stopObserving()
        }

        /// Closes the list when the window stops being key, moves or resizes.
        private func observe(_ window: NSWindow) {
            guard observers.isEmpty else { return }
            let center = NotificationCenter.default
            let names: [Notification.Name] = [NSWindow.didResignKeyNotification, NSWindow.didMoveNotification, NSWindow.didResizeNotification]
            observers = names.map { name in
                center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.dismissSuggestions() }
                }
            }
        }

        private func stopObserving() {
            observers.forEach(NotificationCenter.default.removeObserver)
            observers.removeAll()
        }
    }
}

/// The filter field's AppKit field, which edits with a `GhostTextFieldEditor` of its own.
@MainActor
final class FilterExpressionNSTextField: InsetNSTextField {
    let ghostEditor = GhostTextFieldEditor.make()

    override var ownFieldEditor: NSTextView? {
        ghostEditor
    }
}

/// A field editor that draws a suggestion's rest after the text in the placeholder color, while
/// the caret is at the end of the text the suggestion was made for.
@MainActor
final class GhostTextFieldEditor: NSTextView {
    /// Called on a click in the text, which moves the caret away from the suggestions.
    var onMouseDown: (() -> Void)?

    private var ghost: (text: String, following: String)?

    static func make() -> GhostTextFieldEditor {
        let editor = GhostTextFieldEditor()
        editor.isFieldEditor = true
        editor.allowsUndo = true
        editor.isRichText = false
        editor.usesFontPanel = false
        editor.usesRuler = false
        editor.drawsBackground = false
        // Expressions aren't prose.
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.isContinuousSpellCheckingEnabled = false
        return editor
    }

    /// Shows `text` after the caret while the editor holds `following` with the caret at its end;
    /// nil or empty hides it.
    func showGhost(_ text: String?, following: String) {
        let newGhost = text.flatMap { $0.isEmpty ? nil : ($0, following) }
        guard newGhost?.0 != ghost?.text || newGhost?.1 != ghost?.following else { return }
        ghost = newGhost
        needsDisplay = true
    }

    /// Whether the ghost text is on screen.
    var isShowingGhost: Bool {
        guard let ghost, string == ghost.following else { return false }
        let end = (string as NSString).length
        return end > 0 && selectedRange() == NSRange(location: end, length: 0)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard isShowingGhost, let ghost, let layoutManager, let textContainer else { return }
        let lastGlyph = layoutManager.glyphIndexForCharacter(at: (string as NSString).length - 1)
        let line = layoutManager.lineFragmentRect(forGlyphAt: lastGlyph, effectiveRange: nil)
        let glyph = layoutManager.boundingRect(forGlyphRange: NSRange(location: lastGlyph, length: 1), in: textContainer)
        var attributes = typingAttributes
        attributes[.foregroundColor] = NSColor.placeholderTextColor
        NSAttributedString(string: ghost.text, attributes: attributes).draw(at: NSPoint(
            x: glyph.maxX + textContainerOrigin.x,
            y: line.minY + textContainerOrigin.y
        ))
    }

    // Typing what the ghost text shows keeps the rest of it in place until new suggestions
    // arrive, rather than flickering. Anything else hides it, as the text no longer matches.
    override func didChangeText() {
        if let ghost, string.hasPrefix(ghost.following) {
            let typed = String(string.dropFirst(ghost.following.count))
            if !typed.isEmpty, ghost.text.hasPrefix(typed) {
                self.ghost = (String(ghost.text.dropFirst(typed.count)), string)
                if self.ghost?.text.isEmpty == true {
                    self.ghost = nil
                }
            }
        }
        if ghost != nil {
            needsDisplay = true
        }
        super.didChangeText()
    }

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        if ghost != nil {
            needsDisplay = true
        }
    }

    override func mouseDown(with event: NSEvent) {
        onMouseDown?()
        super.mouseDown(with: event)
    }
}
