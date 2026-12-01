import SwiftUI

// MARK: - Filled Controls

/// The tinted background, hover ring and focus ring shared by the filled controls.
private struct FilledFieldBackground: ViewModifier {
    let isFocused: Bool
    let isPressed: Bool
    let showsRings: Bool
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.theme) private var theme
    @State private var isHovered: Bool = false

    func body(content: Content) -> some View {
        content
            .background(
                FilledBevelBackground(fill: Color.primary.opacity(fillOpacity))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .stroke(ringColor, lineWidth: 2)
            )
            .onHover { hovering in
                isHovered = hovering
            }
    }

    private var ringColor: Color {
        guard showsRings else { return .clear }
        return isFocused ? theme.accentColor : (showsHoverRing ? Color.gray.opacity(0.5) : Color.clear)
    }

    private var showsHoverRing: Bool {
        showsRings && !isFocused && isHovered && isEnabled
    }

    private var fillOpacity: Double {
        guard isEnabled else { return 0.03 }
        return isPressed ? 0.08 : 0.05
    }
}

extension View {
    /// Draws a `.filled` `InsetTextField`'s background and rings, for filled controls that aren't
    /// text fields, such as a `TextEditor`. `isFocused` lights the focus ring. Without `showsRings`
    /// it's only the fill, for a box that holds controls of its own rather than being one.
    func filledFieldBackground(isFocused: Bool, isPressed: Bool = false, showsRings: Bool = true) -> some View {
        modifier(FilledFieldBackground(isFocused: isFocused, isPressed: isPressed, showsRings: showsRings))
    }
}

/// A button on a `.filled` `InsetTextField`'s tinted background, for controls that sit among filled
/// fields. Hover draws the field's hover ring, and `isActive` its focus ring, unless `showsRings`
/// is off, as it is for filled pickers.
struct FilledButtonStyle: ButtonStyle {
    /// Keeps the focus ring lit while an attached menu or popover is open.
    var isActive: Bool = false
    var showsRings: Bool = true

    func makeBody(configuration: Configuration) -> some View {
        Fill(configuration: configuration, isActive: isActive, showsRings: showsRings)
    }

    private struct Fill: View {
        let configuration: Configuration
        let isActive: Bool
        let showsRings: Bool
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
                .opacity(isEnabled ? 1 : 0.4)
                .filledFieldBackground(isFocused: isActive, isPressed: configuration.isPressed, showsRings: showsRings)
        }
    }
}

// MARK: - Hover/Press Button Style for Minus Circle

struct SubtleIconButtonStyle: ButtonStyle {
    /// Keeps the highlight lit while an attached menu or popover is open.
    var isActive: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        Highlight(configuration: configuration, isActive: isActive)
    }

    // Hover state lives in a real View so SwiftUI gives it storage; a ButtonStyle
    // is not a view, so @State declared on the style itself is not reliably tracked.
    private struct Highlight: View {
        let configuration: Configuration
        let isActive: Bool
        @Environment(\.isEnabled) private var isEnabled
        @State private var isHovered: Bool = false

        var body: some View {
            configuration.label
                // A custom style has to dim a disabled button itself.
                .opacity(isEnabled ? 1 : 0.4)
                .background(
                    RoundedRectangle(cornerRadius: 6)
                        .fill(fill)
                )
                .onHover { hovering in
                    isHovered = hovering
                }
        }

        private var fill: Color {
            guard isEnabled else { return Color.clear }
            if configuration.isPressed {
                return Color.primary.opacity(0.15)
            }
            if isActive {
                return Color.primary.opacity(0.12)
            }
            return isHovered ? Color.primary.opacity(0.08) : Color.clear
        }
    }
}

// MARK: - Shared Row Pieces

/// Column titles above a key/value table. Shared by `KeyValueEditorView` and
/// `MultipartEditorView` so the two tables line up the same way.
struct KeyValueEditorHeader: View {
    let keyTitle: String
    let valueTitle: String

    var body: some View {
        HStack(spacing: 0) {
            Text("")
                .frame(width: 30)
            Text(keyTitle)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            Divider()
                .frame(width: 1, height: 16)
                .padding(.horizontal, 24)
            Text(valueTitle)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text("")
                .frame(width: 30)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .cardHeaderBackground()

        Divider()
        Spacer().frame(height: 4)
    }
}

struct KeyValueRemoveButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "minus.circle")
                .foregroundStyle(.secondary)
                .frame(width: 30, height: 30)
        }
        .buttonStyle(SubtleIconButtonStyle())
        // The row's vertical padding is 6, so the same trailing inset keeps the hover highlight
        // evenly spaced from the edges of the striped row.
        .padding(.leading, 2)
        .padding(.trailing, 6)
    }
}

