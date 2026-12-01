import SwiftUI

struct EmptyStateView: View {
    let icon: String
    let usesSystemIcon: Bool
    let title: String
    let subtitle: String

    init(
        icon: String = "arrow.left.circle",
        usesSystemIcon: Bool = true,
        title: String = "No Request Selected",
        subtitle: String = "Select or create a request from the sidebar to get started."
    ) {
        self.icon = icon
        self.usesSystemIcon = usesSystemIcon
        self.title = title
        self.subtitle = subtitle
    }

    var body: some View {
        VStack(spacing: 8) {
            PlaceholderImage(icon, usesSystemIcon: usesSystemIcon, width: 56)
                .frame(width: 100, height: 100)
                .padding(.bottom, 16)
            Text(title)
                .font(.system(size: 18).weight(.semibold))
                .foregroundStyle(.secondary)
            Text(subtitle)
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        // Preserve the slightly raised visual position without drawing outside
        // this view's layout bounds when an enclosing view becomes scrollable.
        .padding(.bottom, 68)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
