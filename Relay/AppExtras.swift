import SwiftUI

/// Hooks for what Relay's official builds add that isn't part of this repository. Here they do
/// nothing.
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

    /// Sections added to Settings → General. None here.
    static var generalSettings: some View { EmptyView() }

    /// Whether onboarding shows the step `onboardingStep` draws. Never here.
    static var hasOnboardingStep: Bool { false }

    /// An onboarding step added to those every build has. None here.
    static func onboardingStep(style: OnboardingStepStyle) -> some View { EmptyView() }

    /// License files in the app bundle for libraries added to those every build has. None here.
    nonisolated static var libraryAcknowledgements: [String] { [] }
}

extension View {
    /// Names a control: its accessibility identifier, for UI tests.
    func uiTarget(_ identifier: String) -> some View {
        accessibilityIdentifier(identifier)
    }
}
