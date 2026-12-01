import SwiftUI

/// Painted behind the main window's toolbar in place of the system's toolbar background, and
/// anywhere else that covers the window's background but should look like it. For a `Theme`
/// without a `windowBackground` it's the window's own background material rather than
/// `windowBackgroundColor`, so it picks up the wallpaper tint (System Settings → Appearance) the
/// way the window's background does; the tint is blended in by the window server, so no color can
/// stand in for it. Otherwise it's the theme's solid color, as the window is.
final class WindowBackgroundView: NSView {
    private let material = NSVisualEffectView()

    var theme: Theme = .systemDark {
        didSet {
            guard theme != oldValue else { return }
            material.isHidden = theme.windowBackground != nil
            needsDisplay = true
        }
    }

    override var wantsUpdateLayer: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        material.material = .windowBackground
        material.blendingMode = .behindWindow
        material.state = .followsWindowActiveState
        material.frame = bounds
        material.autoresizingMask = [.width, .height]
        addSubview(material)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func updateLayer() {
        layer?.backgroundColor = theme.windowBackground?.cgColor
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }
}

struct WindowBackgroundMaterial: NSViewRepresentable {
    @Environment(\.theme) private var theme

    func makeNSView(context: Context) -> WindowBackgroundView {
        WindowBackgroundView()
    }

    func updateNSView(_ nsView: WindowBackgroundView, context: Context) {
        nsView.theme = theme
    }
}

extension View {
    /// Paints a split view column's toolbar strip — the column's top safe area — with
    /// `WindowBackgroundMaterial`, in place of the system's toolbar background and the scroll
    /// edge effect that would otherwise draw a line or blur where the column's content meets it.
    /// Hiding the toolbar background also costs the sidebar its scroll edge effect, which
    /// `SidebarView` restores with a top accessory.
    func windowToolbarBackground() -> some View {
        // An overlay rather than a background, so content scrolled up under the toolbar is
        // covered rather than drawn over the strip. The toolbar's items sit above the content
        // view, so they stay on top of it.
        overlay(alignment: .top) {
            // The reader sits inside the safe area, where its top inset is the toolbar's height;
            // the strip is drawn that far above it, under the toolbar.
            GeometryReader { proxy in
                WindowBackgroundMaterial()
                    .frame(height: proxy.safeAreaInsets.top)
                    .offset(y: -proxy.safeAreaInsets.top)
            }
            .allowsHitTesting(false)
        }
        .scrollEdgeEffectHidden(true, for: .top)
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
    }
}
