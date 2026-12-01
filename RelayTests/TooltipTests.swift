import AppKit
import SwiftUI
import Testing
@testable import Relay

struct TooltipPresenterTests {
    @MainActor
    @Test func showsAPanelSizedToItsContent() throws {
        let window = NSWindow(
            contentRect: CGRect(x: 200, y: 200, width: 400, height: 300),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        let presenter = TooltipPresenter()
        let owner = UUID()
        presenter.show(
            Tooltip(title: "Copy Response", description: "Copies the body.", shortcutAside: "⌘C"),
            anchorScreenRect: CGRect(x: 300, y: 300, width: 32, height: 32),
            in: window,
            appearance: NSAppearance(named: .aqua)!,
            owner: owner
        )

        let panel = try #require(window.childWindows?.first)
        let content = try #require(panel.contentView?.subviews.first)
        #expect(presenter.isShowing(owner: owner))
        #expect(panel.frame.height > 30)
        #expect(content.frame.size == panel.frame.size)

        presenter.dismiss(owner: owner)
        #expect(!presenter.isVisible)
        #expect(window.childWindows?.isEmpty ?? true)
    }

    @MainActor
    @Test func trackerWatchesForHoverFromCreation() {
        let tracker = TooltipTrackingNSView(tooltip: Tooltip(title: "Save Response"))
        #expect(tracker.trackingAreas.contains { $0.options.contains(.mouseEnteredAndExited) })
    }
}
