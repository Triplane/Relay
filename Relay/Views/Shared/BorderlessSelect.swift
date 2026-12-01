import AppKit
import SwiftUI

struct BorderlessSelectSection<Option: Hashable> {
    let title: String?
    let options: [Option]

    init(_ title: String? = nil, options: [Option]) {
        self.title = title
        self.options = options
    }
}

enum BorderlessSelectStyle {
    /// Plain secondary text that highlights on hover, for toolbars and panel headers.
    case subtle
    /// On a `.filled` `InsetTextField`'s background and at its height, for forms of filled fields.
    case filled
}

struct BorderlessSelect<Option: Hashable>: View {
    @Binding private var selection: Option
    @State private var isMenuOpen: Bool = false
    @State private var anchor = MenuAnchor()
    @State private var menuController = SelectMenuController()

    private let sections: [BorderlessSelectSection<Option>]
    private let title: (Option) -> String
    private let accessibilityLabel: String
    private let style: BorderlessSelectStyle
    /// Whether an option has a dot after its title, for one that has something set. When given, the
    /// button keeps room for the dot even while it's hidden, so it doesn't resize as the dot comes
    /// and goes.
    private let showsDot: ((Option) -> Bool)?
    /// Makes the button as wide as its widest option, so it doesn't resize as the selection changes.
    private let sizesToWidestOption: Bool
    /// A fixed width for the button, with the chevron at its trailing edge, instead of fitting its title.
    private let width: CGFloat?

    init(
        selection: Binding<Option>,
        options: [Option],
        accessibilityLabel: String,
        style: BorderlessSelectStyle = .subtle,
        showsDot: ((Option) -> Bool)? = nil,
        sizesToWidestOption: Bool = false,
        width: CGFloat? = nil,
        title: @escaping (Option) -> String
    ) {
        self.init(
            selection: selection,
            sections: [BorderlessSelectSection(options: options)],
            accessibilityLabel: accessibilityLabel,
            style: style,
            showsDot: showsDot,
            sizesToWidestOption: sizesToWidestOption,
            width: width,
            title: title
        )
    }

    init(
        selection: Binding<Option>,
        sections: [BorderlessSelectSection<Option>],
        accessibilityLabel: String,
        style: BorderlessSelectStyle = .subtle,
        showsDot: ((Option) -> Bool)? = nil,
        sizesToWidestOption: Bool = false,
        width: CGFloat? = nil,
        title: @escaping (Option) -> String
    ) {
        _selection = selection
        self.sections = sections
        self.accessibilityLabel = accessibilityLabel
        self.style = style
        self.showsDot = showsDot
        self.sizesToWidestOption = sizesToWidestOption
        self.width = width
        self.title = title
    }

    var body: some View {
        Button {
            presentMenu()
        } label: {
            HStack(spacing: 6) {
                ZStack(alignment: .leading) {
                    if sizesToWidestOption {
                        // Every title, invisibly, so the stack takes the widest one's width.
                        ForEach(Array(sections.flatMap(\.options).enumerated()), id: \.offset) { _, option in
                            Text(title(option))
                                .lineLimit(1)
                                .hidden()
                                .accessibilityHidden(true)
                        }
                    }

                    Text(title(selection))
                        .lineLimit(1)
                        // A filled select shows its value like a field does.
                        .foregroundStyle(style == .filled ? .primary : .secondary)
                }

                if let showsDot {
                    // The size of a request tab's dot badge.
                    Circle()
                        .fill(.secondary)
                        .frame(width: 7, height: 7)
                        .opacity(showsDot(selection) ? 1 : 0)
                }

                if width != nil {
                    Spacer(minLength: 0)
                }

                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .font(.system(size: 13))
            // Filled matches a filled InsetTextField: an 8pt inset and 28pt plus 4pt above and below.
            .padding(.horizontal, style == .filled ? 8 : 6)
            .frame(width: width, height: style == .filled ? 36 : 32)
            .contentShape(Rectangle())
        }
        .modifier(SelectButtonStyle(style: style, isActive: isMenuOpen))
        .background(MenuAnchorView(anchor: anchor))
        .fixedSize()
        .accessibilityLabel(accessibilityLabel)
    }

    private func presentMenu() {
        guard let anchorView = anchor.view else { return }
        let options = sections.flatMap(\.options)

        menuController.select = { index in
            guard options.indices.contains(index) else { return }
            selection = options[index]
        }
        menuController.openStateChanged = { isOpen in
            isMenuOpen = isOpen
        }

        let menu = NSMenu()
        menu.delegate = menuController
        var optionIndex = 0

        for (sectionIndex, section) in sections.enumerated() {
            if sectionIndex > 0 {
                menu.addItem(.separator())
            }

            if let sectionTitle = section.title {
                let header = NSMenuItem(
                    title: sectionTitle,
                    action: nil,
                    keyEquivalent: ""
                )
                header.isEnabled = false
                menu.addItem(header)
            }

            for option in section.options {
                // A menu item can't draw a view, so its dot is a medium black circle drawn as
                // text, not emoji: "•" is too small, "●" too big.
                let item = NSMenuItem(
                    title: showsDot?(option) == true ? "\(title(option)) \u{26AB}\u{FE0E}" : title(option),
                    action: #selector(SelectMenuController.selectItem(_:)),
                    keyEquivalent: ""
                )
                item.target = menuController
                item.tag = optionIndex
                item.state = option == selection ? .on : .off
                menu.addItem(item)
                optionIndex += 1
            }
        }

        // The menu drops from the bottom edge of the control, matching a pop-up button.
        let y = anchorView.isFlipped ? anchorView.bounds.maxY + 4 : anchorView.bounds.minY - 4
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: y), in: anchorView)
    }
}

private struct SelectButtonStyle: ViewModifier {
    let style: BorderlessSelectStyle
    let isActive: Bool

    func body(content: Content) -> some View {
        switch style {
        case .subtle:
            content.buttonStyle(SubtleIconButtonStyle(isActive: isActive))
        case .filled:
            // The fill alone: no hover or focus ring, even while the menu is open.
            content.buttonStyle(FilledButtonStyle(showsRings: false))
        }
    }
}

// MARK: - AppKit Menu Plumbing

private final class SelectMenuController: NSObject, NSMenuDelegate {
    var select: (Int) -> Void = { _ in }
    var openStateChanged: (Bool) -> Void = { _ in }

    @objc func selectItem(_ sender: NSMenuItem) {
        select(sender.tag)
    }

    func menuWillOpen(_ menu: NSMenu) {
        openStateChanged(true)
    }

    func menuDidClose(_ menu: NSMenu) {
        openStateChanged(false)
    }
}

/// Holds the backing view the menu is positioned against.
final class MenuAnchor {
    weak var view: NSView?
}

struct MenuAnchorView: NSViewRepresentable {
    let anchor: MenuAnchor

    func makeNSView(context: Context) -> NSView {
        let view = PassthroughView()
        anchor.view = view
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        anchor.view = nsView
    }

    /// Stays out of hit testing so it never intercepts the button's hover tracking.
    private final class PassthroughView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
