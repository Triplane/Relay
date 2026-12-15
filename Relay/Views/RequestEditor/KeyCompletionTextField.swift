import AppKit
import SwiftUI

/// An `InsetTextField` (`.bordered` by default) that suggests completions in a panel below it.
struct KeyCompletionTextField: View {
    @Binding var text: String
    let placeholder: String
    let isEnabled: Bool
    /// One-shot request to take keyboard focus, for callers that create a row and want
    /// the caret in it, as `InsetTextField`'s.
    var focusRequest: Bool = false
    /// Called once the request above has been acted on, so the caller can clear it.
    var onFocusRequestFulfilled: () -> Void = {}
    let suggestionProvider: (String) -> [KeyCompletionSuggestion]
    /// `.bordered` in key/value rows; `.filled` for a field standing on its own in a form.
    var style: InsetTextFieldStyle = .bordered

    @State private var hasFocus = false

    var body: some View {
        KeyCompletionTextFieldRepresentable(
            text: $text,
            placeholder: placeholder,
            isEnabled: isEnabled,
            focusRequest: focusRequest,
            onFocusRequestFulfilled: onFocusRequestFulfilled,
            suggestionProvider: suggestionProvider,
            style: style,
            onFocusChange: { focused in
                hasFocus = focused
            }
        )
        .insetTextFieldChrome(style, isFocused: hasFocus)
    }
}

