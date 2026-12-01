import SwiftUI

/// A sidebar section header whose trailing accessory appears only while the row is hovered, in
/// step with the system disclosure chevron (like the Favorites header in Mail).
struct SidebarSectionHeader<Accessory: View>: View {
    let title: String
    /// Keeps the accessory visible without hover, e.g. while its menu or popover is open.
    var isAccessoryPinned: Bool = false
    @ViewBuilder let accessory: () -> Accessory

    /// The row's state, from the outline view's cell, which says whether the pointer is over the
    /// row as AppKit judges it for the Show/Hide button. SwiftUI's `.onHover` covers only this
    /// view, which is smaller than the row.
    @Environment(SidebarCellState.self) private var cellState: SidebarCellState?
    @State private var width: CGFloat = 0
    /// The header width when the accessory became pinned. Pinning starts from a click, so the row
    /// is hovered and the system disclosure chevron is showing at that moment.
    @State private var pinnedWidth: CGFloat?

    var body: some View {
        HStack(spacing: 4) {
            Text(title)
            Spacer()
            accessory()
                .opacity(isHovering || isAccessoryPinned ? 1 : 0)
                .padding(.trailing, 4 + chevronInset)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .onChange(of: isAccessoryPinned, initial: true) { _, pinned in
            pinnedWidth = pinned ? width : nil
        }
    }

    private var isHovering: Bool {
        cellState?.isRowHovered ?? false
    }

    /// The chevron hides once the pointer leaves the row, widening the header. While pinned (e.g.
    /// showing a popover), pad by whatever width was gained so the accessory doesn't slide right.
    /// This relies on width alone because hover and the chevron's layout change arrive in either
    /// order depending on which way the pointer exits.
    private var chevronInset: CGFloat {
        guard let pinnedWidth, pinnedWidth > 0 else { return 0 }
        return max(0, width - pinnedWidth)
    }
}

/// A single-action icon button sized to sit in a `SidebarSectionHeader`.
struct SidebarHeaderIconButton: View {
    let systemImage: String
    let help: String
    var tooltipDescription: String? = nil
    var shortcutAside: String? = nil
    var isActive: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: Metrics.FontSize.headerIcon, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 20, height: 20)
                .padding(.horizontal, 2)
                .padding(.vertical, 1)
                .contentShape(Rectangle())
        }
        .buttonStyle(SubtleIconButtonStyle(isActive: isActive))
        .fixedSize()
        .tooltip(help, description: tooltipDescription, shortcutAside: shortcutAside)
        .accessibilityLabel(help)
    }
}
