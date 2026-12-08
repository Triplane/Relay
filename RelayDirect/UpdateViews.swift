import SwiftUI

/// Check for Updates… under About in the app menu.
struct UpdateCommands: Commands {
    let updates: UpdateController

    var body: some Commands {
        CommandGroup(after: .appInfo) {
            if updates.isAvailable {
                CheckForUpdatesButton(updates: updates)
            }
        }
    }
}

/// A view, rather than a button in the commands' body, so its disabled state follows the updater.
private struct CheckForUpdatesButton: View {
    let updates: UpdateController

    var body: some View {
        Button("Check for Updates…") {
            updates.checkForUpdates()
        }
        .disabled(!updates.canCheckForUpdates)
    }
}

/// Settings → General → Updates.
struct UpdateSettingsSection: View {
    @Bindable private var updates = UpdateController.shared

    var body: some View {
        if updates.isAvailable {
            Section("Updates") {
                Toggle("Automatically Check for Updates", isOn: $updates.automaticallyChecksForUpdates)
                    .accessibilityIdentifier("settings.general.updates.automaticChecks")
                Toggle("Automatically Download and Install Updates", isOn: $updates.automaticallyDownloadsUpdates)
                    .disabled(!updates.automaticallyChecksForUpdates || !updates.allowsAutomaticUpdates)
                    .accessibilityIdentifier("settings.general.updates.automaticDownloads")
            }
        }
    }
}
