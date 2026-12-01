import AppKit
import SwiftUI

extension Theme {
    /// Every theme Settings → General offers, light and dark together; each appearance's picker
    /// lists its own in this order. Register a new theme by adding it here.
    static let registered: [Theme] = [
        .systemLight,
        .systemDark,
        .relayLight,
        .relayDark,
        .darkForest,
        .pumpkin,
        .cyberNinja,
        .seafoam,
        .caldera,
        .grape,
    ]
}

// MARK: - System

extension Theme {
    /// The system's own window background, tinted with the wallpaper when System Settings →
    /// Appearance asks, with translucent cards over it.
    static let systemLight = Theme(
        id: "system.light",
        name: "System",
        appearance: .light,
        thumbnailName: "ThemeAutoLight",
        pairedCodeTheme: .relay
    )

    static let systemDark = Theme(
        id: "system.dark",
        name: "System",
        appearance: .dark,
        thumbnailName: "ThemeAutoDark",
        pairedCodeTheme: .relay
    )
}

// MARK: - Relay

extension Theme {
    static let relayLight = Theme(
        id: "relay.light",
        name: "Relay",
        appearance: .light,
        thumbnailName: "ThemeRelayLight",
        pairedCodeTheme: .relay,
        windowBackground: RelayPalette.lightWindow,
        sidebarTint: RelayPalette.lightWindow.withAlphaComponent(RelayPalette.sidebarTintOpacity),
        cardHeaderBackground: .color(Color(nsColor: RelayPalette.lightPanel)),
        cardContentBackground: RelayPalette.lightPanel,
        cardBorder: Color(nsColor: NSColor(hex: 0xD4D4D4)),
        // The panel color is too close to the off-white window to show as a stripe, so stripes
        // keep the System theme's translucent ones.
        glassTint: RelayPalette.lightGlassTint
    )

    static let relayDark = Theme(
        id: "relay.dark",
        name: "Relay",
        appearance: .dark,
        thumbnailName: "ThemeRelayDark",
        pairedCodeTheme: .relay,
        windowBackground: RelayPalette.darkWindow,
        sidebarTint: RelayPalette.darkWindow.withAlphaComponent(RelayPalette.sidebarTintOpacity),
        cardHeaderBackground: .color(Color(nsColor: RelayPalette.darkPanel)),
        cardContentBackground: RelayPalette.darkPanel,
        cardBorder: Color(nsColor: NSColor(hex: 0x3B3B3B)),
        // Stripes match the card header and table header rows.
        cardStripe: Color(nsColor: RelayPalette.darkPanel),
        editorStripe: Color(nsColor: RelayPalette.darkPanel)
    )
}

// MARK: - Dark Forest And Pumpkin

extension Theme {
    /// A forest at night: a deep green window, with panels a step brighter and a faint green glow
    /// over card bodies.
    static let darkForest = Theme(
        id: "dark-forest.dark",
        name: "Dark Forest",
        appearance: .dark,
        thumbnailName: "ThemeDarkForestDark",
        pairedCodeTheme: .forest,
        windowBackground: DarkForestPalette.window,
        sidebarTint: DarkForestPalette.window.withAlphaComponent(0.6),
        cardFill: Color(nsColor: DarkForestPalette.glow).opacity(0.02),
        cardHeaderBackground: .color(Color(nsColor: DarkForestPalette.panel)),
        cardContentBackground: DarkForestPalette.panel,
        cardBorder: Color(nsColor: DarkForestPalette.border),
        cardStripe: Color(nsColor: DarkForestPalette.panel),
        editorStripe: Color(nsColor: DarkForestPalette.panel),
        accentOverride: DarkForestPalette.accent,
        glassTint: DarkForestPalette.glassTint,
        headingGradient: (NSColor(hex: 0xF5FFF9), NSColor(hex: 0xA5E9C2))
    )

    /// Dark Forest's autumn sibling: a deep brown window, with warm panels and a faint orange glow
    /// over card bodies.
    static let pumpkin = Theme(
        id: "pumpkin.dark",
        name: "Pumpkin",
        appearance: .dark,
        thumbnailName: "ThemePumpkinDark",
        pairedCodeTheme: .earth,
        windowBackground: PumpkinPalette.window,
        sidebarTint: PumpkinPalette.window.withAlphaComponent(0.6),
        cardFill: Color(nsColor: PumpkinPalette.glow).opacity(0.02),
        cardHeaderBackground: .color(Color(nsColor: PumpkinPalette.panel)),
        cardContentBackground: PumpkinPalette.panel,
        cardBorder: Color(nsColor: PumpkinPalette.border),
        cardStripe: Color(nsColor: PumpkinPalette.panel),
        editorStripe: Color(nsColor: PumpkinPalette.panel),
        accentOverride: PumpkinPalette.accent,
        glassTint: PumpkinPalette.glassTint,
        headingGradient: (NSColor(hex: 0xFFFAF5), NSColor(hex: 0xFFC999))
    )
}

