import AppKit
import SwiftUI

/// A WebSocket request's Messages tab: an editor for the selected saved message, which Send (⌘↩)
/// sends while the request is connected, with the message's name as a button that lists every
/// saved message in a popover. Text and JSON messages may hold `{{tokens}}`, resolved as each is
/// sent; binary messages are edited as hex or base64 and stored as base64.
struct WebSocketMessagesEditorView: View {
    @Binding var request: HTTPRequestModel

    @Environment(AppState.self) private var appState
    @Environment(WindowState.self) private var windowState
    @Environment(\.undoRegistrar) private var undoRegistrar
    @Environment(\.theme) private var theme
    @AppStorage("webSocketBinaryInput") private var binaryInput = BinaryInput.hex
    @State private var editorText = ""
    @State private var isBinaryTextInvalid = false
    @State private var isShowingMessages = false
    /// Why the last Load from File failed, shown as an alert.
    @State private var fileError: FileError?

    nonisolated enum BinaryInput: String, CaseIterable {
        case hex, base64

        var title: String {
            switch self {
            case .hex: "Hex"
            case .base64: "Base64"
            }
        }
    }

    private var config: WebSocketConfig { request.webSocket ?? WebSocketConfig() }
    private var selected: SavedMessage? { config.selectedMessage }
    private var isEditable: Bool { !windowState.isViewingHistory }
    private var connection: ConnectionSession? { appState.connection(for: request.id) }
    private var isConnected: Bool { connection?.isOpen == true }

