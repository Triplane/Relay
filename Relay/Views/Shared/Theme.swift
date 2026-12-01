import AppKit
import SwiftUI

/// The colors the main window is painted with, and optionally its accent color. Each theme is for one appearance, light or dark,
/// and Settings → General picks one of each (`Theme.storageKey(for:)`); the window shows whichever
/// matches its appearance. Ancillary windows (Settings, Workspaces, Collection Settings) and sheets
/// always use the System theme.
///
/// To add a theme, add its thumbnail to the asset catalog, define it as a `static let` on `Theme`
/// and list it in `Theme.registered` (`BuiltInThemes.swift`). Every color has the System theme's value as its default, so a theme
/// only needs to give the ones it changes.
nonisolated struct Theme: Identifiable, Equatable, Sendable {
    nonisolated enum Appearance: String, CaseIterable, Identifiable, Sendable {
        case light
        case dark

        init(_ colorScheme: ColorScheme) {
            self = colorScheme == .dark ? .dark : .light
        }

        var id: Self { self }
    }

    /// How a surface is filled: the system's sidebar background (the sidebar material in dark
    /// mode, a light gray in light mode), or a color of the theme's own.
    nonisolated enum Fill: Sendable {
        case sidebar
        case color(Color)
    }

    /// Unique across every registered theme, light and dark; it's what Settings stores.
    let id: String
    /// Shown in Settings. A light and a dark theme can share one.
    let name: String
    let appearance: Appearance
    /// The asset catalog image Settings shows for the theme: a 56×43pt window preview with the
    /// same transparent margin and corner radius as the Appearance picker's thumbnails.
    let thumbnailName: String
    /// The syntax highlighting theme that suits it, which onboarding chooses along with it. Settings
    /// leaves the two independent.
    let pairedCodeTheme: CodeTheme

    /// The window's background, or nil to leave it to the system, which tints it with the
    /// wallpaper when System Settings → Appearance asks.
    var windowBackground: NSColor?

    /// Laid over the system's sidebar material, under the sidebar's content, or nil to leave the
    /// sidebar as the system draws it. Keep it translucent so the wallpaper still shows through.
    var sidebarTint: NSColor?

    /// The fill of a `DisclosureCard`'s body. Translucent by default, so the window's background
    /// shows through it.
    var cardFill: Color = Color.primary.opacity(0.01)

    /// Card headers, table header rows and, unless `codePanelBackground` says otherwise, code
    /// panels (`cardHeaderBackground()`, `codePanelBackground(in:)`), filled more strongly than
    /// card bodies so they stand apart.
    var cardHeaderBackground: Fill = .sidebar

    /// Code panels' fill (`codePanelBackground(in:)`), or nil to fill them like card headers. A
    /// light theme whose panels are tinted can give code a paler, more neutral fill here, so dark
    /// and colored syntax reads better on it.
    var codePanelBackground: Fill?

    /// What content inside a card or code panel paints, such as the AppKit code editors, which
    /// draw their own background. Clear by default, so the card's translucent fill shows through
    /// rather than doubling up; a theme with an opaque code panel fill (`codePanelBackground`, or
    /// else `cardHeaderBackground`) sets the same color here, so the content sits flush with it.
    var cardContentBackground: NSColor = .clear

    /// The outline of cards and code panels.
    var cardBorder: Color = Color.primary.opacity(0.15)

    /// The fill of every other row in a table inside a `DisclosureCard`.
    var cardStripe: Color = Color.primary.opacity(0.04)

    /// The fill of every other row in the key/value editors (`keyValueRowStyle(index:)`), which sit
    /// on the window background rather than in a card. Where it's translucent it should be a
    /// little stronger than `cardStripe` to make up for the card fill that isn't under it, so the
    /// two look the same.
    var editorStripe: Color = Color.primary.opacity(0.05)

    /// The ring a bordered `InsetTextField` shows while the pointer is over it, before it's
    /// focused (when it takes the accent color).
    var fieldHoverRing: Color = Color.gray.opacity(0.5)

    /// A backdrop for content that sits directly on the window or sidebar, such as an Agent chat
    /// query's bubble. Translucent by default, so it picks up what's behind it.
    var tertiaryBackground: Color = Color.primary.opacity(0.1)

    /// Replaces the system accent color (System Settings → Appearance) in the main window, as its
    /// `.tint` and in the selected capsules, focus rings and highlights that draw with
    /// `accentColor`. The tint also colors controls that are otherwise neutral, such as glass
    /// buttons and menu pickers. nil keeps the system's accent and sets no tint.
    var accentOverride: NSColor?

    /// Tints the main window's Liquid Glass: the toolbar's items and Relay's own glass bars
    /// (`glass`). Keep it translucent, so the glass still shows what's behind it. nil leaves the
    /// glass as the system draws it.
    var glassTint: NSColor?

    /// The top and bottom of the gradient onboarding fills its headings with in dark mode: an
    /// off-white leaning toward the accent, into a pale tint of it. nil keeps onboarding's own
    /// pale blue. Light mode headings are plain text, so only dark themes give one.
    var headingGradient: (top: NSColor, bottom: NSColor)?

    /// The glass for Relay's own glass surfaces (`glassEffect(_:)`), tinted with `glassTint`.
    var glass: Glass {
        glassTint.map { .regular.tint(Color(nsColor: $0)) } ?? .regular
    }

    /// The accent color to draw with: `accentOverride`, or the system's.
    var accentColor: Color {
        accentOverride.map { Color(nsColor: $0) } ?? .accentColor
    }

    /// `accentColor` for AppKit views.
    var controlAccentColor: NSColor {
        accentOverride ?? .controlAccentColor
    }

    /// What's drawn on the accent color, such as a selected capsule's label or a selected sidebar
    /// row's title: white, unless the override is too light for white to read on, when it's
    /// near-black, as the system does for its own prominent buttons.
    var accentForeground: NSColor {
        hasLightAccent ? NSColor.black.withAlphaComponent(0.85) : .alternateSelectedControlTextColor
    }

    /// Whether the override is too light for white to read on (`accentForeground`). Black reads
    /// better than white on anything above about 0.18; the cutoff sits higher so mid-tone accents
    /// such as Dark Forest's and Pumpkin's (about 0.28–0.3) keep white labels, as the system's blue does.
    var hasLightAccent: Bool {
        (accentOverride?.relativeLuminance ?? 0) > 0.3
    }

    static func == (lhs: Theme, rhs: Theme) -> Bool {
        lhs.id == rhs.id
    }
}