private struct KeyCompletionTextFieldRepresentable: NSViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let isEnabled: Bool
    let focusRequest: Bool
    let onFocusRequestFulfilled: () -> Void
    let suggestionProvider: (String) -> [KeyCompletionSuggestion]
    let style: InsetTextFieldStyle
    let onFocusChange: (Bool) -> Void

    func makeNSView(context: Context) -> AppearanceTrackingTextField {
        let textField = AppearanceTrackingTextField()
        InsetTextFieldSupport.configure(textField)
        textField.stringValue = text
        textField.placeholderString = placeholder
        textField.delegate = context.coordinator
        textField.setAccessibilityLabel(placeholder)
        context.coordinator.textField = textField
        textField.onEffectiveAppearanceChange = { [weak coordinator = context.coordinator] appearance in
            coordinator?.updatePanelAppearance(appearance)
        }
        textField.onBecomeFirstResponder = { [weak coordinator = context.coordinator] in
            coordinator?.handleBecameFirstResponder()
        }
        return textField
    }

    func updateNSView(_ textField: AppearanceTrackingTextField, context: Context) {
        context.coordinator.parent = self
        context.coordinator.updatePanelAppearance(textField.effectiveAppearance)

        if !context.coordinator.isAcceptingSuggestion, textField.stringValue != text {
            textField.stringValue = text
        }

        textField.placeholderString = placeholder
        textField.setAccessibilityLabel(placeholder)
        textField.isEnabled = isEnabled
        textField.isEditable = isEnabled
        textField.isSelectable = isEnabled

        if !isEnabled {
            context.coordinator.dismissSuggestions()
            return
        }

        // Only a one-shot request moves focus programmatically: re-focusing a live field
        // editor ends editing and takes the suggestion panel down with it.
        InsetTextFieldSupport.requestFocus(focusRequest, in: textField, then: onFocusRequestFulfilled)
    }

    // Fills the row like the other inset fields, so the whole cell is the text field.
    func sizeThatFits(
        _ proposal: ProposedViewSize,
        nsView: AppearanceTrackingTextField,
        context: Context
    ) -> CGSize? {
        InsetTextFieldSupport.size(for: proposal, style: style, textField: nsView)
    }

    static func dismantleNSView(_ textField: AppearanceTrackingTextField, coordinator: Coordinator) {
        coordinator.dismissSuggestions()
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: KeyCompletionTextFieldRepresentable
        weak var textField: NSTextField?
        var isAcceptingSuggestion = false

        private let suggestionPanel = KeyCompletionPanel()
        private var observers: [NSObjectProtocol] = []

        init(parent: KeyCompletionTextFieldRepresentable) {
            self.parent = parent
            super.init()
            suggestionPanel.onSelect = { [weak self] suggestion in
                self?.accept(suggestion)
            }
        }

        isolated deinit {
            stopObservingMovement()
        }

        // AppKit posts the begin-editing notification only on the first text change,
        // not when the field gains focus. Drive the focus signal off actually becoming
        // first responder so the border/highlight appears immediately on click.
        func handleBecameFirstResponder() {
            parent.onFocusChange(true)
        }

        func controlTextDidBeginEditing(_ notification: Notification) {
            parent.onFocusChange(true)

            guard let textField = notification.object as? NSTextField else { return }
            observeMovement(of: textField)
            // Deliberately no `updateSuggestions` here. AppKit posts begin-editing from the
            // first text change rather than on focus, and at that point `stringValue` still
            // holds the pre-change text — so querying here opens the panel on a stale query
            // that `controlTextDidChange` replaces or dismisses a few milliseconds later.
            // The window server sometimes gets a frame out in that gap, which is the brief
            // flash of a suggestion panel on the first keystroke.
        }

        func controlTextDidEndEditing(_ notification: Notification) {
            parent.onFocusChange(false)
            dismissSuggestions()
        }

        func controlTextDidChange(_ notification: Notification) {
            guard !isAcceptingSuggestion,
                  let textField = notification.object as? NSTextField else { return }

            parent.text = textField.stringValue
            updateSuggestions(for: textField.stringValue)
        }

        func control(
            _ control: NSControl,
            textView: NSTextView,
            doCommandBy commandSelector: Selector
        ) -> Bool {
            switch commandSelector {
            case #selector(NSResponder.moveDown(_:)):
                guard suggestionPanel.isVisible else {
                    updateSuggestions(for: textView.string)
                    return suggestionPanel.isVisible
                }
                suggestionPanel.selectNext()
                return true
            case #selector(NSResponder.moveUp(_:)):
                guard suggestionPanel.isVisible else { return false }
                suggestionPanel.selectPrevious()
                return true
            case #selector(NSResponder.insertNewline(_:)):
                guard let suggestion = suggestionPanel.selectedSuggestion else { return false }
                accept(suggestion)
                return true
            case #selector(NSResponder.insertTab(_:)):
                // Tab never accepts a suggestion. Dismiss the panel and return false so
                // AppKit performs its standard tab navigation, exactly as it does for the
                // plain text fields — that keeps Tab from getting "stuck" autocompleting.
                dismissSuggestions()
                return false
            case #selector(NSResponder.cancelOperation(_:)):
                guard suggestionPanel.isVisible else { return false }
                dismissSuggestions()
                return true
            default:
                return false
            }
        }

        func dismissSuggestions() {
            suggestionPanel.dismiss()
            stopObservingMovement()
        }

        func updatePanelAppearance(_ appearance: NSAppearance) {
            suggestionPanel.follow(appearance)
        }

        private func updateSuggestions(for query: String) {
            guard let textField else { return }
            let suggestions = parent.suggestionProvider(query)
            guard !suggestions.isEmpty else {
                suggestionPanel.dismiss()
                return
            }

            if observers.isEmpty {
                observeMovement(of: textField)
            }
            suggestionPanel.update(suggestions: suggestions)
            suggestionPanel.show(relativeTo: textField)
        }

        private func accept(_ suggestion: KeyCompletionSuggestion) {
            guard let textField else { return }
            isAcceptingSuggestion = true
            let insertionText = suggestion.insertionText

            if let editor = textField.currentEditor() as? NSTextView {
                let fullRange = NSRange(location: 0, length: (editor.string as NSString).length)
                editor.insertText(insertionText, replacementRange: fullRange)
                editor.setSelectedRange(NSRange(location: (insertionText as NSString).length, length: 0))
            } else {
                textField.stringValue = insertionText
            }

            textField.stringValue = insertionText
            parent.text = insertionText
            isAcceptingSuggestion = false
            suggestionPanel.dismiss()
        }

        /// Keeps the panel by the field while editing. As a child window it moves with the window,
        /// but a resize or a scroll moves the field within the window, so those place it again.
        private func observeMovement(of textField: NSTextField) {
            stopObservingMovement()

            let center = NotificationCenter.default
            let reposition: @Sendable (Notification) -> Void = { [weak self] _ in
                MainActor.assumeIsolated { self?.repositionSuggestions() }
            }
            if let window = textField.window {
                observers.append(center.addObserver(forName: NSWindow.didResizeNotification, object: window, queue: .main, using: reposition))
                observers.append(center.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.dismissSuggestions() }
                })
            }
            if let clipView = textField.enclosingScrollView?.contentView {
                clipView.postsBoundsChangedNotifications = true
                observers.append(center.addObserver(forName: NSView.boundsDidChangeNotification, object: clipView, queue: .main, using: reposition))
            }
        }

        private func repositionSuggestions() {
            guard suggestionPanel.isVisible, let textField else { return }
            suggestionPanel.show(relativeTo: textField)
        }

        private func stopObservingMovement() {
            observers.forEach(NotificationCenter.default.removeObserver)
            observers.removeAll()
        }
    }
}