private enum DarkForestPalette {
    static let window = NSColor(hex: 0x161E19)
    /// Card headers, table header rows, code panels and stripes.
    static let panel = NSColor(hex: 0x1C2820)
    static let border = NSColor(hex: 0x2B3F31)
    /// The glow laid faintly over card bodies.
    static let glow = NSColor(hex: 0x39FF7A)
    /// The glow's hue, deep enough that white text and icons on it stay legible.
    static let accent = NSColor(hex: 0x28A960)
    /// Enough of the accent to color the glass, little enough that it still reads as glass rather
    /// than as a selected control.
    static let glassTint = accent.withAlphaComponent(0.05)
}

private enum PumpkinPalette {
    static let window = NSColor(hex: 0x271B0F)
    /// Card headers, table header rows, code panels and stripes.
    static let panel = NSColor(hex: 0x312316)
    static let border = NSColor(hex: 0x4A3521)
    /// The glow laid faintly over card bodies.
    static let glow = NSColor(hex: 0xFFA032)
    /// The glow's hue, deep enough that white text and icons on it stay legible.
    static let accent = NSColor(hex: 0xD9761E)
    /// As Dark Forest's.
    static let glassTint = accent.withAlphaComponent(0.05)
}

// MARK: - Cyber Ninja

extension Theme {
    /// Neon after dark: a deep violet window with purple panels, glass and glow, and a hazard
    /// yellow accent that cuts across them.
    static let cyberNinja = Theme(
        id: "cyber-ninja.dark",
        name: "Cyber Ninja",
        appearance: .dark,
        thumbnailName: "ThemeCyberNinjaDark",
        pairedCodeTheme: .tokyoNight,
        windowBackground: CyberNinjaPalette.window,
        sidebarTint: CyberNinjaPalette.window.withAlphaComponent(0.6),
        cardFill: Color(nsColor: CyberNinjaPalette.neon).opacity(0.02),
        cardHeaderBackground: .color(Color(nsColor: CyberNinjaPalette.panel)),
        cardContentBackground: CyberNinjaPalette.panel,
        cardBorder: Color(nsColor: CyberNinjaPalette.border),
        cardStripe: Color(nsColor: CyberNinjaPalette.panel),
        editorStripe: Color(nsColor: CyberNinjaPalette.panel),
        accentOverride: CyberNinjaPalette.accent,
        glassTint: CyberNinjaPalette.neon.withAlphaComponent(0.05),
        headingGradient: (NSColor(hex: 0xFFFEF2), NSColor(hex: 0xFFF28F))
    )
}

private enum CyberNinjaPalette {
    static let window = NSColor(hex: 0x1F0D21)
    /// Card headers, table header rows, code panels and stripes.
    static let panel = NSColor(hex: 0x2A1330)
    static let border = NSColor(hex: 0x47234F)
    /// The purple glowing faintly over card bodies and tinting the glass.
    static let neon = NSColor(hex: 0xB44DFF)
    static let accent = NSColor(hex: 0xF5D90A)
}

// MARK: - Seafoam

extension Theme {
    /// A pale green-gray window with panels a shade deeper, and a soft seafoam accent, light
    /// enough that labels on it turn dark (`accentForeground`).
    static let seafoam = Theme(
        id: "seafoam.light",
        name: "Seafoam",
        appearance: .light,
        thumbnailName: "ThemeSeafoamLight",
        pairedCodeTheme: .gradient,
        windowBackground: SeafoamPalette.window,
        sidebarTint: SeafoamPalette.window.withAlphaComponent(0.5),
        cardHeaderBackground: .color(Color(nsColor: SeafoamPalette.panel)),
        codePanelBackground: .color(Color(nsColor: SeafoamPalette.code)),
        cardContentBackground: SeafoamPalette.code,
        cardBorder: Color(nsColor: SeafoamPalette.border),
        // Stripes match the card header and table header rows.
        cardStripe: Color(nsColor: SeafoamPalette.panel),
        editorStripe: Color(nsColor: SeafoamPalette.panel),
        accentOverride: SeafoamPalette.accent,
        glassTint: SeafoamPalette.accent.withAlphaComponent(0.06)
    )
}

