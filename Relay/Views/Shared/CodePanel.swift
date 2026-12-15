import SwiftUI

/// A code pane with a compact control bar above it, as used by the request preview and the
/// response body. Content that hosts a code editor should paint it with the theme's
/// `cardContentBackground`, and the pane should sit inside `codePanelChrome()`.
struct CodePanel<Controls: View, Content: View>: View {
    private let controls: Controls
    private let content: Content

    init(
        @ViewBuilder controls: () -> Controls,
        @ViewBuilder content: () -> Content
    ) {
        self.controls = controls()
        self.content = content()
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                controls
            }
            .padding(.horizontal, 4)
            .frame(height: 40)

            Divider()

            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// An icon-only action in a `CodePanel` control bar.
struct CodePanelIconButton: View {
    let systemImage: String
    let label: String
    var tooltipDescription: String? = nil
    var shortcutAside: String? = nil
    /// Briefly swaps the icon for a green checkmark after the action, e.g. to confirm a copy.
    var confirmsWithCheckmark = false
    /// Keeps the highlight lit while what the button opens is showing, such as a search field.
    var isActive = false
    let action: () -> Void

    @State private var confirmation = CheckmarkConfirmation()

    var body: some View {
        Button {
            action()
            if confirmsWithCheckmark { confirmation.trigger() }
        } label: {
            CodePanelIcon(systemImage: systemImage, isConfirming: confirmation.isShowing)
        }
        .buttonStyle(SubtleIconButtonStyle(isActive: isActive))
        .tooltip(label, description: tooltipDescription, shortcutAside: shortcutAside)
        .accessibilityLabel(label)
    }
}

/// The style of a `CodePanel` control bar's main action, such as a WebSocket composer's Send: the
/// accent fill of a prominent button, at the height of the bar's icon buttons.
struct CodePanelProminentButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        ProminentLabel(configuration: configuration)
    }

    private struct ProminentLabel: View {
        let configuration: Configuration
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.theme) private var theme

        var body: some View {
            configuration.label
                .labelStyle(.titleAndIcon)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Color(nsColor: theme.accentForeground))
                .padding(.horizontal, 12)
                .frame(height: 32)
                .background(
                    RoundedRectangle(cornerRadius: 6)
                        .fill(theme.accentColor.opacity(configuration.isPressed ? 0.8 : 1))
                )
                .contentShape(RoundedRectangle(cornerRadius: 6))
                // A custom style has to dim a disabled button itself.
                .opacity(isEnabled ? 1 : 0.4)
        }
    }
}

/// An icon-only button in a `CodePanel` control bar that drops a menu.
struct CodePanelMenuButton: View {
    let systemImage: String
    let label: String
    var tooltipDescription: String? = nil
    let items: [OverflowMenuItem]

    var body: some View {
        NSMenuButton(
            items: items,
            help: label,
            tooltip: Tooltip(title: label, description: tooltipDescription)
        ) {
            CodePanelIcon(systemImage: systemImage)
        }
    }
}

/// An icon button in a `CodePanel` control bar joined to a chevron that drops a menu of its
/// options, such as Search beside how it matches. Hovering lights both halves, and `isActive`
/// keeps them lit while what the button opens is showing. Without `showsMenu` it's the icon
/// button alone, rounded all round.
struct CodePanelSplitButton: View {
    let systemImage: String
    let label: String
    var shortcutAside: String? = nil
    /// The main half's shortcut; the chevron has none.
    var keyboardShortcut: KeyboardShortcut? = nil
    var isActive = false
    var identifier: String? = nil
    let action: () -> Void
    let menuLabel: String
    var menuIdentifier: String? = nil
    let menuItems: [OverflowMenuItem]
    var showsMenu = true

    static let gap: CGFloat = 1
    static let chevronWidth: CGFloat = 16

    @State private var isHovered = false
    @State private var isMenuOpen = false
    @State private var menuPresenter = NSMenuPresenter()