// MARK: - Selection

extension Theme {
    /// The registered themes for `appearance`, in the order Settings lists them.
    static func themes(for appearance: Appearance) -> [Theme] {
        registered.filter { $0.appearance == appearance }
    }

    /// The registered theme with `id` if it's for `appearance`, else that appearance's default.
    static func theme(id: String, for appearance: Appearance) -> Theme {
        registered.first { $0.id == id && $0.appearance == appearance } ?? defaultTheme(for: appearance)
    }

    /// The theme Settings chose for `colorScheme`, from the stored ids of both choices.
    static func selected(lightId: String, darkId: String, for colorScheme: ColorScheme) -> Theme {
        let appearance = Appearance(colorScheme)
        return theme(id: appearance == .dark ? darkId : lightId, for: appearance)
    }

    static func defaultTheme(for appearance: Appearance) -> Theme {
        system(for: appearance)
    }

    static func system(for appearance: Appearance) -> Theme {
        switch appearance {
        case .light: .systemLight
        case .dark: .systemDark
        }
    }

    /// Where Settings stores the id of the theme chosen for `appearance`.
    static func storageKey(for appearance: Appearance) -> String {
        switch appearance {
        case .light: "lightTheme"
        case .dark: "darkTheme"
        }
    }

}

extension NSColor {
    /// An opaque sRGB color from a hex literal such as `0x222326`.
    nonisolated convenience init(hex: UInt32) {
        self.init(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1
        )
    }

