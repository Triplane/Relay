import Foundation

/// The main windows `AppState` tells when a workspace is removed or reloaded, or the load
/// finishes. Held weakly, and holding no selection: each window owns its workspace.
final class WindowRegistry {
    private let windows = NSHashTable<AnyObject>.weakObjects()

    func register(_ window: WorkspaceSelecting) {
        windows.add(window)
    }

    func forEach(_ body: (WorkspaceSelecting) -> Void) {
        for case let window as WorkspaceSelecting in windows.allObjects {
            body(window)
        }
    }
}
