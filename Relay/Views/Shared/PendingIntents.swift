import AppKit

/// Something a view has been asked to do that has to wait until the view is laid out in a window.
enum ViewIntent: Hashable {
    /// Make a field first responder.
    case focus
    /// Select and scroll to a line of a code editor.
    case revealLine
    /// Scroll a code view's current search match into view.
    case revealSearchMatch
    /// Lay the rename field over a sidebar row's title.
    case beginRename
    /// Apply sidebar updates held back while the outline view was busy.
    case reconcile
}

/// What a view has been asked to do once it's laid out: focus, reveal a line, begin a rename.
/// Asking marks the view as needing layout, and the view does what's queued at the end of its
/// next `layout()`, when it's in its window at its final size and SwiftUI has finished updating
/// it, rather than on a later turn of the run loop, which is either too early or a frame late.
///
/// The owning view calls `fulfill(in:)` at the end of its `layout()` override and
/// `viewDidMoveToWindow(_:)` from its `viewDidMoveToWindow()`. Asking again for an
/// intent that's still queued replaces it, so a request repeated on every update is done once.
@MainActor
final class PendingIntents {
    private var queue: [(intent: ViewIntent, action: () -> Void)] = []

    var isEmpty: Bool { queue.isEmpty }

    func contains(_ intent: ViewIntent) -> Bool {
        queue.contains { $0.intent == intent }
    }

    /// Queues `action` for `view`'s next layout, replacing anything queued for `intent`.
    func request(_ intent: ViewIntent, of view: NSView, _ action: @escaping () -> Void) {
        queue.removeAll { $0.intent == intent }
        queue.append((intent, action))
        view.needsLayout = true
    }

    func cancel(_ intent: ViewIntent) {
        queue.removeAll { $0.intent == intent }
    }

    /// Asks for a layout if anything is queued and `view` is now in a window, since a layout
    /// before it was in one did nothing. Call from the owner's `viewDidMoveToWindow()`.
    func viewDidMoveToWindow(_ view: NSView) {
        if view.window != nil, !queue.isEmpty {
            view.needsLayout = true
        }
    }

    /// Does what's queued, in the order it was asked for, if `view` is in a window; otherwise it
    /// waits for the view to be put in one (`viewDidMoveToWindow(_:)`). An action may queue more,
    /// which waits for the next layout.
    func fulfill(in view: NSView) {
        guard view.window != nil, !queue.isEmpty else { return }
        let actions = queue
        queue = []
        for (_, action) in actions {
            action()
        }
    }
}