private enum SeafoamPalette {
    static let window = NSColor(hex: 0xF0F4F3)
    /// Card headers, table header rows and stripes.
    static let panel = NSColor(hex: 0xE8EEEC)
    /// Code panels: nearly white, with only a trace of the window's hue, so syntax colors read
    /// clearly.
    static let code = NSColor(hex: 0xF8FAFA)
    static let border = NSColor(hex: 0xCAD9D5)
    static let accent = NSColor(hex: 0x68D0B9)
}

// MARK: - Caldera

extension Theme {
    /// Warm pale ash with panels a shade deeper, and a lava red accent, dark enough to keep
    /// white labels (`accentForeground`).
    static let caldera = Theme(
        id: "caldera.light",
        name: "Caldera",
        appearance: .light,
        thumbnailName: "ThemeCalderaLight",
        pairedCodeTheme: .earth,
        windowBackground: CalderaPalette.window,
        sidebarTint: CalderaPalette.window.withAlphaComponent(0.5),
        cardHeaderBackground: .color(Color(nsColor: CalderaPalette.panel)),
        codePanelBackground: .color(Color(nsColor: CalderaPalette.code)),
        cardContentBackground: CalderaPalette.code,
        cardBorder: Color(nsColor: CalderaPalette.border),
        // Stripes match the card header and table header rows.
        cardStripe: Color(nsColor: CalderaPalette.panel),
        editorStripe: Color(nsColor: CalderaPalette.panel),
        accentOverride: CalderaPalette.accent,
        glassTint: CalderaPalette.accent.withAlphaComponent(0.05)
    )
}

private enum CalderaPalette {
    static let window = NSColor(hex: 0xF4F1F0)
    /// Card headers, table header rows and stripes.
    static let panel = NSColor(hex: 0xECE8E7)
    /// Code panels: nearly white, with only a trace of the window's hue, so syntax colors read
    /// clearly.
    static let code = NSColor(hex: 0xFAF9F8)
    static let border = NSColor(hex: 0xD8CFCC)
    static let accent = NSColor(hex: 0xC2362B)
}

// MARK: - Grape

extension Theme {
    /// A pale lilac window with panels a shade deeper, and a grape purple accent, dark enough to
    /// keep white labels (`accentForeground`).
    static let grape = Theme(
        id: "grape.light",
        name: "Grape",
        appearance: .light,
        thumbnailName: "ThemeGrapeLight",
        pairedCodeTheme: .tokyoNight,
        windowBackground: GrapePalette.window,
        sidebarTint: GrapePalette.window.withAlphaComponent(0.5),
        cardHeaderBackground: .color(Color(nsColor: GrapePalette.panel)),
        codePanelBackground: .color(Color(nsColor: GrapePalette.code)),
        cardContentBackground: GrapePalette.code,
        cardBorder: Color(nsColor: GrapePalette.border),
        // Stripes match the card header and table header rows.
        cardStripe: Color(nsColor: GrapePalette.panel),
        editorStripe: Color(nsColor: GrapePalette.panel),
        accentOverride: GrapePalette.accent,
        glassTint: GrapePalette.accent.withAlphaComponent(0.05)
    )
}

private enum GrapePalette {
    static let window = NSColor(hex: 0xF3F0F4)
    /// Card headers, table header rows and stripes.
    static let panel = NSColor(hex: 0xEBE8ED)
    /// Code panels: nearly white, with only a trace of the window's hue, so syntax colors read
    /// clearly.
    static let code = NSColor(hex: 0xF9F8FA)
    static let border = NSColor(hex: 0xD5CCD9)
    static let accent = NSColor(hex: 0x8A4FD0)
}

private enum RelayPalette {
    static let lightWindow = NSColor(hex: 0xF7F7F7)
    static let darkWindow = NSColor(hex: 0x222326)
    /// Card headers, table header rows and code panels.
    static let lightPanel = NSColor(hex: 0xF3F3F3)
    static let darkPanel = NSColor(hex: 0x292A2F)
    /// Enough of the window color to pull the sidebar toward it, little enough that the
    /// wallpaper still shows through.
    static let sidebarTintOpacity: CGFloat = 0.5
    /// A hint of blue on the off-white glass.
    static let lightGlassTint = NSColor.textColor.withAlphaComponent(0.05)
}
