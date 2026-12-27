import AppKit
import SwiftUI

/// An outline view item. The outline view tracks rows by object identity, so the coordinator
/// keeps one node per key across rebuilds and updates it in place. Cells observe `content`, so a
/// content change (a new title or method) redraws the row without reloading it.
@Observable
final class SidebarNode: NSObject {
    let key: SidebarNodeKey
    /// The row's content, without children. (Not `value`, which would clash with KVC on NSObject.)
    var content: SidebarNodeValue
    @ObservationIgnored var children: [SidebarNode] = []
    @ObservationIgnored weak var parent: SidebarNode?

    init(value: SidebarNodeValue) {
        self.key = value.key
        self.content = value
    }
}

/// Per-cell display state that AppKit owns: selection emphasis, hover and inline renaming. Every
/// cell's content gets it in its environment.
@Observable
final class SidebarCellState {
    var isEmphasized = false
    /// Whether the pointer is over the row, as `SidebarRowView` judges it.
    var isRowHovered = false
    /// What the row draws in while emphasized, on the selection: the theme's `accentForeground`.
    var emphasizedForeground: NSColor = .alternateSelectedControlTextColor
    /// The window's theme. Hosted cells don't inherit the window's environment, so the coordinator
    /// keeps this current and `SidebarCellContent` passes it on as `\.theme`.
    var theme: Theme = .systemDark
    var isRenaming = false
    /// Where the title starts within the cell, so the rename field can sit on top of it.
    var titleMinX: CGFloat = 0
}

/// A hosted cell's root: gives its content the cell's theme, and redraws it when the theme changes
/// without the cell being configured again.
struct SidebarCellContent: View {
    let state: SidebarCellState
    let content: AnyView

    var body: some View {
        content.environment(\.theme, state.theme)
    }
}

/// Hosts a row's SwiftUI content. Renaming uses an AppKit text field laid over the title, which
/// keeps first responder handling and field-editor undo under AppKit's control.
final class SidebarCellView: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("SidebarCell")

    let state = SidebarCellState()
    private let hostingView: LayoutReportingHostingView
    private var renameEditor: SidebarRenameField?
    var renameField: NSTextField? { renameEditor?.textField }
    /// Renders the row for drag images; the hosted SwiftUI content doesn't draw into a bitmap cache.
    var dragImageContent: (() -> AnyView)?
    /// Whether the content has been laid out since it was last configured, which places the
    /// title (`state.titleMinX`).
    private var isContentLaidOut = false
    private let pendingIntents = PendingIntents()

    init() {
        hostingView = LayoutReportingHostingView(rootView: AnyView(EmptyView()))
        super.init(frame: .zero)
        identifier = Self.identifier
        hostingView.didLayout = { [weak self] in
            guard let self else { return }
            self.isContentLaidOut = true
            self.pendingIntents.fulfill(in: self.hostingView)
        }
        hostingView.didMoveToWindow = { [weak self] in
            guard let self else { return }
            self.pendingIntents.viewDidMoveToWindow(self.hostingView)
        }
        hostingView.sizingOptions = []
        hostingView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(hostingView)
        NSLayoutConstraint.activate([
            hostingView.leadingAnchor.constraint(equalTo: leadingAnchor),
            hostingView.trailingAnchor.constraint(equalTo: trailingAnchor),
            hostingView.topAnchor.constraint(equalTo: topAnchor),
            hostingView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(_ content: AnyView) {
        endEditing()
        pendingIntents.cancel(.beginRename)
        isContentLaidOut = false
        hostingView.rootView = content
    }

    /// Runs `action` once the cell's content is laid out in a window: now, if it is, or at the end
    /// of its next layout, such as for a cell the outline view has only just made.
    func whenContentLaidOut(_ intent: ViewIntent, _ action: @escaping () -> Void) {
        if isContentLaidOut, window != nil, !hostingView.needsLayout {
            action()
        } else {
            pendingIntents.request(intent, of: hostingView, action)
        }
    }

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet {
            state.isEmphasized = backgroundStyle == .emphasized
            renameEditor?.resetBackgroundStyle()
        }
    }

    // MARK: Renaming

    func beginEditing(_ text: String, placeholder: String?, delegate: NSTextFieldDelegate) {
        endEditing()
        let editor = SidebarRenameField(text: text, placeholder: placeholder)
        editor.textField.delegate = delegate
        let x = max(0, state.titleMinX - 4)
        let height = SidebarRenameField.height
        editor.frame = NSRect(x: x, y: (bounds.height - height) / 2, width: max(60, bounds.width - x - 4), height: height)
        editor.autoresizingMask = [.width]
        addSubview(editor)
        renameEditor = editor
        state.isRenaming = true
        window?.makeFirstResponder(editor.textField)
        editor.textField.currentEditor()?.selectAll(nil)
    }

    func endEditing() {
        guard let editor = renameEditor else { return }
        renameEditor = nil
        editor.textField.delegate = nil
        editor.removeFromSuperview()
        state.isRenaming = false
    }

    // MARK: Dragging

    override var draggingImageComponents: [NSDraggingImageComponent] {
        guard let dragImageContent else { return super.draggingImageComponents }
        // `ImageRenderer` renders outside the window's environment, so it would otherwise draw in
        // the light colour scheme and resolve dynamic `NSColor`s against the default appearance.
        let appearance = effectiveAppearance
        let colorScheme: ColorScheme = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? .dark : .light
        let renderer = ImageRenderer(content: dragImageContent()
            .frame(width: bounds.width, height: bounds.height)
            .environment(\.colorScheme, colorScheme))
        renderer.scale = window?.backingScaleFactor ?? 2
        var image: NSImage?
        appearance.performAsCurrentDrawingAppearance { image = renderer.nsImage }
        guard let image else { return super.draggingImageComponents }
        let component = NSDraggingImageComponent(key: .icon)
        component.contents = image
        component.frame = bounds
        return [component]
    }
}

/// A hosting view that says when it has laid out its content. SwiftUI lays out, and reports
/// geometry such as `SidebarCellState.titleMinX`, within the hosting view's `layout()`.
private final class LayoutReportingHostingView: NSHostingView<AnyView> {
    var didLayout: (() -> Void)?
    var didMoveToWindow: (() -> Void)?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        didMoveToWindow?()
    }

    override func layout() {
        super.layout()
        didLayout?()
    }
}

