import AppKit
import SwiftUI

/// Hosts `content` as a top- or bottom-aligned accessory of the enclosing `NSSplitViewItem`, so
/// AppKit gives AppKit scroll views in that column (such as the sidebar's outline view) a scroll
/// edge effect behind it, soft unless `scrollEdgeEffectStyle` says otherwise. SwiftUI's
/// `safeAreaBar` only does that for SwiftUI scroll views.
///
/// Place it in the background of the column's content. `NavigationSplitView` doesn't expose its
/// split view items, so the item is found from this view once it's in a window
/// (`AppKitIntrospection.enclosingSplitViewItem(of:)`).
/// The accessory is a separate hosting view: pass any environment `content` needs explicitly.
struct SplitViewItemAccessory<Content: View>: NSViewRepresentable {
    var edge: VerticalEdge
    var scrollEdgeEffectStyle: ScrollEdgeEffectStyle = .soft
    let content: Content
    /// The accessory's top edge in window coordinates (origin at the bottom), for content that
    /// scrolls behind it to inset itself by.
    var onTopEdgeChange: (CGFloat) -> Void = { _ in }

    func makeNSView(context: Context) -> SplitViewItemAccessoryInstaller<Content> {
        SplitViewItemAccessoryInstaller(
            edge: edge, scrollEdgeEffectStyle: scrollEdgeEffectStyle, content: content, onTopEdgeChange: onTopEdgeChange
        )
    }

    func updateNSView(_ installer: SplitViewItemAccessoryInstaller<Content>, context: Context) {
        installer.update(content: content, scrollEdgeEffectStyle: scrollEdgeEffectStyle, onTopEdgeChange: onTopEdgeChange)
    }

    static func dismantleNSView(_ installer: SplitViewItemAccessoryInstaller<Content>, coordinator: ()) {
        installer.uninstall()
    }
}

final class SplitViewItemAccessoryInstaller<Content: View>: NSView {
    private let edge: VerticalEdge
    private let accessory = NSSplitViewItemAccessoryViewController()
    private let container: AccessoryContainerView
    private let hostingView: NSHostingView<Content>

    init(
        edge: VerticalEdge,
        scrollEdgeEffectStyle: ScrollEdgeEffectStyle,
        content: Content,
        onTopEdgeChange: @escaping (CGFloat) -> Void
    ) {
        self.edge = edge
        hostingView = NSHostingView(rootView: content)
        hostingView.sizingOptions = [.minSize, .intrinsicContentSize]
        hostingView.setContentHuggingPriority(.defaultLow, for: .horizontal)
        hostingView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        hostingView.translatesAutoresizingMaskIntoConstraints = false

        container = AccessoryContainerView()
        container.onTopEdgeChange = onTopEdgeChange
        container.addSubview(hostingView)
        NSLayoutConstraint.activate([
            hostingView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            hostingView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            hostingView.topAnchor.constraint(equalTo: container.topAnchor),
            hostingView.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])

        accessory.view = container
        // The content brings its own padding.
        accessory.automaticallyAppliesContentInsets = false
        super.init(frame: .zero)
        apply(scrollEdgeEffectStyle)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func update(content: Content, scrollEdgeEffectStyle: ScrollEdgeEffectStyle, onTopEdgeChange: @escaping (CGFloat) -> Void) {
        hostingView.rootView = content
        container.onTopEdgeChange = onTopEdgeChange
        apply(scrollEdgeEffectStyle)
    }

    private func apply(_ style: ScrollEdgeEffectStyle) {
        guard #available(macOS 26.1, *) else { return }
        let style: NSScrollEdgeEffectStyle = switch style {
        case .hard: .hard
        case .automatic: .automatic
        default: .soft
        }
        if accessory.preferredScrollEdgeEffectStyle != style {
            accessory.preferredScrollEdgeEffectStyle = style
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            if !install() {
                // The split view may not have finished assembling the column yet, but it has once
                // the window lays this view out.
                needsLayout = true
            }
        } else {
            uninstall()
        }
    }

    func uninstall() {
        guard accessory.parent != nil else { return }
        accessory.removeFromParent()
    }

    override func layout() {
        super.layout()
        if window != nil { install() }
    }

    /// Adds the accessory to the split view item this view is in, unless it's there already.
    /// Returns whether it's there.
    @discardableResult
    private func install() -> Bool {
        guard accessory.parent == nil else { return true }
        guard let item = AppKitIntrospection.enclosingSplitViewItem(of: self) else { return false }
        add(to: item)
        return true
    }

    private func add(to item: NSSplitViewItem) {
        switch edge {
        case .top: item.addTopAlignedAccessoryViewController(accessory)
        case .bottom: item.addBottomAlignedAccessoryViewController(accessory)
        }
    }
}

/// Reports where its top edge sits in the window whenever it's laid out, and posts
/// `didLayoutNotification` so AppKit views beside it can follow it in the same layout pass.
final class AccessoryContainerView: NSView {
    /// Posted with the window as its object after an accessory is laid out.
    static let didLayoutNotification = Notification.Name("co.triplane.relay.splitViewItemAccessoryDidLayout")

    var onTopEdgeChange: (CGFloat) -> Void = { _ in }
    private var reportedTopEdge: CGFloat?
    private var contentLayoutObservation: NSKeyValueObservation?

    override func layout() {
        super.layout()
        reportTopEdge()
        NotificationCenter.default.post(name: Self.didLayoutNotification, object: window)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // The toolbar's height changes as the tab bar comes and goes and in full screen, moving
        // this view without resizing it, so it isn't laid out again by itself.
        contentLayoutObservation = window?.observe(\.contentLayoutRect) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.needsLayout = true }
        }
        reportTopEdge()
    }

    private func reportTopEdge() {
        let topEdge = window == nil ? 0 : convert(bounds, to: nil).maxY
        guard topEdge != reportedTopEdge else { return }
        reportedTopEdge = topEdge
        // Layout isn't a safe time to change SwiftUI state.
        DispatchQueue.main.async { [onTopEdgeChange] in onTopEdgeChange(topEdge) }
    }
}
