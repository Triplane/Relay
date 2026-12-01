import AppKit
import Testing
@testable import Relay

@MainActor
struct ThemeTests {
    @Test func registeredThemeIdsAreUniqueAndEachAppearanceHasItsDefault() {
        let ids = Theme.registered.map(\.id)
        #expect(Set(ids).count == ids.count)
        for appearance in Theme.Appearance.allCases {
            #expect(Theme.themes(for: appearance).contains(Theme.defaultTheme(for: appearance)))
            #expect(Theme.themes(for: appearance).allSatisfy { $0.appearance == appearance })
        }
    }

    @Test func everyRegisteredThemeHasAThumbnail() {
        for theme in Theme.registered {
            #expect(NSImage(named: theme.thumbnailName) != nil, "\(theme.id) has no \(theme.thumbnailName) image")
        }
    }

    @Test func aThemeIsOnlySelectedForItsOwnAppearance() {
        #expect(Theme.theme(id: Theme.relayDark.id, for: .dark) == .relayDark)
        // A dark theme's id chosen for light mode, or one that names no theme, falls back.
        #expect(Theme.theme(id: Theme.relayDark.id, for: .light) == Theme.defaultTheme(for: .light))
        #expect(Theme.theme(id: "removed.theme", for: .dark) == Theme.defaultTheme(for: .dark))
    }

    @Test func onlyALightAccentGetsADarkForeground() {
        #expect(Theme.cyberNinja.hasLightAccent)
        #expect(Theme.seafoam.hasLightAccent)
        #expect(!Theme.darkForest.hasLightAccent)
        #expect(!Theme.pumpkin.hasLightAccent)
        #expect(!Theme.caldera.hasLightAccent)
        #expect(!Theme.grape.hasLightAccent)
        // Without an override the system accent, and the system's own white on it, are kept.
        #expect(!Theme.relayDark.hasLightAccent)
    }
}
