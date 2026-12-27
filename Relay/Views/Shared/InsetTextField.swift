import AppKit
import Carbon.HIToolbox
import SwiftUI

/// How an `InsetTextField` draws its box.
enum InsetTextFieldStyle {
    /// Fills the space it's given, with a ring only on hover and focus, for fields in a key/value
    /// row or a toolbar slot.
    case bordered
    /// On a tinted background at a fixed height, for fields that stand on their own in a form.
    case filled
    /// No box at all, filling the space it's given, for a field that a bar of its own sets off,
    /// such as a search field heading a list.
    case plain
}

/// Keys an `InsetTextField` can hand to its owner rather than its field editor.
enum InsetTextFieldCommand {
    /// The Up Arrow.
    case moveUp
    /// The Down Arrow.
    case moveDown
    /// Escape.
    case cancel
}

/// How an `InsetTextField` shows its text.
enum InsetTextFieldMasking {
    case none
    /// As dots, in an `NSSecureTextField`. Changing to or from it replaces the field, so it loses
    /// focus.
    case secure
    /// As dots, except while the pointer is over the field or it's being edited, as the Passwords
    /// app shows a password. It's the same field either way, so revealing it never moves focus.
    /// Otherwise it's treated as a secure field is: its value is withheld from accessibility,
    /// typing in it is hidden from other processes, text services such as spelling and text
    /// replacement don't see it, and a copy of it is marked concealed (`MaskedFieldEditor`).
    case revealOnHover
}

/// A single-line text field whose whole box is the AppKit control. Its text is inset inside the
/// control rather than padded outside it, so a click anywhere in the box places the caret, starts
/// a drag selection and shows the I-beam, exactly as a click on the text does.
///
/// It's an `NSViewRepresentable` underneath, so it takes no part in `@FocusState`: callers that
/// want the caret in it, such as a newly added row, set `focusRequest` until
/// `onFocusRequestFulfilled` is called.
struct InsetTextField: View {
    let title: String
    @Binding var text: String
    var prompt: String?
    var style: InsetTextFieldStyle
    var masking: InsetTextFieldMasking
    var focusRequest: Bool
    var onFocusRequestFulfilled: () -> Void
    /// Called when Return is pressed in the field.
    var onSubmit: (() -> Void)?
    /// Called when the field gains or loses focus.
    var onFocusChange: ((Bool) -> Void)?
    /// Offered Up Arrow, Down Arrow and Escape before the field editor; returns whether it handled
    /// the key. A search field uses it to move through its results.
    var onCommand: ((InsetTextFieldCommand) -> Bool)?
    /// False shows the field as disabled while its accessories stay usable, such as a stored
    /// value's placeholder beside a button that clears it.
    var isEditable: Bool
    /// Views inside the box, before and after the text, such as a `SubtleIconButtonStyle` button.
    /// They're within the ring but not part of the AppKit field, so clicks reach them.
    private var leadingAccessory: AnyView?
    private var trailingAccessory: AnyView?

    @State private var isFocused = false

    /// `title` is the accessibility label, and the placeholder unless there's a `prompt`.
    init(
        _ title: String,
        text: Binding<String>,
        prompt: String? = nil,
        style: InsetTextFieldStyle = .bordered,
        masking: InsetTextFieldMasking = .none,
        focusRequest: Bool = false,
        onFocusRequestFulfilled: @escaping () -> Void = {},
        onSubmit: (() -> Void)? = nil,
        onFocusChange: ((Bool) -> Void)? = nil,
        onCommand: ((InsetTextFieldCommand) -> Bool)? = nil,
        isEditable: Bool = true
    ) {
        self.onCommand = onCommand
        self.isEditable = isEditable
        self.title = title
        self._text = text
        self.prompt = prompt
        self.style = style
        self.masking = masking
        self.focusRequest = focusRequest
        self.onFocusRequestFulfilled = onFocusRequestFulfilled
        self.onSubmit = onSubmit
        self.onFocusChange = onFocusChange
    }

    /// Puts `content` inside the box before the text.
    func leadingAccessory<Content: View>(@ViewBuilder _ content: () -> Content) -> InsetTextField {
        var field = self
        field.leadingAccessory = AnyView(content())
        return field
    }

    /// Puts `content` inside the box after the text.
    func trailingAccessory<Content: View>(@ViewBuilder _ content: () -> Content) -> InsetTextField {
        var field = self
        field.trailingAccessory = AnyView(content())
        return field
    }

