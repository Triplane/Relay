import Foundation
import Observation

/// Coordinates navigation into the Settings window from elsewhere, such as the Agent model
/// picker's Open Settings button. Transient, like `WorkspaceManagerNavigation`: the window visits
/// the location (so Back returns to where it was) and consumes it.
@Observable
final class SettingsNavigation {
    private(set) var destination: SettingsView.Location?

    func show(_ destination: SettingsView.Location) {
        self.destination = destination
    }

    func consume(_ destination: SettingsView.Location) {
        guard self.destination == destination else { return }
        self.destination = nil
    }
}
