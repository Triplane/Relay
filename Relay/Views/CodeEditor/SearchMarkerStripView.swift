import AppKit

/// Marks where a code view's search matches are along its scroller, as Xcode and browsers do.
/// It's laid over the scroll view's trailing edge rather than drawn by the scroller, since an
/// overlay scroller fades out between scrolls. It never takes clicks, so they reach the scroller.
final class SearchMarkerStripView: NSView {
    /// Where the matches are, each a fraction of the document's height from the top.
    var positions: [CGFloat] = [] {
        didSet {
            guard positions != oldValue else { return }
            isHidden = positions.isEmpty
            needsDisplay = true
        }
    }

    static let markerHeight: CGFloat = 2
    /// The markers' inset from the strip's sides, so they sit within the scroller's track.
    static let horizontalInset: CGFloat = 3
    /// The color matches are highlighted with in the text.
    static let color = NSColor.findHighlightColor

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        isHidden = true
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func draw(_ dirtyRect: NSRect) {
        guard !positions.isEmpty else { return }
        Self.color.setFill()
        for y in Self.markerOrigins(for: positions, height: bounds.height) {
            NSRect(
                x: Self.horizontalInset,
                y: y,
                width: max(0, bounds.width - 2 * Self.horizontalInset),
                height: Self.markerHeight
            ).fill()
        }
    }

    /// Each marker's top edge for a strip `height` tall, one per whole point however many matches
    /// share it, so thousands of matches draw as a few hundred rectangles.
    static func markerOrigins(for positions: [CGFloat], height: CGFloat) -> [CGFloat] {
        let range = max(0, height - markerHeight)
        var origins: [CGFloat] = []
        var last: CGFloat = -1
        for position in positions {
            let y = (min(max(position, 0), 1) * range).rounded(.down)
            guard y != last else { continue }
            origins.append(y)
            last = y
        }
        return origins
    }
}