    var body: some View {
        HStack(spacing: 0) {
            if let leadingAccessory {
                leadingAccessory
                    .padding(.vertical, InsetTextFieldSupport.accessoryInset)
                    .padding(.leading, InsetTextFieldSupport.accessoryInset)
            }
            field
            if let trailingAccessory {
                trailingAccessory
                    .padding(.vertical, InsetTextFieldSupport.accessoryInset)
                    .padding(.trailing, InsetTextFieldSupport.accessoryInset)
            }
        }
        // SwiftUI can't see where the cell draws its text, so give it the baseline for grids
        // aligned on text baselines. The field is the box's full height, so it's the box's too.
        // Layout runs on the main thread, though alignment guides aren't marked as such.
        .alignmentGuide(.firstTextBaseline) { d in
            let height = d.height
            return MainActor.assumeIsolated { InsetTextFieldSupport.baseline(inHeight: height) }
        }
        .alignmentGuide(.lastTextBaseline) { d in
            let height = d.height
            return MainActor.assumeIsolated { InsetTextFieldSupport.baseline(inHeight: height) }
        }
        .insetTextFieldChrome(style, isFocused: isFocused)
    }

    private var field: some View {
        InsetTextFieldRepresentable(
            title: title,
            text: $text,
            placeholder: prompt ?? title,
            style: style,
            masking: masking,
            focusRequest: focusRequest,
            onFocusRequestFulfilled: onFocusRequestFulfilled,
            onSubmit: onSubmit,
            onFocusChange: { focused in
                isFocused = focused
                onFocusChange?(focused)
            },
            onCommand: onCommand,
            isEditable: isEditable
        )
        // A secure field is a different AppKit control, so masking or revealing replaces it.
        .id(masking == .secure)
    }
}

extension View {
    /// Draws an `InsetTextField`'s ring, and for `.filled` its background, around a view of the
    /// same box, such as `KeyCompletionTextField`.
    func insetTextFieldChrome(_ style: InsetTextFieldStyle, isFocused: Bool) -> some View {
        modifier(InsetTextFieldChrome(style: style, isFocused: isFocused))
    }
}

private struct InsetTextFieldChrome: ViewModifier {
    let style: InsetTextFieldStyle
    let isFocused: Bool
    @State private var isHovered = false
    @Environment(\.theme) private var theme

    func body(content: Content) -> some View {
        switch style {
        case .bordered:
            content
                .background(
                    RoundedRectangle(cornerRadius: Metrics.CornerRadius.field)
                        .stroke(
                            isFocused ? theme.accentColor : (isHovered ? theme.fieldHoverRing : Color.clear),
                            lineWidth: 2
                        )
                )
                .onHover { hovering in
                    isHovered = hovering
                }
        case .filled:
            content.filledFieldBackground(isFocused: isFocused)
        case .plain:
            content
        }
    }
}

private struct InsetTextFieldRepresentable: NSViewRepresentable {
    let title: String
    @Binding var text: String
    let placeholder: String
    let style: InsetTextFieldStyle
    let masking: InsetTextFieldMasking
    let focusRequest: Bool
    let onFocusRequestFulfilled: () -> Void
    let onSubmit: (() -> Void)?
    let onFocusChange: (Bool) -> Void
    var onCommand: ((InsetTextFieldCommand) -> Bool)?
    var isEditable = true

    func makeNSView(context: Context) -> NSTextField {
        let textField: NSTextField & InsetTextFieldControl = masking == .secure ? InsetNSSecureTextField() : InsetNSTextField()
        InsetTextFieldSupport.configure(textField)
        textField.stringValue = text
        textField.delegate = context.coordinator
        textField.onBecomeFirstResponder = { [weak coordinator = context.coordinator] in
            coordinator?.parent.onFocusChange(true)
        }
        return textField
    }

    func updateNSView(_ textField: NSTextField, context: Context) {
        context.coordinator.parent = self

        InsetTextFieldSupport.update(textField, value: text, placeholder: placeholder)
        textField.setAccessibilityLabel(title)
        (textField as? InsetNSTextField)?.revealsOnHover = masking == .revealOnHover
        textField.target = onSubmit == nil ? nil : context.coordinator
        textField.action = onSubmit == nil ? nil : #selector(Coordinator.submit(_:))

        let isEnabled = context.environment.isEnabled && isEditable
        if textField.isEnabled != isEnabled {
            // Disabling the field doesn't end an edit in progress, so leave its field editor first.
            if !isEnabled, textField.currentEditor() != nil {
                textField.window?.makeFirstResponder(nil)
            }
            textField.isEnabled = isEnabled
            textField.isEditable = isEnabled
            textField.isSelectable = isEnabled
            textField.window?.invalidateCursorRects(for: textField)
        }

        guard isEnabled, let control = textField as? any InsetTextFieldControl else { return }
        InsetTextFieldSupport.requestFocus(focusRequest, in: control, then: onFocusRequestFulfilled)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSTextField, context: Context) -> CGSize? {
        InsetTextFieldSupport.size(for: proposal, style: style, textField: nsView)
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: InsetTextFieldRepresentable

        init(parent: InsetTextFieldRepresentable) {
            self.parent = parent
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let textField = notification.object as? NSTextField else { return }
            parent.text = textField.stringValue
        }

        func controlTextDidEndEditing(_ notification: Notification) {
            parent.onFocusChange(false)
        }

        @objc func submit(_ sender: Any?) {
            parent.onSubmit?()
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            guard let onCommand = parent.onCommand else { return false }
            let command: InsetTextFieldCommand
            switch commandSelector {
            case #selector(NSResponder.moveUp(_:)): command = .moveUp
            case #selector(NSResponder.moveDown(_:)): command = .moveDown
            case #selector(NSResponder.cancelOperation(_:)): command = .cancel
            default: return false
            }
            return onCommand(command)
        }
    }
}

