import SwiftUI

/// The levels an item inherits auth through, with the one its auth comes from checked.
struct AuthInheritancePathView: View {
    let effectiveAuth: EffectiveAuth
    let context: AuthInheritanceContext
    let onEditSource: ((Level) -> Void)?

    @Environment(\.theme) private var theme

    var body: some View {
        VStack(spacing: 16) {
            Label {
                summary
                    .font(.body)
            } icon: {
                Image(systemName: effectiveAuth.isAuthenticated ? "lock.fill" : "lock.slash")
                    .foregroundStyle(.secondary)
            }
                .accessibilityIdentifier("auth-inheritance-summary")

            VStack(spacing: 7) {
                ForEach(Array(context.levels.enumerated()), id: \.element.owner) { index, level in
                    inheritanceRow(level, isItself: index == context.levels.count - 1)

                    if index < context.levels.count - 1 {
                        Image(systemName: "arrow.down")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                    }
                }
            }
            .accessibilityIdentifier("auth-inheritance-path")
        }
        .frame(maxWidth: 410)
        // Keep the visual emphasis above center while ensuring the full
        // hierarchy remains inside the scroll view's layout bounds.
        .padding(.bottom, 88)
        .frame(maxWidth: .infinity)
    }

    private var summary: Text {
        let sourceName = switch context.activeLevel?.owner {
        case .globals, nil: "Global Settings"
        default: context.activeLevel?.name ?? ""
        }
        let methodName = effectiveAuth.isAuthenticated
            ? effectiveAuth.auth.displayName
            : "No Authentication"

        return Text(
            "Inheriting \(Text(methodName).foregroundStyle(.primary)) from \(Text(sourceName).foregroundStyle(.primary))"
        )
        .foregroundStyle(.secondary)
    }

    private func inheritanceRow(_ level: AuthInheritanceLevel, isItself: Bool) -> some View {
        let isActive = level.owner == context.activeOwner
        let identifier = identifier(for: level)

        return HStack(spacing: 12) {
            Group {
                if isActive {
                    Image(systemName: "checkmark.circle.fill")
                        .symbolRenderingMode(.palette)
                        // Near-black on a light accent such as Cyber Ninja's, like the Edit button.
                        .foregroundStyle(Color(nsColor: theme.accentForeground), .tint)
                } else {
                    Image(systemName: "circle.fill")
                        .foregroundStyle(.quaternary)
                }
            }
            .font(.system(size: 22))

            Image(systemName: icon(for: level))
                .font(.system(size: 16))
                .foregroundStyle(iconColor(for: level))
                .frame(width: 20)

            VStack(alignment: .leading, spacing: 1) {
                Text(title(for: level, isItself: isItself))
                    .font(.body)
                    .lineLimit(1)
                if let caption = caption(for: level, isItself: isItself) {
                    Text(caption)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer(minLength: 8)

            if isActive, let onEditSource, !isItself {
                Button("Edit") {
                    onEditSource(level.owner)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
                .accessibilityIdentifier("edit-\(identifier)-authentication")
            }
        }
        .padding(.horizontal, 13)
        .frame(height: 50)
        .codePanelBackground(in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(theme.cardBorder, lineWidth: 1)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("auth-inheritance-\(identifier)-row")
    }

    /// `global`, `workspace`, `collection`, `request`, or `folder-<depth>` with the outermost
    /// folder at depth 0.
    private func identifier(for level: AuthInheritanceLevel) -> String {
        let kind = level.source.rawValue.lowercased()
        guard case .folder = level.owner else { return kind }
        let depth = context.levels.prefix { $0.owner != level.owner }.filter { $0.source == .folder }.count
        return "\(kind)-\(depth)"
    }

    private func title(for level: AuthInheritanceLevel, isItself: Bool) -> String {
        switch level.owner {
        case .globals: "Global Authentication"
        case .workspace: "Workspace Authentication"
        case .request: "This Request"
        case .collection, .folder: level.name
        }
    }

    private func caption(for level: AuthInheritanceLevel, isItself: Bool) -> String? {
        switch level.owner {
        case .collection: isItself ? "This Collection" : "Collection"
        case .folder: isItself ? "This Folder" : "Folder"
        case .globals, .workspace, .request: nil
        }
    }

    private func icon(for level: AuthInheritanceLevel) -> String {
        switch level.owner {
        case .globals: "globe"
        case .workspace: "cube.fill"
        case .collection: collectionIconSystemName(for: level.iconName)
        case .folder: "folder.fill"
        case .request: "arrow.up.arrow.down"
        }
    }

    private func iconColor(for level: AuthInheritanceLevel) -> AnyShapeStyle {
        switch level.owner {
        case .collection, .folder:
            collectionIconColor(for: level.colorName).map { AnyShapeStyle($0) } ?? AnyShapeStyle(.secondary)
        case .globals, .workspace, .request:
            AnyShapeStyle(.secondary)
        }
    }
}
