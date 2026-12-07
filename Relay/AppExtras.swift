import SwiftUI

/// Hooks for tooling that Relay's own builds add (screen-recording support) and that isn't part of
/// this repository. Here they do nothing.
@MainActor
final class AppExtras {
    /// The AI providers main windows use in place of the app's. Always nil here.
    var intelligence: IntelligenceController? { nil }

    /// The Agent main windows use in place of the app's. Always nil here.
    var agent: AgentController? { nil }

    /// Called once the first main window appears.
    func attach(appState: AppState, agent: AgentController) {}

    /// The menus the app adds. None here.
    var commands: some Commands { EmptyCommands() }
}

extension View {
    /// Names a control: its accessibility identifier, for UI tests.
    func uiTarget(_ identifier: String) -> some View {
        accessibilityIdentifier(identifier)
    }
}