// MARK: - AppKit

/// What `InsetNSTextField` and `InsetNSSecureTextField` share. They can't share a superclass,
/// since a secure field has to be an `NSSecureTextField`.
@MainActor
protocol InsetTextFieldControl: NSTextField {
    /// AppKit reports begin-editing only on the first change, so focus is read from this instead.
    var onBecomeFirstResponder: (() -> Void)? { get set }
    /// Focus requests waiting for the field's next layout.
    var pendingIntents: PendingIntents { get }
}

/// A borderless text field that draws and edits its text inset within its bounds, so the margin
/// around the text is part of the field. Used by `InsetTextField` and `KeyCompletionTextField`.
@MainActor
class InsetNSTextField: NSTextField, InsetTextFieldControl {
    var onBecomeFirstResponder: (() -> Void)?
    let pendingIntents = PendingIntents()

    /// Draws the text as dots unless the pointer is over the field or it's being edited
    /// (`InsetTextFieldMasking.revealOnHover`). The field editor always shows the text as typed.
    var revealsOnHover = false {
        didSet {
            guard revealsOnHover != oldValue else { return }
            if let hoverTrackingArea {
                removeTrackingArea(hoverTrackingArea)
                self.hoverTrackingArea = nil
                isHovered = false
            }
            // Added once: `.inVisibleRect` keeps it on the visible part of the field through
            // scrolling and resizing. Replacing it then could miss the pointer leaving.
            if revealsOnHover {
                let area = NSTrackingArea(
                    rect: .zero,
                    options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                    owner: self
                )
                addTrackingArea(area)
                hoverTrackingArea = area
            }
            needsDisplay = true
        }
    }

    private var hoverTrackingArea: NSTrackingArea?
    private var resignKeyObserver: NSObjectProtocol?

    /// The field editor a masked field edits with, made when it's first edited. It's kept here
    /// rather than on the cell, which AppKit may copy.
    private(set) lazy var maskedFieldEditor = MaskedFieldEditor.make()

    /// The field editor the field edits with, or nil for the window's shared one. A subclass that
    /// draws in its editor, such as the response filter's, returns one of its own.
    var ownFieldEditor: NSTextView? {
        revealsOnHover ? maskedFieldEditor : nil
    }

    private var isHovered = false {
        didSet {
            if isHovered != oldValue, revealsOnHover {
                needsDisplay = true
            }
        }
    }

    /// Whether the cell draws dots in place of the text right now.
    var isMaskingText: Bool {
        revealsOnHover && !isHovered && currentEditor() == nil
    }

    override class var cellClass: AnyClass? {
        get { InsetTextFieldCell.self }
        set {}
    }

    override func mouseEntered(with event: NSEvent) {
        if let area = event.trackingArea, area === hoverTrackingArea {
            isHovered = true
        } else {
            super.mouseEntered(with: event)
        }
    }

    override func mouseExited(with event: NSEvent) {
        if let area = event.trackingArea, area === hoverTrackingArea {
            isHovered = false
        } else {
            super.mouseExited(with: event)
        }
    }

    // The tracking area stops with the window's key status without saying the pointer left, so
    // mask the text again rather than leaving it shown in a window that isn't in use.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        pendingIntents.viewDidMoveToWindow(self)
        if let resignKeyObserver {
            NotificationCenter.default.removeObserver(resignKeyObserver)
            self.resignKeyObserver = nil
        }
        isHovered = false
        guard let window else { return }
        resignKeyObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.isHovered = false
            }
        }
    }

    override func becomeFirstResponder() -> Bool {
        let didBecome = super.becomeFirstResponder()
        if didBecome {
            InsetTextFieldSupport.placeCaretForClick(in: self)
            onBecomeFirstResponder?()
        }
        return didBecome
    }

    override func mouseDown(with event: NSEvent) {
        InsetTextFieldSupport.mouseDown(with: event, in: self) { super.mouseDown(with: $0) }
    }

    override func resetCursorRects() {
        InsetTextFieldSupport.resetCursorRects(in: self) { super.resetCursorRects() }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        InsetTextFieldSupport.relayoutEditor(in: self)
    }

    override func layout() {
        super.layout()
        pendingIntents.fulfill(in: self)
    }

    // AppKit outsets a borderless field 2pt each side; the inset text accounts for that instead,
    // so the field's frame is exactly its box.
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsetsZero }
}