struct KeyValueAddRowButton: View {
    let title: String
    let action: () -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                // Palette layers: the plus takes the accent, its circle a pale tint of it.
                Image(systemName: "plus.circle.fill")
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(theme.accentColor, theme.accentColor.opacity(0.2))
                    .font(.system(size: Metrics.FontSize.addRowIcon))
                    .frame(width: 24)
                Text(title)
                    .font(.system(size: 13, weight: .regular))
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.vertical, 8)
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(SubtleIconButtonStyle())
        .cornerRadius(8)
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
    }
}

extension View {
    /// Padding and zebra striping for a key/value table row, striped like the tables in cards.
    func keyValueRowStyle(index: Int) -> some View {
        modifier(KeyValueRowStyle(index: index))
    }
}

private struct KeyValueRowStyle: ViewModifier {
    let index: Int
    @Environment(\.theme) private var theme

    func body(content: Content) -> some View {
        content
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(index.isMultiple(of: 2) ? Color.clear : theme.editorStripe)
            )
            .padding(.horizontal, 8)
    }
}

// MARK: - KeyValueEditorView

struct KeyValueEditorView: View {
    @Binding var pairs: [KeyValuePair]
    var keyPlaceholder: String = "Key"
    var valuePlaceholder: String = "Value"
    var itemName: String = "Row"
    var keyCompletion: KeyCompletionConfiguration?
    var valueCompletion: HeaderValueCompletionConfiguration?
    /// Marks a row's value as locked (unreadable here) and returns the prompt shown in its place.
    /// A locked value field starts empty and anything typed replaces the value. Only applies to
    /// the plain value field, not the one with `valueCompletion`.
    var lockedValuePrompt: ((KeyValuePair) -> String?)?
    /// Whether the rows scroll within the editor. Turn it off inside a form that already scrolls,
    /// so the editor is as tall as its rows instead of needing a set height.
    var isScrollable = true
    /// Shows each row's lock, which marks a variable secret (`KeyValuePair.secret`): kept on this
    /// Mac rather than in the workspace folder, and shown as dots until hovered or edited.
    var showsSecretToggle = false
    @Environment(\.undoRegistrar) private var undoRegistrar
    @Environment(\.isEnabled) private var isEnabled
    // The key fields are NSViewRepresentables, which take no part in @FocusState, so a newly
    // added row asks for the caret in its key field through this one-shot request.
    @State private var pendingFocusPairID: UUID?

    private func bindingForPair(_ id: UUID) -> Binding<KeyValuePair> {
        Binding(
            get: {
                pairs.first(where: { $0.id == id }) ?? KeyValuePair(id: id)
            },
            set: { newValue in
                if let idx = pairs.firstIndex(where: { $0.id == id }) {
                    pairs[idx] = newValue
                }
            }
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            KeyValueEditorHeader(keyTitle: keyPlaceholder, valueTitle: valuePlaceholder)
            if isScrollable {
                ScrollView {
                    rows
                }
            } else {
                rows
            }
        }
    }

