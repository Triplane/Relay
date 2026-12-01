import Foundation

/// A lightweight helper that wraps `UndoManager` to register undo/redo pairs.
///
/// The key feature: when you register an "undo" closure, the registrar also
/// automatically registers the inverse (the "redo" closure) when the undo fires.
/// This avoids the need to manually manage redo in every call site.
///
/// Because `UndoManager.registerUndo(withTarget:handler:)` does NOT strongly
/// retain its target, we use `self` (the long-lived `UndoRegistrar`) as the
/// target and look up closures by a unique token.
///
/// Usage:
///     undoRegistrar.register("Delete Request", undo: { restore() }, redo: { deleteAgain() })
final class UndoRegistrar {
    weak var undoManager: UndoManager?

    /// Every registrar alive, so reloading a workspace can drop the steps that touch it in every
    /// window, Workspace Manager and Collection Settings included. Held weakly.
    private static let live = NSHashTable<UndoRegistrar>.weakObjects()

    /// The `UndoManager` target for steps touching one set of workspaces, so they can be removed
    /// together (`removeAllActions(withTarget:)`). Steps with unknown workspaces use the registrar.
    private final class StepTarget {}
    private var targets: [Set<UUID>: StepTarget] = [:]

    private struct Step {
        var actionName: String
        /// The workspaces whose folders the step changes: nil if unknown, empty for none (drafts,
        /// globals, cookies, history).
        var workspaceIds: Set<UUID>?
        var undo: () -> Void
        var redo: () -> Void
    }

    /// Pending undo/redo closure pairs, keyed by a unique token.
    /// Entries are removed after the closure fires.
    private var pending: [UUID: Step] = [:]

    /// True while an undo or redo closure runs, so `register` can catch one that registers.
    private var isRunningStep = false

    init() {
        Self.live.add(self)
    }

    /// Register an undo/redo pair with the given action name.
    ///
    /// The closures must replay a captured snapshot through non-undoable helpers. They must never
    /// call a public mutator with an `UndoRegistrar`: the registrar registers the inverse itself,
    /// so a closure that registers too leaves an extra step on the stack, and the next redo or
    /// undo replays the wrong change. Debug builds assert on it.
    ///
    /// - Parameters:
    ///   - actionName: The name shown in the Edit menu (e.g. "Undo Delete Request").
    ///   - workspaceIds: The workspaces whose folders the step changes, so reloading one drops
    ///     only its steps; empty for none, nil (the default) if unknown, which any reload drops.
    ///   - undo: Closure that reverses the operation.
    ///   - redo: Closure that re-applies the operation.
    func register(_ actionName: String, touching workspaceIds: Set<UUID>? = nil, undo undoClosure: @escaping () -> Void, redo redoClosure: @escaping () -> Void) {
        register(Step(actionName: actionName, workspaceIds: workspaceIds, undo: undoClosure, redo: redoClosure))
    }

    private func register(_ step: Step) {
        assert(!isRunningStep, "An undo or redo closure registered a step of its own (\(step.actionName)); replay a snapshot instead.")
        guard let undoManager else { return }
        let token = UUID()
        pending[token] = step
        let target: AnyObject
        if let ids = step.workspaceIds {
            let stepTarget = targets[ids] ?? StepTarget()
            targets[ids] = stepTarget
            target = stepTarget
        } else {
            target = self
        }
        undoManager.registerUndo(withTarget: target) { [weak self] _ in
            self?.performUndo(token: token)
        }
        undoManager.setActionName(step.actionName)
    }

    /// How many steps are waiting to be undone or redone. Tests use it to check that undoing a
    /// step registers exactly one inverse.
    var pendingStepCount: Int { pending.count }

    /// Forgets every step.
    func removeAllActions() {
        undoManager?.removeAllActions(withTarget: self)
        for target in targets.values { undoManager?.removeAllActions(withTarget: target) }
        targets.removeAll()
        pending.removeAll()
    }

    /// Forgets the steps that touch a workspace, and those whose workspaces aren't known, as a
    /// reload from disk does: what they'd restore no longer matches its files.
    func removeSteps(touching workspaceId: UUID) {
        undoManager?.removeAllActions(withTarget: self)
        for (ids, target) in targets where ids.contains(workspaceId) {
            undoManager?.removeAllActions(withTarget: target)
            targets[ids] = nil
        }
        pending = pending.filter { $0.value.workspaceIds.map { !$0.contains(workspaceId) } ?? false }
    }

    /// `removeSteps(touching:)` in every registrar.
    static func removeSteps(touching workspaceId: UUID) {
        for registrar in live.allObjects {
            registrar.removeSteps(touching: workspaceId)
        }
    }

    /// Called by UndoManager when the user triggers undo.
    /// Runs the undo closure and registers the redo as a new undo (standard UndoManager redo pattern).
    private func performUndo(token: UUID) {
        guard let step = pending.removeValue(forKey: token) else { return }
        isRunningStep = true
        step.undo()
        isRunningStep = false
        // Register the inverse so Cmd+Shift+Z (redo) works.
        register(Step(actionName: step.actionName, workspaceIds: step.workspaceIds, undo: step.redo, redo: step.undo))
    }
}
