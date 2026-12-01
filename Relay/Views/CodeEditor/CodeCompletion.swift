import AppKit

/// Completions for a position in a code editor.
struct CodeCompletionResult {
    var items: [ScriptCompletionItem]
    /// The UTF-16 range an accepted completion replaces.
    var replacementRange: NSRange
}

/// Supplies completions for the editor's text at a UTF-16 caret offset. `explicit` is true when
/// the user asked for completions (⌥⎋ or F5) rather than typing.
typealias CodeCompletionProvider = (_ text: String, _ caret: Int, _ explicit: Bool) -> CodeCompletionResult?

/// The script editor's completion provider for one phase.
func scriptCompletionProvider(for phase: ScriptPhase) -> CodeCompletionProvider {
    { text, caret, explicit in
        guard let context = ScriptCompletionContext.parse(text, caret: caret) else { return nil }
        let items = ScriptCompletionCatalog.suggestions(for: context, phase: phase, explicit: explicit)
        return items.isEmpty ? nil : CodeCompletionResult(items: Array(items.prefix(60)), replacementRange: context.replacementRange)
    }
}

/// Shows completions under a text view's caret, in the same panel the header-name fields use.
@MainActor
final class CodeCompletionSession {
    private let panel = KeyCompletionPanel()
    private weak var textView: NSTextView?
    private var result: CodeCompletionResult?
    private var observers: [NSObjectProtocol] = []
    /// Set while a completion is being inserted, so the edit doesn't reopen the panel.
    private(set) var isAccepting = false

    init() {
        panel.usesMonospacedTitles = true
        panel.onSelect = { [weak self] suggestion in
            self?.accept(suggestion)
        }
    }

    isolated deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
    }

    var isVisible: Bool { panel.isVisible }

    /// Recomputes completions at the caret, showing, moving or hiding the panel.
    func update(in textView: NSTextView, provider: CodeCompletionProvider, explicit: Bool) {
        let selection = textView.selectedRange()
        guard selection.length == 0, textView.isEditable,
              let result = provider(textView.string, selection.location, explicit),
              !result.items.isEmpty,
              let window = textView.window else {
            dismiss()
            return
        }
        // Nothing to add when the only suggestion is what's already typed.
        let typed = (textView.string as NSString).substring(with: result.replacementRange)
        if !explicit, result.items.count == 1, result.items[0].insertText == typed || result.items[0].label == typed {
            dismiss()
            return
        }

        self.textView = textView
        self.result = result
        panel.update(suggestions: result.items.map { item in
            KeyCompletionSuggestion(
                displayText: item.label,
                insertionText: item.insertText,
                // A method's parameters follow its name; other details, such as "module", sit at the end.
                detail: item.parameters == nil ? item.detail : nil,
                parameters: item.parameters,
                documentation: item.summary.map {
                    KeyCompletionDocumentation(name: item.label, parameters: item.parameters, summary: $0)
                }
            )
        })
        let caret = textView.firstRect(forCharacterRange: NSRange(location: result.replacementRange.location, length: 0), actualRange: nil)
        panel.show(anchoredTo: caret, in: window, appearance: textView.effectiveAppearance, width: 340, gap: 2)
        observe(window)
    }

    /// Handles navigation keys while the panel is open. Returns true when it used the command.
    func handle(_ selector: Selector) -> Bool {
        guard panel.isVisible else { return false }
        switch selector {
        case #selector(NSResponder.moveDown(_:)):
            panel.selectNext()
            return true
        case #selector(NSResponder.moveUp(_:)):
            panel.selectPrevious()
            return true
        case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertTab(_:)):
            guard let suggestion = panel.selectedSuggestion else { return false }
            accept(suggestion)
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            dismiss()
            return true
        default:
            return false
        }
    }

    func dismiss() {
        panel.dismiss()
        result = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
    }

    private func accept(_ suggestion: KeyCompletionSuggestion) {
        guard let textView, let result,
              let item = result.items.first(where: { $0.label == suggestion.displayText && $0.insertText == suggestion.insertionText }) else {
            dismiss()
            return
        }
        isAccepting = true
        defer { isAccepting = false }
        textView.insertText(item.insertText, replacementRange: result.replacementRange)
        let end = result.replacementRange.location + (item.insertText as NSString).length
        textView.setSelectedRange(NSRange(location: end - item.caretOffset, length: 0))
        dismiss()
    }

    private func observe(_ window: NSWindow) {
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        let names: [Notification.Name] = [NSWindow.didResignKeyNotification, NSWindow.didMoveNotification, NSWindow.didResizeNotification]
        observers = names.map { name in
            center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.dismiss() }
            }
        }
        if let clipView = textView?.enclosingScrollView?.contentView {
            observers.append(center.addObserver(forName: NSView.boundsDidChangeNotification, object: clipView, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.dismiss() }
            })
        }
    }
}