    /// How light the color looks, from 0 (black) to 1 (white), as WCAG defines it.
    nonisolated var relativeLuminance: CGFloat {
        guard let color = usingColorSpace(.sRGB) else { return 0 }
        func linear(_ component: CGFloat) -> CGFloat {
            component <= 0.04045 ? component / 12.92 : pow((component + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(color.redComponent) + 0.7152 * linear(color.greenComponent)
            + 0.0722 * linear(color.blueComponent)
    }

    /// The color for text drawn on a pale tint of itself, such as a method or status badge's
    /// label. Unchanged in dark mode; in light mode, darkened toward black until it reads on a
    /// pale background (at least 4.5:1), so bright colors such as yellow and green darken the
    /// most and deeper ones such as red and purple the least.
    nonisolated var badgeForeground: NSColor {
        NSColor(name: nil) { appearance in
            guard appearance.bestMatch(from: [.aqua, .darkAqua]) == .aqua else { return self }
            var color = self
            appearance.performAsCurrentDrawingAppearance {
                var fraction: CGFloat = 0
                while color.relativeLuminance > 0.13, fraction < 0.7 {
                    fraction += 0.05
                    color = self.blended(withFraction: fraction, of: .black) ?? self
                }
            }
            return color
        }
    }
}

// MARK: - Environment

extension EnvironmentValues {
    /// The theme `windowTheme()` applied to the enclosing window. Windows that don't apply one
    /// get the System theme, whose colors follow the appearance, so the dark one stands in for
    /// either.
    @Entry var theme: Theme = .systemDark
}

extension View {
    /// Colors the enclosing window with the theme Settings → General chose for its appearance,
    /// and passes the theme down for views that paint over the window background with
    /// `WindowBackgroundMaterial`. Only the main window's scene applies it. Sheets are windows of
    /// their own, so the window color doesn't reach them, but they do inherit the environment,
    /// so each sheet's content resets it with `systemTheme()`.
    func windowTheme() -> some View {
        modifier(WindowThemeModifier())
    }

    /// Passes down the theme Settings chose for the current appearance without coloring the
    /// window, for a preview of the main window's look in another window, such as Settings.
    func selectedTheme() -> some View {
        modifier(SelectedThemeModifier())
    }

    /// Puts views that follow the theme back on the System theme, for a sheet presented from the
    /// main window, which keeps the system's background whatever the theme.
    func systemTheme() -> some View {
        modifier(SystemThemeModifier())
    }

    /// Lays the theme's `sidebarTint` over the sidebar column's system material, under its
    /// content, so the theme carries into the sidebar while it keeps the material's blur and
    /// wallpaper. Apply it to the sidebar column's root view.
    func sidebarTint() -> some View {
        background {
            SidebarTintLayer()
                .ignoresSafeArea()
        }
    }
}

private struct SidebarTintLayer: View {
    @Environment(\.theme) private var theme

    var body: some View {
        if let color = theme.sidebarTint {
            Color(nsColor: color)
                .allowsHitTesting(false)
        }
    }
}

private struct SystemThemeModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        content
            // Sheets inherit the window's tint along with its theme, so it's reset too.
            .modifier(ThemeTintModifier())
            .environment(\.theme, .system(for: Theme.Appearance(colorScheme)))
    }
}

/// Tints everything under it with the theme's `accentOverride`. Any tint, even the accent color
/// itself, also colors controls that are otherwise neutral, such as glass buttons and menu
/// pickers, so a theme without an override sets none: a nil tint is the same as no tint.
private struct ThemeTintModifier: ViewModifier {
    @Environment(\.theme) private var theme

    func body(content: Content) -> some View {
        content.tint(theme.accentOverride.map { Color(nsColor: $0) })
    }
}

private struct SelectedThemeModifier: ViewModifier {
    @AppStorage(Theme.storageKey(for: .light)) private var lightThemeId = Theme.defaultTheme(for: .light).id
    @AppStorage(Theme.storageKey(for: .dark)) private var darkThemeId = Theme.defaultTheme(for: .dark).id
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        content.environment(\.theme, Theme.selected(lightId: lightThemeId, darkId: darkThemeId, for: colorScheme))
    }
}

private struct WindowThemeModifier: ViewModifier {
    func body(content: Content) -> some View {
        content
            // Set on the window rather than through `containerBackground`, so switching the theme
            // doesn't change the scene's view structure and rebuild its content.
            .background { WindowThemeApplier() }
            .modifier(ThemeTintModifier())
            .selectedTheme()
    }
}

private struct WindowThemeApplier: NSViewRepresentable {
    @Environment(\.theme) private var theme

    func makeNSView(context: Context) -> WindowThemeApplierView {
        WindowThemeApplierView()
    }