/// `InsetNSTextField`'s secure counterpart.
@MainActor
final class InsetNSSecureTextField: NSSecureTextField, InsetTextFieldControl {
    var onBecomeFirstResponder: (() -> Void)?
    let pendingIntents = PendingIntents()

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        pendingIntents.viewDidMoveToWindow(self)
    }

    override class var cellClass: AnyClass? {
        get { InsetSecureTextFieldCell.self }
        set {}
    }

    override func becomeFirstResponder() -> Bool {
        let didBecome = super.becomeFirstResponder()
        if didBecome {
            InsetTextFieldSupport.placeCaretForClick(in: self)
            onBecomeFirstResponder?()
        }
        return didBecome
    }

    override func mouseDown(with event: NSEvent) {
        InsetTextFieldSupport.mouseDown(with: event, in: self) { super.mouseDown(with: $0) }
    }

    override func resetCursorRects() {
        InsetTextFieldSupport.resetCursorRects(in: self) { super.resetCursorRects() }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        InsetTextFieldSupport.relayoutEditor(in: self)
    }

    override func layout() {
        super.layout()
        pendingIntents.fulfill(in: self)
    }

    // AppKit outsets a borderless field 2pt each side; the inset text accounts for that instead,
    // so the field's frame is exactly its box.
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsetsZero }
}

// The cells draw the text as a plain cell would in the text rect, by way of
// `drawingRect(forBounds:)`, so anything that asks a cell where its text is (such as variable
// tooltips' hit-testing) gets the inset rect. Editing is positioned from the frame passed to edit
// and select, not from `drawingRect(forBounds:)`, so those take the editor rect, which puts the
// field editor's text in the same place.
private final class InsetTextFieldCell: NSTextFieldCell {
    override func drawingRect(forBounds rect: NSRect) -> NSRect {
        super.drawingRect(forBounds: InsetTextFieldSupport.textRect(in: rect, controlView: controlView))
    }

    // A masked field draws its value through a secure cell set up as this one is, so the dots
    // are the size and spacing of a real secure field's and sit where the text would. The field's
    // own value is never touched, so nothing editing or reading it sees the dots. An empty field
    // draws its placeholder as usual.
    override func drawInterior(withFrame cellFrame: NSRect, in controlView: NSView) {
        guard let field = controlView as? InsetNSTextField,
              field.isMaskingText,
              !stringValue.isEmpty
        else {
            super.drawInterior(withFrame: cellFrame, in: controlView)
            return
        }
        let mask = InsetSecureTextFieldCell(textCell: stringValue)
        mask.controlView = controlView
        mask.font = font
        mask.textColor = textColor
        mask.isEnabled = isEnabled
        mask.isEditable = isEditable
        mask.isSelectable = isSelectable
        mask.lineBreakMode = lineBreakMode
        mask.alignment = alignment
        mask.isBordered = isBordered
        mask.isBezeled = isBezeled
        mask.drawsBackground = drawsBackground
        mask.usesSingleLineMode = usesSingleLineMode
        mask.wraps = wraps
        mask.isScrollable = isScrollable
        mask.drawInterior(withFrame: cellFrame, in: controlView)
    }

    override func edit(withFrame rect: NSRect, in controlView: NSView, editor textObj: NSText, delegate: Any?, event: NSEvent?) {
        super.edit(withFrame: InsetTextFieldSupport.editorRect(in: rect, editor: textObj, controlView: controlView), in: controlView, editor: textObj, delegate: delegate, event: event)
    }

    override func select(withFrame rect: NSRect, in controlView: NSView, editor textObj: NSText, delegate: Any?, start selStart: Int, length selLength: Int) {
        super.select(withFrame: InsetTextFieldSupport.editorRect(in: rect, editor: textObj, controlView: controlView), in: controlView, editor: textObj, delegate: delegate, start: selStart, length: selLength)
    }

    override func endEditing(_ textObj: NSText) {
        InsetTextFieldSupport.restore(textObj)
        super.endEditing(textObj)
    }

    // A masked field, among others, edits with its own field editor rather than the window's
    // shared one.
    override func fieldEditor(for controlView: NSView) -> NSTextView? {
        (controlView as? InsetNSTextField)?.ownFieldEditor ?? super.fieldEditor(for: controlView)
    }

    // The cell, not the field, is the accessibility element. A masked field reports itself as a
    // secure text field does: by its subrole, with an empty value.
    private var isMasked: Bool {
        (controlView as? InsetNSTextField)?.revealsOnHover == true
    }

    override func accessibilitySubrole() -> NSAccessibility.Subrole? {
        isMasked ? .secureTextField : super.accessibilitySubrole()
    }

    override func accessibilityValue() -> Any? {
        isMasked ? "" : super.accessibilityValue()
    }

    override func accessibilityNumberOfCharacters() -> Int {
        isMasked ? 0 : super.accessibilityNumberOfCharacters()
    }

    override func accessibilitySelectedText() -> String? {
        isMasked ? "" : super.accessibilitySelectedText()
    }

    override func accessibilityString(for range: NSRange) -> String? {
        isMasked ? "" : super.accessibilityString(for: range)
    }