// MARK: - Row Content

/// Ends a section that's showing only its first rows. Clicking it shows the rest in this window.
struct SidebarShowMoreRow: View {
    let title: String
    let section: SidebarSection

    @Environment(WindowState.self) private var windowState

    var body: some View {
        Button {
            switch section {
            case .history: windowState.showsAllSidebarHistory = true
            case .workspace, .drafts: break
            }
        } label: {
            Text(title)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(SubtleIconButtonStyle())
        .dimsWhenWindowInactive()
        .padding(.vertical, 2)
        // The hover highlight reaches past the text, which lines up with the other rows' content.
        .padding(.leading, -6)
        .accessibilityIdentifier("sidebar.\(section.rawValue).showMoreButton")
    }
}

/// The last row of the workspace and Drafts sections: a filled plus and a title, like a table's
/// add-row button (`KeyValueAddRowButton`).
struct SidebarAddRow: View {
    let title: String
    /// Keeps the highlight lit while its popover is open.
    var isActive = false
    let action: () -> Void

    @Environment(\.theme) private var theme
    @Environment(\.appearsActive) private var appearsActive

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                // Palette layers: the plus takes the accent, its circle a pale tint of it. Both
                // drop out to gray while the window is inactive, like the other rows' icons.
                Image(systemName: "plus.circle.fill")
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(iconColor, iconColor.opacity(0.2))
                    .font(.system(size: Metrics.FontSize.addRowIcon))
                Text(title)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .dimsWhenWindowInactive()
            }
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(SubtleIconButtonStyle(isActive: isActive))
        .padding(.vertical, 2)
        // As in `SidebarShowMoreRow`: the hover highlight reaches past the content, which lines up
        // with the other rows' icons.
        .padding(.leading, -6)
        .accessibilityLabel(title)
    }

    private var iconColor: Color {
        appearsActive ? theme.accentColor : .gray
    }
}

