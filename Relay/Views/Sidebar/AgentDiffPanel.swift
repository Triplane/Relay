import AppKit
import SwiftUI

/// Sizes the diff window: tall enough for a short diff's rows, and no taller than fits.
nonisolated enum AgentDiffPanelLayout {
    static let width: CGFloat = 640
    static let minimumSize = CGSize(width: 360, height: 180)
    static let maximumHeight: CGFloat = 640
    static let screenMargin: CGFloat = 20
    /// The space below the rows. The first starts right under the title bar.
    static let listPadding: CGFloat = 12
    /// Near enough to size the window. The header itself uses the real title bar's height.
    private static let estimatedTitlebarHeight: CGFloat = 40

    static func frame(rowCount: Int, centeredOver parent: CGRect, within screen: CGRect) -> CGRect {
        let safe = screen.insetBy(dx: screenMargin, dy: screenMargin)
        let rows = CGFloat(rowCount) * AgentCodeBlock.fontSize * 1.65
        let height = min(
            max(estimatedTitlebarHeight + rows + listPadding, minimumSize.height),
            maximumHeight,
            safe.height
        )
        let size = CGSize(width: min(width, safe.width), height: height)
        return CGRect(
            x: min(max(parent.midX - size.width / 2, safe.minX), safe.maxX - size.width),
            y: min(max(parent.midY - size.height / 2, safe.minY), safe.maxY - size.height),
            width: size.width,
            height: size.height
        )
    }
}

/// The HUD a diff chip opens. There's one at a time, like Quick Look: clicking another chip shows
/// that chip's change in it, where the user left it.
@MainActor
final class AgentDiffPanelPresenter {
    static let shared = AgentDiffPanelPresenter()

    private let panel: AgentDiffPanel

    private init() {
        panel = AgentDiffPanel(
            contentRect: .zero,
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: true
        )
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        // An empty toolbar makes the title bar as tall as the header, so all of it drags the window.
        panel.toolbar = NSToolbar(identifier: "agent-diff-panel")
        panel.toolbarStyle = .unifiedCompact
        panel.titlebarSeparatorStyle = .none
        // The header draws its own close button.
        panel.standardWindowButton(.closeButton)?.isHidden = true
        panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        panel.standardWindowButton(.zoomButton)?.isHidden = true
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = true
        panel.isReleasedWhenClosed = false
        panel.isExcludedFromWindowsMenu = true
        panel.animationBehavior = .utilityWindow
        panel.collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
        panel.minSize = AgentDiffPanelLayout.minimumSize
    }

    func show(_ diff: AgentToolDiff) {
        // This window is outside the app's scenes, so `preferredColorScheme` doesn't reach it.
        panel.appearance = RelayApp.AppearanceMode.current().nsAppearance
        let hostingView = NSHostingView(rootView: AgentDiffPanelContent(diff: diff) { [panel] in panel.close() })
        // The window's size is the user's, not the content's.
        hostingView.sizingOptions = []
        panel.contentView = hostingView
        panel.title = diff.file

        if !panel.isVisible, let parent = NSApp.mainWindow, let screen = parent.screen ?? NSScreen.main {
            panel.setFrame(
                AgentDiffPanelLayout.frame(
                    rowCount: diff.rows.count,
                    centeredOver: parent.frame,
                    within: screen.visibleFrame
                ),
                display: false
            )
        }
        panel.makeKeyAndOrderFront(nil)
    }
}

private final class AgentDiffPanel: NSPanel {
    override func cancelOperation(_ sender: Any?) {
        close()
    }

    /// ⌘W; AppKit's version clicks the close button, which is hidden.
    override func performClose(_ sender: Any?) {
        close()
    }
}

/// A HUD's close button: a disc with an × cut out of it, brightening on hover.
private struct AgentDiffPanelCloseButton: View {
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark.circle.fill")
                .font(.system(size: 15))
                .foregroundStyle(isHovered ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .accessibilityLabel("Close")
        .accessibilityIdentifier("sidebar.agent.tools.diffWindow.close")
    }
}

/// The window's translucent background, light or dark with the window's appearance.
private struct AgentDiffPanelMaterial: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

/// A file's whole change: its name and counts in the title bar, over every row of the diff.
struct AgentDiffPanelContent: View {
    let diff: AgentToolDiff
    let onClose: () -> Void

    var body: some View {
        // The top safe area is the title bar, whose height varies between versions of macOS.
        GeometryReader { proxy in
            content(titlebarHeight: proxy.safeAreaInsets.top)
        }
        .background { AgentDiffPanelMaterial().ignoresSafeArea() }
        .systemTheme()
    }

    @ViewBuilder
    private func content(titlebarHeight: CGFloat) -> some View {
        let rows = diff.rows
        let gutterWidth = AgentCodeRow.gutterWidth(for: rows)
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                AgentDiffPanelCloseButton(action: onClose)
                Text(verbatim: diff.file)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 8)
                AgentDiffCounts(added: diff.added, removed: diff.removed, spacing: 8)
            }
            .font(.system(size: 13, weight: .medium))
            .padding(.leading, 8)
            .padding(.trailing, 12)
            .frame(height: titlebarHeight)

            Divider()

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                        AgentCodeDiffLine(row: row, gutterWidth: gutterWidth)
                    }
                }
                .modifier(AgentCodeListStyle(gutterWidth: gutterWidth))
                .padding(.bottom, AgentDiffPanelLayout.listPadding)
            }
            .accessibilityIdentifier("sidebar.agent.tools.diffWindow")
        }
        .ignoresSafeArea(edges: .top)
    }
}
