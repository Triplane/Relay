import AppKit

/// The inline rename field laid over a sidebar row's title. A bezeled field draws a translucent
/// fill that lets the row's selection show through, so this draws its own opaque, text-field-style
/// background and hosts a borderless field vertically centred inside it.
final class SidebarRenameField: NSView {
    static let height: CGFloat = 22
    private static let cornerRadius: CGFloat = 5
    private static let horizontalInset: CGFloat = 4

    let textField: NSTextField

    init(text: String, placeholder: String?) {
        textField = NSTextField(string: text)
        super.init(frame: NSRect(x: 0, y: 0, width: 100, height: Self.height))
        textField.font = .systemFont(ofSize: NSFont.systemFontSize)
        textField.placeholderString = placeholder
        textField.isBezeled = false
        textField.isBordered = false
        textField.drawsBackground = false
        textField.focusRingType = .none
        textField.lineBreakMode = .byTruncatingTail
        textField.cell?.isScrollable = true
        textField.cell?.wraps = false
        // Typing undo stays inside the field instead of joining the document's undo stack.
        textField.cell?.allowsUndo = false
        textField.translatesAutoresizingMaskIntoConstraints = false
        addSubview(textField)
        NSLayoutConstraint.activate([
            textField.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.horizontalInset),
            textField.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Self.horizontalInset),
            textField.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        resetBackgroundStyle()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// NSTableCellView forwards a selected row's emphasized style to its controls, which would
    /// draw the text in the selection's contrasting colour.
    func resetBackgroundStyle() {
        textField.cell?.backgroundStyle = .normal
    }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(
            roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5),
            xRadius: Self.cornerRadius,
            yRadius: Self.cornerRadius
        )
        NSColor.textBackgroundColor.setFill()
        path.fill()
        NSColor.separatorColor.setStroke()
        path.lineWidth = 1
        path.stroke()
    }
}
