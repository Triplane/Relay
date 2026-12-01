import SwiftUI

/// The bars at the top of the sidebar, request editor (including the history overview) and response
/// inspector share one height so they and their dividers line up.
enum TabBarMetrics {
    static let height: CGFloat = 30
    /// The space above and below each bar.
    static let verticalPadding: CGFloat = 8
    /// From the top of the column to the divider under its bar.
    static let bandHeight = height + 2 * verticalPadding
}

private struct CapsuleButtonStyle: ButtonStyle {
    let isSelected: Bool
    let isWindowActive: Bool
    @Binding var isPressed: Bool
    @Environment(\.theme) private var theme

    func makeBody(configuration: Configuration) -> some View {
        background(configuration)
            .foregroundStyle(foregroundColor)
            .opacity(configuration.isPressed && isSelected ? 0.85 : 1.0)
            .contentShape(RoundedRectangle(cornerRadius: 25))
            .onChange(of: configuration.isPressed) { _, newValue in
                isPressed = newValue
            }
    }

    @ViewBuilder
    private func background(_ configuration: Configuration) -> some View {
        if isSelected {
            configuration.label
                .glassEffect(
                    .regular.tint(backgroundColor(pressed: configuration.isPressed)),
                    in: RoundedRectangle(cornerRadius: 25)
                )
        } else {
            configuration.label
                .background(
                    RoundedRectangle(cornerRadius: 25)
                        .fill(backgroundColor(pressed: configuration.isPressed))
                )
        }
    }

    private var foregroundColor: Color {
        if isSelected {
            return isWindowActive ? Color(nsColor: theme.accentForeground) : .secondary
        } else {
            return isWindowActive ? .primary : .secondary
        }
    }

    private func backgroundColor(pressed: Bool) -> Color {
        if isSelected {
            let activeColor = isWindowActive ? theme.accentColor : Color.primary.opacity(0.15)
            return pressed ? activeColor.opacity(0.75) : activeColor
        } else {
            return pressed ? Color.primary.opacity(0.1) : Color.clear
        }
    }
}

struct CapsulePicker<Item: Hashable & CaseIterable & Identifiable, Label: View>: View
    where Item.AllCases: RandomAccessCollection
{
    @Binding var selection: Item
    @ViewBuilder let label: (Item) -> Label
    let leadingPadding: (Item) -> CGFloat
    let trailingPadding: (Item) -> CGFloat
    let isCondensed: Bool
    let icon: ((Item) -> String)?
    let tooltip: ((Item) -> Tooltip)?
    /// The items shown, in order.
    let items: [Item]

    @State private var pressedItem: Item?
    @Environment(\.controlActiveState) private var controlActiveState
    @Environment(\.theme) private var theme

    /// - Parameters:
    ///   - isCondensed: Shows only each item's `icon` instead of the full label,
    ///     for when there isn't room for it. Ignored when `icon` is nil.
    ///   - icon: The SF Symbol name to show for an item when condensed.
    ///   - tooltip: The tooltip shown on hovering an item, which names it when condensed.
    ///   - leadingPadding: Space before an item's label. A label with an accessory in its trailing
    ///     padding, such as a badge, can take more here so it looks centred in its capsule.
    ///   - items: The items to show, when only some of them apply. Defaults to every case.
    init(
        selection: Binding<Item>,
        items: [Item]? = nil,
        isCondensed: Bool = false,
        icon: ((Item) -> String)? = nil,
        tooltip: ((Item) -> Tooltip)? = nil,
        leadingPadding: @escaping (Item) -> CGFloat = { _ in 19 },
        trailingPadding: @escaping (Item) -> CGFloat = { _ in 23 },
        @ViewBuilder label: @escaping (Item) -> Label
    ) {
        self._selection = selection
        self.isCondensed = isCondensed
        self.icon = icon
        self.tooltip = tooltip
        self.leadingPadding = leadingPadding
        self.trailingPadding = trailingPadding
        self.label = label
        self.items = items ?? Array(Item.allCases)
    }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                let isSelected = selection == item

                if index > 0 {
                    let previousItem = items[index - 1]
                    let hidesDivider = isSelected || selection == previousItem
                        || pressedItem == item || pressedItem == previousItem
                    Rectangle()
                        .fill(Color.primary.opacity(hidesDivider ? 0 : 0.15))
                        .frame(width: 1)
                        .padding(.vertical, 6)
                }

                Button {
                    withAnimation(.easeInOut(duration: 0.05)) {
                        selection = item
                    }
                } label: {
                    // Fill the bar's height so icon segments, which are shorter than text,
                    // get the same capsule as the rest.
                    itemLabel(item)
                        .frame(maxHeight: .infinity)
                        .contentShape(RoundedRectangle(cornerRadius: 25))
                }
                .buttonStyle(CapsuleButtonStyle(
                    isSelected: isSelected,
                    isWindowActive: controlActiveState == .key,
                    isPressed: Binding(
                        get: { pressedItem == item },
                        set: { pressedItem = $0 ? item : nil }
                    )
                ))
                .frame(height: 28)
                .modifier(OptionalTooltip(tooltip: tooltip?(item)))
            }
        }
        .frame(height: 28)
        .glassEffect(theme.glass)
        .background(
            RoundedRectangle(cornerRadius: 20)
                .fill(.quaternary.opacity(0.5))
        )
    }

    private struct OptionalTooltip: ViewModifier {
        let tooltip: Tooltip?

        func body(content: Content) -> some View {
            if let tooltip {
                content.tooltip(tooltip)
            } else {
                content
            }
        }
    }

    @ViewBuilder
    private func itemLabel(_ item: Item) -> some View {
        if isCondensed, let icon {
            Image(systemName: icon(item))
                .font(.system(size: 12, weight: .medium))
                .padding(.horizontal, 28)
                .accessibilityRepresentation { label(item) }
        } else {
            label(item)
                .padding(.leading, leadingPadding(item))
                .padding(.trailing, trailingPadding(item))
        }
    }
}
