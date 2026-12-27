import AppKit
import SwiftUI

struct OverflowMenuItem {
    let title: String
    var systemImage: String?
    /// An image to show instead of `systemImage`, such as a template logo from the asset catalog.
    var image: NSImage? = nil
    /// Keeps the image showing on macOS 27 and later, where AppKit hides most menu item images.
    var alwaysShowsImage: Bool = false
    /// Shows a checkmark beside the item.
    var isChecked: Bool = false
    /// Items shown in a submenu; an item with a submenu ignores `action`.
    var submenu: [OverflowMenuItem] = []
    var isEnabled: Bool = true
    /// Indents the item, e.g. to show a tree of destinations in a flat menu.
    var indentationLevel: Int = 0
    var isSeparator: Bool = false
    /// A heading over the items that follow it, which can't be chosen.
    var isHeader: Bool = false
    let action: () -> Void

    static func submenu(_ title: String, systemImage: String? = nil, items: [OverflowMenuItem]) -> OverflowMenuItem {
        OverflowMenuItem(title: title, systemImage: systemImage, submenu: items, action: {})
    }

    static var separator: OverflowMenuItem {
        OverflowMenuItem(title: "", isSeparator: true, action: {})
    }

    static func header(_ title: String) -> OverflowMenuItem {
        OverflowMenuItem(title: title, isHeader: true, action: {})
    }
}

/// A borderless "…" button that drops an `NSMenu`.
struct OverflowMenuButton: View {
    let items: [OverflowMenuItem]
    var help: String = "More"
    /// Called when the menu opens or closes, e.g. to keep a hover-revealed button visible.
    var onMenuOpenChange: (Bool) -> Void = { _ in }

    var body: some View {
        NSMenuButton(items: items, help: help, onMenuOpenChange: onMenuOpenChange) {
            Image(systemName: "ellipsis")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 20, height: 20)
                .contentShape(Rectangle())
        }
    }
}

/// A borderless button that drops an `NSMenu`. SwiftUI's `Menu` ignores custom button styles, so
/// this presents the menu itself to keep `SubtleIconButtonStyle`'s hover/pressed highlight, and
/// holds the highlight while the menu is open.
struct NSMenuButton<Label: View>: View {
    let items: [OverflowMenuItem]
    let help: String
    /// Shown in place of the system `help` tooltip when set.
    var tooltip: Tooltip? = nil
    /// The side of the button the menu opens from; `.top` suits controls at the bottom of a window.
    var menuEdge: VerticalEdge = .bottom
    var onMenuOpenChange: (Bool) -> Void = { _ in }
    @ViewBuilder let label: () -> Label

    @State private var isMenuOpen: Bool = false
    @State private var menuPresenter = NSMenuPresenter()

    var body: some View {
        Button {
            presentMenu()
        } label: {
            label()
        }
        .buttonStyle(SubtleIconButtonStyle(isActive: isMenuOpen))
        .background(MenuAnchorView(anchor: menuPresenter.anchor))
        .fixedSize()
        .modifier(MenuButtonTooltip(help: help, tooltip: tooltip))
        .accessibilityLabel(help)
    }

    private func presentMenu() {
        menuPresenter.present(items, from: menuEdge) { isOpen in
            isMenuOpen = isOpen
            onMenuOpenChange(isOpen)
        }
    }
}

private struct MenuButtonTooltip: ViewModifier {
    let help: String
    let tooltip: Tooltip?

    func body(content: Content) -> some View {
        if let tooltip {
            content.tooltip(tooltip.title, description: tooltip.description, shortcutAside: tooltip.shortcutAside)
        } else {
            content.help(help)
        }
    }
}

/// Pops an `NSMenu` from the view behind `anchor`, so a button of any style can drop a native menu
/// without being wrapped in SwiftUI's `Menu`. Attach `MenuAnchorView(anchor: presenter.anchor)` as
/// the button's background.
final class NSMenuPresenter {
    let anchor = MenuAnchor()
    private let controller = OverflowMenuController()

    /// - Parameter edge: The side of the anchor the menu opens from; `.top` suits controls at the
    ///   bottom of a window.
    func present(
        _ items: [OverflowMenuItem],
        from edge: VerticalEdge = .bottom,
        onOpenChange: @escaping (Bool) -> Void = { _ in }
    ) {
        guard let anchorView = anchor.view else { return }

        controller.openStateChanged = onOpenChange

        let menu = NSMenu()
        controller.populate(menu, with: items)
        menu.delegate = controller

        // `popUp` places the menu's top-left corner, so opening upward also clears the menu's height.
        let bounds = anchorView.bounds
        let gap: CGFloat = 4
        let y: CGFloat
        switch (edge, anchorView.isFlipped) {
        case (.bottom, true): y = bounds.maxY + gap
        case (.bottom, false): y = bounds.minY - gap
        case (.top, true): y = bounds.minY - gap - menu.size.height
        case (.top, false): y = bounds.maxY + gap + menu.size.height
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: y), in: anchorView)
    }
}

/// Fills `NSMenu`s from `OverflowMenuItem`s and runs their actions. Keep it alive while the menu
/// is showing; menu items only hold it weakly as their target.
final class OverflowMenuController: NSObject, NSMenuDelegate {
    private var actions: [() -> Void] = []
    var openStateChanged: (Bool) -> Void = { _ in }

    /// Replaces the menu's items, numbering every action across submenus by its index in `actions`.
    func populate(_ menu: NSMenu, with items: [OverflowMenuItem]) {
        actions = []
        menu.removeAllItems()
        addItems(items, to: menu)
    }

    private func addItems(_ items: [OverflowMenuItem], to menu: NSMenu) {
        menu.autoenablesItems = false
        for item in items {
            if item.isSeparator {
                menu.addItem(.separator())
                continue
            }
            if item.isHeader {
                menu.addItem(.sectionHeader(title: item.title))
                continue
            }
            let menuItem = NSMenuItem(title: item.title, action: nil, keyEquivalent: "")
            if item.submenu.isEmpty {
                menuItem.action = #selector(performItem(_:))
                menuItem.target = self
                menuItem.tag = actions.count
                actions.append(item.action)
            } else {
                let submenu = NSMenu()
                addItems(item.submenu, to: submenu)
                menuItem.submenu = submenu
            }
            menuItem.isEnabled = item.isEnabled
            menuItem.indentationLevel = item.indentationLevel
            menuItem.state = item.isChecked ? .on : .off
            if let image = item.image {
                menuItem.image = image
            } else if let systemImage = item.systemImage {
                menuItem.image = NSImage(systemSymbolName: systemImage, accessibilityDescription: nil)
            }
            if item.alwaysShowsImage, #available(macOS 27.0, *) {
                menuItem.preferredImageVisibility = .visible
            }
            menu.addItem(menuItem)
        }
    }

    @objc func performItem(_ sender: NSMenuItem) {
        guard actions.indices.contains(sender.tag) else { return }
        actions[sender.tag]()
    }

    func menuWillOpen(_ menu: NSMenu) {
        openStateChanged(true)
    }

    func menuDidClose(_ menu: NSMenu) {
        openStateChanged(false)
    }
}
