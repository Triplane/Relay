import SwiftUI

/// Environment value carrying the active `UndoRegistrar` for views that want to register
/// undoable edits without binding to a specific `WindowState`. May be `nil` for views hosted
/// in windows that don't participate in undo (e.g. the workspace manager when undo isn't wired).
private struct UndoRegistrarEnvironmentKey: EnvironmentKey {
    static let defaultValue: UndoRegistrar? = nil
}

extension EnvironmentValues {
    var undoRegistrar: UndoRegistrar? {
        get { self[UndoRegistrarEnvironmentKey.self] }
        set { self[UndoRegistrarEnvironmentKey.self] = newValue }
    }
}

extension View {
    /// Inject an `UndoRegistrar` into the environment for descendant views.
    func undoRegistrar(_ registrar: UndoRegistrar?) -> some View {
        environment(\.undoRegistrar, registrar)
    }
}
