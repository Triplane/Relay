import SwiftUI

/// Pins a `NavigationSplitView` sidebar open. `toolbar(removing: .sidebarToggle)` only hides the
/// button; AppKit still lets the divider be dragged shut and still answers `toggleSidebar(_:)` from
/// the View menu and ⌃⌘S. Clearing `canCollapse` on the underlying split item closes all of those.
///
/// Apply to the sidebar column's content.
struct NonCollapsibleSidebar: NSViewRepresentable {
    func makeNSView(context: Context) -> SidebarPinningView {
        SidebarPinningView(frame: .zero)
    }

    func updateNSView(_ nsView: SidebarPinningView, context: Context) {}
}

/// Pins the sidebar of the split view it's in open, once, when it's put in a window. SwiftUI
/// leaves `canCollapse` alone after that.
final class SidebarPinningView: NSView {
    private var hasPinned = false

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        hasPinned = false
        guard window != nil else { return }
        pinSidebarOpen()
        if !hasPinned {
            // The split view may not have finished assembling the column yet, but it has once the
            // window lays this view out.
            needsLayout = true
        }
    }

    override func layout() {
        super.layout()
        if !hasPinned, window != nil { pinSidebarOpen() }
    }

    private func pinSidebarOpen() {
        guard let controller = AppKitIntrospection.enclosingSplitViewController(of: self) else { return }
        for item in controller.splitViewItems where item.behavior == .sidebar {
            item.canCollapse = false
            if item.isCollapsed {
                item.isCollapsed = false
            }
        }
        hasPinned = true
    }
}

extension View {
    /// Stops the enclosing `NavigationSplitView` sidebar from being collapsed.
    func nonCollapsibleSidebar() -> some View {
        background(NonCollapsibleSidebar().frame(width: 0, height: 0))
    }
}
