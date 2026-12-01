import AppKit
import SwiftUI

/// Paints over the split view divider on the leading edge of the enclosing column, in the
/// toolbar's band and `belowToolbar` points under it, with `WindowBackgroundView`, so the
/// divider doesn't cut through the band. The divider is its own view above the columns, so
/// nothing drawn in a column covers it. In place of the divider, the part below the toolbar can
/// show a short rule like `CodePanelSeparator`, `separatorHeight` tall and centred in it.
///
/// Place it in the background of the column's content. `NavigationSplitView` doesn't expose its
/// split view, so the divider is found from this view once it's in a window
/// (`AppKitIntrospection.leadingSplitViewDivider(of:)`).
struct SplitViewDividerCover: NSViewRepresentable {
    var belowToolbar: CGFloat = 0
    var separatorHeight: CGFloat = 0
    @Environment(\.theme) private var theme

    func makeNSView(context: Context) -> SplitViewDividerCoverInstaller {
        let installer = SplitViewDividerCoverInstaller()
        updateNSView(installer, context: context)
        return installer
    }

    func updateNSView(_ installer: SplitViewDividerCoverInstaller, context: Context) {
        installer.belowToolbar = belowToolbar
        installer.separatorHeight = separatorHeight
        installer.cover.theme = theme
    }

    static func dismantleNSView(_ installer: SplitViewDividerCoverInstaller, coordinator: ()) {
        installer.cover.removeFromSuperview()
    }
}

final class SplitViewDividerCoverInstaller: NSView {
    let cover = DividerCoverView()
    var belowToolbar: CGFloat = 0 {
        didSet { if belowToolbar != oldValue { updateCover() } }
    }
    var separatorHeight: CGFloat = 0 {
        didSet { if separatorHeight != oldValue { updateCover() } }
    }
    private var contentLayoutObservation: NSKeyValueObservation?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else {
            contentLayoutObservation = nil
            cover.removeFromSuperview()
            return
        }
        // The toolbar's height changes with the tab bar and in full screen, without this view's
        // frame changing.
        contentLayoutObservation = window.observe(\.contentLayoutRect) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.updateCover() }
        }
        // The split view may not have finished assembling the column yet, but it has once the
        // window lays this view out.
        needsLayout = true
    }

    override func layout() {
        super.layout()
        updateCover()
    }

    private func updateCover() {
        guard let window, let divider = AppKitIntrospection.leadingSplitViewDivider(of: self) else {
            cover.removeFromSuperview()
            return
        }
        if cover.superview !== divider {
            divider.addSubview(cover)
        }
        let dividerInWindow = divider.convert(divider.bounds, to: nil)
        let coveredBottom = window.contentLayoutRect.maxY - belowToolbar
        let height = max(0, min(divider.bounds.height, dividerInWindow.maxY - coveredBottom))
        let y = divider.isFlipped ? 0 : divider.bounds.height - height
        let frame = NSRect(x: 0, y: y, width: divider.bounds.width, height: height)
        if cover.frame != frame {
            cover.frame = frame
        }
        // The part of the cover below the toolbar, which may be cut short by the divider's bottom.
        let bandHeight = min(belowToolbar, height)
        cover.band = NSRect(x: 0, y: cover.isFlipped ? height - bandHeight : 0, width: frame.width, height: bandHeight)
        cover.separatorHeight = min(separatorHeight, bandHeight)
    }
}

/// The view laid over the divider, showing the window's background material, with an optional short rule in `band` that
/// thickens and takes the accent colour while the pointer is over it, since the divider can be
/// dragged from there, and for the whole of a drag that starts there. It lets clicks through, so
/// the divider can still be dragged.
final class DividerCoverView: NSView {
    private static let separatorWidth: CGFloat = 1
    private static let hoveredSeparatorWidth: CGFloat = 3
    /// The width the pointer is tracked over, wider than the rule so it's easy to find.
    private static let hoverWidth: CGFloat = 7

    private let background = WindowBackgroundView()
    /// Holds `separator` above `background`; AppKit doesn't keep a view's own sublayers in order
    /// with its subviews' layers.
    private let separatorHost = NSView()
    private let separator = CALayer()
    private var hoverTrackingArea: NSTrackingArea?
    private var mouseMonitor: Any?

