import AppKit
import Testing
@testable import Relay

@MainActor
struct TooltipTimingTests {
    @Test func waitsTheFullDelayWhenNoTooltipHidRecently() {
        #expect(TooltipTiming.delay(sinceLastHide: nil) == 1.0)
        #expect(TooltipTiming.delay(sinceLastHide: 2) == 1.0)
    }

    @Test func showsImmediatelyJustAfterAnotherTooltipHid() {
        #expect(TooltipTiming.delay(sinceLastHide: 0.1) == 0)
    }
}

@MainActor
struct TooltipPlacementTests {
    private let window = CGRect(x: 100, y: 100, width: 800, height: 600)
    private let tooltip = CGSize(width: 200, height: 30)

    @Test func placesTooltipAboveTheTokenByDefault() {
        let anchor = CGRect(x: 400, y: 350, width: 80, height: 18)
        let origin = TooltipPlacement.origin(
            anchor: anchor,
            tooltipSize: tooltip,
            within: window
        )

        #expect(origin.x == 340)
        #expect(origin.y == anchor.maxY + TooltipPlacement.gap)
    }

    @Test func fallsBelowWhenAboveWouldCrossTheTopWindowEdge() {
        let anchor = CGRect(x: 400, y: 670, width: 80, height: 18)
        let origin = TooltipPlacement.origin(
            anchor: anchor,
            tooltipSize: tooltip,
            within: window
        )

        #expect(origin.y == anchor.minY - TooltipPlacement.gap - tooltip.height)
    }

    @Test func clampsHorizontallyWithinWindowMargins() {
        let leftAnchor = CGRect(x: 101, y: 350, width: 10, height: 18)
        let rightAnchor = CGRect(x: 895, y: 350, width: 10, height: 18)

        let left = TooltipPlacement.origin(
            anchor: leftAnchor,
            tooltipSize: tooltip,
            within: window
        )
        let right = TooltipPlacement.origin(
            anchor: rightAnchor,
            tooltipSize: tooltip,
            within: window
        )

        #expect(left.x == window.minX + TooltipPlacement.margin)
        #expect(right.x == window.maxX - TooltipPlacement.margin - tooltip.width)
    }

    @Test func keepsOriginStableInANarrowWindow() {
        let narrowWindow = CGRect(x: 50, y: 50, width: 120, height: 100)
        let oversizedTooltip = CGSize(width: 200, height: 30)
        let anchor = CGRect(x: 90, y: 125, width: 30, height: 12)
        let origin = TooltipPlacement.origin(
            anchor: anchor,
            tooltipSize: oversizedTooltip,
            within: narrowWindow
        )

        #expect(origin.x == narrowWindow.minX + TooltipPlacement.margin)
        #expect(origin.y >= narrowWindow.minY + TooltipPlacement.margin)
    }
}

struct VariableTooltipHoverBridgeTests {
    @MainActor
    @Test func nativeTextFieldHoverShowsAndClearsTooltipImmediately() {
        let window = NSWindow(
            contentRect: CGRect(x: 100, y: 100, width: 400, height: 120),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        let root = NSView(frame: CGRect(x: 0, y: 0, width: 400, height: 120))
        window.contentView = root

        let textField = NSTextField(frame: CGRect(x: 20, y: 45, width: 300, height: 24))
        textField.stringValue = "{{host}}"
        textField.font = .systemFont(ofSize: 13)
        root.addSubview(textField)

        let presenter = VariableTooltipPresenter()
        let resolver = VariableResolver(
            workspaceVariables: [KeyValuePair(key: "host", value: "example.com")],
            globalVariables: []
        )
        let tracker = VariableHoverTrackingNSView(
            text: textField.stringValue,
            resolver: resolver,
            presenter: presenter
        )
        tracker.frame = textField.frame
        root.addSubview(tracker)
        root.layoutSubtreeIfNeeded()

        let drawingRect = textField.cell?.drawingRect(forBounds: textField.bounds) ?? textField.bounds
        let tokenPoint = NSPoint(
            x: textField.frame.minX + drawingRect.minX + 4,
            y: textField.frame.minY + drawingRect.midY
        )
        tracker.processMouseMovement(at: tokenPoint, in: window)
        #expect(presenter.isVisible)

        let literalPoint = NSPoint(x: textField.frame.maxX - 8, y: textField.frame.midY)
        tracker.processMouseMovement(at: literalPoint, in: window)
        #expect(!presenter.isVisible)
    }

    /// Toolbar items, like the URL bar, live in the titlebar rather than under the window's
    /// content view.
    @MainActor
    @Test func textFieldOutsideTheContentViewShowsTooltip() throws {
        let window = NSWindow(
            contentRect: CGRect(x: 100, y: 100, width: 400, height: 120),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.contentView = NSView(frame: CGRect(x: 0, y: 0, width: 400, height: 120))

        let accessoryView = NSView(frame: CGRect(x: 0, y: 0, width: 400, height: 40))
        let textField = NSTextField(frame: CGRect(x: 20, y: 8, width: 300, height: 24))
        textField.stringValue = "{{host}}"
        textField.font = .systemFont(ofSize: 13)
        accessoryView.addSubview(textField)

        let presenter = VariableTooltipPresenter()
        let resolver = VariableResolver(
            workspaceVariables: [KeyValuePair(key: "host", value: "example.com")],
            globalVariables: []
        )
        let tracker = VariableHoverTrackingNSView(text: textField.stringValue, resolver: resolver, presenter: presenter)
        tracker.frame = textField.frame
        accessoryView.addSubview(tracker)

        let accessory = NSTitlebarAccessoryViewController()
        accessory.view = accessoryView
        accessory.layoutAttribute = .bottom
        window.addTitlebarAccessoryViewController(accessory)
        window.layoutIfNeeded()

        let contentView = try #require(window.contentView)
        #expect(!textField.isDescendant(of: contentView))

        let drawingRect = textField.cell?.drawingRect(forBounds: textField.bounds) ?? textField.bounds
        let tokenPoint = textField.convert(NSPoint(x: drawingRect.minX + 4, y: drawingRect.midY), to: nil)
        tracker.processMouseMovement(at: tokenPoint, in: window)
        #expect(presenter.isVisible)
        presenter.dismiss()
    }
}