@MainActor
private final class AppearanceTrackingTextField: InsetNSTextField {
    var onEffectiveAppearanceChange: ((NSAppearance) -> Void)?

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        onEffectiveAppearanceChange?(effectiveAppearance)
    }
}

@MainActor
final class KeyCompletionPanel: FloatingPanel, NSTableViewDataSource, NSTableViewDelegate {
    private static let rowHeight: CGFloat = 24
    private static let maximumVisibleRows = 8
    private static let anchorGap: CGFloat = 12
    private static let horizontalPadding: CGFloat = 5
    private static let verticalPadding: CGFloat = 5
    private static let cornerRadius: CGFloat = 10
    // Light-mode chrome, tuned to match the variable expansion tooltip's
    // `.regularMaterial` fill and its hairline `.separator.opacity(0.45)` stroke.
    // Dark mode keeps the plain menu material, which already reads correctly.
    private static let lightBorderWidth: CGFloat = 0.5
    private static let lightBorderOpacity: CGFloat = 0.45
    private static let lightTintOpacity: CGFloat = 0.3

    private let tintView = NSView()
    private let tableView = NSTableView()
    private let scrollView = NSScrollView()
    private let documentationView = KeyCompletionDocumentationView()
    private lazy var documentationHeight = documentationView.heightAnchor.constraint(equalToConstant: 0)
    /// Where the panel was last shown, so it can be laid out again when the selection's
    /// documentation changes its height.
    private var placement: Placement?
    private(set) var suggestions: [KeyCompletionSuggestion] = []
    var onSelect: ((KeyCompletionSuggestion) -> Void)?
    /// Code completion shows titles in the editor's monospaced font.
    var usesMonospacedTitles = false

    var selectedSuggestion: KeyCompletionSuggestion? {
        selectedSuggestionIndex.map { suggestions[$0] }
    }

    /// The selected suggestion's index in `suggestions`.
    var selectedSuggestionIndex: Int? {
        suggestionIndex(forTableRow: tableView.selectedRow)
    }