    func updateNSView(_ nsView: WindowThemeApplierView, context: Context) {
        nsView.backgroundColor = theme.windowBackground
        nsView.glassTint = theme.glassTint
    }
}

final class WindowThemeApplierView: NSView {
    var backgroundColor: NSColor? {
        didSet { if backgroundColor != oldValue { apply() } }
    }

    var glassTint: NSColor? {
        didSet { if glassTint != oldValue { tintToolbarGlass() } }
    }

    private var observers: [NSObjectProtocol] = []
    /// Set when the toolbar may have new glass views, which `updateLayer` tints.
    private var needsGlassTint = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    isolated deinit {
        observers.forEach { NotificationCenter.default.removeObserver($0) }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        apply()
        observeToolbarChanges()
        tintToolbarGlass()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        setNeedsGlassTint()
    }

    /// Whether this view has given the window a background of its own, which a theme without
    /// one has to undo.
    private var hasCustomBackground = false

    /// The system's wallpaper-tinted background belongs to the window's default background color,
    /// so a theme without a background leaves the window alone, or resets the color (it's
    /// null-resettable) after one with, rather than assigning `windowBackgroundColor`, which may
    /// not be the same thing.
    private func apply() {
        guard let window else { return }
        if let backgroundColor {
            window.backgroundColor = backgroundColor
            hasCustomBackground = true
        } else if hasCustomBackground {
            window.backgroundColor = nil
            hasCustomBackground = false
        }
    }

    // MARK: Toolbar glass

    /// The toolbar's glass views this view tinted, and the tint it gave them, so it can tell its
    /// own tint from one the system set and put them back for a theme without one.
    private let tintedGlass = NSHashTable<NSGlassEffectView>.weakObjects()
    private var appliedGlassTint: NSColor?

    /// The toolbar makes and replaces its glass views when it lays out its items: when an item is
    /// added or removed, when the window's width changes which items fit, when a split view's
    /// columns move the items above them, and on entering and leaving full screen. Each of those
    /// asks for the glass to be tinted once the window has been laid out.
    private func observeToolbarChanges() {
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers = []
        guard let window else { return }
        let center = NotificationCenter.default
        let changed: @Sendable (Notification) -> Void = { [weak self] _ in
            MainActor.assumeIsolated { self?.setNeedsGlassTint() }
        }
        // The window's toolbar can be assigned after this view is in the window, and its items are
        // added as it is, so any toolbar's changes count.
        for name in [NSToolbar.willAddItemNotification, NSToolbar.didRemoveItemNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main, using: changed))
        }
        for name in [NSWindow.didResizeNotification, NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification] {
            observers.append(center.addObserver(forName: name, object: window, queue: .main, using: changed))
        }
        observers.append(center.addObserver(forName: NSSplitView.didResizeSubviewsNotification, object: nil, queue: .main) { [weak self] notification in
            let splitView = notification.object as? NSSplitView
            MainActor.assumeIsolated {
                guard let self, splitView?.window === self.window else { return }
                self.setNeedsGlassTint()
            }
        })
    }

    /// The window lays out its toolbar, making any new glass views, before it displays, so the
    /// glass is tinted in `updateLayer`, when the window next displays.
    private func setNeedsGlassTint() {
        guard glassTint != nil || tintedGlass.count > 0 else { return }
        needsGlassTint = true
        needsDisplay = true
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        super.updateLayer()
        guard needsGlassTint else { return }
        needsGlassTint = false
        tintToolbarGlass()
    }

    private func tintToolbarGlass() {
        guard glassTint != nil || tintedGlass.count > 0, let window else { return }
        AppKitIntrospection.toolbarGlassViews(in: window).forEach(tint)
        appliedGlassTint = glassTint
    }

    private func tint(_ glass: NSGlassEffectView) {
        let isOwnTint = tintedGlass.contains(glass) && glass.tintColor == appliedGlassTint
        if !isOwnTint {
            tintedGlass.remove(glass)
            // The system's own tint, such as a prominent button's accent, stays.
            guard glass.tintColor == nil else { return }
        }
        if glass.tintColor != glassTint { glass.tintColor = glassTint }
        if glassTint != nil {
            tintedGlass.add(glass)
        } else {
            tintedGlass.remove(glass)
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }
}