    /// The part of the cover between the tab bars, in its own coordinates.
    var band: NSRect = .zero {
        didSet {
            guard band != oldValue else { return }
            layoutSeparator(animated: false)
            updateTrackingAreas()
        }
    }

    var separatorHeight: CGFloat = 0 {
        didSet {
            guard separatorHeight != oldValue else { return }
            layoutSeparator(animated: false)
            updateTrackingAreas()
        }
    }

    var theme: Theme {
        get { background.theme }
        set {
            background.theme = newValue
            needsDisplay = true
        }
    }

    private var isHovered = false {
        didSet { if isHovered != oldValue { highlightDidChange() } }
    }

    /// The divider is being dragged from the rule. The pointer can leave the rule mid-drag, when
    /// a column reaches its minimum width or the divider lags behind it, so this outlasts hovering.
    private var isDragging = false {
        didSet { if isDragging != oldValue { highlightDidChange() } }
    }

    private var isHighlighted: Bool { isHovered || isDragging }

    override var wantsUpdateLayer: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        background.frame = bounds
        background.autoresizingMask = [.width, .height]
        addSubview(background)
        separatorHost.frame = bounds
        separatorHost.autoresizingMask = [.width, .height]
        separatorHost.wantsLayer = true
        addSubview(separatorHost)
        separator.isHidden = true
        separatorHost.layer?.addSublayer(separator)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let mouseMonitor {
            NSEvent.removeMonitor(mouseMonitor)
            self.mouseMonitor = nil
        }
        isDragging = false
        guard window != nil else { return }
        // The cover lets clicks through, so it watches for them instead.
        mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp]) { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) }
            return event
        }
    }

    private func handle(_ event: NSEvent) {
        guard event.window === window else { return }
        switch event.type {
        case .leftMouseDown where isHovered:
            isDragging = true
            // The split view tracks the drag in its own event loop, which takes the mouse-up
            // before a monitor sees it, so check once that loop has returned to the default mode.
            RunLoop.main.perform(inModes: [.default]) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, NSEvent.pressedMouseButtons & 1 == 0 else { return }
                    self.endDrag()
                }
            }
        case .leftMouseUp where isDragging:
            endDrag()
        default:
            break
        }
    }

    private func endDrag() {
        isDragging = false
        updateHoverFromPointer()
    }

    private func highlightDidChange() {
        layoutSeparator(animated: true)
        needsDisplay = true
    }

    override func updateLayer() {
        // Resolved here, where the view's appearance is current, so it follows light and dark.
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.15)
        separator.backgroundColor = isHighlighted
            ? theme.controlAccentColor.cgColor
            : NSColor.labelColor.withAlphaComponent(CodePanelSeparator.opacity).cgColor
        CATransaction.commit()
    }

    /// Centred on the gap between the columns, which the divider is centred on, and in `band`.
    private func layoutSeparator(animated: Bool) {
        let width = isHighlighted ? Self.hoveredSeparatorWidth : Self.separatorWidth
        let frame = backingAlignedRect(
            NSRect(
                x: band.midX - width / 2,
                y: band.midY - separatorHeight / 2,
                width: width,
                height: separatorHeight
            ),
            options: .alignAllEdgesNearest
        )
        CATransaction.begin()
        if animated {
            CATransaction.setAnimationDuration(0.15)
        } else {
            CATransaction.setDisableActions(true)
        }
        separator.frame = frame
        separator.cornerRadius = width / 2
        separator.isHidden = separatorHeight <= 0
        CATransaction.commit()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTrackingArea {
            removeTrackingArea(hoverTrackingArea)
            self.hoverTrackingArea = nil
        }
        guard separatorHeight > 0, !band.isEmpty else {
            isHovered = false
            return
        }
        let rect = band.insetBy(dx: (band.width - Self.hoverWidth) / 2, dy: 0)
        let trackingArea = NSTrackingArea(
            rect: rect,
            options: [.mouseEnteredAndExited, .activeInActiveApp, .enabledDuringMouseDrag],
            owner: self
        )
        addTrackingArea(trackingArea)
        hoverTrackingArea = trackingArea
        updateHoverFromPointer()
    }

    private func updateHoverFromPointer() {
        guard let window, let hoverTrackingArea else {
            isHovered = false
            return
        }
        isHovered = hoverTrackingArea.rect.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil))
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }
}
