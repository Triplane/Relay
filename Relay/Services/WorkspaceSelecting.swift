import Foundation

/// A main window, which shows one workspace. `AppState` holds the windows weakly and tells them
/// when a workspace they may be showing goes away, or when the load has finished.
protocol WorkspaceSelecting: AnyObject {
    var workspaceId: UUID? { get }
    /// Shows a workspace. Does nothing for one that doesn't exist.
    func selectWorkspace(_ workspaceId: UUID)
    /// A workspace was removed; a window showing it moves to another.
    func workspaceWasRemoved(_ workspaceId: UUID)
    /// Settles on an existing workspace if the window has none, or one that doesn't exist.
    func validateWorkspaceSelection()
    /// A workspace was read again from its folder: drop a selection that's gone. (Its undo steps
    /// are dropped by `UndoRegistrar.removeSteps(touching:)`.)
    func workspaceDidReload(_ workspaceId: UUID)
}

/// Selects a workspace in one window, remembering what the window showed before so that undo can
/// put it back. The window is held weakly, so undo steps don't keep a closed window alive.
struct WindowWorkspaceSelection {
    private weak var window: WorkspaceSelecting?
    private let workspaceId: UUID
    private let previousWorkspaceId: UUID?

    init(window: WorkspaceSelecting?, workspaceId: UUID) {
        self.window = window
        self.workspaceId = workspaceId
        previousWorkspaceId = window?.workspaceId
    }

    func select() {
        window?.selectWorkspace(workspaceId)
    }

    /// Puts the window back on the workspace it showed before, if it still shows this one.
    func restorePrevious() {
        guard let window, window.workspaceId == workspaceId, let previousWorkspaceId else { return }
        window.selectWorkspace(previousWorkspaceId)
    }
}
