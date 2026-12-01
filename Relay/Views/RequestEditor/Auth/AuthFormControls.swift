import SwiftUI

/// A titled card of auth fields.
struct AuthFormCard<Accessory: View, Content: View>: View {
    let title: String
    /// Puts a divider between each of the card's views, for a card of `AuthFormRow`s.
    var dividesRows = false
    /// Sits at the header's trailing edge.
    @ViewBuilder var accessory: Accessory
    @ViewBuilder let content: Content

    @Environment(\.theme) private var theme

    var body: some View {
        DisclosureCard {
            Text(title)
        } accessory: {
            accessory
        } content: {
            VStack(alignment: .leading, spacing: 12) {
                if dividesRows {
                    Group(subviews: content) { rows in
                        ForEach(rows) { row in
                            if row.id != rows.first?.id {
                                // Edge to edge, out through the card's horizontal padding, and
                                // fainter than the card's border.
                                Rectangle()
                                    .fill(theme.cardBorder.opacity(0.6))
                                    .frame(height: 1)
                                    .padding(.horizontal, -Self.horizontalPadding)
                            }
                            row
                        }
                    }
                } else {
                    content
                }
            }
            // Spans the card so a card of only compact controls sits leading, not centred.
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 8)
            .padding(.bottom, 16)
            .padding(.horizontal, Self.horizontalPadding)
        }
    }

    private static var horizontalPadding: CGFloat { 16 }
}

extension AuthFormCard where Accessory == EmptyView {
    init(title: String, dividesRows: Bool = false, @ViewBuilder content: () -> Content) {
        self.init(title: title, dividesRows: dividesRows, accessory: { EmptyView() }, content: content)
    }
}

/// Labels and notes are inset this far from the controls' leading edge.
let authFormTextInset: CGFloat = 2

/// A field's caption above its control, and an optional note below it.
struct AuthFormField<Control: View>: View {
    let title: String
    var note: String? = nil
    @ViewBuilder let control: Control

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.callout.weight(.medium))
                .foregroundStyle(.secondary)
                .padding(.leading, authFormTextInset)
            control
            if let note {
                AuthFormNote(note)
            }
        }
    }
}

/// A field laid out in one row, as a grouped `Form` lays out its rows: the title and an optional note
/// leading, the control (and anything after it, such as a unit) trailing. Controls that would
/// otherwise fill the row, such as text fields, need a width.
struct AuthFormRow<Control: View>: View {
    let title: String
    var note: String? = nil
    @ViewBuilder let control: Control

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                // Styled as `AuthFormField`'s caption.
                Text(title)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.secondary)
                if let note {
                    Text(note)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.leading, authFormTextInset)
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 8) {
                control
            }
            // The note wraps before the control gives up any width.
            .layoutPriority(1)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
    }
}

/// Secondary text explaining a field or an option, below it.
struct AuthFormNote: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.leading, authFormTextInset)
    }
}

/// A text field for an auth value, showing what its `{{variables}}` expand to on hover.
struct AuthTextField: View {
    let title: String
    @Binding var text: String
    var prompt = ""
    var note: String? = nil

    var body: some View {
        AuthFormField(title: title, note: note) {
            InsetTextField(title, text: $text, prompt: prompt, style: .filled)
                .variableExpansionTooltip(for: text)
        }
    }
}

/// A field for a credential, shown as dots except while hovered or edited. When it holds a value
/// sealed on another Mac it shows empty with a prompt saying so; anything typed replaces it.
struct AuthSecretField: View {
    let title: String
    @Binding var text: String
    var prompt = ""
    var note: String? = nil

    private var isLocked: Bool { FieldCipher.isSealed(text) }

    var body: some View {
        AuthFormField(title: title, note: note) {
            InsetTextField(
                title,
                text: unlockedText,
                prompt: isLocked ? "Encrypted on another Mac" : prompt,
                style: .filled,
                masking: .revealOnHover
            )
            // Hovering shows the value, so its variables can be explained then too.
            .variableExpansionTooltip(for: isLocked ? "" : text)
        }
    }

    private var unlockedText: Binding<String> {
        Binding(
            get: { isLocked ? "" : text },
            set: { newValue in
                if isLocked, newValue.isEmpty { return }
                text = newValue
            }
        )
    }
}

/// A multi-line field for long values such as private keys and JSON, showing what its
/// `{{variables}}` expand to on hover.
struct AuthTextArea: View {
    let title: String
    @Binding var text: String
    var note: String? = nil
    var isSecret = false
    var minHeight: CGFloat = 80
    /// Keeps the area this tall, scrolling its text, instead of growing to fit it.
    var fixedHeight: CGFloat? = nil

    private var isLocked: Bool { isSecret && FieldCipher.isSealed(text) }

    var body: some View {
        AuthFormField(title: title, note: isLocked ? "Encrypted on another Mac. Type a new value to replace it." : note) {
            InsetTextEditor(
                text: Binding(
                    get: { isLocked ? "" : text },
                    set: { newValue in
                        if isLocked, newValue.isEmpty { return }
                        text = newValue
                    }
                ),
                minHeight: minHeight,
                fixedHeight: fixedHeight
            )
            .variableExpansionTooltip(for: isLocked ? "" : text)
        }
    }
}

/// A table of key/value rows, boxed so it reads as one field among the others.
struct AuthKeyValueField: View {
    let title: String
    @Binding var pairs: [KeyValuePair]
    var note: String? = nil

    var body: some View {
        AuthFormField(title: title, note: note) {
            // The form scrolls, so the table fits its rows rather than scrolling at a set height.
            KeyValueEditorView(pairs: $pairs, isScrollable: false)
                // Evens the space below the last row with the space under the header.
                .padding(.bottom, 4)
                // The corner radius of the filled fields and selects.
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.separator))
        }
    }
}

/// A choice among a few options, as a menu.
struct AuthOptionPicker<Option: Hashable & Identifiable>: View {
    let title: String
    @Binding var selection: Option
    let options: [Option]
    let label: (Option) -> String
    var note: String? = nil

    var body: some View {
        AuthFormField(title: title, note: note) {
            BorderlessSelect(
                selection: $selection,
                options: options,
                accessibilityLabel: title,
                style: .filled,
                title: label
            )
        }
    }
}

/// A choice among two or three options, as a row of radio buttons.
struct AuthRadioPicker<Option: Hashable>: View {
    let title: String
    @Binding var selection: Option
    let options: [Option]
    let label: (Option) -> String
    var note: String? = nil

    var body: some View {
        AuthFormField(title: title, note: note) {
            RadioButtonRow(
                selection: $selection,
                options: options,
                label: label,
                accessibilityLabel: title
            )
        }
    }
}

/// A switch with a label beside it.
struct AuthToggle: View {
    let title: String
    @Binding var isOn: Bool
    var note: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle(title, isOn: $isOn)
                .toggleStyle(.checkbox)
            if let note {
                AuthFormNote(note)
            }
        }
    }
}