    init() {
        // Clickable, kept while Relay is in the background, and at the pop-up menu level like a
        // completion list. Its window device waits until it's first shown, since every key field
        // makes one.
        super.init(
            material: .menu,
            cornerRadius: Self.cornerRadius,
            ignoresMouseEvents: false,
            hidesOnDeactivate: false,
            level: .popUpMenu,
            createsWindowLazily: true
        )

        // The mask image clips the behind-window material and shapes the window shadow;
        // the layer corner radius still rounds the border and clips the tint subview.
        effectView.wantsLayer = true
        effectView.layer?.cornerRadius = Self.cornerRadius
        effectView.layer?.masksToBounds = true

        tintView.wantsLayer = true
        tintView.translatesAutoresizingMaskIntoConstraints = false
        effectView.addSubview(tintView)
        NSLayoutConstraint.activate([
            tintView.leadingAnchor.constraint(equalTo: effectView.leadingAnchor),
            tintView.trailingAnchor.constraint(equalTo: effectView.trailingAnchor),
            tintView.topAnchor.constraint(equalTo: effectView.topAnchor),
            tintView.bottomAnchor.constraint(equalTo: effectView.bottomAnchor)
        ])

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("suggestion"))
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)
        tableView.headerView = nil
        tableView.style = .plain
        tableView.backgroundColor = .clear
        tableView.intercellSpacing = .zero
        tableView.rowHeight = Self.rowHeight
        tableView.usesAutomaticRowHeights = false
        tableView.selectionHighlightStyle = .regular
        tableView.allowsEmptySelection = false
        tableView.focusRingType = .none
        tableView.delegate = self
        tableView.dataSource = self
        tableView.target = self
        tableView.action = #selector(didClickSuggestion)

        scrollView.documentView = tableView
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        effectView.addSubview(scrollView)
        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: effectView.leadingAnchor, constant: Self.horizontalPadding),
            scrollView.trailingAnchor.constraint(equalTo: effectView.trailingAnchor, constant: -Self.horizontalPadding),
            scrollView.topAnchor.constraint(equalTo: effectView.topAnchor)
        ])

        documentationView.translatesAutoresizingMaskIntoConstraints = false
        documentationView.isHidden = true
        effectView.addSubview(documentationView)
        NSLayoutConstraint.activate([
            documentationView.topAnchor.constraint(equalTo: scrollView.bottomAnchor),
            documentationView.leadingAnchor.constraint(equalTo: effectView.leadingAnchor),
            documentationView.trailingAnchor.constraint(equalTo: effectView.trailingAnchor),
            documentationView.bottomAnchor.constraint(equalTo: effectView.bottomAnchor),
            documentationHeight
        ])
        follow(effectiveAppearance)
    }

    func update(suggestions: [KeyCompletionSuggestion]) {
        self.suggestions = suggestions
        tableView.reloadData()
        if suggestions.isEmpty {
            tableView.deselectAll(nil)
        } else {
            tableView.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
            tableView.scrollRowToVisible(0)
        }
    }

    func show(relativeTo anchorView: NSView) {
        guard let parentWindow = anchorView.window else {
            dismiss()
            return
        }
        let anchorInWindow = anchorView.convert(anchorView.bounds, to: nil)
        show(
            anchoredTo: parentWindow.convertToScreen(anchorInWindow),
            in: parentWindow,
            appearance: anchorView.effectiveAppearance,
            width: max(anchorInWindow.width, 240),
            gap: Self.anchorGap
        )
    }

    /// Shows the panel below (or, without room, above) a rectangle in screen coordinates, such as
    /// a text view's caret. `preferringAbove` tries above first, for a field at the bottom of a pane.
    func show(
        anchoredTo anchor: NSRect,
        in parentWindow: NSWindow,
        appearance: NSAppearance,
        width: CGFloat,
        gap: CGFloat,
        preferringAbove: Bool = false
    ) {
        placement = Placement(anchor: anchor, parentWindow: parentWindow, width: width, gap: gap, prefersAbove: preferringAbove)
        guard let frame = laidOutFrame() else {
            dismiss()
            return
        }
        show(frame: frame, over: parentWindow, appearance: appearance)
    }

    func dismiss() {
        placement = nil
        hide()
    }

    /// Sizes the panel for its rows and the selection's documentation, and places it below or
    /// above the anchor; nil without a window to place it in.
    private func laidOutFrame() -> NSRect? {
        guard let placement, let parentWindow = placement.parentWindow,
              let screen = parentWindow.screen ?? NSScreen.main else { return nil }

        let footerHeight: CGFloat
        if let documentation = selectedSuggestion?.documentation {
            documentationView.configure(documentation)
            documentationView.isHidden = false
            footerHeight = documentationView.fittingHeight(forWidth: placement.width)
        } else {
            documentationView.isHidden = true
            footerHeight = 0
        }
        documentationHeight.constant = footerHeight

        let visibleRows = min(suggestions.count, Self.maximumVisibleRows)
        let panelSize = NSSize(
            width: placement.width,
            height: CGFloat(visibleRows) * Self.rowHeight + Self.verticalPadding * 2 + footerHeight
        )

        let origin = KeyCompletionPanelPlacement.origin(
            for: panelSize,
            relativeTo: placement.anchor,
            within: screen.visibleFrame,
            gap: placement.gap,
            preferringAbove: placement.prefersAbove
        )

        return NSRect(origin: origin, size: panelSize)
    }

    override func follow(_ newAppearance: NSAppearance) {
        super.follow(newAppearance)
        effectView.appearance = newAppearance

        let isDark = newAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        effectView.layer?.borderWidth = isDark ? 1 : Self.lightBorderWidth
        newAppearance.performAsCurrentDrawingAppearance {
            let separator = NSColor.separatorColor.usingColorSpace(.sRGB) ?? .separatorColor
            effectView.layer?.borderColor = isDark
                ? separator.cgColor
                : separator
                    .withAlphaComponent(separator.alphaComponent * Self.lightBorderOpacity)
                    .cgColor
            tintView.layer?.backgroundColor = isDark
                ? NSColor.clear.cgColor
                : NSColor.white.withAlphaComponent(Self.lightTintOpacity).cgColor
        }
        effectView.needsDisplay = true
        tableView.needsDisplay = true
        documentationView.needsDisplay = true
    }

    func selectNext() {
        guard !suggestions.isEmpty else { return }
        let nextRow = min(max(tableView.selectedRow, 0) + 1, suggestions.count)
        select(row: nextRow)
    }

    func selectPrevious() {
        guard !suggestions.isEmpty else { return }
        let previousRow = max(tableView.selectedRow - 1, 1)
        select(row: previousRow)
    }

    func numberOfRows(in tableView: NSTableView) -> Int {
        suggestions.isEmpty ? 0 : suggestions.count + 2
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        suggestionIndex(forTableRow: row) == nil ? Self.verticalPadding : Self.rowHeight
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        suggestionIndex(forTableRow: row) != nil
    }

    func tableView(
        _ tableView: NSTableView,
        viewFor tableColumn: NSTableColumn?,
        row: Int
    ) -> NSView? {
        guard let suggestionIndex = suggestionIndex(forTableRow: row) else {
            return NSView()
        }
        let identifier = NSUserInterfaceItemIdentifier("suggestion-cell")
        let cell = (tableView.makeView(withIdentifier: identifier, owner: nil) as? KeyCompletionCellView)
            ?? KeyCompletionCellView(identifier: identifier)
        cell.configure(
            title: suggestions[suggestionIndex].displayText,
            parameters: suggestions[suggestionIndex].parameters,
            detail: suggestions[suggestionIndex].detail,
            monospaced: usesMonospacedTitles
        )
        return cell
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        suggestionIndex(forTableRow: row) == nil ? NSTableRowView() : KeyCompletionRowView()
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        // The new selection's documentation may need a different height.
        guard isVisible, placement != nil else { return }
        guard let frame = laidOutFrame() else {
            dismiss()
            return
        }
        setFrame(frame, display: true)
        invalidateShadow()
    }

    @objc private func didClickSuggestion() {
        guard let selectedSuggestion else { return }
        onSelect?(selectedSuggestion)
    }

    private func select(row: Int) {
        tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        scrollSelectionToComfortablePosition(row)
    }

    private func suggestionIndex(forTableRow row: Int) -> Int? {
        let index = row - 1
        return suggestions.indices.contains(index) ? index : nil
    }

    private func scrollSelectionToComfortablePosition(_ row: Int) {
        tableView.layoutSubtreeIfNeeded()
        guard let clipView = tableView.enclosingScrollView?.contentView else { return }

        let visibleRect = tableView.visibleRect
        let targetY = KeyCompletionScrollPosition.originY(
            revealing: tableView.rect(ofRow: row),
            within: visibleRect,
            contentHeight: tableView.bounds.height,
            padding: Self.verticalPadding
        )
        guard abs(targetY - visibleRect.minY) > 0.5 else { return }

        clipView.scroll(to: NSPoint(x: clipView.bounds.minX, y: targetY))
        scrollView.reflectScrolledClipView(clipView)
    }
}

