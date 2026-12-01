import SwiftUI

struct DisclosureCard<Label: View, Accessory: View, Content: View>: View {
    private let isExpanded: Binding<Bool>?

    private let label: Label
    private let accessory: Accessory
    private let content: Content

    @Environment(\.theme) private var theme

    /// `accessory` sits at the trailing edge of the header, outside the expand/collapse button,
    /// so controls placed there take their own clicks.
    init(
        isExpanded: Binding<Bool>? = nil,
        @ViewBuilder label: () -> Label,
        @ViewBuilder accessory: () -> Accessory,
        @ViewBuilder content: () -> Content
    ) {
        self.isExpanded = isExpanded
        self.label = label()
        self.accessory = accessory()
        self.content = content()
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                if let isExpanded {
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            isExpanded.wrappedValue.toggle()
                        }
                    } label: {
                        header
                    }
                    .buttonStyle(.plain)
                } else {
                    header
                }

                if !(accessory is EmptyView) {
                    HStack(spacing: 2) {
                        accessory
                    }
                    .padding(.trailing, 8)
                }
            }
            .cardHeaderBackground()

            Divider()

            if isExpanded?.wrappedValue ?? true {
                content
            }
        }
        .background(theme.cardFill)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(theme.cardBorder, lineWidth: 1)
        )
    }

    private var header: some View {
        HStack(spacing: 8) {
            if let isExpanded {
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(isExpanded.wrappedValue ? 90 : 0))
            }

            label

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}

extension DisclosureCard where Accessory == EmptyView {
    init(
        isExpanded: Binding<Bool>? = nil,
        @ViewBuilder label: () -> Label,
        @ViewBuilder content: () -> Content
    ) {
        self.init(isExpanded: isExpanded, label: label, accessory: { EmptyView() }, content: content)
    }
}
