import AppKit

/// Every place Relay reads a view hierarchy that AppKit or SwiftUI builds rather than Relay itself:
/// the window's chrome, the split views behind `NavigationSplitView`, and a source list's row
/// views. None of that structure is API and a macOS release can change it, so it's kept here, in
/// one file, and each function returns nil (or nothing) when the structure isn't what it expects.
/// Callers then go without the effect rather than failing.
@MainActor
enum AppKitIntrospection {
    // MARK: Window chrome

    /// The window's frame view, the content view's superview. It holds the window's chrome, the
    /// titlebar and toolbar among it, as well as the content view.
    static func frameView(of window: NSWindow) -> NSView? {
        window.contentView?.superview
    }

    /// The glass views in the window's chrome. The toolbar puts each item, or group of items, on an
    /// `NSGlassEffectView` of its own, and makes and replaces them as items come and go and the
    /// toolbar is laid out again.
    static func toolbarGlassViews(in window: NSWindow) -> [NSGlassEffectView] {
        guard let contentView = window.contentView, let frameView = frameView(of: window) else { return [] }
        var glassViews: [NSGlassEffectView] = []
        func visit(_ view: NSView) {
            if let glass = view as? NSGlassEffectView { glassViews.append(glass) }
            view.subviews.forEach(visit)
        }
        // Everything outside the content is chrome.
        for view in frameView.subviews where view !== contentView {
            visit(view)
        }
        return glassViews
    }

    // MARK: Split views

    /// The split view controller `view` is in, found along the responder chain, where each view
    /// controller sits after its view.
    static func enclosingSplitViewController(of view: NSView) -> NSSplitViewController? {
        var responder: NSResponder? = view
        while let current = responder {
            if let controller = current as? NSSplitViewController {
                return controller
            }
            responder = current.nextResponder
        }
        return nil
    }

    /// The split view item whose view holds `view`. `NavigationSplitView` doesn't expose its items,
    /// but its split view's delegate is an `NSSplitViewController`.
    static func enclosingSplitViewItem(of view: NSView) -> NSSplitViewItem? {
        var ancestor = view.superview
        while let current = ancestor {
            if let splitView = current as? NSSplitView,
               let controller = splitView.delegate as? NSSplitViewController,
               let item = controller.splitViewItems.first(where: { view.isDescendant(of: $0.viewController.view) }) {
                return item
            }
            ancestor = current.superview
        }
        return nil
    }

    /// The divider just before the column of a vertical split view that `view` is in. Dividers are
    /// the split view's full-height subviews that aren't arranged subviews; each is wider than the
    /// gap between the columns, for dragging, and centred on it.
    static func leadingSplitViewDivider(of view: NSView) -> NSView? {
        var column: NSView = view
        while let parent = column.superview {
            if let splitView = parent as? NSSplitView, splitView.isVertical {
                let gap = column.frame.minX - splitView.dividerThickness / 2
                return splitView.subviews
                    .filter { !splitView.arrangedSubviews.contains($0) }
                    .filter { $0.frame.height == splitView.bounds.height && $0.frame.width <= 10 }
                    .filter { abs($0.frame.midX - gap) <= 2 }
                    .min { abs($0.frame.midX - gap) < abs($1.frame.midX - gap) }
            }
            column = parent
        }
        return nil
    }

    // MARK: Source lists

    /// The view a source list's row draws its selection with: an `NSVisualEffectView` of the
    /// `.selection` material that AppKit adds to the row view when the row is first selected.
    static func sourceListSelectionView(in rowView: NSTableRowView) -> NSVisualEffectView? {
        rowView.subviews.lazy
            .compactMap { $0 as? NSVisualEffectView }
            .first { $0.material == .selection }
    }

    /// Whether `view` is the Show/Hide button a source list adds to a group row, which shows while
    /// the pointer is over the row. The outline view makes it with `makeView(withIdentifier:owner:)`
    /// under `showHideButtonIdentifier`, which it documents, and adds it to the row view.
    static func isShowHideButton(_ view: NSView) -> Bool {
        view.identifier == NSOutlineView.showHideButtonIdentifier
    }
}
