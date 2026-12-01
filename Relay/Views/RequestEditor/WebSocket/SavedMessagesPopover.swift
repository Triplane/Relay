import SwiftUI

/// The messages saved on a WebSocket request, from the Messages tab's title button: one striped
/// row each, chosen with a click, with Rename, Duplicate, Move and Delete in its overflow menu, and
/// New Message in the bar along the bottom. Laid out like the Variables popover.
struct SavedMessagesPopover: View {
    struct Actions {
        let select: (UUID) -> Void
        let add: () -> Void
        let rename: (UUID, String) -> Void
        let duplicate: (UUID) -> Void
        /// Moves a message one place up (-1) or down (1).
        let move: (UUID, Int) -> Void
        let delete: (UUID) -> Void
    }

    let messages: [SavedMessage]
    let selectedId: UUID?
    let isEditable: Bool
    let actions: Actions

    @State private var renamingId: UUID?
    @State private var renameText = ""

    private static let iconWidth: CGFloat = 18

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ListPopoverHeader(title: "Messages", count: messages.count, itemName: "message")

            if messages.isEmpty {
                ListPopoverEmptyState(systemImage: "text.bubble", text: "No saved messages")
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(messages.enumerated()), id: \.element.id) { index, message in
                            row(message, at: index)
                                .listPopoverRow(index: index)
                        }
                    }
                    .padding(.vertical, 6)
                }
                .frame(maxHeight: .infinity)
            }

            ListPopoverFooter {
                ListPopoverFooterButton(title: "New Message", systemImage: "plus") {
                    commitRename()
                    actions.add()
                }
                .disabled(!isEditable)
                .accessibilityIdentifier("request-websocket-add-message")
            }
        }
        .frame(width: 340, height: 320, alignment: .top)
        .accessibilityIdentifier("request-websocket-messages-popover")
    }

    @ViewBuilder
    private func row(_ message: SavedMessage, at index: Int) -> some View {
        HStack(spacing: 8) {
            Image(systemName: message.id == selectedId ? "checkmark" : Self.icon(for: message.format))
                .font(.system(size: 12, weight: message.id == selectedId ? .bold : .medium))
                .foregroundStyle(message.id == selectedId ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                .frame(width: Self.iconWidth, height: 18)
                .accessibilityHidden(true)

            if renamingId == message.id {
                InsetTextField(
                    "Message Name",
                    text: $renameText,
                    prompt: "Untitled Message",
                    focusRequest: true,
                    onSubmit: commitRename
                )
                .frame(height: 24)
                .accessibilityIdentifier("request-websocket-rename-field")
            } else {
                Text(message.name.isEmpty ? "Untitled Message" : message.name)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(message.name.isEmpty ? .secondary : .primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            Text(message.format.displayName)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)

            OverflowMenuButton(items: menuItems(for: message, at: index), help: "Actions for \(message.name)")
                .disabled(!isEditable)
                .accessibilityIdentifier("request-websocket-message-row-menu")
        }
        .contentShape(Rectangle())
        .onTapGesture {
            guard renamingId != message.id else { return }
            commitRename()
            actions.select(message.id)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(message.id == selectedId ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { actions.select(message.id) }
        .accessibilityIdentifier("request-websocket-message-row")
    }

    private func menuItems(for message: SavedMessage, at index: Int) -> [OverflowMenuItem] {
        [
            OverflowMenuItem(title: "Rename", systemImage: "pencil") {
                commitRename()
                renameText = message.name
                renamingId = message.id
            },
            OverflowMenuItem(title: "Duplicate", systemImage: "plus.square.on.square") {
                commitRename()
                actions.duplicate(message.id)
            },
            .separator,
            OverflowMenuItem(title: "Move Up", systemImage: "arrow.up", isEnabled: index > 0) {
                actions.move(message.id, -1)
            },
            OverflowMenuItem(title: "Move Down", systemImage: "arrow.down", isEnabled: index < messages.count - 1) {
                actions.move(message.id, 1)
            },
            .separator,
            OverflowMenuItem(title: "Delete", systemImage: "trash") {
                if renamingId == message.id { renamingId = nil }
                actions.delete(message.id)
            },
        ]
    }

    /// Saves the name being typed, if a row is being renamed.
    private func commitRename() {
        guard let id = renamingId else { return }
        renamingId = nil
        let name = renameText.trimmingCharacters(in: .whitespaces)
        if messages.first(where: { $0.id == id })?.name != name {
            actions.rename(id, name)
        }
    }

    private static func icon(for format: SavedMessage.Format) -> String {
        switch format {
        case .text: "text.alignleft"
        case .json: "curlybraces"
        case .binary: "number"
        }
    }
}
