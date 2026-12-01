import AppKit
import SwiftUI

/// A small icon-only copy button in the subtle style that shows a green checkmark after copying.
struct CopyIconButton: View {
    let label: String
    var description: String? = nil
    /// The text to copy, read when the button is clicked.
    let text: () -> String

    @State private var confirmation = CheckmarkConfirmation()

    var body: some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text(), forType: .string)
            confirmation.trigger()
        } label: {
            ConfirmableIcon(systemImage: "doc.on.doc", isConfirming: confirmation.isShowing)
                .font(.system(size: 12))
                .frame(width: 26, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(SubtleIconButtonStyle())
        .tooltip(label, description: description)
        .accessibilityLabel(label)
    }
}
