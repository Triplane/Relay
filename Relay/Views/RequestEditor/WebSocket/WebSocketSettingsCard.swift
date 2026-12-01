import SwiftUI

/// A WebSocket request's own settings in its Settings tab: the subprotocols its handshake offers,
/// automatic pings and the largest message it accepts. They take effect on the next connect.
struct WebSocketSettingsCard: View {
    @Binding var config: WebSocketConfig

    @Environment(\.undoRegistrar) private var undoRegistrar
    @State private var focusedRow: Int?

    private static let pingIntervals: [TimeInterval?] = [nil, 10, 20, 30, 60]
    nonisolated private static let mebibyte = 1024 * 1024
    private static let messageSizes = [1, 4, 16, 64, 256].map { $0 * mebibyte }

    var body: some View {
        AuthFormCard(title: "WebSocket") {
            AuthFormField(title: "Subprotocols") {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(config.subprotocols.indices, id: \.self) { index in
                        HStack(spacing: 6) {
                            InsetTextField(
                                "Subprotocol",
                                text: subprotocol(at: index),
                                prompt: "graphql-transport-ws",
                                style: .filled,
                                focusRequest: focusedRow == index,
                                onFocusRequestFulfilled: { focusedRow = nil }
                            )
                            .frame(maxWidth: 320)
                            .variableExpansionTooltip(for: config.subprotocols[index])
                            .accessibilityIdentifier("request-websocket-subprotocol-\(index)")

                            Button {
                                removeSubprotocol(at: index)
                            } label: {
                                Image(systemName: "minus.circle")
                            }
                            .buttonStyle(.borderless)
                            .help("Remove Subprotocol")
                            .accessibilityLabel("Remove Subprotocol")
                        }
                    }
                    Button("Add Subprotocol", systemImage: "plus") {
                        change("Add Subprotocol") { $0.subprotocols.append("") }
                        focusedRow = config.subprotocols.count - 1
                    }
                    .buttonStyle(.link)
                    .accessibilityIdentifier("request-websocket-add-subprotocol")
                }
            }

            AuthFormField(title: "Automatic Pings", note: "Keeps idle connections open.") {
                BorderlessSelect(
                    selection: Binding(
                        get: { config.pingInterval },
                        set: { interval in change("Change Automatic Pings") { $0.pingInterval = interval } }
                    ),
                    options: pingOptions,
                    accessibilityLabel: "Automatic Pings",
                    style: .filled,
                    sizesToWidestOption: true,
                    title: Self.describePing
                )
                .accessibilityIdentifier("request-websocket-ping-interval")
            }

            AuthFormField(
                title: "Maximum Message Size",
                note: "A larger message closes the connection."
            ) {
                BorderlessSelect(
                    selection: Binding(
                        get: { config.maximumMessageSize },
                        set: { size in change("Change Maximum Message Size") { $0.maximumMessageSize = size } }
                    ),
                    options: sizeOptions,
                    accessibilityLabel: "Maximum Message Size",
                    style: .filled,
                    sizesToWidestOption: true,
                    title: Self.describeSize
                )
                .accessibilityIdentifier("request-websocket-maximum-message-size")
            }
        }
        .accessibilityIdentifier("request-websocket-settings")
    }

    /// The presets, plus the current value when a file holds another.
    private var pingOptions: [TimeInterval?] {
        Self.pingIntervals.contains(config.pingInterval) ? Self.pingIntervals : Self.pingIntervals + [config.pingInterval]
    }

    private var sizeOptions: [Int] {
        Self.messageSizes.contains(config.maximumMessageSize) ? Self.messageSizes : (Self.messageSizes + [config.maximumMessageSize]).sorted()
    }

    nonisolated private static func describePing(_ interval: TimeInterval?) -> String {
        guard let interval else { return "Off" }
        return "Every \(interval.formatted(.number.precision(.fractionLength(0...1)))) seconds"
    }

    nonisolated private static func describeSize(_ bytes: Int) -> String {
        if bytes % mebibyte == 0 { return "\(bytes / mebibyte) MB" }
        return ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .memory)
    }

    private func subprotocol(at index: Int) -> Binding<String> {
        Binding(
            get: { config.subprotocols.indices.contains(index) ? config.subprotocols[index] : "" },
            set: { value in
                guard config.subprotocols.indices.contains(index) else { return }
                config.subprotocols[index] = value
            }
        )
    }

    private func removeSubprotocol(at index: Int) {
        change("Remove Subprotocol") { config in
            guard config.subprotocols.indices.contains(index) else { return }
            config.subprotocols.remove(at: index)
        }
    }

    /// Applies `edit` as one undo step.
    private func change(_ actionName: String, _ edit: (inout WebSocketConfig) -> Void) {
        let old = config
        var new = config
        edit(&new)
        guard new != old else { return }
        config = new
        undoRegistrar?.register(actionName, undo: { config = old }, redo: { config = new })
    }
}