private extension KeyCompletionPanel {
    struct Placement {
        /// A rectangle in screen coordinates, such as a text view's caret.
        var anchor: NSRect
        weak var parentWindow: NSWindow?
        var width: CGFloat
        var gap: CGFloat
        var prefersAbove: Bool
    }
}

nonisolated enum KeyCompletionScrollPosition {
    static func originY(
        revealing rowRect: CGRect,
        within visibleRect: CGRect,
        contentHeight: CGFloat,
        padding: CGFloat
    ) -> CGFloat {
        let proposedY: CGFloat
        if rowRect.minY < visibleRect.minY + padding {
            proposedY = rowRect.minY - padding
        } else if rowRect.maxY > visibleRect.maxY - padding {
            proposedY = rowRect.maxY + padding - visibleRect.height
        } else {
            proposedY = visibleRect.minY
        }

        let maximumY = max(0, contentHeight - visibleRect.height)
        return min(max(proposedY, 0), maximumY)
    }
}

nonisolated enum KeyCompletionPanelPlacement {
    static func origin(
        for panelSize: CGSize,
        relativeTo anchor: CGRect,
        within visibleFrame: CGRect,
        gap: CGFloat,
        preferringAbove: Bool = false
    ) -> CGPoint {
        let belowY = anchor.minY - panelSize.height - gap
        let aboveY = anchor.maxY + gap
        let fitsBelow = belowY >= visibleFrame.minY
        let fitsAbove = aboveY + panelSize.height <= visibleFrame.maxY
        let y = preferringAbove
            ? (fitsAbove || !fitsBelow ? aboveY : belowY)
            : (fitsBelow ? belowY : aboveY)
        let maximumX = max(visibleFrame.minX, visibleFrame.maxX - panelSize.width)
        let x = min(max(anchor.minX, visibleFrame.minX), maximumX)
        return CGPoint(x: x, y: y)
    }
}

