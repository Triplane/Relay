import AppKit
import SwiftUI

/// The response inspector's Events tab: a streamed response's messages as a table, filterable by
/// text and event name, with the selected message's data below and a live footer. Shared with
/// WebSocket connections, which show the same transcript model.
struct TranscriptView: View {
    /// What the transcript holds: a streamed response's events, or a connection's messages.
    enum Mode {
        case events
        case messages

        fileprivate var noun: String { self == .events ? "event" : "message" }
        fileprivate var identifierPrefix: String { self == .events ? "response-events" : "response-messages" }
    }

    @Environment(\.theme) private var theme
    let transcript: MessageTranscript
    var mode = Mode.events
    /// When the stream opened, while it's still open; nil once it has ended.
    var liveStartedAt: Date?
    var isStopping = false
    /// Bytes received, including any past the raw body's cap.
    let byteCount: Int64
    /// How long the stream was open, once it has ended.
    let duration: TimeInterval
    /// For a live connection: the last ping's round trip.
    var lastPingRoundTrip: TimeInterval?
    /// Empties a live connection's transcript; nil hides Clear.
    var onClear: (() -> Void)?

    @State private var filter = TranscriptFilter()
    @State private var selection: UUID?
    @State private var isFollowing = true
    /// The detail pane's share of the split's height; it keeps that share as the window resizes.
    @State private var detailFraction: CGFloat = 0.5
    @GestureState private var resizeTranslation: CGFloat = 0

    /// Room for the table's header and a few rows.
    private static let minimumTableHeight: CGFloat = 80
    /// Room for the detail pane's bar and a couple of lines of data.
    private static let minimumDetailHeight: CGFloat = BottomBarMetrics.height + 40

    private var hasSentMessages: Bool {
        transcript.messages.contains { $0.direction == .sent }
    }

    var body: some View {
        let visible = filter.apply(to: transcript.messages)
        CodePanel {
            controls(eventNames: TranscriptFilter.eventNames(in: transcript.messages))
        } content: {
            VStack(spacing: 0) {
                GeometryReader { geometry in
                    let detailHeight = resolvedDetailHeight(
                        proposed: detailFraction * geometry.size.height - resizeTranslation,
                        containerHeight: geometry.size.height
                    )
                    VStack(spacing: 0) {
                        ZStack {
                            TranscriptTableView(
                                messages: visible,
                                filter: filter,
                                showsDirection: hasSentMessages || mode == .messages,
                                isConnection: mode == .messages,
                                selection: $selection,
                                isFollowing: $isFollowing
                            )
                            if visible.isEmpty {
                                emptyState
                            }
                        }
                        .frame(maxHeight: .infinity)

                        TranscriptDetailView(message: selectedMessage, noun: mode.noun) {
                            resizeHandle(containerHeight: geometry.size.height)
                        }
                        .frame(height: detailHeight)
                    }
                }
                footer
            }
        }
        .codePanelChrome()
        .padding(8)
    }

    // MARK: - Split

