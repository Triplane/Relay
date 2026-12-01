import SwiftUI

// MARK: - Fill

/// The rounded fill behind filled fields, pickers and `BeveledButtonStyle` buttons.
struct FilledBevelBackground<Fill: ShapeStyle>: View {
    static var cornerRadius: CGFloat { 6 }

    let fill: Fill

    var body: some View {
        RoundedRectangle(cornerRadius: Self.cornerRadius)
            .fill(fill)
    }
}

// MARK: - Buttons

/// A push button drawn like the filled fields. `.beveled` sits on the fields' tinted fill;
/// `.beveledProminent` is the primary button, filled with the theme's accent. Regular buttons are
/// 32pt tall and small ones 24pt.
struct BeveledButtonStyle: ButtonStyle {
    enum Prominence {
        case standard
        case primary
    }

    var prominence: Prominence = .standard

    func makeBody(configuration: Configuration) -> some View {
        Bevel(configuration: configuration, prominence: prominence)
    }

    private struct Bevel: View {
        let configuration: Configuration
        let prominence: Prominence
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.controlSize) private var controlSize
        @Environment(\.theme) private var theme

        var body: some View {
            let isSmall = controlSize == .small || controlSize == .mini
            configuration.label
                .font(.system(size: isSmall ? 12 : 13, weight: prominence == .primary ? .medium : .regular))
                .foregroundStyle(foreground)
                .lineLimit(1)
                .padding(.horizontal, isSmall ? 14 : 20)
                .frame(minHeight: isSmall ? 24 : 32)
                .background(FilledBevelBackground(fill: fill))
                .contentShape(RoundedRectangle(cornerRadius: FilledBevelBackground<Color>.cornerRadius))
        }

        private var foreground: Color {
            switch prominence {
            case .primary:
                return Color(nsColor: theme.accentForeground).opacity(isEnabled ? 1 : 0.6)
            case .standard:
                return Color.primary.opacity(isEnabled ? 1 : 0.4)
            }
        }

        private var fill: Color {
            switch prominence {
            case .primary:
                // A disabled primary button keeps its accent, faded, as a standard prominent one does.
                guard isEnabled else { return theme.accentColor.opacity(0.45) }
                return configuration.isPressed ? theme.accentColor.mix(with: .black, by: 0.15) : theme.accentColor
            case .standard:
                guard isEnabled else { return Color.primary.opacity(0.03) }
                return Color.primary.opacity(configuration.isPressed ? 0.1 : 0.06)
            }
        }
    }
}

extension ButtonStyle where Self == BeveledButtonStyle {
    /// A push button with the filled fields' tinted fill.
    static var beveled: BeveledButtonStyle { BeveledButtonStyle() }

    /// The primary push button, filled with the theme's accent.
    static var beveledProminent: BeveledButtonStyle { BeveledButtonStyle(prominence: .primary) }
}
