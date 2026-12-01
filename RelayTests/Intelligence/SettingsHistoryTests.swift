import Foundation
import Testing
@testable import Relay

@MainActor
struct SettingsHistoryTests {
    private typealias Location = SettingsView.Location

    @Test func removingTheShownProviderReturnsToTheList() {
        let removed = UUID()
        let history = [Location(pane: .general), Location(pane: .intelligence), Location(pane: .intelligence, intelligenceProviderID: removed)]
        let (pruned, index) = SettingsView.pruned(history, index: 2, keeping: [])
        #expect(pruned == [Location(pane: .general), Location(pane: .intelligence)])
        #expect(index == 1)
    }

    @Test func keepsOtherProvidersPagesAndTheCurrentPlace() {
        let kept = UUID()
        let removed = UUID()
        let history = [
            Location(pane: .intelligence),
            Location(pane: .intelligence, intelligenceProviderID: removed),
            Location(pane: .intelligence, intelligenceProviderID: kept),
            Location(pane: .mcp),
        ]
        let (pruned, index) = SettingsView.pruned(history, index: 2, keeping: [kept])
        #expect(pruned == [Location(pane: .intelligence), Location(pane: .intelligence, intelligenceProviderID: kept), Location(pane: .mcp)])
        #expect(index == 1)
    }
}
