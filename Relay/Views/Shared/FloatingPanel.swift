import AppKit

/// A borderless, non-activating panel shown above a window as its child: the tooltips', the
/// variable previews' and the completion lists'. It never becomes key, so the window under it
/// keeps focus, and it moves with that window.
@MainActor
class FloatingPanel: NSPanel {
    /// The panel's background: a behind-window material clipped to a rounded rectangle.
    let effectView = NSVisualEffectView()
    /// An opaque color laid over the material, under the content, when `show` is given one, such
    /// as the main window theme's background. Rounded with a layer corner radius, which clips a
    /// within-window layer as the mask image clips the material.
    private let backgroundFill = NSView()
    private var fillColor: NSColor?

    /// The level to keep once attached; nil keeps the parent's. Attaching a child window resets its
    /// level to its parent's, so this is applied again after each attach.
    private let attachedLevel: NSWindow.Level?
    /// Bumped by every show and hide, so a fade that finishes after the panel was shown again
    /// doesn't take it down.
    private var generation = 0

    /// - Parameters:
    ///   - ignoresMouseEvents: True for tooltips, which clicks pass straight through.
    ///   - level: The level above other windows, or nil for the parent's.
    ///   - createsWindowLazily: Defers the window device until first shown, for panels that are
    ///     made for every field but rarely shown.
    init(
        material: NSVisualEffectView.Material,
        cornerRadius: CGFloat,
        ignoresMouseEvents: Bool = true,
        hidesOnDeactivate: Bool = true,
        level: NSWindow.Level? = nil,
        createsWindowLazily: Bool = false
    ) {
        attachedLevel = level
        super.init(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: createsWindowLazily
        )
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        self.ignoresMouseEvents = ignoresMouseEvents
        self.hidesOnDeactivate = hidesOnDeactivate
        isReleasedWhenClosed = false
        becomesKeyOnlyIfNeeded = true
        collectionBehavior = [.transient, .ignoresCycle]

        effectView.material = material
        effectView.blendingMode = .behindWindow
        effectView.state = .active
        // A mask image, rather than a layer corner radius, also shapes the window shadow.
        effectView.maskImage = .roundedMask(radius: cornerRadius)
        contentView = effectView

        backgroundFill.wantsLayer = true
        backgroundFill.layer?.cornerRadius = cornerRadius
        backgroundFill.autoresizingMask = [.width, .height]
        backgroundFill.isHidden = true
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// Places the panel at `frame` (screen coordinates) over `window` and orders it in as the
    /// window's child. `content`, when given, replaces what the effect view holds and fills it,
    /// over `background` when that's given (nil shows the material alone).
    func show(
        frame: CGRect,
        over window: NSWindow,
        appearance: NSAppearance,
        background: NSColor? = nil,
        content: NSView? = nil
    ) {
        generation += 1
        alphaValue = 1
        follow(appearance)
        setFrame(frame, display: false)
        if let content {
            // Sized after the panel so autoresizing doesn't grow them from the previous frame.
            backgroundFill.frame = effectView.bounds
            content.frame = effectView.bounds
            content.autoresizingMask = [.width, .height]
            effectView.subviews = [backgroundFill, content]
            fill(with: background)
        }
        display()
        invalidateShadow()
        // Attached last: adding a child window orders it in, which would otherwise briefly show
        // the previous frame and content.
        if parent !== window {
            parent?.removeChildWindow(self)
            window.addChildWindow(self, ordered: .above)
            if let attachedLevel { level = attachedLevel }
        }
        orderFront(nil)
    }

    /// Takes the panel down and detaches it from its window, at once or after a short fade.
    func hide(animated: Bool = false) {
        generation += 1
        guard animated, isVisible else {
            finishHiding()
            return
        }
        let hidingGeneration = generation
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.15
            animator().alphaValue = 0
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.generation == hidingGeneration else { return }
                self.finishHiding()
            }
        }
    }

    /// Matches the panel to the view it belongs to, as that view's appearance changes.
    func follow(_ appearance: NSAppearance) {
        self.appearance = appearance
        fill(with: fillColor)
    }

    /// Lays `color` over the material, or shows the material alone for nil.
    func fill(with color: NSColor?) {
        fillColor = color
        backgroundFill.isHidden = color == nil
        guard let color else { return }
        // Resolved in the panel's appearance, since a layer's CGColor doesn't follow it.
        var resolved = color.cgColor
        effectiveAppearance.performAsCurrentDrawingAppearance { resolved = color.cgColor }
        backgroundFill.layer?.backgroundColor = resolved
    }

    private func finishHiding() {
        orderOut(nil)
        parent?.removeChildWindow(self)
        alphaValue = 1
    }
}

