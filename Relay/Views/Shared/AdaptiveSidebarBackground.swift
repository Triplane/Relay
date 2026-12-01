import SwiftUI

private struct AdaptiveSidebarBackground: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if colorScheme == .dark {
            SidebarMaterialBackground()
        } else {
            Rectangle()
                .fill(.quaternary.opacity(0.3))
        }
    }
}

extension View {
    func adaptiveSidebarBackground() -> some View {
        background {
            AdaptiveSidebarBackground()
        }
    }

    /// A card header's background, and a table header row's: the theme's `cardHeaderBackground`,
    /// the same as a code panel's.
    func cardHeaderBackground() -> some View {
        modifier(CardHeaderBackground())
    }
}

extension View {
    /// A code panel's fill, in `shape`: the theme's `codePanelBackground`, or else its
    /// `cardHeaderBackground`, the same as a card header, so code stands apart from the card bodies
    /// around it.
    func codePanelBackground<S: Shape>(in shape: S) -> some View {
        modifier(CodePanelBackground(shape: shape))
    }
}

/// Paints a theme's `Fill`.
private struct ThemeFillView: View {
    let fill: Theme.Fill

    var body: some View {
        switch fill {
        case .sidebar: AdaptiveSidebarBackground()
        case .color(let color): color
        }
    }
}

private struct CodePanelBackground<S: Shape>: ViewModifier {
    let shape: S
    @Environment(\.theme) private var theme

    func body(content: Content) -> some View {
        content.background {
            ThemeFillView(fill: theme.codePanelBackground ?? theme.cardHeaderBackground)
                .clipShape(shape)
        }
    }
}

private struct CardHeaderBackground: ViewModifier {
    @Environment(\.theme) private var theme

    func body(content: Content) -> some View {
        content.background {
            ThemeFillView(fill: theme.cardHeaderBackground)
        }
    }
}
