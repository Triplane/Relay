import SwiftUI

// MARK: - Preset Data

/// The color options available for collection icons.
/// Each entry is (displayName, colorName stored in model, SwiftUI Color).
/// `nil` colorName means "use system default".
enum CollectionColorOption: String, CaseIterable, Identifiable {
    case `default` = "default"
    case green = "green"
    case pink = "pink"
    case blue = "blue"
    case purple = "purple"
    case red = "red"
    case orange = "orange"
    case magenta = "magenta"
    case cyan = "cyan"
    case yellow = "yellow"

    var id: String { rawValue }

    /// The stored string value, or `nil` for the default.
    var storedValue: String? {
        self == .default ? nil : rawValue
    }

    var color: Color {
        switch self {
        case .default: return .gray
        case .green: return .green
        case .pink: return .pink
        case .blue: return .blue
        case .purple: return .purple
        case .red: return .red
        case .orange: return .orange
        case .magenta: return Color(red: 1.0, green: 0.2, blue: 0.6)
        case .cyan: return .cyan
        case .yellow: return .yellow
        }
    }

    static func from(storedValue: String?) -> CollectionColorOption {
        guard let storedValue else { return .default }
        return CollectionColorOption(rawValue: storedValue) ?? .default
    }
}

/// The icon options available for collection icons.
/// `nil` stored value means "use default folder icon".
struct CollectionIconOption: Identifiable {
    let sfSymbol: String
    let storedValue: String?
    var id: String { sfSymbol }
}

/// All available icon options, organized in rows to match the reference layout.
let collectionIconRows: [[CollectionIconOption]] = [
    [
        CollectionIconOption(sfSymbol: "folder", storedValue: nil),
        CollectionIconOption(sfSymbol: "folder.fill", storedValue: "folder.fill"),
        CollectionIconOption(sfSymbol: "star.fill", storedValue: "star.fill"),
        CollectionIconOption(sfSymbol: "heart.fill", storedValue: "heart.fill"),
        CollectionIconOption(sfSymbol: "triangle.fill", storedValue: "triangle.fill"),
        CollectionIconOption(sfSymbol: "square.fill", storedValue: "square.fill"),
        CollectionIconOption(sfSymbol: "diamond.fill", storedValue: "diamond.fill"),
        CollectionIconOption(sfSymbol: "hexagon.fill", storedValue: "hexagon.fill"),
    ],
    [
        CollectionIconOption(sfSymbol: "hand.thumbsup.fill", storedValue: "hand.thumbsup.fill"),
        CollectionIconOption(sfSymbol: "paperplane.fill", storedValue: "paperplane.fill"),
        CollectionIconOption(sfSymbol: "cloud.fill", storedValue: "cloud.fill"),
        CollectionIconOption(sfSymbol: "lightbulb.fill", storedValue: "lightbulb.fill"),
        CollectionIconOption(sfSymbol: "externaldrive.connected.to.line.below.fill", storedValue: "externaldrive.connected.to.line.below.fill"),
        CollectionIconOption(sfSymbol: "lock.fill", storedValue: "lock.fill"),
        CollectionIconOption(sfSymbol: "bolt.horizontal.fill", storedValue: "bolt.horizontal.fill"),
        CollectionIconOption(sfSymbol: "hammer.fill", storedValue: "hammer.fill"),
    ],
    [
        CollectionIconOption(sfSymbol: "flame.fill", storedValue: "flame.fill"),
        CollectionIconOption(sfSymbol: "desktopcomputer", storedValue: "desktopcomputer"),
        CollectionIconOption(sfSymbol: "iphone", storedValue: "iphone"),
        CollectionIconOption(sfSymbol: "globe", storedValue: "globe"),
        CollectionIconOption(sfSymbol: "cylinder.fill", storedValue: "cylinder.fill"),
        CollectionIconOption(sfSymbol: "creditcard.fill", storedValue: "creditcard.fill"),
        CollectionIconOption(sfSymbol: "sparkles.2", storedValue: "sparkles.2"),
        CollectionIconOption(sfSymbol: "bubble.left.fill", storedValue: "bubble.left.fill"),
    ],
]

let allCollectionIcons: [CollectionIconOption] = collectionIconRows.flatMap { $0 }

// MARK: - Helper to resolve stored values to SwiftUI types

func collectionIconSystemName(for storedValue: String?) -> String {
    guard let storedValue else { return "folder" }
    return storedValue
}

func collectionIconColor(for storedValue: String?) -> Color? {
    guard let storedValue else { return nil }
    return CollectionColorOption.from(storedValue: storedValue).color
}

// MARK: - Appearance Picker View

struct CollectionAppearancePicker: View {
    @Binding var selectedColorName: String?
    @Binding var selectedIconName: String?

    private let iconSize: CGFloat = 14
    private let buttonSize: CGFloat = 33

    var body: some View {
        VStack(spacing: 8) {
            // Color row – 10 items, distributed to match icon row width
            HStack(spacing: 2) {
                ForEach(CollectionColorOption.allCases) { option in
                    colorButton(option)
                        .frame(maxWidth: .infinity)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 0)
            .padding(.bottom, 8)

            // Icon rows – 8 items each
            ForEach(Array(collectionIconRows.enumerated()), id: \.offset) { _, row in
                HStack(spacing: 6) {
                    ForEach(row) { icon in
                        iconButton(icon)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func colorButton(_ option: CollectionColorOption) -> some View {
        let isSelected = selectedColorName == option.storedValue
        let circleSize: CGFloat = 22
        Button {
            selectedColorName = option.storedValue
        } label: {
            ZStack(alignment: .center){
                if option == .default {
                    Circle()
                        .fill(Color.gray.opacity(0.4))
                        .frame(width: circleSize, height: circleSize)
                        .overlay(
                            Circle()
                                .strokeBorder(Color.black.opacity(0.3), lineWidth: 1)
                        )
                    if isSelected {
                        Image(systemName: "checkmark")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.primary)
                    }
                } else {
                    Circle()
                        .fill(option.color)
                        .frame(width: circleSize, height: circleSize)
                        .overlay(
                            Circle()
                                .strokeBorder(Color.black.opacity(0.3), lineWidth: 1)
                        )
                    if isSelected {
                        Image(systemName: "checkmark")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.white)
                    }
                }
            }
            .frame(height: 22)
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func iconButton(_ icon: CollectionIconOption) -> some View {
        let isSelected = selectedIconName == icon.storedValue
        Button {
            selectedIconName = icon.storedValue
        } label: {
            Image(systemName: icon.sfSymbol)
                .font(.system(size: iconSize))
                .foregroundStyle(.primary)
                .frame(width: buttonSize, height: buttonSize)
                .background(
                    RoundedRectangle(cornerRadius: 6)
                        .fill(isSelected ? Color.primary.opacity(0.15) : Color.primary.opacity(0.05))
                )
        }
        .buttonStyle(.plain)
    }
}