@MainActor
private final class KeyCompletionCellView: NSTableCellView {
    private let titleLabel = NSTextField(labelWithString: "")
    private let detailLabel = NSTextField(labelWithString: "")

    func configure(title: String, parameters: String?, detail: String?, monospaced: Bool) {
        let font: NSFont = monospaced ? .monospacedSystemFont(ofSize: 12, weight: .regular) : .systemFont(ofSize: 13)
        titleLabel.font = font
        if let parameters {
            let text = NSMutableAttributedString(string: title, attributes: [.font: font, .foregroundColor: NSColor.labelColor])
            text.append(NSAttributedString(string: parameters, attributes: [.font: font, .foregroundColor: NSColor.secondaryLabelColor]))
            titleLabel.attributedStringValue = text
        } else {
            titleLabel.stringValue = title
        }
        detailLabel.stringValue = detail ?? ""
        detailLabel.isHidden = detail == nil
    }

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier
        textField = titleLabel

        titleLabel.font = .systemFont(ofSize: 13)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        addSubview(titleLabel)

        detailLabel.font = .systemFont(ofSize: 11)
        detailLabel.textColor = .secondaryLabelColor
        detailLabel.lineBreakMode = .byTruncatingTail
        detailLabel.alignment = .right
        detailLabel.isHidden = true
        detailLabel.translatesAutoresizingMaskIntoConstraints = false
        detailLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        addSubview(detailLabel)

