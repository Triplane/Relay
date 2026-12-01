import Foundation
import Observation

enum WorkspaceManagerDestination: Equatable {
    /// A workspace, on whichever tab is showing: where "Edit Workspaces…" opens.
    case workspace(UUID)
    case globalAuth
    case workspaceAuth(UUID)
    /// A workspace's Variables tab, showing one environment (or the active one when nil).
    case environments(UUID, environmentId: UUID?)
    /// A workspace's Variables tab, showing its default variables.
    case workspaceVariables(UUID)
    /// The global variables.
    case globalVariables
    /// A workspace's Settings tab: the request settings its requests inherit.
    case workspaceSettings(UUID)
    /// A workspace's Certificates tab.
    case workspaceCertificates(UUID)
    /// The global certificates.
    case globalCertificates
}

/// Coordinates navigation into the app's single Workspace Manager window.
/// This state is intentionally transient and is never persisted with AppState.
@Observable
final class WorkspaceManagerNavigation {
    private(set) var destination: WorkspaceManagerDestination?

    func show(_ destination: WorkspaceManagerDestination) {
        self.destination = destination
    }

    func consume(_ destination: WorkspaceManagerDestination) {
        guard self.destination == destination else { return }
        self.destination = nil
    }
}

/// What the Collection Settings window edits: a collection or a folder.
enum CollectionSettingsTarget: Hashable {
    case collection(UUID)
    case folder(UUID)

    var id: UUID {
        switch self {
        case .collection(let id), .folder(let id): id
        }
    }

    var authOwner: Level {
        switch self {
        case .collection(let id): .collection(id)
        case .folder(let id): .folder(id)
        }
    }

    /// The owner of its request settings, which is also its auth owner.
    var settingsOwner: Level { authOwner }

    var scriptOwner: ScriptOwner {
        switch self {
        case .collection(let id): .collection(id)
        case .folder(let id): .folder(id)
        }
    }
}

/// The Collection Settings window's tabs.
enum ItemSettingsTab: String, CaseIterable, Identifiable {
    case variables = "Variables"
    case auth = "Auth"
    case scripts = "Scripts"
    case settings = "Settings"

    var id: String { rawValue }
}

/// Coordinates navigation into the app's single Collection Settings window, which edits
/// collection and folder variables, auth, scripts and request settings. Transient, like `WorkspaceManagerNavigation`.
@Observable
final class CollectionSettingsNavigation {
    private(set) var target: CollectionSettingsTarget?
    /// The tab to show `target` in.
    private(set) var tab: ItemSettingsTab = .variables
    /// A script line to show in the Scripts tab, set from a Console entry.
    var scriptReveal: ScriptRevealTarget?

    func show(_ target: CollectionSettingsTarget, tab: ItemSettingsTab = .variables, revealing scriptReveal: ScriptRevealTarget? = nil) {
        self.tab = tab
        self.scriptReveal = scriptReveal
        self.target = target
    }

    func consume(_ target: CollectionSettingsTarget) {
        guard self.target == target else { return }
        self.target = nil
    }
}