    override func accessibilityAttributedString(for range: NSRange) -> NSAttributedString? {
        isMasked ? NSAttributedString() : super.accessibilityAttributedString(for: range)
    }

    override func accessibilityRTF(for range: NSRange) -> Data? {
        isMasked ? nil : super.accessibilityRTF(for: range)
    }
}

/// The field editor a masked field (`InsetTextFieldMasking.revealOnHover`) edits with, so its
/// value gets what a secure field's does even though it's shown while editing:
///
/// - Secure event input is on while it's being typed in and the app is active, so other
///   processes' event taps and key monitors don't see the keystrokes.
/// - Accessibility gets a secure text field with an empty value, as from `NSSecureTextView`.
/// - Copying still works, but the pasteboard item is marked `org.nspasteboard.ConcealedType`, so
///   clipboard managers leave it out of their history.
/// - No text service sees or changes what's typed: spelling and grammar checking, autocorrect,
///   text replacement, smart quotes and dashes, link and data detection, completion, inline
///   predictions and Writing Tools are off and can't be turned on, no service is sent the
///   selection, and only Roman input sources are allowed, as in a secure field, so a third-party
///   input method isn't handed the keystrokes. It takes only the actions in `allowedActions`,
///   from menus and key bindings alike, so one a later macOS adds is refused until it's listed.
/// - Its context menu is a secure field's (Cut, Copy, Paste, Delete, Select All), so nothing
///   offers to look up, translate, share or speak the value, and Look Up gestures do nothing.
/// - Selected text can't be dragged out.
///
/// Otherwise it's set up as the window's shared field editor is.
@MainActor
final class MaskedFieldEditor: NSTextView {
    static let concealedType = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")

    /// Whether this editor turned secure event input on. Secure event input is counted across the
    /// process, so every enable is paired with exactly one disable.
    private(set) var holdsSecureEventInput = false
    /// Whether the app is active. Tests replace it.
    var isApplicationActive: () -> Bool = { NSApp.isActive }

    private var isEditing = false
    private var observers: [NSObjectProtocol] = []

    static func make() -> MaskedFieldEditor {
        let editor = MaskedFieldEditor()
        editor.isFieldEditor = true
        editor.allowsUndo = true
        editor.isRichText = false
        editor.usesFontPanel = false
        editor.usesRuler = false
        editor.drawsBackground = false
        editor.restrictInputSources()
        return editor
    }

    override func becomeFirstResponder() -> Bool {
        let didBecome = super.becomeFirstResponder()
        if didBecome {
            isEditing = true
            restrictInputSources()
            updateSecureEventInput()
        }
        return didBecome
    }

    private func restrictInputSources() {
        inputContext?.allowedInputSourceLocales = [NSAllRomanInputSourcesLocaleIdentifier]
    }

    // MARK: Text services

    // Fixed off, rather than set off, so neither the Edit menu nor a change to the user's
    // defaults turns them back on.
    override var isContinuousSpellCheckingEnabled: Bool { get { false } set {} }
    override var isGrammarCheckingEnabled: Bool { get { false } set {} }
    override var isAutomaticSpellingCorrectionEnabled: Bool { get { false } set {} }
    override var isAutomaticTextReplacementEnabled: Bool { get { false } set {} }
    override var isAutomaticQuoteSubstitutionEnabled: Bool { get { false } set {} }
    override var isAutomaticDashSubstitutionEnabled: Bool { get { false } set {} }
    override var isAutomaticLinkDetectionEnabled: Bool { get { false } set {} }
    override var isAutomaticDataDetectionEnabled: Bool { get { false } set {} }
    override var isAutomaticTextCompletionEnabled: Bool { get { false } set {} }
    override var inlinePredictionType: NSTextInputTraitType { get { .no } set {} }
    override var writingToolsBehavior: NSWritingToolsBehavior { get { .none } set {} }

