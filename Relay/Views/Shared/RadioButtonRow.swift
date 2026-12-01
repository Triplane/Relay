import AppKit
import SwiftUI

/// A row of native radio buttons with adjustable spacing; SwiftUI's horizontal radio group packs
/// them at a fixed gap. The buttons share a superview and action, so AppKit treats them as one
/// group, arrow keys included.
struct RadioButtonRow<Option: Hashable>: NSViewRepresentable {
    @Binding var selection: Option
    let options: [Option]
    let label: (Option) -> String
    let accessibilityLabel: String
    var spacing: CGFloat = 14

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> NSStackView {
        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.alignment = .firstBaseline
        stack.setAccessibilityElement(true)
        stack.setAccessibilityRole(.radioGroup)
        return stack
    }

    func updateNSView(_ stack: NSStackView, context: Context) {
        let coordinator = context.coordinator
        coordinator.options = options
        coordinator.select = { selection = $0 }

        stack.spacing = spacing
        stack.setAccessibilityLabel(accessibilityLabel)

        let titles = options.map(label)
        if (stack.arrangedSubviews as? [NSButton])?.map(\.title) != titles {
            stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
            for (index, title) in titles.enumerated() {
                let button = NSButton(radioButtonWithTitle: title, target: coordinator, action: #selector(Coordinator.choose(_:)))
                button.tag = index
                stack.addArrangedSubview(button)
            }
        }

        // `.tint` doesn't reach AppKit, so the theme's accent is applied as the bezel color (nil
        // keeps the system accent).
        let accent = context.environment.theme.accentOverride
        for case let button as NSButton in stack.arrangedSubviews {
            button.state = options[button.tag] == selection ? .on : .off
            button.isEnabled = context.environment.isEnabled
            if button.bezelColor != accent { button.bezelColor = accent }
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSStackView, context: Context) -> CGSize? {
        nsView.fittingSize
    }

    final class Coordinator: NSObject {
        var options: [Option] = []
        var select: (Option) -> Void = { _ in }

        @objc func choose(_ sender: NSButton) {
            guard options.indices.contains(sender.tag) else { return }
            select(options[sender.tag])
        }
    }
}
