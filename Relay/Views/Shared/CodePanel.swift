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
    let action: () -> Void

    @State private var confirmation = CheckmarkConfirmation()

    var body: some View {
        Button {
            action()
            if confirmsWithCheckmark { confirmation.trigger() }
        } label: {
            CodePanelIcon(systemImage: systemImage, isConfirming: confirmation.isShowing)
        }
        .buttonStyle(SubtleIconButtonStyle())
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
