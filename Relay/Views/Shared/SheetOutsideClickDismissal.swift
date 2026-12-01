import AppKit
import SwiftUI

extension View {
    /// For a sheet that should act like a popover: a click in the window it's attached to calls
    /// `action` (usually the sheet's `dismiss`) and goes no further, so it doesn't also land on
    /// whatever was under the pointer. Clicks inside the sheet are untouched.
    func onClickOutsideSheet(perform action: @escaping () -> Void) -> some View {
        background(SheetOutsideClickMonitor(action: action))
    }
}

private struct SheetOutsideClickMonitor: NSViewRepresentable {
    let action: () -> Void

    func makeNSView(context: Context) -> SheetOutsideClickView {
        let view = SheetOutsideClickView()
        view.action = action
        return view
    }

    func updateNSView(_ view: SheetOutsideClickView, context: Context) {
        view.action = action
    }
}

private final class SheetOutsideClickView: NSView {
    var action: () -> Void = {}
    private var monitor: Any?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        removeMonitor()
        guard window != nil else { return }
        // The parent window refuses clicks while a sheet is attached, but a local monitor still
        // sees them before they're dispatched.
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            let windowNumber = event.windowNumber
            let isOutside = MainActor.assumeIsolated {
                guard let self, let parent = self.window?.sheetParent, parent.windowNumber == windowNumber else { return false }
                self.action()
                return true
            }
            return isOutside ? nil : event
        }
    }

    override func removeFromSuperview() {
        removeMonitor()
        super.removeFromSuperview()
    }

    private func removeMonitor() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
    }

    // Never takes clicks itself.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