    /// The only actions it takes, from a menu or from the keyboard: cut, copy, paste, delete,
    /// select all, undo, and the key bindings' movement and editing commands, with the commands a
    /// field's owner handles (Return, Tab, Escape). Everything else, whether a text service,
    /// a transformation that hands the text to the system, or one a later macOS adds, is refused:
    /// disabled in menus and ignored from key bindings, such as completion's Option-Escape.
    static let allowedActions: Set<Selector> = Set([
        // Edit menu and the context menu.
        "cut:", "copy:", "paste:", "pasteAsPlainText:", "delete:", "selectAll:", "undo:", "redo:",
        // Insertion and the commands a field's owner handles.
        "insertNewline:", "insertNewlineIgnoringFieldEditor:", "insertLineBreak:", "insertParagraphSeparator:",
        "insertTab:", "insertTabIgnoringFieldEditor:", "insertBacktab:",
        "insertSingleQuoteIgnoringSubstitution:", "insertDoubleQuoteIgnoringSubstitution:",
        "cancelOperation:", "noop:",
        // Movement.
        "moveForward:", "moveBackward:", "moveLeft:", "moveRight:", "moveUp:", "moveDown:",
        "moveWordForward:", "moveWordBackward:", "moveWordLeft:", "moveWordRight:",
        "moveToBeginningOfLine:", "moveToEndOfLine:", "moveToLeftEndOfLine:", "moveToRightEndOfLine:",
        "moveToBeginningOfParagraph:", "moveToEndOfParagraph:", "moveParagraphForwardAndModifySelection:",
        "moveParagraphBackwardAndModifySelection:", "moveToBeginningOfDocument:", "moveToEndOfDocument:",
        "pageUp:", "pageDown:", "centerSelectionInVisibleArea:",
        "scrollPageUp:", "scrollPageDown:", "scrollLineUp:", "scrollLineDown:",
        "scrollToBeginningOfDocument:", "scrollToEndOfDocument:",
        // Extending the selection.
        "moveForwardAndModifySelection:", "moveBackwardAndModifySelection:",
        "moveLeftAndModifySelection:", "moveRightAndModifySelection:",
        "moveUpAndModifySelection:", "moveDownAndModifySelection:",
        "moveWordForwardAndModifySelection:", "moveWordBackwardAndModifySelection:",
        "moveWordLeftAndModifySelection:", "moveWordRightAndModifySelection:",
        "moveToBeginningOfLineAndModifySelection:", "moveToEndOfLineAndModifySelection:",
        "moveToLeftEndOfLineAndModifySelection:", "moveToRightEndOfLineAndModifySelection:",
        "moveToBeginningOfParagraphAndModifySelection:", "moveToEndOfParagraphAndModifySelection:",
        "moveToBeginningOfDocumentAndModifySelection:", "moveToEndOfDocumentAndModifySelection:",
        "pageUpAndModifySelection:", "pageDownAndModifySelection:",
        "selectWord:", "selectLine:", "selectParagraph:",
        "setMark:", "selectToMark:", "swapWithMark:",
        // Deletion and in-place editing.
        "deleteForward:", "deleteBackward:", "deleteBackwardByDecomposingPreviousCharacter:",
        "deleteWordForward:", "deleteWordBackward:", "deleteToBeginningOfLine:", "deleteToEndOfLine:",
        "deleteToBeginningOfParagraph:", "deleteToEndOfParagraph:", "deleteToMark:", "yank:",
        "transpose:", "transposeWords:", "capitalizeWord:", "lowercaseWord:", "uppercaseWord:",
    ].map(NSSelectorFromString))

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        guard let action = item.action, Self.allowedActions.contains(action) else { return false }
        return super.validateUserInterfaceItem(item)
    }

    override func doCommand(by selector: Selector) {
        guard Self.allowedActions.contains(selector) else { return }
        super.doCommand(by: selector)
    }

    // A text view answers Escape (`cancelOperation:`, which is allowed so a field's owner can
    // handle it) by offering completions, without going through either check above.
    override func complete(_ sender: Any?) {}

    // Services that take the selection aren't offered it; ones that only insert text still are.
    override func validRequestor(forSendType sendType: NSPasteboard.PasteboardType?, returnType: NSPasteboard.PasteboardType?) -> Any? {
        sendType == nil ? super.validRequestor(forSendType: sendType, returnType: returnType) : nil
    }

    // MARK: Context menu, Look Up and dragging

    /// A secure field's context menu, without the items a text view adds for the selection.
    static func contextMenu() -> NSMenu {
        let menu = NSMenu()
        menu.automaticallyInsertsWritingToolsItems = false
        menu.allowsContextMenuPlugIns = false
        let items: [(String, Selector)] = [
            ("Cut", #selector(NSText.cut(_:))),
            ("Copy", #selector(NSText.copy(_:))),
            ("Paste", #selector(NSText.paste(_:))),
            ("Delete", #selector(NSText.delete(_:))),
            ("Select All", #selector(NSText.selectAll(_:)))
        ]
        for (title, action) in items {
            menu.addItem(withTitle: title, action: action, keyEquivalent: "")
        }
        return menu
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        Self.contextMenu()
    }

    // Force click and three-finger tap.
    override func quickLook(with event: NSEvent) {}

    override func quickLookPreviewItems(_ sender: Any?) {}

    // A drag would put the text on the drag pasteboard, which any app can read, so none starts.
    override func dragSelection(with event: NSEvent, offset mouseOffset: NSSize, slideBack: Bool) -> Bool {
        false
    }

    override func resignFirstResponder() -> Bool {
        let didResign = super.resignFirstResponder()
        if didResign {
            isEditing = false
            updateSecureEventInput()
        }
        return didResign
    }

    // It's in a window only while it's editing, so it watches the app and the window only then.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
        observers = []
        if let window {
            let center = NotificationCenter.default
            let update: @Sendable (Notification) -> Void = { [weak self] _ in
                MainActor.assumeIsolated { self?.updateSecureEventInput() }
            }
            observers = [
                center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main, using: update),
                center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main, using: update),
                // Closing the window mid-edit may not resign the editor first.
                center.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.isEditing = false
                        self?.updateSecureEventInput()
                    }
                }
            ]
        }
        updateSecureEventInput()
    }

    private func updateSecureEventInput() {
        let wantsSecureEventInput = isEditing && window != nil && isApplicationActive()
        guard wantsSecureEventInput != holdsSecureEventInput else { return }
        if wantsSecureEventInput {
            EnableSecureEventInput()
        } else {
            DisableSecureEventInput()
        }
        holdsSecureEventInput = wantsSecureEventInput
    }

    override func writeSelection(to pboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
        guard super.writeSelection(to: pboard, types: types) else { return false }
        pboard.addTypes([Self.concealedType], owner: nil)
        pboard.setData(Data(), forType: Self.concealedType)
        return true
    }

    override func accessibilitySubrole() -> NSAccessibility.Subrole? {
        .secureTextField
    }

    override func accessibilityValue() -> String? {
        ""
    }

    override func accessibilityNumberOfCharacters() -> Int {
        0
    }

    override func accessibilitySelectedText() -> String? {
        ""
    }

    override func accessibilityString(for range: NSRange) -> String? {
        ""
    }

    override func accessibilityAttributedString(for range: NSRange) -> NSAttributedString? {
        NSAttributedString()
    }

    override func accessibilityRTF(for range: NSRange) -> Data? {
        nil
    }
}

