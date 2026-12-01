import AppKit

/// A sidebar row that draws its selection in the theme's `accentOverride` while the sidebar has
/// focus. Without an override, or while the sidebar doesn't have focus (when the selection is
/// gray), it leaves the selection to AppKit.
///
/// AppKit draws a source list's selection with an `NSVisualEffectView` of the `.selection`
/// material that it adds to the row view; it isn't drawn by `drawSelection(in:)`, and its color
/// can't be changed. So the row hides that view and puts a fill in its place, taking its frame
/// and corner radius so the selection keeps the system's shape.
///
/// It also tells its cell's content whether the pointer is over the row
/// (`SidebarCellState.isRowHovered`), as AppKit judges it for the row's own hover controls,
/// such as a section's Show/Hide button. SwiftUI's `.onHover` covers only the cell's content,
/// which is smaller than the row.
final class SidebarRowView: NSTableRowView {
    var accentOverride: NSColor? {
        didSet { if accentOverride != oldValue { updateSelectionFill() } }
    }

    private let selectionFill = NSView()

    override var isSelected: Bool {
        didSet { updateSelectionFill() }
    }

    override var isEmphasized: Bool {
        didSet { updateSelectionFill() }
    }

    /// The Show/Hide button the outline view added to the row, if it's a group row.
    private weak var showHideButton: NSView?
    private var hoverTrackingArea: NSTrackingArea?
    private var isHovered = false {
        didSet { if isHovered != oldValue { cellState?.isRowHovered = isHovered } }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        selectionFill.wantsLayer = true
        selectionFill.isHidden = true
        // Added once: `.inVisibleRect` keeps it on the row's visible part as it moves and resizes.
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeInActiveApp, .inVisibleRect],
            owner: self
        )
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func didAddSubview(_ subview: NSView) {
        super.didAddSubview(subview)
        // AppKit adds its selection view when the row is first selected.
        if subview !== selectionFill { updateSelectionFill() }
        if AppKitIntrospection.isShowHideButton(subview) {
            showHideButton = subview
            updateHoverFromPointer()
        } else if let cell = subview as? SidebarCellView {
            // A reused cell takes this row's state.
            cell.state.isRowHovered = isHovered
        }
    }

    // MARK: Hover

    private var cellState: SidebarCellState? {
        (view(atColumn: 0) as? SidebarCellView)?.state
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateHoverFromPointer()
    }

    override func mouseEntered(with event: NSEvent) {
        guard let area = event.trackingArea, area === hoverTrackingArea else {
            super.mouseEntered(with: event)
            return
        }
        updateHover(atWindowLocation: event.locationInWindow)
    }

    // `NSEvent.trackingArea` is valid only for entered, exited and cursor-update events; reading
    // it on a mouse-moved event raises an exception, so a move can't be matched to its area.
    // Updating the hover on every move is cheap and gives the same result.
    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        updateHover(atWindowLocation: event.locationInWindow)
    }

    override func mouseExited(with event: NSEvent) {
        guard let area = event.trackingArea, area === hoverTrackingArea else {
            super.mouseExited(with: event)
            return
        }
        isHovered = false
    }

    private func updateHoverFromPointer() {
        guard let window else {
            isHovered = false
            return
        }
        updateHover(atWindowLocation: window.mouseLocationOutsideOfEventStream)
    }

    /// The row reaches past its Show/Hide button to the sidebar's edge, but AppKit hides the
    /// button there, so that trailing strip counts as outside the row.
    func updateHover(atWindowLocation windowLocation: NSPoint) {
        let location = convert(windowLocation, from: nil)
        let maxX = showHideButton?.frame.maxX ?? bounds.maxX
        isHovered = bounds.contains(location) && location.x <= maxX
    }

    override func layout() {
        super.layout()
        updateSelectionFill()
    }

    private var systemSelectionView: NSVisualEffectView? {
        AppKitIntrospection.sourceListSelectionView(in: self)
    }

    private func updateSelectionFill() {
        guard let systemSelectionView else {
            selectionFill.isHidden = true
            return
        }
        let drawsAccent = accentOverride != nil && isSelected && isEmphasized
        if systemSelectionView.isHidden != drawsAccent {
            systemSelectionView.isHidden = drawsAccent
        }
        selectionFill.isHidden = !drawsAccent
        guard drawsAccent, let accentOverride, let layer = selectionFill.layer else { return }

        selectionFill.frame = systemSelectionView.frame
        layer.cornerRadius = systemSelectionView.layer?.cornerRadius ?? 8
        layer.cornerCurve = systemSelectionView.layer?.cornerCurve ?? .continuous
        layer.backgroundColor = accentOverride.cgColor
        // Directly above AppKit's selection view, so it's under the row's content.
        if let index = subviews.firstIndex(of: systemSelectionView),
           subviews.firstIndex(of: selectionFill) != index + 1 {
            addSubview(selectionFill, positioned: .above, relativeTo: systemSelectionView)
        }
    }
}
