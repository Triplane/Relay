import AppKit
import SwiftUI
import Testing
@testable import Relay

/// Work a view is asked to do once it's laid out, in place of a hop to the next turn of the run
/// loop: focusing a field, revealing a line, starting a sidebar rename.
@MainActor
struct PendingIntentsTests {
    private func runLoop(for seconds: TimeInterval = 0.2) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    private func makeWindow() -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 120, y: 120, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        return window
    }

    private final class LayoutView: NSView {
        let pendingIntents = PendingIntents()

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            pendingIntents.viewDidMoveToWindow(self)
        }

        override func layout() {
            super.layout()
            pendingIntents.fulfill(in: self)
        }
    }

    @Test func intentsWaitForALayoutInAWindowAndRunInOrderOnce() {
        let view = LayoutView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
        var done: [String] = []
        view.pendingIntents.request(.focus, of: view) { done.append("stale focus") }
        view.pendingIntents.request(.revealLine, of: view) { done.append("reveal") }
        view.pendingIntents.request(.focus, of: view) { done.append("focus") }
        #expect(view.needsLayout)

        // Not in a window: nothing happens, however often it's laid out.
        view.layoutSubtreeIfNeeded()
        view.pendingIntents.fulfill(in: view)
        #expect(done.isEmpty)

        let window = makeWindow()
        defer { window.close() }
        window.contentView?.addSubview(view)
        window.contentView?.layoutSubtreeIfNeeded()
        #expect(done == ["reveal", "focus"])
        #expect(view.pendingIntents.isEmpty)

        view.needsLayout = true
        window.contentView?.layoutSubtreeIfNeeded()
        #expect(done == ["reveal", "focus"])
    }

    // MARK: Focus

    private struct FocusedField: View {
        @State var text = "Value"
        let onFulfilled: () -> Void

        var body: some View {
            InsetTextField("Name", text: $text, focusRequest: true, onFocusRequestFulfilled: onFulfilled)
                .frame(width: 200)
        }
    }

    @Test func aFocusRequestFocusesTheFieldOnceItsLaidOut() throws {
        let window = makeWindow()
        defer { window.close() }
        var fulfilledCount = 0
        window.contentView = NSHostingView(rootView: FocusedField { fulfilledCount += 1 })
        window.orderFront(nil)
        runLoop()

        let editor = try #require(window.firstResponder as? NSTextView)
        #expect(editor.isFieldEditor)
        #expect((editor.delegate as? NSTextField)?.stringValue == "Value")
        // Asked on every update while the request stands, but done once.
        #expect(fulfilledCount == 1)
    }

    // MARK: Revealing a line

    private func editor(in window: NSWindow, text: String) -> CodeEditorContainerView {
        let container = CodeEditorContainerView()
        container.textView.string = text
        container.frame = window.contentView!.bounds
        window.contentView!.addSubview(container)
        return container
    }

    @Test func aLineIsRevealedOnceTheEditorIsLaidOut() {
        let window = makeWindow()
        defer { window.close() }
        let container = editor(in: window, text: "one\ntwo\nthree\n")
        let controller = CodeEditorController()
        controller.attach(container)

        let caret = container.textView.selectedRange()
        controller.reveal(line: 2)
        #expect(container.textView.selectedRange() == caret)
        window.contentView!.layoutSubtreeIfNeeded()
        #expect(container.textView.selectedRange() == NSRange(location: 4, length: 3))
    }

    /// Switching phase replaces the editor; the line belongs in the one that replaces it.
    @Test func aLineAskedForBeforeTheEditorIsReplacedIsRevealedInTheNewOne() {
        let window = makeWindow()
        defer { window.close() }
        let old = editor(in: window, text: "a\nb\nc\n")
        let oldCaret = old.textView.selectedRange()
        let controller = CodeEditorController()
        controller.attach(old)

        controller.detach()
        controller.reveal(line: 3)
        window.contentView!.layoutSubtreeIfNeeded()
        let new = editor(in: window, text: "first\nsecond\nthird\n")
        controller.attach(new)
        window.contentView!.layoutSubtreeIfNeeded()

        #expect(old.textView.selectedRange() == oldCaret)
        #expect(new.textView.selectedRange() == NSRange(location: 13, length: 5))
    }

    // MARK: Sidebar cells

    @Test func aSidebarCellRunsWorkOnceItsContentIsLaidOut() {
        let window = makeWindow()
        defer { window.close() }
        let cell = SidebarCellView()
        cell.frame = NSRect(x: 0, y: 0, width: 200, height: 24)
        cell.configure(AnyView(Text("Folder")))
        var count = 0
        cell.whenContentLaidOut(.beginRename) { count += 1 }
        #expect(count == 0)

        window.contentView!.addSubview(cell)
        window.contentView!.layoutSubtreeIfNeeded()
        #expect(count == 1)

        // Laid out already, so it runs straight away.
        cell.whenContentLaidOut(.beginRename) { count += 1 }
        #expect(count == 2)

        // New content waits for its layout.
        cell.configure(AnyView(Text("Request")))
        cell.whenContentLaidOut(.beginRename) { count += 1 }
        #expect(count == 2)
        window.contentView!.layoutSubtreeIfNeeded()
        #expect(count == 3)
    }
}
