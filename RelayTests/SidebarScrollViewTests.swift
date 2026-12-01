import AppKit
import Testing
@testable import Relay

@MainActor
struct SidebarScrollViewTests {
    /// A scroll view reaching under a window's titlebar, as the sidebar's does, tall enough to scroll.
    private func makeScrollView() -> (scrollView: SidebarScrollView, window: NSWindow) {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 300, height: 400),
            styleMask: [.titled, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        let scrollView = SidebarScrollView(frame: window.contentView!.bounds)
        scrollView.documentView = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 2000))
        window.contentView!.addSubview(scrollView)
        return (scrollView, window)
    }

    /// The scroll view as a split view's sidebar column, below a top accessory of the given height.
    private func makeSidebar(barHeight: CGFloat) -> (scrollView: SidebarScrollView, bar: NSView, window: NSWindow) {
        let (scrollView, window) = makeScrollView()
        let sidebar = NSViewController()
        sidebar.view = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 400))
        scrollView.frame = sidebar.view.bounds
        scrollView.autoresizingMask = [.width, .height]
        sidebar.view.addSubview(scrollView)

        let accessory = NSSplitViewItemAccessoryViewController()
        let bar = AccessoryContainerView()
        bar.translatesAutoresizingMaskIntoConstraints = false
        let height = bar.heightAnchor.constraint(equalToConstant: barHeight)
        height.identifier = "height"
        height.isActive = true
        accessory.view = bar

        let item = NSSplitViewItem(sidebarWithViewController: sidebar)
        item.addTopAlignedAccessoryViewController(accessory)
        let detail = NSViewController()
        detail.view = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 400))
        let split = NSSplitViewController()
        split.addSplitViewItem(item)
        split.addSplitViewItem(NSSplitViewItem(viewController: detail))
        window.contentViewController = split
        window.setContentSize(NSSize(width: 700, height: 400))
        window.layoutIfNeeded()
        return (scrollView, bar, window)
    }

    private func setHeight(_ height: CGFloat, of bar: NSView, in window: NSWindow) {
        bar.constraints.first { $0.identifier == "height" }?.constant = height
        window.contentView?.needsLayout = true
        window.layoutIfNeeded()
    }

    /// How far the bar's bottom edge is below the scroll view's top, which the rows must clear.
    private func distanceBelowTop(of bar: NSView, in scrollView: SidebarScrollView) -> CGFloat {
        scrollView.convert(scrollView.bounds, to: nil).maxY - bar.convert(bar.bounds, to: nil).minY
    }

    @Test func topInsetClearsTheToolbarWithoutABar() {
        let (scrollView, window) = makeScrollView()
        #expect(scrollView.contentInsets.top == window.frame.height - window.contentLayoutRect.maxY)
    }

    @Test func topInsetClearsTheToolbarAndTheBarBelowIt() {
        let (scrollView, bar, window) = makeSidebar(barHeight: 34)
        let inset = scrollView.contentInsets.top
        #expect(inset >= 34)
        #expect(inset == distanceBelowTop(of: bar, in: scrollView))

        // The file issues banner appearing makes the bar taller.
        setHeight(84, of: bar, in: window)
        #expect(scrollView.contentInsets.top == inset + 50)
        #expect(scrollView.contentInsets.top == distanceBelowTop(of: bar, in: scrollView))
    }

    @Test func aListAtTheTopStaysThereWhenTheBarGrows() {
        let (scrollView, bar, window) = makeSidebar(barHeight: 34)
        let atTop = -scrollView.contentInsets.top
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: atTop))
        scrollView.reflectScrolledClipView(scrollView.contentView)

        setHeight(84, of: bar, in: window)

        #expect(scrollView.contentInsets.top > -atTop)
        #expect(scrollView.contentView.bounds.origin.y == -scrollView.contentInsets.top)
    }

    /// Hiding the scroll view itself makes the toolbar's glass buttons flash.
    @Test func hidingTheListLeavesTheScrollViewShowingAndTakesNoHits() {
        let (scrollView, _) = makeScrollView()
        let point = NSPoint(x: scrollView.frame.midX, y: scrollView.frame.midY)
        #expect(scrollView.hitTest(point) != nil)

        scrollView.isListHidden = true

        #expect(!scrollView.isHidden)
        #expect(scrollView.documentView?.isHidden == true)
        #expect(scrollView.hitTest(point) == nil)
    }

    @Test func aHiddenListComesBackWhereItWas() {
        let (scrollView, _) = makeScrollView()
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: 500))
        scrollView.reflectScrolledClipView(scrollView.contentView)

        scrollView.isListHidden = true
        scrollView.isListHidden = false

        #expect(scrollView.contentView.bounds.origin.y == 500)
        #expect(scrollView.documentView?.isHidden == false)
        #expect(scrollView.hasVerticalScroller)
    }
}
