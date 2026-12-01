import Foundation
import Testing
@testable import Relay

/// Undoes and redoes one registered step `steps` times (undo first), calling `check(applied)` after
/// the action and after each step, and expecting the registrar to hold exactly one step throughout:
/// a step that registers more than its one inverse leaves the stack replaying the wrong change.
/// `afterEachStep` runs further checks, such as a fixture's consistency.
@MainActor
func assertUndoRedoCycles(
    steps: Int = 5,
    registrar: UndoRegistrar,
    undoManager: UndoManager,
    sourceLocation: SourceLocation = #_sourceLocation,
    afterEachStep: () -> Void = {},
    check: (_ applied: Bool) -> Void
) {
    check(true)
    #expect(registrar.pendingStepCount == 1, sourceLocation: sourceLocation)
    for step in 0..<steps {
        let undoing = step.isMultiple(of: 2)
        if undoing { undoManager.undo() } else { undoManager.redo() }
        check(!undoing)
        #expect(registrar.pendingStepCount == 1, "step \(step) registered more than one inverse", sourceLocation: sourceLocation)
        afterEachStep()
    }
    let endsUndone = !steps.isMultiple(of: 2)
    #expect(undoManager.canUndo == !endsUndone, sourceLocation: sourceLocation)
    #expect(undoManager.canRedo == endsUndone, sourceLocation: sourceLocation)
}