private final class InsetSecureTextFieldCell: NSSecureTextFieldCell {
    override func drawingRect(forBounds rect: NSRect) -> NSRect {
        super.drawingRect(forBounds: InsetTextFieldSupport.textRect(in: rect, controlView: controlView))
    }

    override func edit(withFrame rect: NSRect, in controlView: NSView, editor textObj: NSText, delegate: Any?, event: NSEvent?) {
        super.edit(withFrame: InsetTextFieldSupport.editorRect(in: rect, editor: textObj, controlView: controlView), in: controlView, editor: textObj, delegate: delegate, event: event)
    }

    override func select(withFrame rect: NSRect, in controlView: NSView, editor textObj: NSText, delegate: Any?, start selStart: Int, length selLength: Int) {
        super.select(withFrame: InsetTextFieldSupport.editorRect(in: rect, editor: textObj, controlView: controlView), in: controlView, editor: textObj, delegate: delegate, start: selStart, length: selLength)
    }

    override func endEditing(_ textObj: NSText) {
        InsetTextFieldSupport.restore(textObj)
        super.endEditing(textObj)
    }
}

@MainActor
enum InsetTextFieldSupport {
    /// The text rect's inset from the field's sides. The field editor's 2pt line fragment padding
    /// brings the text itself 8pt in.
    static let horizontalInset: CGFloat = 6
    /// An accessory's distance from the box's edges, which keeps a `SubtleIconButtonStyle`
    /// highlight clear of the 2pt ring (drawn 1pt inside the box).
    static let accessoryInset: CGFloat = 4
    /// A filled field's height: 28pt plus 4pt above and below, like a filled `BorderlessSelect`.
    static let filledHeight: CGFloat = 36
    static let font = NSFont.systemFont(ofSize: Metrics.FontSize.body, weight: .regular)

    /// The height of one line of text in a borderless field, which is the field's height without
    /// any inset.
    static let textHeight: CGFloat = {
        let cell = NSTextFieldCell(textCell: "")
        cell.font = font
        cell.isBordered = false
        cell.isBezeled = false
        return cell.cellSize.height
    }()

    static let baselineOffset = NSLayoutManager().defaultBaselineOffset(for: font)

    /// Sets up a field as borderless, single-line and scrolling, in the shared font.
    static func configure(_ textField: NSTextField) {
        textField.isBordered = false
        textField.isBezeled = false
        textField.drawsBackground = false
        textField.focusRingType = .none
        textField.font = font
        textField.usesSingleLineMode = true
        textField.cell?.wraps = false
        textField.cell?.isScrollable = true
    }

    /// Where the text goes in `bounds`: inset horizontally and one line high, centred vertically.
    static func textRect(in bounds: NSRect, controlView: NSView?) -> NSRect {
        let rect = NSRect(
            x: bounds.minX + horizontalInset,
            y: bounds.minY + (bounds.height - textHeight) / 2,
            width: max(bounds.width - horizontalInset * 2, 0),
            height: textHeight
        )
        return controlView?.backingAlignedRect(rect, options: .alignAllEdgesNearest) ?? rect
    }

    /// The field editor's frame: the text rect's width but the field's full height, with its line
    /// centred by the text container inset, so a click anywhere in the field is inside it.
    static func editorRect(in bounds: NSRect, editor: NSText, controlView: NSView) -> NSRect {
        let text = textRect(in: bounds, controlView: controlView)
        (editor as? NSTextView)?.textContainerInset = NSSize(width: 0, height: text.minY - bounds.minY)
        return NSRect(x: text.minX, y: bounds.minY, width: text.width, height: bounds.height)
    }