/// The Update badge at the end of a collection row whose linked spec URL has a newer spec: a small
/// capsule that updates the collection when clicked, with a spinner in place of its label while
/// fetching. Clicking doesn't select the row.
struct SpecUpdateCapsule: View {
    let isFetching: Bool
    let isEmphasized: Bool
    let emphasizedForeground: NSColor
    let action: () -> Void

    @Environment(\.theme) private var theme

    var body: some View {
        Button(action: action) {
            ZStack {
                Text("Update").hidden()
                if isFetching {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(foreground)
                } else {
                    Text("Update")
                }
            }
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(foreground)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Capsule().fill(foreground.opacity(isEmphasized ? 0.22 : 0.14)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(isFetching)
        .help("Update from Spec")
        .accessibilityLabel("Update from Spec")
        .accessibilityIdentifier("sidebar-collection-update-badge")
    }

    private var foreground: Color {
        isEmphasized ? Color(nsColor: emphasizedForeground) : theme.accentColor
    }
}

/// A collection, folder, request, draft or history row.
struct SidebarItemRow: View {
    let node: SidebarNode
    let state: SidebarCellState

    @Environment(\.appearsActive) private var appearsActive
    @Environment(WindowState.self) private var windowState: WindowState?

    private nonisolated static let coordinateSpace = "SidebarItemRow"

    var body: some View {
        let value = node.content
        HStack(spacing: value.badge == nil ? 6 : 8) {
            icon(for: value)
            Text(value.title)
                .lineLimit(1)
                .truncationMode(truncation(for: value.key))
                .opacity(state.isRenaming ? 0 : 1)
                .dimsWhenWindowInactive()
                .onGeometryChange(for: CGFloat.self) { proxy in
                    proxy.frame(in: .named(Self.coordinateSpace)).minX
                } action: { minX in
                    state.titleMinX = minX
                }
            if value.specUpdate != .hidden, case .collection(let id) = value.key {
                Spacer(minLength: 4)
                SpecUpdateCapsule(
                    isFetching: value.specUpdate == .fetching,
                    isEmphasized: state.isEmphasized,
                    emphasizedForeground: state.emphasizedForeground
                ) {
                    windowState?.updateCollectionFromSpecURL(id)
                }
                .padding(.trailing, 2)
            }
            if value.isConnected {
                Spacer(minLength: 4)
                Circle()
                    .fill(iconColor(.green))
                    .frame(width: 7, height: 7)
                    .padding(.trailing, 4)
                    .help("Connected")
                    .accessibilityLabel("Connected")
                    .accessibilityIdentifier("sidebar-connected-indicator")
            }
        }
        .foregroundStyle(state.isEmphasized ? AnyShapeStyle(Color(nsColor: state.emphasizedForeground)) : AnyShapeStyle(.primary))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .coordinateSpace(.named(Self.coordinateSpace))
    }

    @ViewBuilder
    private func icon(for value: SidebarNodeValue) -> some View {
        switch value.key {
        case .collection:
            Image(systemName: collectionIconSystemName(for: value.iconName))
                .foregroundStyle(iconColor(collectionIconColor(for: value.colorName) ?? .primary))
                .font(.system(size: 18, weight: .medium))
        case .folder:
            Image(systemName: "folder")
                .foregroundStyle(iconColor(collectionIconColor(for: value.colorName) ?? .primary))
                .font(.system(size: 18, weight: .medium))
        default:
            if let badge = value.badge {
                MethodBadge(
                    badge: badge, compact: true, isSelected: state.isEmphasized,
                    selectedColor: state.emphasizedForeground
                )
            }
        }
    }

    /// Icon colours drop out to gray while the window is inactive, matching `MethodBadge`.
    private func iconColor(_ color: Color) -> Color {
        if state.isEmphasized {
            return Color(nsColor: state.emphasizedForeground)
        }
        return appearsActive ? color : .gray
    }

    private func truncation(for key: SidebarNodeKey) -> Text.TruncationMode {
        switch key {
        case .draft, .history: .middle
        default: .tail
        }
    }
}