    var body: some View {
        Group {
            if let selected {
                editor(for: selected)
            } else {
                VerticallyScrollableContent {
                    VStack(spacing: 12) {
                        EmptyStateView(
                            icon: "text.bubble",
                            title: "No Messages",
                            subtitle: "Save the messages you send on this connection, then send them with ⌘↩ once it's open."
                        )
                        Button("New Message", systemImage: "plus", action: add)
                            .disabled(!isEditable)
                            .accessibilityIdentifier("request-websocket-add-message")
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .alert(fileError?.title ?? "", isPresented: Binding(
            get: { fileError != nil },
            set: { if !$0 { fileError = nil } }
        ), presenting: fileError) { _ in
            Button("OK") {}
        } message: { error in
            Text(error.message)
        }
        .onAppear(perform: syncEditorFromModel)
        .onChange(of: selected?.id) { _, _ in syncEditorFromModel() }
        .onChange(of: selected?.body) { _, _ in syncEditorFromModel() }
        .onChange(of: selected?.format) { _, _ in syncEditorFromModel() }
        .onChange(of: binaryInput) { _, _ in syncEditorFromModel(force: true) }
        .accessibilityIdentifier("request-websocket-messages")
    }

    // MARK: - Saved messages

    /// The selected message's name, which opens the list of saved messages.
    private func messagesButton(for message: SavedMessage) -> some View {
        Button {
            isShowingMessages.toggle()
        } label: {
            // Laid out like a subtle `BorderlessSelect`, so it sits evenly beside the format picker.
            HStack(spacing: 6) {
                // A fixed width, so the controls after it stay put whatever the name.
                Text(message.name.isEmpty ? "Untitled Message" : message.name)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(width: 160, alignment: .leading)
                Image(systemName: "chevron.down")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .font(.system(size: 13, weight: .medium))
            .padding(.horizontal, 6)
            .frame(height: 32)
            .contentShape(Rectangle())
        }
        .buttonStyle(SubtleIconButtonStyle(isActive: isShowingMessages))
        .fixedSize()
        .tooltip(
            "Saved Messages",
            description: "Choose, add, rename and arrange the messages saved on this request.",
            isEnabled: !isShowingMessages
        )
        .accessibilityLabel("Saved Messages, \(message.name)")
        .accessibilityIdentifier("request-websocket-messages-button")
        .popover(isPresented: $isShowingMessages, arrowEdge: .bottom) {
            SavedMessagesPopover(
                messages: config.messages,
                selectedId: message.id,
                isEditable: isEditable,
                actions: SavedMessagesPopover.Actions(
                    select: { id in
                        edit { $0.selectedMessageId = id }
                        isShowingMessages = false
                    },
                    add: add,
                    rename: rename,
                    duplicate: duplicate,
                    move: moveMessage,
                    delete: delete
                )
            )
        }
    }

    // MARK: - Editor

    private func editor(for message: SavedMessage) -> some View {
        CodePanel {
            messagesButton(for: message)

            CodePanelSeparator()

            BorderlessSelect(
                selection: Binding(get: { message.format }, set: setFormat),
                options: SavedMessage.Format.allCases,
                accessibilityLabel: "Message Format",
                sizesToWidestOption: true,
                title: \.displayName
            )
            .disabled(!isEditable)
            .accessibilityIdentifier("request-websocket-message-format")

            if message.format == .binary {
                BorderlessSelect(
                    selection: $binaryInput,
                    options: BinaryInput.allCases,
                    accessibilityLabel: "Binary Input",
                    sizesToWidestOption: true,
                    title: \.title
                )
                .accessibilityIdentifier("request-websocket-binary-input")

                CodePanelIconButton(
                    systemImage: "folder",
                    label: "Load from File…",
                    tooltipDescription: "Use a file's bytes as the message.",
                    action: loadFromFile
                )
                .disabled(!isEditable)
            }

            Spacer(minLength: 8)

            if message.format == .json {
                CodePanelIconButton(
                    systemImage: "wand.and.stars",
                    label: "Beautify JSON",
                    tooltipDescription: "Indent the JSON and sort its keys.",
                    action: beautifyJSON
                )
                .disabled(!isEditable)
            }

            CodePanelIconButton(
                systemImage: "dot.radiowaves.left.and.right",
                label: "Ping",
                tooltipDescription: isConnected ? "Send a ping and show how long its pong takes." : "Connect first to send a ping.",
                action: { appState.ping(request.id) }
            )
            .disabled(!isConnected)
            .accessibilityIdentifier("request-websocket-ping-button")

            Button {
                windowState.sendMessage(message)
            } label: {
                Label("Send", systemImage: "paperplane.fill")
            }
            .buttonStyle(CodePanelProminentButtonStyle())
            .disabled(!isConnected || isBinaryTextInvalid)
            .tooltip(
                "Send Message",
                description: isConnected ? "Send this message over the open connection." : "Connect first to send messages.",
                shortcutAside: "⌘↩"
            )
            .accessibilityIdentifier("request-websocket-send-button")
            .padding(.trailing, 4)
        } content: {
            CodeEditorView(
                text: $editorText,
                language: message.format == .json ? .json : .plainText,
                isEditable: isEditable,
                backgroundColor: theme.cardContentBackground
            )
            // A fresh editor per message, so undo doesn't reach across them.
            .id(message.id)
            .variableExpansionTooltip(for: message.format == .binary ? "" : editorText)
            .overlay(alignment: .bottomLeading) {
                if isBinaryTextInvalid {
                    Text(binaryInput == .hex ? "Not valid hex: use pairs of 0–9 and a–f." : "Not valid base64.")
                        .font(.caption)
                        .foregroundStyle(.red)
                        .padding(8)
                        .accessibilityIdentifier("request-websocket-binary-error")
                }
            }
            .onChange(of: editorText) { _, _ in writeEditorToModel() }
        }
        .codePanelChrome()
        .padding(8)
    }

    // MARK: - Syncing

    /// The editor's text for `message`: binary as hex or base64, anything else as stored.
    private func editorText(for message: SavedMessage) -> String {
        guard message.format == .binary, binaryInput == .hex else { return message.body }
        return message.binaryData.map(Self.hex) ?? message.body
    }

    private func syncEditorFromModel() {
        syncEditorFromModel(force: false)
    }

    private func syncEditorFromModel(force: Bool) {
        guard let selected else {
            editorText = ""
            isBinaryTextInvalid = false
            return
        }
        let text = editorText(for: selected)
        // Don't reformat what the user is typing when it already says the same thing.
        if force || Self.normalized(editorText, for: selected.format, input: binaryInput) != Self.normalized(text, for: selected.format, input: binaryInput) {
            editorText = text
        }
        isBinaryTextInvalid = selected.format == .binary && Self.data(from: editorText, input: binaryInput) == nil
    }

    private func writeEditorToModel() {
        guard let selected, isEditable else { return }
        let body: String
        if selected.format == .binary {
            guard let data = Self.data(from: editorText, input: binaryInput) else {
                isBinaryTextInvalid = true
                return
            }
            isBinaryTextInvalid = false
            // Base64 is kept as typed, so its line breaks and spacing survive.
            body = binaryInput == .base64 ? editorText : data.base64EncodedString()
        } else {
            isBinaryTextInvalid = false
            body = editorText
        }
        guard body != selected.body else { return }
        updateSelected { $0.body = body }
    }

    // MARK: - Editing

    /// Changes the config without an undo step, for typing (the text editor has its own undo) and
    /// selection.
    private func edit(_ change: (inout WebSocketConfig) -> Void) {
        guard isEditable, var config = request.webSocket else { return }
        change(&config)
        request.webSocket = config
    }

    private func updateSelected(_ change: (inout SavedMessage) -> Void) {
        guard let id = selected?.id else { return }
        edit { config in
            guard let index = config.messages.firstIndex(where: { $0.id == id }) else { return }
            change(&config.messages[index])
        }
    }

    /// Changes the config as one undo step.
    private func change(_ actionName: String, _ change: (inout WebSocketConfig) -> Void) {
        guard isEditable, let old = request.webSocket else { return }
        var new = old
        change(&new)
        guard new != old else { return }
        request.webSocket = new
        undoRegistrar?.register(actionName, undo: { request.webSocket = old }, redo: { request.webSocket = new })
    }

    private func add() {
        let message = SavedMessage(name: nextName(), format: selected?.format ?? .json)
        change("Add Message") { config in
            let index = config.messages.firstIndex { $0.id == config.selectedMessage?.id }.map { $0 + 1 } ?? config.messages.endIndex
            config.messages.insert(message, at: index)
            config.selectedMessageId = message.id
        }
    }

    private func duplicate(_ id: UUID) {
        guard let original = config.messages.first(where: { $0.id == id }) else { return }
        let copy = SavedMessage(name: original.name.isEmpty ? "" : "\(original.name) Copy", format: original.format, body: original.body)
        change("Duplicate Message") { config in
            guard let index = config.messages.firstIndex(where: { $0.id == id }) else { return }
            config.messages.insert(copy, at: index + 1)
            config.selectedMessageId = copy.id
        }
    }

    private func delete(_ id: UUID) {
        change("Delete Message") { config in
            guard let index = config.messages.firstIndex(where: { $0.id == id }) else { return }
            config.messages.remove(at: index)
            if config.selectedMessageId == id {
                let neighbour = config.messages.indices.contains(index) ? index : config.messages.index(before: index)
                config.selectedMessageId = config.messages.indices.contains(neighbour) ? config.messages[neighbour].id : nil
            }
        }
    }

    private func rename(_ id: UUID, to name: String) {
        change("Rename Message") { config in
            guard let index = config.messages.firstIndex(where: { $0.id == id }) else { return }
            config.messages[index].name = name
        }
    }

    /// Moves a message one place up (`offset` -1) or down (1).
    private func moveMessage(_ id: UUID, by offset: Int) {
        change("Move Message") { config in
            guard let index = config.messages.firstIndex(where: { $0.id == id }),
                  config.messages.indices.contains(index + offset) else { return }
            config.messages.swapAt(index, index + offset)
        }
    }

    /// Switches format, carrying the content across: text becomes its UTF-8 bytes, and binary that
    /// reads as UTF-8 becomes that text.
    private func setFormat(_ format: SavedMessage.Format) {
        guard let message = selected, format != message.format else { return }
        let id = message.id
        change("Change Message Format") { config in
            guard let index = config.messages.firstIndex(where: { $0.id == id }) else { return }
            var updated = config.messages[index]
            switch (message.format, format) {
            case (.binary, _):
                updated.body = message.binaryData.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            case (_, .binary):
                updated.body = Data(message.body.utf8).base64EncodedString()
            default:
                break
            }
            updated.format = format
            config.messages[index] = updated
        }
    }

    private func beautifyJSON() {
        guard let text = JSONFormatter.format(editorText), let id = selected?.id else { return }
        change("Beautify JSON") { config in
            guard let index = config.messages.firstIndex(where: { $0.id == id }) else { return }
            config.messages[index].body = text
        }
    }

    private func loadFromFile() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let size = (try url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            guard size <= config.maximumMessageSize else {
                fileError = FileError(title: "File Too Large", message: "“\(url.lastPathComponent)” is larger than the connection's maximum message size.")
                return
            }
            let data = try Data(contentsOf: url)
            let id = selected?.id
            change("Load Message from File") { config in
                guard let index = config.messages.firstIndex(where: { $0.id == id }) else { return }
                config.messages[index].format = .binary
                config.messages[index].body = data.base64EncodedString()
                if config.messages[index].name.isEmpty {
                    config.messages[index].name = url.lastPathComponent
                }
            }
        } catch {
            fileError = FileError(title: "Couldn’t Read File", message: "“\(url.lastPathComponent)”: \(error.localizedDescription)")
        }
    }

    private struct FileError {
        var title: String
        var message: String
    }

    private func nextName() -> String {
        let names = Set(config.messages.map(\.name))
        var number = config.messages.count + 1
        while names.contains("Message \(number)") { number += 1 }
        return "Message \(number)"
    }

    // MARK: - Binary text

    /// Bytes as lowercase hex pairs, sixteen to a line.
    nonisolated static func hex(_ data: Data) -> String {
        var lines: [String] = []
        var line: [String] = []
        for byte in data {
            line.append(String(format: "%02x", byte))
            if line.count == 16 {
                lines.append(line.joined(separator: " "))
                line.removeAll()
            }
        }
        if !line.isEmpty { lines.append(line.joined(separator: " ")) }
        return lines.joined(separator: "\n")
    }

    /// The bytes `text` spells in `input`, or nil when it isn't valid. Whitespace is ignored.
    nonisolated static func data(from text: String, input: BinaryInput) -> Data? {
        let compact = text.filter { !$0.isWhitespace }
        switch input {
        case .base64:
            return Data(base64Encoded: compact)
        case .hex:
            let digits = compact.lowercased().hasPrefix("0x") ? String(compact.dropFirst(2)) : compact
            guard digits.count.isMultiple(of: 2) else { return nil }
            var data = Data(capacity: digits.count / 2)
            var index = digits.startIndex
            while index < digits.endIndex {
                let next = digits.index(index, offsetBy: 2)
                guard let byte = UInt8(digits[index..<next], radix: 16) else { return nil }
                data.append(byte)
                index = next
            }
            return data
        }
    }

    nonisolated private static func normalized(_ text: String, for format: SavedMessage.Format, input: BinaryInput) -> String {
        guard format == .binary else { return text }
        let compact = text.filter { !$0.isWhitespace }
        return input == .hex ? compact.lowercased() : compact
    }
}
