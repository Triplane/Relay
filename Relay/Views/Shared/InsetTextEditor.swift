import AppKit
import SwiftUI

/// A multi-line plain-text editor on a filled field's background, whose whole box is the text
/// view. The margin around the text is the text view's container inset rather than padding
/// outside it, so a click anywhere in the box places the caret or starts a selection, exactly as a
/// click on the text does.
///
/// Like `TextEditor`, it grows to fit its text (never shorter than `minHeight`) when it isn't
/// given a height, as in a scrolling form, and fills and scrolls when it is. With `fixedHeight` it's
/// always that tall and scrolls its text instead.
struct InsetTextEditor: View {
    @Binding var text: String
    var minHeight: CGFloat = 80
    var fixedHeight: CGFloat? = nil

    @State private var isFocused = false

    var body: some View {
        InsetTextEditorRepresentable(
            text: $text,
            minHeight: minHeight,
            fixedHeight: fixedHeight,
            onFocusChange: { isFocused = $0 }
        )
        .filledFieldBackground(isFocused: isFocused)
    }
}

/// The text view itself, for a field that draws its own background. `InsetTextEditor` is this on
/// a filled field's.
struct InsetTextEditorRepresentable: NSViewRepresentable {
    @Binding var text: String
    let minHeight: CGFloat
    var fixedHeight: CGFloat? = nil
    /// Where it stops growing and scrolls its text instead, when it isn't given a height.
    var maxHeight: CGFloat = .greatestFiniteMagnitude
    /// Room kept below the text for a control laid over the box's bottom edge.
    var bottomMargin: CGFloat = 0
    let onFocusChange: (Bool) -> Void
    /// Return sends instead of adding a line, as in a chat. Shift or Option still adds one.
    var onReturn: (() -> Void)? = nil

    /// The text sits 8pt in from every edge: the container inset above and below, and the line
    /// fragment padding at the sides. A TextKit 1 text view doesn't take clicks in the trailing
    /// strip of a horizontal container inset, so the sides use padding instead.
    static let verticalInset: CGFloat = 8
    static let lineFragmentPadding: CGFloat = 8
    static let font = NSFont.systemFont(ofSize: NSFont.systemFontSize)

    func makeNSView(context: Context) -> NSScrollView {
        // TextKit 1, as `TextEditor` uses, so the variable tooltip can read its layout manager.
        let textView = InsetNSTextView(usingTextLayoutManager: false)
        textView.delegate = context.coordinator
        textView.onFocusChange = { [weak coordinator = context.coordinator] focused in
            coordinator?.parent.onFocusChange(focused)
        }
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.usesFindBar = true
        textView.drawsBackground = false
        textView.font = Self.font
        textView.textColor = .textColor
        // A text view's inset is the same above and below, so the margin is shared between them
        // and `textContainerTop` moves the text back up.
        textView.textContainerInset = NSSize(width: 0, height: Self.verticalInset + bottomMargin / 2)
        textView.textContainerTop = Self.verticalInset
        textView.textContainer?.lineFragmentPadding = Self.lineFragmentPadding
        // Values here are keys, JSON and Markdown, where substitutions would corrupt them.
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = true
        textView.string = text

        let scrollView = InsetScrollView()
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        // Keeps the scroller where a padded `TextEditor`'s was, inside the margin.
        scrollView.scrollerInsets = NSEdgeInsets(top: Self.verticalInset, left: 0, bottom: Self.verticalInset + bottomMargin, right: 3)
        scrollView.documentView = textView
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let textView = scrollView.documentView as? NSTextView else { return }

        // Leave a composition in progress alone; its text reaches the binding when it's committed.
        if textView.string != text, !textView.hasMarkedText() {
            textView.string = text
        }

        let isEnabled = context.environment.isEnabled
        // `TextEditor` stops interaction when disabled without dimming its text, and so does this.
        if textView.isEditable != isEnabled {
            textView.isEditable = isEnabled
            textView.isSelectable = isEnabled
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        let width = proposal.width ?? nsView.frame.width
        if let fixedHeight {
            return CGSize(width: width, height: fixedHeight)
        }
        if let height = proposal.height {
            return CGSize(width: width, height: max(height, minHeight))
        }
        let content = context.coordinator.textHeight(forWidth: width) + Self.verticalInset * 2 + bottomMargin
        return CGSize(width: width, height: min(max(ceil(content), minHeight), maxHeight))
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: InsetTextEditorRepresentable
        private var measured: (text: String, width: CGFloat, height: CGFloat)?

        init(parent: InsetTextEditorRepresentable) {
            self.parent = parent
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            parent.text = textView.string
        }

        func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard selector == #selector(NSResponder.insertNewline(_:)),
                  let onReturn = parent.onReturn,
                  !textView.hasMarkedText(),
                  NSApp.currentEvent?.modifierFlags.contains(.shift) != true else { return false }
            onReturn()
            return true
        }

        /// The laid-out height of the text at this box width, measured apart from the text view
        /// so it doesn't depend on the view's current size.
        func textHeight(forWidth width: CGFloat) -> CGFloat {
            let text = parent.text
            if let measured, measured.text == text, measured.width == width {
                return measured.height
            }
            let storage = NSTextStorage(string: text, attributes: [.font: InsetTextEditorRepresentable.font])
            let layoutManager = NSLayoutManager()
            let container = NSTextContainer(size: NSSize(
                width: width,
                height: .greatestFiniteMagnitude
            ))
            container.lineFragmentPadding = InsetTextEditorRepresentable.lineFragmentPadding
            layoutManager.addTextContainer(container)
            storage.addLayoutManager(layoutManager)
            layoutManager.ensureLayout(for: container)
            // An empty text still shows one line, but without a text view there are no typing
            // attributes to size it from.
            let height = text.isEmpty
                ? layoutManager.defaultLineHeight(for: InsetTextEditorRepresentable.font)
                : layoutManager.usedRect(for: container).height
            measured = (text, width, height)
            return height
        }
    }
}

/// Keeps the text view at the top of the clip view and at least as tall as it, so it covers the
/// whole box. SwiftUI sizes the scroll view up from zero after the text view has laid out its
/// text, and autoresizing alone carries the text view up out of view as the clip view grows.
@MainActor
private final class InsetScrollView: NSScrollView {
    override func tile() {
        super.tile()
        guard let textView = documentView as? NSTextView else { return }
        textView.minSize = NSSize(width: 0, height: contentSize.height)
        if textView.frame.origin != .zero {
            textView.setFrameOrigin(.zero)
        }
        textView.sizeToFit()
    }
}

/// Reports focus as it's gained and lost; `textDidBeginEditing` waits for the first change.
@MainActor
private final class InsetNSTextView: NSTextView {
    var onFocusChange: ((Bool) -> Void)?
    /// How far the text sits from the top of the view, whatever `textContainerInset` says.
    var textContainerTop: CGFloat = 0

    override var textContainerOrigin: NSPoint {
        NSPoint(x: super.textContainerOrigin.x, y: textContainerTop)
    }

    override func becomeFirstResponder() -> Bool {
        let didBecome = super.becomeFirstResponder()
        if didBecome {
            onFocusChange?(true)
        }
        return didBecome
    }

    override func resignFirstResponder() -> Bool {
        let didResign = super.resignFirstResponder()
        if didResign {
            onFocusChange?(false)
        }
        return didResign
    }
}
