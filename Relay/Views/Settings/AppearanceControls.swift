import AppKit
import SwiftUI

// The appearance and syntax-theme controls shared by Settings → General and onboarding.

/// Thumbnail tiles for Auto/Light/Dark, like the Appearance picker in Xcode's Settings.
struct AppearancePicker: View {
    @Binding var selection: String
    /// The group's identifier; each tile appends `.<mode>`.
    let accessibilityIdentifier: String

    private static let thumbnailSize = CGSize(width: 76, height: 58)

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            ForEach(RelayApp.AppearanceMode.allCases) { mode in
                tile(for: mode)
            }
        }
        // Always full width: squeezed, the tiles' labels wrap a letter at a time.
        .fixedSize()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Appearance")
        .accessibilityIdentifier(accessibilityIdentifier)
    }

    private func tile(for mode: RelayApp.AppearanceMode) -> some View {
        let isSelected = selection == mode.rawValue
        return Button {
            selection = mode.rawValue
        } label: {
            VStack(spacing: 0) {
                SelectableThumbnail(name: mode.thumbnailName, size: Self.thumbnailSize, isSelected: isSelected)

                Text(mode.label)
                    .font(.callout)
                    .fontWeight(isSelected ? .semibold : .regular)
                    .foregroundStyle(isSelected ? .primary : .secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(mode.label)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("\(accessibilityIdentifier).\(mode.rawValue)")
    }
}

private extension RelayApp.AppearanceMode {
    var thumbnailName: String {
        switch self {
        case .automatic:
            return "AutoModeImage"
        case .light:
            return "LightModeImage"
        case .dark:
            return "DarkModeImage"
        }
    }
}

/// Thumbnail tiles for the registered window themes for one appearance. To keep the row quiet,
/// only one name shows, under the hovered tile or else the selected one, like the accent color
/// picker in System Settings → Appearance.
struct ThemePicker: View {
    let appearance: Theme.Appearance
    @Binding var selection: String
    /// The group's identifier; each tile appends `.<theme id>`.
    let accessibilityIdentifier: String
    /// Onboarding's narrower sheet closes the gaps up to fit the row beside its title.
    var spacing: CGFloat = 8
    /// Themes left out to save space, unless one is the current selection.
    var omittedIds: Set<String> = []

    /// Smaller than the Appearance picker's, so a row of them fits beside the title.
    private static let thumbnailSize = CGSize(width: 56, height: 43)

    @State private var hoveredId: String?

    var body: some View {
        // An id that names no theme for this appearance (one since removed) shows as the default.
        let selectedId = Theme.theme(id: selection, for: appearance).id
        let labeledId = hoveredId ?? selectedId
        HStack(alignment: .top, spacing: spacing) {
            ForEach(Theme.themes(for: appearance).filter { !omittedIds.contains($0.id) || $0.id == selectedId }) { theme in
                tile(for: theme, isSelected: theme.id == selectedId, showsName: theme.id == labeledId)
            }
        }
        .fixedSize()
        // Hover covers the gaps between thumbnails too, not just the thumbnails themselves.
        .contentShape(Rectangle())
        .onHover { isHovering in
            if !isHovering {
                hoveredId = nil
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
        .accessibilityIdentifier(accessibilityIdentifier)
    }

    private var title: String {
        switch appearance {
        case .light: "Light Theme"
        case .dark: "Dark Theme"
        }
    }

    private func tile(for theme: Theme, isSelected: Bool, showsName: Bool) -> some View {
        VStack(spacing: 0) {
            Button {
                selection = theme.id
            } label: {
                SelectableThumbnail(name: theme.thumbnailName, size: Self.thumbnailSize, isSelected: isSelected)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            // Leaving a thumbnail doesn't clear its name: the row does that when the pointer
            // leaves it, so crossing the gap to the next thumbnail never flashes the selected
            // theme's name.
            .onHover { isHovering in
                if isHovering {
                    hoveredId = theme.id
                }
            }
            .accessibilityLabel(theme.name)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .accessibilityIdentifier("\(accessibilityIdentifier).\(theme.id)")

            // Every tile keeps a line for its name, so the row doesn't jump as the pointer moves.
            // A name wider than its tile spills evenly to both sides rather than spacing the
            // tiles out.
            Text(theme.name)
                .font(.callout)
                .fontWeight(isSelected ? .semibold : .regular)
                .foregroundStyle(isSelected ? .primary : .secondary)
                .fixedSize()
                .frame(width: Self.thumbnailSize.width + 2 * SelectableThumbnail.ringWidth)
                .opacity(showsName ? 1 : 0)
                .accessibilityHidden(true)
        }
    }
}

/// A window preview thumbnail with the accent ring the pickers draw around the selected one. Every
/// thumbnail has a transparent drop-shadow margin around a preview with a ~7pt corner radius; the
/// ring hugs the preview, not the margin.
private struct SelectableThumbnail: View {
    let name: String
    let size: CGSize
    let isSelected: Bool

    private static let previewInsets = EdgeInsets(top: 1, leading: 2, bottom: 3, trailing: 2)
    private static let previewCornerRadius: CGFloat = 7
    static let ringWidth: CGFloat = 3
    /// How far the ring's inner edge overlaps the preview, so antialiasing never leaves a seam.
    private static let ringOverlap: CGFloat = 0.5

    /// The ring's frame relative to the image: the preview's rect grown by the ring's visible width.
    private static var ringInsets: EdgeInsets {
        let grow = ringWidth - ringOverlap
        return EdgeInsets(
            top: previewInsets.top - grow,
            leading: previewInsets.leading - grow,
            bottom: previewInsets.bottom - grow,
            trailing: previewInsets.trailing - grow
        )
    }

    var body: some View {
        Image(name)
            .resizable()
            .frame(width: size.width, height: size.height)
            .overlay {
                RoundedRectangle(
                    cornerRadius: Self.previewCornerRadius + Self.ringWidth - Self.ringOverlap,
                    style: .continuous
                )
                // The tint, where one is set (onboarding uses the chosen theme's accent), else
                // the accent color.
                .strokeBorder(.tint, lineWidth: Self.ringWidth)
                .padding(Self.ringInsets)
                .opacity(isSelected ? 1 : 0)
            }
            // Leaves room for the ring where it extends past the image's own margin.
            .padding(Self.ringWidth)
    }
}

/// The syntax highlighting theme pop-up menu.
struct CodeThemePicker: View {
    @Binding var selection: CodeTheme

    var body: some View {
        Picker("Syntax Highlighting", selection: $selection) {
            ForEach(CodeTheme.allCases) { theme in
                Text(theme.label).tag(theme)
            }
        }
    }
}

/// A read-only editor showing the chosen syntax theme, in the same card as the request preview's
/// bottom panel. Every theme has a light and a dark variant; the one shown follows the appearance.
struct CodeThemePreview: View {
    @Environment(\.theme) private var theme

    /// A string, number, boolean, null, array and nested object.
    private static let sample = """
        {
          "id": 1024,
          "name": "Relay",
          "active": true,
          "tags": ["http", "json"],
          "owner": null,
          "endpoint": {
            "method": "GET",
            "url": "https://api.example.com/v1/items"
          }
        }
        """

    /// Exactly tall enough to show the whole sample: its lines in the editor's font plus the text
    /// view's 8pt top and bottom insets.
    static let fullHeight: CGFloat = {
        let lineCount = sample.reduce(into: 1) { count, character in
            if character.isNewline { count += 1 }
        }
        let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        return CGFloat(lineCount) * NSLayoutManager().defaultLineHeight(for: font) + 16
    }()

    var body: some View {
        CodeEditorView(
            text: .constant(Self.sample),
            language: .json,
            isEditable: false,
            backgroundColor: theme.cardContentBackground
        )
        .frame(maxWidth: .infinity)
        .codePanelChrome()
    }
}