    /// Resizing a field while it's being edited has AppKit move the field editor to fit
    /// `drawingRect(forBounds:)`, the one-line text rect, but it keeps the text container inset
    /// that centred the line in the full-height editor, which pushed the text down by that inset.
    /// Wherever the editor now is, set the inset that puts its line back on the text rect.
    static func relayoutEditor(in textField: NSTextField) {
        guard let editor = textField.currentEditor() as? NSTextView else { return }
        let text = textRect(in: textField.bounds, controlView: textField)
        let editorFrame = textField.convert(editor.bounds, from: editor)
        // From the editor's top edge down to the text's.
        let top = textField.isFlipped ? text.minY - editorFrame.minY : editorFrame.maxY - text.maxY
        let inset = NSSize(width: 0, height: max(top, 0))
        if editor.textContainerInset != inset {
            editor.textContainerInset = inset
        }
    }

    /// Sets a field's value and placeholder, each only when it changed. Changing either while the
    /// field is being edited has AppKit set its field editor up again with no inset, which put the
    /// line at the top of the box, so the inset that centres it is put back.
    static func update(_ textField: NSTextField, value: String? = nil, placeholder: String?) {
        var changed = false
        if let value, textField.stringValue != value {
            textField.stringValue = value
            changed = true
        }
        if textField.placeholderString != placeholder {
            textField.placeholderString = placeholder
            changed = true
        }
        if changed {
            relayoutEditor(in: textField)
        }
    }

    /// The window shares its field editor among all its fields, so put its inset back.
    static func restore(_ editor: NSText) {
        (editor as? NSTextView)?.textContainerInset = .zero
    }

    /// The text baseline's distance from the top of a field this tall.
    static func baseline(inHeight height: CGFloat) -> CGFloat {
        (height - textHeight) / 2 + baselineOffset
    }

    /// A field's size: `.bordered` and `.plain` fill the proposal like a flexible frame (never
    /// shorter than a line), and `.filled` is a fixed height.
    static func size(for proposal: ProposedViewSize, style: InsetTextFieldStyle, textField: NSTextField) -> CGSize {
        let width = proposal.width ?? (ceil(textField.cell?.cellSize.width ?? 0) + horizontalInset * 2)
        switch style {
        case .bordered, .plain:
            return CGSize(width: width, height: max(proposal.height ?? textHeight, textHeight))
        case .filled:
            return CGSize(width: width, height: filledHeight)
        }
    }

    /// Makes the field first responder for a one-shot focus request when it's next laid out
    /// (`PendingIntents`): in its window, and after SwiftUI has finished updating it, so the
    /// focus change it reports isn't a change made during a view update. Driving focus off a
    /// two-way binding instead re-entered `makeFirstResponder` each time the field gained focus,
    /// which tore the field editor down. A field that's already being edited is left alone, since
    /// focusing it again would end the edit.
    static func requestFocus(_ focusRequest: Bool, in textField: any InsetTextFieldControl, then onFulfilled: @escaping () -> Void) {
        guard focusRequest, textField.currentEditor() == nil else { return }
        textField.pendingIntents.request(.focus, of: textField) { [weak textField] in
            guard let textField else { return }
            if textField.currentEditor() == nil {
                textField.window?.makeFirstResponder(textField)
            }
            onFulfilled()
        }
    }

    /// Becoming first responder selects all the text, and only then does the click that focused
    /// the field move the caret. Anything that draws in between, such as SwiftUI reacting to the
    /// focus change, flashes the whole value selected, so put the caret where the click is first.
    static func placeCaretForClick(in textField: NSTextField) {
        guard let event = NSApp.currentEvent,
              event.type == .leftMouseDown,
              let window = textField.window,
              event.windowNumber == window.windowNumber,
              textField.bounds.contains(textField.convert(event.locationInWindow, from: nil)),
              let editor = textField.currentEditor() as? NSTextView
        else { return }
        let index = editor.characterIndexForInsertion(at: editor.convert(event.locationInWindow, from: nil))
        editor.setSelectedRange(NSRange(location: index, length: 0))
    }

    /// While the field is being edited, a click in the margin beside the text lands on the field
    /// rather than the field editor, which only spans the text's width. Hand it to the field
    /// editor so it places the caret and tracks a drag just as a click on the text would.
    static func mouseDown(with event: NSEvent, in textField: NSTextField, otherwise: (NSEvent) -> Void) {
        if let editor = textField.currentEditor() {
            editor.mouseDown(with: event)
        } else {
            otherwise(event)
        }
    }

    /// Shows the I-beam over the whole field, margin included, while it can be edited or selected.
    static func resetCursorRects(in textField: NSTextField, otherwise: () -> Void) {
        if textField.isEnabled, textField.isEditable || textField.isSelectable {
            textField.addCursorRect(textField.bounds, cursor: .iBeam)
        } else {
            otherwise()
        }
    }
}