    var body: some View {
        HStack(spacing: Self.gap) {
            Button(action: action) {
                CodePanelIcon(systemImage: systemImage)
            }
            .buttonStyle(SplitSegmentStyle(roundedEdges: showsMenu ? .leading : .all, isLit: isHovered, isActive: isActive))
            .keyboardShortcut(keyboardShortcut)
            .tooltip(label, shortcutAside: shortcutAside)
            .accessibilityLabel(label)
            .accessibilityIdentifier(identifier ?? "")

            if showsMenu {
                Button(action: presentMenu) {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: Self.chevronWidth, height: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(SplitSegmentStyle(roundedEdges: .trailing, isLit: isHovered, isActive: isActive || isMenuOpen))
                .background(MenuAnchorView(anchor: menuPresenter.anchor))
                .tooltip(menuLabel)
                .accessibilityLabel(menuLabel)
                .accessibilityIdentifier(menuIdentifier ?? "")
            }
        }
        .fixedSize()
        .onHover { isHovered = $0 }
    }

    private func presentMenu() {
        menuPresenter.present(menuItems) { isOpen in
            isMenuOpen = isOpen
        }
    }
}

/// One half of a `CodePanelSplitButton`: `SubtleIconButtonStyle`'s fills, rounded only on the
/// outside so the two halves read as one control split by a gap.
private struct SplitSegmentStyle: ButtonStyle {
    let roundedEdges: HorizontalEdge.Set
    /// Whether the pointer is over the control, either half.
    let isLit: Bool
    let isActive: Bool

    func makeBody(configuration: Configuration) -> some View {
        Segment(configuration: configuration, roundedEdges: roundedEdges, isLit: isLit, isActive: isActive)
    }

    private struct Segment: View {
        let configuration: Configuration
        let roundedEdges: HorizontalEdge.Set
        let isLit: Bool
        let isActive: Bool
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            let leading: CGFloat = roundedEdges.contains(.leading) ? 6 : 0
            let trailing: CGFloat = roundedEdges.contains(.trailing) ? 6 : 0
            let shape = UnevenRoundedRectangle(
                topLeadingRadius: leading,
                bottomLeadingRadius: leading,
                bottomTrailingRadius: trailing,
                topTrailingRadius: trailing
            )
            configuration.label
                .opacity(isEnabled ? 1 : 0.4)
                .background(shape.fill(fill(isPressed: configuration.isPressed)))
                .contentShape(shape)
        }

        private func fill(isPressed: Bool) -> Color {
            guard isEnabled else { return .clear }
            if isPressed { return Color.primary.opacity(0.15) }
            if isActive { return Color.primary.opacity(0.12) }
            return isLit ? Color.primary.opacity(0.08) : .clear
        }
    }
}

/// A short vertical rule that separates groups of controls in a `CodePanel` control bar.
struct CodePanelSeparator: View {
    static let height: CGFloat = 16
    static let opacity = 0.15

    var body: some View {
        Capsule()
            .fill(Color.primary.opacity(Self.opacity))
            .frame(width: 1, height: Self.height)
            .padding(.horizontal, 4)
            .accessibilityHidden(true)
    }
}

private struct CodePanelIcon: View {
    let systemImage: String
    var isConfirming = false

    var body: some View {
        ConfirmableIcon(systemImage: systemImage, isConfirming: isConfirming)
            .font(.body)
            .frame(width: 32, height: 32)
            .contentShape(Rectangle())
    }
}

/// An icon that shows a green checkmark in its place while `isConfirming`, in the secondary
/// colour otherwise. The checkmark is bold so it reads at small sizes.
struct ConfirmableIcon: View {
    let systemImage: String
    let isConfirming: Bool

    var body: some View {
        if isConfirming {
            Image(systemName: "checkmark")
                .fontWeight(.bold)
                .foregroundStyle(.green)
                .accessibilityLabel("Copied")
        } else {
            Image(systemName: systemImage)
                .foregroundStyle(.secondary)
        }
    }
}

/// Times the checkmark a confirmable button shows after its action. Triggering again restarts it.
@MainActor
@Observable
final class CheckmarkConfirmation {
    static let duration: Duration = .seconds(1.2)

    private(set) var isShowing = false
    @ObservationIgnored private var hideTask: Task<Void, Never>?

    func trigger() {
        isShowing = true
        hideTask?.cancel()
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: Self.duration)
            guard !Task.isCancelled else { return }
            self?.isShowing = false
        }
    }
}

extension View {
    /// The rounded, bordered card that code panels sit in, outlined like `DisclosureCard` and
    /// filled like its header (see `codePanelBackground(in:)`).
    func codePanelChrome() -> some View {
        modifier(CodePanelChrome())
    }
}

private struct CodePanelChrome: ViewModifier {
    @Environment(\.theme) private var theme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8)
        content
            .codePanelBackground(in: shape)
            // Panel content includes AppKit views that paint their own opaque background;
            // without this they square off the panel's corners.
            .clipShape(shape)
            .overlay {
                shape.strokeBorder(theme.cardBorder, lineWidth: 1)
            }
    }
}