extension NSImage {
    /// A stretchable rounded-rect mask for a behind-window `NSVisualEffectView`. A layer
    /// corner radius doesn't clip behind-window blending, which the window server
    /// composites over the view's whole rectangle, so the corners show through square.
    static func roundedMask(radius: CGFloat) -> NSImage {
        let edge = radius * 2 + 1
        let image = NSImage(size: NSSize(width: edge, height: edge), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }
}

/// A transparent view that reports the pointer entering, moving over and leaving it, for a
/// tooltip laid behind or over a SwiftUI view. It never takes clicks (`hitTest` is nil), and its
/// tracking area follows its visible rect, so it never needs replacing. Hover ends when the window
/// resigns key or closes, or the view moves to another window.
///
/// Subclasses override the `hover…` methods. While hovering, events matching `monitoredEvents` in
/// this view's window are passed to `hoverObserved(_:)` before they're dispatched.
@MainActor
class HoverTracker: NSView {
    private(set) var isHovering = false
    private let monitoredEvents: NSEvent.EventTypeMask
    private let tracksMovement: Bool
    private var eventMonitor: Any?
    private var windowObservers: [NSObjectProtocol] = []

    /// - Parameters:
    ///   - activation: When the tracking area is live, `.activeInKeyWindow` or `.activeInActiveApp`.
    ///   - tracksMovement: Reports moves with `hoverMoved(to:)`, and entries and exits during a drag.
    ///   - monitoredEvents: Local events to observe while hovering.
    init(
        activation: NSTrackingArea.Options = .activeInKeyWindow,
        tracksMovement: Bool = false,
        monitoredEvents: NSEvent.EventTypeMask = []
    ) {
        self.tracksMovement = tracksMovement
        self.monitoredEvents = monitoredEvents
        super.init(frame: .zero)
        var options: NSTrackingArea.Options = [activation, .inVisibleRect, .mouseEnteredAndExited]
        if tracksMovement { options.formUnion([.mouseMoved, .enabledDuringMouseDrag]) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: options, owner: self, userInfo: nil))
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    isolated deinit {
        removeEventMonitor()
        removeWindowObservers()
    }

    // MARK: Overridable

    /// The pointer entered the view, at a point in window coordinates.
    func hoverBegan(at windowPoint: NSPoint) {}
    /// The pointer moved within the view, to a point in window coordinates.
    func hoverMoved(to windowPoint: NSPoint) {}
    /// The pointer left, the window resigned key or closed, or the view moved windows.
    func hoverEnded() {}
    /// A monitored event in this view's window, while hovering.
    func hoverObserved(_ event: NSEvent) {}

    // MARK: Tracking

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        endHover()
        removeWindowObservers()
        guard let window else { return }
        if tracksMovement {
            window.acceptsMouseMovedEvents = true
        }
        let center = NotificationCenter.default
        windowObservers = [NSWindow.didResignKeyNotification, NSWindow.willCloseNotification].map { name in
            center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.endHover() }
            }
        }
    }

    override func mouseEntered(with event: NSEvent) {
        beginHover(at: event.locationInWindow)
    }

    override func mouseMoved(with event: NSEvent) {
        guard tracksMovement else { return }
        guard isHovering else {
            beginHover(at: event.locationInWindow)
            return
        }
        hoverMoved(to: event.locationInWindow)
    }

    override func mouseExited(with event: NSEvent) {
        endHover()
    }

    /// Ends hovering as if the pointer had left; it begins again when the pointer next enters.
    func endHover() {
        isHovering = false
        removeEventMonitor()
        hoverEnded()
    }

    private func beginHover(at windowPoint: NSPoint) {
        isHovering = true
        installEventMonitor()
        hoverBegan(at: windowPoint)
    }

    private func installEventMonitor() {
        guard eventMonitor == nil, !monitoredEvents.isEmpty else { return }
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: monitoredEvents) { [weak self] event in
            if let self, let window = self.window, event.window === window {
                self.hoverObserved(event)
            }
            return event
        }
    }

    private func removeEventMonitor() {
        if let eventMonitor {
            NSEvent.removeMonitor(eventMonitor)
            self.eventMonitor = nil
        }
    }

    private func removeWindowObservers() {
        windowObservers.forEach(NotificationCenter.default.removeObserver)
        windowObservers.removeAll()
    }
}