    private var rows: some View {
        LazyVStack(spacing: 0) {
            ForEach(Array(pairs.enumerated()), id: \.element.id) { item in
                let index = item.offset
                let pair = item.element
                let pairBinding = bindingForPair(pair.id)
                HStack(spacing: 8) {
                    Toggle("", isOn: Binding(
                        get: { pair.enabled },
                        set: { newValue in
                            let oldPairs = pairs
                            if let idx = pairs.firstIndex(where: { $0.id == pair.id }) {
                                pairs[idx].enabled = newValue
                            }
                            let newPairs = pairs
                            undoRegistrar?.register(newValue ? "Enable \(itemName)" : "Disable \(itemName)", undo: {
                                self.pairs = oldPairs
                            }, redo: {
                                self.pairs = newPairs
                            })
                        }
                    ))
                        .labelsHidden()
                        .toggleStyle(.checkbox)
                        .frame(width: 30)

                    if let keyCompletion {
                        KeyCompletionTextField(
                            text: pairBinding.key,
                            placeholder: keyPlaceholder,
                            isEnabled: isEnabled,
                            focusRequest: pendingFocusPairID == pair.id,
                            onFocusRequestFulfilled: { pendingFocusPairID = nil },
                            suggestionProvider: { query in
                                let usedKeys = pairs.lazy
                                    .filter { $0.id != pair.id }
                                    .map(\.key)
                                return keyCompletion.suggestions(for: query, excluding: usedKeys)
                                    .map(KeyCompletionSuggestion.init)
                            }
                        )
                        .variableExpansionTooltip(for: pair.key)
                    } else {
                        InsetTextField(
                            keyPlaceholder,
                            text: pairBinding.key,
                            focusRequest: pendingFocusPairID == pair.id,
                            onFocusRequestFulfilled: { pendingFocusPairID = nil }
                        )
                        .variableExpansionTooltip(for: pair.key)
                    }

                    if let valueCompletion {
                        KeyCompletionTextField(
                            text: pairBinding.value,
                            placeholder: valuePlaceholder,
                            isEnabled: isEnabled,
                            suggestionProvider: { query in
                                valueCompletion.suggestions(forHeaderKey: pair.key, query: query)
                            }
                        )
                        .variableExpansionTooltip(for: pair.value)
                    } else if showsSecretToggle, pair.secret {
                        SecretValueField(
                            placeholder: valuePlaceholder,
                            missingPrompt: lockedValuePrompt?(pair),
                            text: pairBinding.value,
                            secretToggle: secretToggle(for: pair)
                        )
                    } else {
                        let lockedPrompt = lockedValuePrompt?(pair)
                        HStack(spacing: 4) {
                            if lockedPrompt != nil {
                                Image(systemName: "lock.fill")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                                    .accessibilityHidden(true)
                            }
                            // One field either way, so it keeps focus when the first
                            // typed character unlocks the row.
                            let field = InsetTextField(
                                lockedPrompt ?? valuePlaceholder,
                                text: lockedPrompt == nil ? pairBinding.value : Binding(
                                    get: { "" },
                                    set: { newValue in
                                        guard !newValue.isEmpty else { return }
                                        pairBinding.wrappedValue.value = newValue
                                    }
                                )
                            )
                            (showsSecretToggle ? field.trailingAccessory { secretToggle(for: pair) } : field)
                                .variableExpansionTooltip(for: pair.value)
                        }
                        .help(lockedPrompt == nil ? "" : "This value isn’t stored on this Mac. Type a value to use here.")
                    }

                    // A value with completion isn't an `InsetTextField`, so its lock sits beside it.
                    if showsSecretToggle, valueCompletion != nil {
                        secretToggle(for: pair)
                    }

                    KeyValueRemoveButton {
                        let oldPairs = pairs
                        pairs.removeAll { $0.id == pair.id }
                        let newPairs = pairs
                        undoRegistrar?.register("Remove \(itemName)", undo: {
                            self.pairs = oldPairs
                        }, redo: {
                            self.pairs = newPairs
                        })
                    }
                }
                .keyValueRowStyle(index: index)
            }

            // Add row
            if isEnabled {
                KeyValueAddRowButton(title: "Add \(itemName)") {
                    let oldPairs = pairs
                    let newPair = KeyValuePair()
                    pairs.append(newPair)
                    let newPairs = pairs
                    undoRegistrar?.register("Add \(itemName)", undo: {
                        self.pairs = oldPairs
                    }, redo: {
                        self.pairs = newPairs
                    })
                    pendingFocusPairID = newPair.id
                }
            }
        }
    }

    private func secretToggle(for pair: KeyValuePair) -> SecretToggleButton {
        SecretToggleButton(isSecret: pair.secret) {
            let oldPairs = pairs
            if let idx = pairs.firstIndex(where: { $0.id == pair.id }) {
                pairs[idx].secret.toggle()
            }
            let newPairs = pairs
            let isSecret = newPairs.first(where: { $0.id == pair.id })?.secret == true
            undoRegistrar?.register(isSecret ? "Make \(itemName) Secret" : "Make \(itemName) Plain", undo: {
                self.pairs = oldPairs
            }, redo: {
                self.pairs = newPairs
            })
        }
    }
}

// MARK: - Secret Variables

/// A row's lock, at the trailing end of its value field: closed for a secret, whose value stays on
/// this Mac, open for a plain variable, whose value is written to the workspace folder.
private struct SecretToggleButton: View {
    let isSecret: Bool
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            Image(systemName: isSecret ? "lock.fill" : "lock.open.fill")
                .font(.system(size: 11))
                .foregroundStyle(isSecret ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(SubtleIconButtonStyle())
        .tooltip(
            isSecret ? "Secret" : "Plain",
            description: isSecret
                ? "Stored only on this Mac."
                : "Stored in the workspace."
        )
        .accessibilityLabel(isSecret ? "Secret" : "Plain")
        .accessibilityAddTraits(isSecret ? .isSelected : [])
        .accessibilityIdentifier("variable-secret-toggle")
    }
}

/// A secret's value: shown as dots, except while the pointer is over it or it's being edited. One
/// with no value on this Mac shows `missingPrompt` until a value is typed.
private struct SecretValueField: View {
    let placeholder: String
    let missingPrompt: String?
    @Binding var text: String
    let secretToggle: SecretToggleButton

    var body: some View {
        InsetTextField(placeholder, text: $text, prompt: missingPrompt, masking: .revealOnHover)
            .trailingAccessory { secretToggle }
            .variableExpansionTooltip(for: text)
            .help(missingPrompt == nil ? "" : "This secret has no value on this Mac. Type one to use here; it isn't written to the workspace folder.")
    }
}
