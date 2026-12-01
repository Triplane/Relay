import SwiftUI

/// The pieces of a list popover, shared by the Variables, Messages and Open Connections popovers:
/// a title with a count, zebra-striped rows each with an overflow menu, and a bar along the bottom.

/// The popover's title and its count in a capsule, above a divider.
struct ListPopoverHeader: View {
    let title: String
    let count: Int
    /// What one item is called, for VoiceOver's reading of the count, e.g. "variable".
    let itemName: String

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Text(title)
                    .font(.headline)
                ListPopoverCountBadge(count: count, itemName: itemName)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 10)

            Divider()
        }
    }
}

/// A count in a capsule, like the request tabs' badges.
struct ListPopoverCountBadge: View {
    let count: Int
    let itemName: String

    var body: some View {
        Text("\(count)")
            .font(.system(size: 10, weight: .bold).monospacedDigit())
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(Capsule().fill(.primary.opacity(0.15)))
            .accessibilityLabel("\(count) \(count == 1 ? itemName : "\(itemName)s")")
    }
}

/// What a list popover shows with nothing in it: an icon over a line of text, centred.
struct ListPopoverEmptyState: View {
    let systemImage: String
    let text: String

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: systemImage)
                .font(.system(size: 28, weight: .regular))
            Text(text)
                .font(.callout)
                .multilineTextAlignment(.center)
        }
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(16)
    }
}

/// The bar along the bottom of a list popover, washed like the variable tooltip's lower section.
struct ListPopoverFooter<Content: View>: View {
    /// The space at either end. Content that scrolls edge to edge, such as breadcrumbs, passes 0
    /// and insets itself inside its scroll view.
    var horizontalPadding: CGFloat = 10
    @ViewBuilder let content: Content

    var body: some View {
        HStack(spacing: 2) {
            content
        }
        .padding(.horizontal, horizontalPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: BottomBarMetrics.height)
        .background(Color.primary.opacity(0.05))
        .overlay(alignment: .top) {
            Divider()
        }
    }
}

/// A text button in a list popover's footer, such as "New Message".
struct ListPopoverFooterButton: View {
    let title: String
    var systemImage: String?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: Metrics.FontSize.smallIcon, weight: .medium))
                }
                Text(title)
                    .font(.system(size: Metrics.FontSize.secondary))
                    .lineLimit(1)
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6)
            .frame(height: 24)
            .contentShape(Rectangle())
        }
        .buttonStyle(SubtleIconButtonStyle())
    }
}

extension View {
    /// A list popover row's padding and zebra stripe: every other row gets a faint wash, full width
    /// under the padding.
    func listPopoverRow(index: Int) -> some View {
        self
            .padding(.leading, 16)
            .padding(.trailing, 12)
            .padding(.vertical, 5)
            .background(index.isMultiple(of: 2) ? Color.clear : Color.primary.opacity(0.03))
    }
}
