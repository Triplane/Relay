import AppKit
import Testing
@testable import Relay

/// The window chrome Relay adjusts in AppKit's own view hierarchy: toolbar glass, which the window
/// theme tints, and a source list's Show/Hide button, which section headers keep in step with.
@MainActor
struct WindowChromeTests {
    private func runLoop(for seconds: TimeInterval = 0.3) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    // MARK: Toolbar glass

    private final class ToolbarItems: NSObject, NSToolbarDelegate {
        static let all: [NSToolbarItem.Identifier] = ["one", "two", "three"].map { NSToolbarItem.Identifier($0) }

        func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
            let item = NSToolbarItem(itemIdentifier: identifier)
            item.view = NSButton(title: identifier.rawValue, target: nil, action: nil)
            return item
        }

        func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { Array(Self.all.prefix(2)) }
        func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { Self.all }
    }

    /// A window with a two-item toolbar and the theme applier in its content, on screen so it lays
    /// out and displays as a main window does.
    private func makeWindow() -> (NSWindow, NSToolbar, WindowThemeApplierView, ToolbarItems) {
        let window = NSWindow(
            contentRect: NSRect(x: 120, y: 120, width: 640, height: 320),
            styleMask: [.titled, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        let items = ToolbarItems()
        let toolbar = NSToolbar(identifier: "relay-tests-\(UUID().uuidString)")
        toolbar.delegate = items
        window.toolbar = toolbar
        let applier = WindowThemeApplierView(frame: window.contentView!.bounds)
        applier.autoresizingMask = [.width, .height]
        window.contentView!.addSubview(applier)
        window.orderFront(nil)
        runLoop()
        return (window, toolbar, applier, items)
    }

    private func glassTints(in window: NSWindow) -> [NSColor?] {
        AppKitIntrospection.toolbarGlassViews(in: window).map(\.tintColor)
    }

    @Test func toolbarGlassFollowsTheThemeAsTheToolbarChanges() throws {
        let (window, toolbar, applier, _) = makeWindow()
        defer { window.close() }
        try #require(!AppKitIntrospection.toolbarGlassViews(in: window).isEmpty)

        applier.glassTint = .systemRed
        #expect(glassTints(in: window).allSatisfy { $0 == .systemRed })

        let tintedDirectly = AppKitIntrospection.toolbarGlassViews(in: window)

        // The toolbar makes glass views when it next lays out, after a new item...
        toolbar.insertItem(withItemIdentifier: ToolbarItems.all[2], at: 2)
        runLoop()
        #expect(glassTints(in: window).allSatisfy { $0 == .systemRed })

        // ...and when narrowing the window regroups the items and widening it brings them back.
        window.setContentSize(NSSize(width: 200, height: 320))
        runLoop()
        window.setContentSize(NSSize(width: 640, height: 320))
        runLoop()
        #expect(glassTints(in: window).allSatisfy { $0 == .systemRed })
        // Some of them are new, so they were tinted after the toolbar laid out.
        #expect(AppKitIntrospection.toolbarGlassViews(in: window).contains { glass in !tintedDirectly.contains { $0 === glass } })

        applier.glassTint = .systemBlue
        #expect(glassTints(in: window).allSatisfy { $0 == .systemBlue })

        applier.glassTint = nil
        #expect(glassTints(in: window).allSatisfy { $0 == nil })
    }

    /// Glass the system tinted, such as a prominent button's, keeps its tint.
    @Test func toolbarGlassTintedBySomethingElseIsLeftAlone() throws {
        let (window, _, applier, _) = makeWindow()
        defer { window.close() }
        let glass = try #require(AppKitIntrospection.toolbarGlassViews(in: window).first)
        glass.tintColor = .systemGreen

        applier.glassTint = .systemRed
        #expect(glass.tintColor == .systemGreen)
        applier.glassTint = nil
        #expect(glass.tintColor == .systemGreen)
    }

    // MARK: Sidebar rows

    private final class GroupedOutline: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate {
        let groups: [NSString] = ["Drafts", "History"]
        var rowViews: [SidebarRowView] = []

        func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
            item == nil ? groups.count : 1
        }

        func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
            guard let group = item as? NSString else { return groups[index] }
            return "\(group) item" as NSString
        }

        func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
            groups.contains(item as? NSString ?? "")
        }

        func outlineView(_ outlineView: NSOutlineView, isGroupItem item: Any) -> Bool {
            groups.contains(item as? NSString ?? "")
        }

        func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
            SidebarCellView()
        }

        func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
            let rowView = SidebarRowView()
            rowViews.append(rowView)
            return rowView
        }
    }

    /// A section header's accessory shows while the pointer is over its row, up to the Show/Hide
    /// button: AppKit hides the button over the strip past it, so that counts as outside the row.
    @Test func aGroupRowIsHoveredUpToItsShowHideButton() throws {
        let window = NSWindow(contentRect: NSRect(x: 120, y: 120, width: 300, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let outlineView = NSOutlineView()
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("column"))
        outlineView.addTableColumn(column)
        outlineView.outlineTableColumn = column
        outlineView.style = .sourceList
        outlineView.floatsGroupRows = false
        let source = GroupedOutline()
        outlineView.dataSource = source
        outlineView.delegate = source
        let scrollView = NSScrollView(frame: window.contentView!.bounds)
        scrollView.documentView = outlineView
        window.contentView!.addSubview(scrollView)
        window.orderFront(nil)
        outlineView.reloadData()
        runLoop(for: 0.1)

        let rowView = try #require(outlineView.rowView(atRow: 0, makeIfNecessary: false) as? SidebarRowView)
        let cell = try #require(rowView.view(atColumn: 0) as? SidebarCellView)
        let button = try #require(rowView.subviews.first(where: AppKitIntrospection.isShowHideButton))
        func hover(atX x: CGFloat) -> Bool {
            rowView.updateHover(atWindowLocation: rowView.convert(NSPoint(x: x, y: rowView.bounds.midY), to: nil))
            return cell.state.isRowHovered
        }

        #expect(hover(atX: 4))
        #expect(hover(atX: button.frame.maxX - 1))
        #expect(!hover(atX: button.frame.maxX + 1))
        #expect(!hover(atX: -4))
    }
}
