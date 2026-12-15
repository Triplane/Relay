import SwiftUI

/// A `CodePanel` control bar's search: a button that expands into a borderless search field
/// filling the bar up to the controls after it, with the number of matches and buttons to step
/// through them. While it's open, a chevron joins the button and drops a menu of Match Case,
/// Whole Word and Regular Expression, remembered in `CodeSearchPreferences`. Return and Down Arrow go to the next match, Shift-Return and Up Arrow to
/// the previous, and Escape closes the field. It takes the bar's free space whether open or
/// closed, so the controls after it stay at the trailing edge.
struct CodeSearchBar: View {
    @Bindable var search: CodeSearch
    /// Starts the accessibility identifiers: `<prefix>-button`, `-options`, `-field`, `-count`,
    /// `-previous`, `-next` and `-close`.
    let identifierPrefix: String

    @AppStorage(CodeSearchPreferences.matchesCaseKey) private var matchesCase = false
    @AppStorage(CodeSearchPreferences.matchesWholeWordKey) private var matchesWholeWord = false
    @AppStorage(CodeSearchPreferences.usesRegularExpressionKey) private var usesRegularExpression = false

    static let fieldHeight: CGFloat = 28

    private var storedOptions: TextSearch.Options {
        TextSearch.Options(
            matchesCase: matchesCase,
            matchesWholeWord: matchesWholeWord,
            usesRegularExpression: usesRegularExpression
        )
    }

    var body: some View {
        HStack(spacing: 4) {
            // Stays put as the field opens beside it, lit while it's open.
            CodePanelSplitButton(
                systemImage: "magnifyingglass",
                label: "Search",
                shortcutAside: "⌘F",
                keyboardShortcut: KeyboardShortcut("f", modifiers: .command),
                isActive: search.isPresented,
                identifier: "\(identifierPrefix)-button",
                action: toggle,
                menuLabel: "Search Options",
                menuIdentifier: "\(identifierPrefix)-options",
                menuItems: optionItems,
                showsMenu: search.isPresented
            )

            if search.isPresented {
                field
                CodePanelSeparator()
            } else {
                Spacer(minLength: 8)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear { search.options = storedOptions }
        .onChange(of: storedOptions) { search.options = storedOptions }
    }

    private var field: some View {
        InsetTextField(
            "Search",
            text: $search.query,
            style: .plain,
            focusRequest: search.focusRequest,
            onFocusRequestFulfilled: { search.focusRequest = false },
            onSubmit: submit,
            onCommand: handle
        )
        .trailingAccessory {
            HStack(spacing: 0) {
                if let status = search.status {
                    Text(status)
                        .font(.system(size: Metrics.FontSize.secondary))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, 4)
                        .accessibilityIdentifier("\(identifierPrefix)-count")
                }
                stepButton(
                    systemImage: "chevron.up",
                    label: "Previous Match",
                    shortcutAside: "⇧⌘G",
                    identifier: "previous",
                    action: search.previous
                )
                .keyboardShortcut("g", modifiers: [.command, .shift])
                stepButton(
                    systemImage: "chevron.down",
                    label: "Next Match",
                    shortcutAside: "⌘G",
                    identifier: "next",
                    action: search.next
                )
                .keyboardShortcut("g", modifiers: .command)
                fieldButton(systemImage: "xmark.circle.fill", label: "Close Search", identifier: "close", action: close)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: Self.fieldHeight)
        .accessibilityIdentifier("\(identifierPrefix)-field")
    }

    private var optionItems: [OverflowMenuItem] {
        [
            OverflowMenuItem(title: "Match Case", isChecked: matchesCase) { matchesCase.toggle() },
            OverflowMenuItem(title: "Whole Word", isChecked: matchesWholeWord) { matchesWholeWord.toggle() },
            OverflowMenuItem(title: "Regular Expression", isChecked: usesRegularExpression) { usesRegularExpression.toggle() },
        ]
    }

    private func stepButton(
        systemImage: String,
        label: String,
        shortcutAside: String,
        identifier: String,
        action: @escaping () -> Void
    ) -> some View {
        fieldButton(systemImage: systemImage, label: label, shortcutAside: shortcutAside, identifier: identifier, action: action)
            .disabled(search.matchCount == 0)
    }

    private func fieldButton(
        systemImage: String,
        label: String,
        shortcutAside: String? = nil,
        identifier: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: Metrics.FontSize.smallIcon, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 20, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(SubtleIconButtonStyle())
        .tooltip(label, shortcutAside: shortcutAside)
        .accessibilityLabel(label)
        .accessibilityIdentifier("\(identifierPrefix)-\(identifier)")
    }

    // MARK: Actions

    /// A click opens or closes the search; ⌘F only opens it, or puts the caret back in the field.
    private func toggle() {
        if search.isPresented, NSApp.currentEvent?.type != .keyDown {
            close()
        } else {
            search.present()
        }
    }

    private func close() {
        search.dismiss()
    }

    private func submit() {
        // The field sends its action when Return ends editing; only a key press steps.
        guard let event = NSApp.currentEvent, event.type == .keyDown else { return }
        if event.modifierFlags.contains(.shift) {
            search.previous()
        } else {
            search.next()
        }
    }

    private func handle(_ command: InsetTextFieldCommand) -> Bool {
        switch command {
        case .moveDown:
            search.next()
        case .moveUp:
            search.previous()
        case .cancel:
            close()
        }
        return true
    }
}