        NSLayoutConstraint.activate([
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            detailLabel.leadingAnchor.constraint(greaterThanOrEqualTo: titleLabel.trailingAnchor, constant: 12),
            detailLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            detailLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -4)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

/// The selected suggestion's name, parameters and summary below the list, like Xcode's completion
/// documentation, in the same washed bar under a hairline as the variables popover's breadcrumbs.
@MainActor
private final class KeyCompletionDocumentationView: NSView {
    /// Lines the text up with the suggestion titles above it.
    private static let horizontalPadding: CGFloat = 13
    private static let verticalPadding: CGFloat = 8
    private static let spacing: CGFloat = 2
    /// `Color.primary.opacity(0.05)`, the popover bars' wash.
    private static let washOpacity: CGFloat = 0.05

    private let separator = NSBox()
    private let titleLabel = NSTextField(labelWithString: "")
    private let summaryLabel = NSTextField(wrappingLabelWithString: "")

    init() {
        super.init(frame: .zero)
        wantsLayer = true

        separator.boxType = .separator
        separator.translatesAutoresizingMaskIntoConstraints = false
        addSubview(separator)

        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(titleLabel)

        summaryLabel.font = .systemFont(ofSize: 12)
        summaryLabel.textColor = .secondaryLabelColor
        summaryLabel.isSelectable = false
        summaryLabel.translatesAutoresizingMaskIntoConstraints = false
        summaryLabel.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        addSubview(summaryLabel)

        NSLayoutConstraint.activate([
            separator.topAnchor.constraint(equalTo: topAnchor),
            separator.leadingAnchor.constraint(equalTo: leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: trailingAnchor),
            separator.heightAnchor.constraint(equalToConstant: 1),
            titleLabel.topAnchor.constraint(equalTo: topAnchor, constant: Self.verticalPadding),
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.horizontalPadding),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -Self.horizontalPadding),
            summaryLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: Self.spacing),
            summaryLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.horizontalPadding),
            summaryLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Self.horizontalPadding)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        // Resolved here, where the view's appearance is the current one.
        let label = NSColor.labelColor.usingColorSpace(.sRGB) ?? .labelColor
        layer?.backgroundColor = label.withAlphaComponent(label.alphaComponent * Self.washOpacity).cgColor
    }

    func configure(_ documentation: KeyCompletionDocumentation) {
        let title = NSMutableAttributedString(string: documentation.name, attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .semibold),
            .foregroundColor: NSColor.labelColor
        ])
        if let parameters = documentation.parameters {
            title.append(NSAttributedString(string: parameters, attributes: [
                .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular),
                .foregroundColor: NSColor.secondaryLabelColor
            ]))
        }
        titleLabel.attributedStringValue = title
        summaryLabel.stringValue = documentation.summary
        setAccessibilityLabel("\(documentation.name)\(documentation.parameters ?? ""): \(documentation.summary)")
    }

    /// The height the configured text needs at a width, the summary wrapping as it must.
    func fittingHeight(forWidth width: CGFloat) -> CGFloat {
        let textWidth = max(width - Self.horizontalPadding * 2, 1)
        summaryLabel.preferredMaxLayoutWidth = textWidth
        let bounds = NSRect(x: 0, y: 0, width: textWidth, height: .greatestFiniteMagnitude)
        let titleHeight = titleLabel.cell?.cellSize(forBounds: bounds).height ?? 0
        let summaryHeight = summaryLabel.cell?.cellSize(forBounds: bounds).height ?? 0
        return ceil(Self.verticalPadding * 2 + titleHeight + Self.spacing + summaryHeight)
    }
}

@MainActor
private final class KeyCompletionRowView: NSTableRowView {
    override func drawSelection(in dirtyRect: NSRect) {
        guard selectionHighlightStyle != .none else { return }
        let selectionColor = isEmphasized
            ? NSColor.selectedContentBackgroundColor
            : NSColor.unemphasizedSelectedContentBackgroundColor
        selectionColor.setFill()
        NSBezierPath(
            roundedRect: bounds.insetBy(dx: 0, dy: 1),
            xRadius: 6,
            yRadius: 6
        ).fill()
    }
}