    /// The detail pane's top bar resizes the split, like the request editor's bottom panel.
    private func resizeHandle(containerHeight: CGFloat) -> some View {
        Color.clear
            .contentShape(Rectangle())
            .onHover { isHovering in
                if isHovering {
                    NSCursor.resizeUpDown.set()
                } else {
                    NSCursor.arrow.set()
                }
            }
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .global)
                    .updating($resizeTranslation) { value, state, _ in
                        state = value.translation.height
                    }
                    .onEnded { value in
                        guard containerHeight > 0 else { return }
                        let height = resolvedDetailHeight(
                            proposed: detailFraction * containerHeight - value.translation.height,
                            containerHeight: containerHeight
                        )
                        detailFraction = height / containerHeight
                    }
            )
            .accessibilityHidden(true)
    }

    private func resolvedDetailHeight(proposed: CGFloat, containerHeight: CGFloat) -> CGFloat {
        let maximum = max(0, containerHeight - Self.minimumTableHeight)
        let minimum = min(Self.minimumDetailHeight, maximum)
        return min(max(proposed, minimum), maximum)
    }

    private var selectedMessage: TranscriptMessage? {
        guard let selection else { return nil }
        return transcript.messages.last { $0.id == selection }
    }

    // MARK: - Controls

    @ViewBuilder
    private func controls(eventNames: [String]) -> some View {
        if mode == .messages {
            BorderlessSelect(
                selection: $filter.direction,
                options: [nil, .sent, .received],
                accessibilityLabel: "Direction",
                sizesToWidestOption: true,
                title: { direction in
                    switch direction {
                    case .sent: "Sent"
                    case .received: "Received"
                    default: "All Messages"
                    }
                }
            )
            .accessibilityIdentifier("response-messages-direction-filter")

            CodePanelSeparator()
        } else if !eventNames.isEmpty {
            BorderlessSelect(
                selection: $filter.eventName,
                options: [nil] + eventNames.map(Optional.some),
                accessibilityLabel: "Event Name",
                title: { $0 ?? "All Events" }
            )
            .accessibilityIdentifier("response-events-name-filter")
            
            CodePanelSeparator()
        }
        
        HStack(spacing: 4) {
            Image(systemName: "line.3.horizontal.decrease.circle")
                .foregroundStyle(.secondary)
                .font(.system(size: 13))
            TextField("Filter", text: $filter.text)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .accessibilityIdentifier("\(mode.identifierPrefix)-filter")
            if !filter.text.isEmpty {
                Button {
                    filter.text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                        .font(.system(size: 12))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear Filter")
            }
        }
        .padding(.leading, 6)
        .frame(minWidth: 80, maxWidth: 260)

        Spacer(minLength: 8)

        Button {
            isFollowing.toggle()
        } label: {
            Image(systemName: "arrow.down.to.line")
                .font(.body)
                .foregroundStyle(isFollowing ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                .frame(width: 32, height: 32)
                .contentShape(Rectangle())
        }
        .buttonStyle(SubtleIconButtonStyle(isActive: isFollowing))
        .tooltip("Follow", description: isFollowing
            ? "Keeping the newest \(mode.noun) in view. Scroll up to pause."
            : "Scroll to the newest \(mode.noun) and keep it in view.")
        .accessibilityLabel("Follow")
        .accessibilityValue(isFollowing ? "On" : "Off")
        .accessibilityIdentifier("\(mode.identifierPrefix)-follow")

        CodePanelIconButton(
            systemImage: "doc.on.doc",
            label: "Copy \(mode.noun.capitalized)",
            tooltipDescription: selectedMessage == nil ? "Select a\(mode == .events ? "n" : "") \(mode.noun) to copy its data." : "Copy the selected \(mode.noun)'s data to the clipboard.",
            confirmsWithCheckmark: selectedMessage != nil,
            action: copySelected
        )
        .disabled(selectedMessage == nil)
        .accessibilityIdentifier("\(mode.identifierPrefix)-copy")

        if let onClear {
            CodePanelIconButton(
                systemImage: "trash",
                label: "Clear",
                tooltipDescription: "Clear messages.",
                action: {
                    selection = nil
                    onClear()
                }
            )
            .disabled(transcript.isEmpty)
            .accessibilityIdentifier("response-messages-clear")
        }

        CodePanelMenuButton(
            systemImage: "ellipsis",
            label: "More",
            items: [
                mode == .messages
                    ? OverflowMenuItem(title: "Show Pings", isChecked: filter.showsPings) {
                        filter.showsPings.toggle()
                    }
                    : OverflowMenuItem(title: "Show Comments", isChecked: filter.showsComments) {
                        filter.showsComments.toggle()
                    },
                .separator,
                OverflowMenuItem(title: filter.isActive ? "Copy Shown as NDJSON" : "Copy All as NDJSON", systemImage: "doc.on.doc") {
                    copyAll()
                },
            ]
        )
        .accessibilityIdentifier("\(mode.identifierPrefix)-more")
    }

    private var emptyState: some View {
        Group {
            if mode == .messages {
                if transcript.messages.isEmpty {
                    EmptyStateView(
                        icon: "text.bubble",
                        title: liveStartedAt == nil ? "No Messages" : "Connected",
                        subtitle: liveStartedAt == nil ? "The connection closed without any messages." : "Send a message from the Messages tab; what the server sends appears here."
                    )
                } else {
                    EmptyStateView(
                        icon: "line.3.horizontal.decrease.circle",
                        title: "No Matching Messages",
                        subtitle: "Nothing matches this filter."
                    )
                }
            } else if transcript.messages.isEmpty {
                EmptyStateView(
                    icon: "dot.radiowaves.left.and.right",
                    title: liveStartedAt == nil ? "No Events" : "Waiting for Events",
                    subtitle: liveStartedAt == nil ? "The stream ended without sending any events." : "Events appear here as the server sends them."
                )
            } else {
                EmptyStateView(
                    icon: "line.3.horizontal.decrease.circle",
                    title: "No Matching Events",
                    subtitle: filter.showsComments || !transcript.messages.allSatisfy({ $0.kind == .comment })
                        ? "Nothing matches this filter."
                        : "Only comments have arrived. Show them from the More menu."
                )
            }
        }
        .background(Color(nsColor: theme.cardContentBackground))
    }

    // MARK: - Footer

    private var footer: some View {
        HStack(spacing: 12) {
            Text(countText)
            Text(ByteCountFormatter.string(fromByteCount: byteCount, countStyle: .binary))
            if let liveStartedAt {
                TimelineView(.periodic(from: liveStartedAt, by: 1)) { context in
                    Text(Self.formatDuration(context.date.timeIntervalSince(liveStartedAt)))
                }
            } else {
                Text(Self.formatDuration(duration))
            }
            if transcript.droppedCount > 0 {
                Text("\(transcript.droppedCount.formatted()) earlier dropped")
            }
            if let lastPingRoundTrip {
                Text("Ping \(Int((lastPingRoundTrip * 1000).rounded())) ms")
                    .help("How long the last ping took to come back.")
            }
            Spacer(minLength: 8)
            stateLabel
        }
        .font(.system(size: 12).monospacedDigit())
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .padding(.horizontal, 12)
        .frame(height: BottomBarMetrics.height)
        .overlay(alignment: .top) {
            Divider()
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("\(mode.identifierPrefix)-footer")
    }

    private var countText: String {
        let count = mode == .events ? transcript.eventCount : transcript.messageCount
        return count == 1 ? "1 \(mode.noun)" : "\(count.formatted()) \(mode.noun)s"
    }

    @ViewBuilder
    private var stateLabel: some View {
        if liveStartedAt != nil {
            HStack(spacing: 6) {
                if mode == .messages && !isStopping {
                    Circle()
                        .fill(.green)
                        .frame(width: 7, height: 7)
                    Text("Connected")
                } else {
                    ProgressView()
                        .controlSize(.mini)
                    Text(isStopping ? (mode == .messages ? "Closing…" : "Stopping…") : "Streaming…")
                }
            }
        } else if let reason = transcript.endReason {
            if case .error = reason {
                Text(reason.displayText)
                    .foregroundStyle(.red)
                    .help(reason.displayText)
            } else {
                Text(reason.displayText)
            }
        }
    }

    static func formatDuration(_ seconds: TimeInterval) -> String {
        let seconds = max(0, seconds)
        if seconds < 60 {
            return String(format: "%.1f s", seconds)
        }
        let whole = Int(seconds)
        return whole >= 3600
            ? String(format: "%d:%02d:%02d", whole / 3600, whole / 60 % 60, whole % 60)
            : String(format: "%d:%02d", whole / 60, whole % 60)
    }

    // MARK: - Copying

    private func copySelected() {
        guard let message = selectedMessage else { return }
        let text = message.kind == .binary
            ? (message.payloadData?.base64EncodedString() ?? "")
            : (message.text ?? message.data?.base64EncodedString() ?? "")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private func copyAll() {
        let messages = filter.isActive ? filter.apply(to: transcript.messages) : transcript.messages
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(transcript.ndjson(messages), forType: .string)
    }
}

// MARK: - Detail

/// The selected message: a bar of its attributes, then its data, pretty-printed and highlighted
/// when it's JSON. The bar sits over `resizeHandle`, so all of it drags the split.
struct TranscriptDetailView<ResizeHandle: View>: View {
    @Environment(\.theme) private var theme
    let message: TranscriptMessage?
    var noun = "event"
    @ViewBuilder let resizeHandle: ResizeHandle

    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(CodeTheme.storageKey) private var codeTheme: CodeTheme = .defaultTheme
    @State private var highlighted: (key: Key, code: HighlightedCode)?

    private struct Key: Equatable {
        let messageId: UUID
        let appearance: CodeAppearance
    }

    var body: some View {
        VStack(spacing: 0) {
            bar
            Divider()
            if let message {
                HighlightedCodeView(code: code(for: message), backgroundColor: theme.cardContentBackground)
                    .task(id: key(for: message)) {
                        await highlight(message)
                    }
            } else {
                Text("Select a\(noun == "event" ? "n" : "") \(noun) to see its data.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(nsColor: theme.cardContentBackground))
            }
        }
        .accessibilityIdentifier("response-events-detail")
    }

    private var bar: some View {
        ZStack {
            resizeHandle
            HStack(spacing: 14) {
                ForEach(attributes, id: \.0) { name, value in
                    HStack(spacing: 4) {
                        Text(name)
                            .foregroundStyle(.secondary)
                        Text(value)
                    }
                    .lineLimit(1)
                }
            }
            .font(.system(size: 12))
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .clipped()
            // Leaves the whole bar to the resize handle; Copy Event copies the data.
            .allowsHitTesting(false)
        }
        .frame(height: BottomBarMetrics.height)
        .overlay(alignment: .top) {
            Divider()
        }
    }

    private var attributes: [(String, String)] {
        guard let message else { return [] }
        var pairs: [(String, String)] = []
        if let name = message.eventName {
            pairs.append(("Event", name))
        } else {
            pairs.append(("Kind", message.kind.rawValue.capitalized))
        }
        for attribute in message.attributes where attribute.name != ServerSentEventParser.Field.event && attribute.name != TranscriptMessage.encodingAttribute {
            switch attribute.name {
            case "id": pairs.append(("ID", attribute.value))
            case "rtt": pairs.append(("Round Trip", "\(attribute.value) ms"))
            default: pairs.append((attribute.name.capitalized, attribute.value))
            }
        }
        pairs.append(("Time", message.formattedOffset))
        pairs.append(("Size", ByteCountFormatter.string(fromByteCount: Int64(message.byteCount), countStyle: .binary)))
        return pairs
    }

    private func key(for message: TranscriptMessage) -> Key {
        Key(messageId: message.id, appearance: CodeAppearance(colorScheme, theme: codeTheme))
    }

    /// The message's data, highlighted if that's done; plain until then.
    private func code(for message: TranscriptMessage) -> HighlightedCode {
        if let highlighted, highlighted.key == key(for: message) {
            return highlighted.code
        }
        let text = Self.displayText(of: message)
        return HighlightedCode(attributedText: SyntaxHighlighter.plain(text))
    }

    private static func displayText(of message: TranscriptMessage) -> String {
        if message.kind == .binary || message.data != nil {
            return message.payloadData.map(hexDump) ?? (message.text ?? "")
        }
        return message.prettyPrintedJSON ?? message.text ?? ""
    }

    /// Bytes as a hex dump: offset, sixteen bytes and their printable ASCII, a line each. Long
    /// payloads are cut short, since the dump is many times the size of the data.
    static func hexDump(_ data: Data) -> String {
        let limit = 64 * 1024
        var lines: [String] = []
        let bytes = [UInt8](data.prefix(limit))
        for start in stride(from: 0, to: bytes.count, by: 16) {
            let row = bytes[start..<min(start + 16, bytes.count)]
            let hex = row.map { String(format: "%02x", $0) }.joined(separator: " ")
            let ascii = String(row.map { (0x20...0x7e).contains($0) ? Character(UnicodeScalar($0)) : "." })
            lines.append(String(format: "%08x  ", start) + hex.padding(toLength: 47, withPad: " ", startingAt: 0) + "  " + ascii)
        }
        if data.count > limit {
            lines.append("… \((data.count - limit).formatted()) more bytes; Copy Message copies them all as base64.")
        }
        return lines.joined(separator: "\n")
    }

    private func highlight(_ message: TranscriptMessage) async {
        let key = key(for: message)
        guard highlighted?.key != key else { return }
        let appearance = key.appearance
        let work = Task.detached(priority: .userInitiated) { () -> HighlightedCode? in
            guard let pretty = message.prettyPrintedJSON else { return nil }
            return HighlightedCode.make(pretty, language: .json, appearance: appearance)
        }
        let code = await withTaskCancellationHandler {
            await work.value
        } onCancel: {
            work.cancel()
        }
        guard !Task.isCancelled, let code else { return }
        highlighted = (key, code)
    }
}
