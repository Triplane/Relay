import SwiftUI

/// Whether the request toolbar condenses to fit beside the sidebar, narrowing the URL field
/// and dropping the Send button's label together.
enum RequestToolbarLayout {
    case regular
    case condensed

    /// Below this combined editor + inspector width, the full toolbar no longer fits.
    static let regularMinimumWidth: CGFloat = 960

    init(availableWidth: CGFloat) {
        self = availableWidth >= Self.regularMinimumWidth ? .regular : .condensed
    }
}

struct RequestToolbarInputsView: View {
    @Binding var request: HTTPRequestModel
    let requestId: UUID
    let showsSaveToCollection: Bool
    let isHistory: Bool
    let onSend: () -> Void
    let isLoading: Bool
    /// Narrows the URL field for when the window is too small for the full toolbar.
    var isCondensed = false
    @State private var showingSaveToCollection = false
    @State private var showingCustomMethod = false
    @Environment(WindowState.self) private var windowState
    @Environment(AppState.self) private var appState
    @Environment(\.appearsActive) private var appearsActive

    private enum MethodMenuItem: Hashable {
        case method(HTTPMethod)
        case custom
        /// Turns the request into a WebSocket, or shows that it is one.
        case webSocket
        /// Turns a connection back into an HTTP request.
        case http
        /// A connection type this build doesn't know.
        case unsupported
    }

    private var selectedMenuItem: MethodMenuItem {
        switch request.kind {
        case .http: .method(request.method)
        case .webSocket: .webSocket
        case .unsupported: .unsupported
        }
    }

    var body: some View {
        HStack(spacing: 8) {
            Picker("Method", selection: Binding(
                get: { selectedMenuItem },
                set: { (item: MethodMenuItem) in
                    switch item {
                    case .method(let method):
                        setMethod(method)
                    case .custom:
                        showingCustomMethod = true
                    case .webSocket:
                        setKind(.webSocket)
                    case .http:
                        setKind(.http)
                    case .unsupported:
                        break
                    }
                }
            )) {
                if request.isConnection {
                    if request.kind == .webSocket {
                        badgeRow(RequestBadge.webSocket.label, color: RequestBadge.webSocket.nsColor)
                            .tag(MethodMenuItem.webSocket)
                    } else {
                        badgeRow("CONN", color: RequestBadge.connection.nsColor)
                            .tag(MethodMenuItem.unsupported)
                    }
                    Divider()
                    Text("HTTP Request")
                        .tag(MethodMenuItem.http)
                        .font(.system(size: 10, weight: .medium))
                        .padding(.leading, 6)
                } else {
                    ForEach(availableMethods.filter(\.isStandard)) { method in
                        methodRow(method)
                    }
                    let customMethods = availableMethods.filter { !$0.isStandard }
                    if !customMethods.isEmpty {
                        Divider()
                        ForEach(customMethods) { method in
                            methodRow(method)
                        }
                    }
                    Divider()
                    Text("Custom…")
                        .tag(MethodMenuItem.custom)
                        .font(.system(size: 10, weight: .medium))
                        .padding(.leading, 6)
                    Divider()
                    Text("WebSocket")
                        .tag(MethodMenuItem.webSocket)
                        .font(.system(size: 10, weight: .medium))
                        .padding(.leading, 6)
                }
            }
            .labelsHidden()
            .disabled(isHistory)
            .accessibilityIdentifier("request-method-picker")
            .popover(isPresented: $showingCustomMethod, arrowEdge: .bottom) {
                CustomMethodPopover(
                    initialMethod: request.method.isStandard ? "" : request.method.rawValue,
                    allowsRequestBody: !request.body.hasRequestBody,
                    onCommit: { method in
                        showingCustomMethod = false
                        setMethod(method)
                    },
                    onCancel: { showingCustomMethod = false }
                )
            }

            if request.isConnection {
                ConnectionStateDot(requestId: request.id)
            }

            TextField(text: $request.url, prompt: Text(verbatim: request.isConnection ? "wss://echo.example.com/" : "https://www.example.com/")) {
                Text("URL")
            }
                .textFieldStyle(.automatic)
                .controlSize(.regular)
                // AppKit draws toolbar placeholders in Medium; match it so typed text doesn't look lighter.
                .fontWeight(.medium)
                .foregroundStyle(appearsActive ? Color.primary : .gray)
                .variableExpansionTooltip(for: request.url)
                .accessibilityIdentifier("request-url-field")
                .onSubmit(onSend)
                .onChange(of: request.url) { _, url in
                    // A ws:// or wss:// URL is a WebSocket; typed or pasted, the request becomes one.
                    let url = url.trimmingCharacters(in: .whitespaces)
                    guard !isHistory, request.kind == .http, RequestEncoding.hasScheme(url),
                          RequestEncoding.isWebSocketScheme(URLComponents(string: url)?.scheme) else { return }
                    setKind(.webSocket)
                }
                .frame(width: isCondensed ? 240 : 400)
                .layoutPriority(1)
                .disabled(isHistory)
            
            if isLoading {
                ProgressView()
                    .controlSize(.small)
                    .frame(width: 40, alignment: .center)
            } else if isHistory {
                Button {
                    windowState.convertHistoryToDraft()
                } label: {
                    Image(systemName: "doc.badge.plus")
                        .font(.system(size: 12, weight: .semibold))
                        .frame(width: 40)
                }
                .buttonStyle(.bordered)
                .frame(width: 40)
                .tooltip("Edit as New Draft", description: "Copy this history entry into a new draft you can edit and send.")
                .accessibilityLabel("Edit as New Draft")
            } else if showsSaveToCollection {
                Button {
                    showingSaveToCollection = true
                } label: {
                    Image(systemName: "folder.badge.plus")
                        .font(.system(size: 12, weight: .semibold))
                }
                .buttonStyle(.bordered)
                .frame(width: 40)
                .tooltip("Save to Collection", description: "Move this draft out of Drafts and into a collection.")
                .accessibilityLabel("Save to Collection")
                .popover(isPresented: $showingSaveToCollection, arrowEdge: .bottom) {
                    SaveToCollectionPopover(draftId: requestId)
                }
            } else {
                Spacer()
                    .frame(width: 40)
            }
            
        }
        .frame(alignment: .leading)
    }

    /// The standard methods, then any custom methods used by the drafts or the window's
    /// workspace's requests (always including this request's), minus those that can't carry
    /// the body.
    private var availableMethods: [HTTPMethod] {
        var customMethods = Set(
            appState.customMethodsInUse(workspaceId: windowState.workspaceId ?? request.workspaceId)
        )
        if !request.method.isStandard {
            customMethods.insert(request.method)
        }
        let methods = HTTPMethod.standard + customMethods.sorted { $0.rawValue < $1.rawValue }
        return methods.filter { method in
            !request.body.hasRequestBody || method.allowsRequestBody
        }
    }

    private func badgeRow(_ label: String, color: NSColor) -> some View {
        Text(label)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(Color(nsColor: (appearsActive ? color : .systemGray).badgeForeground))
            .padding(.leading, 6)
    }

    /// Switches between an HTTP request and a WebSocket as one undo step. A connection that's
    /// open stays open until the user disconnects.
    private func setKind(_ kind: HTTPRequestModel.Kind) {
        guard kind != request.kind else { return }
        let oldRequest = request
        request.switchKind(to: kind)
        if kind == .webSocket {
            windowState.selectedRequestTab = .body
        }
        windowState.undoRegistrar.register("Change Request Type", touching: windowState.currentRequestUndoScope, undo: { [oldRequest] in
            self.request = oldRequest
        }, redo: { [request] in
            self.request = request
        })
    }

    private func methodRow(_ method: HTTPMethod) -> some View {
        Text(method.rawValue)
            .font(.system(size: 12, weight: .medium))
            // Grays out with the rest of the toolbar while the window is inactive.
            .foregroundStyle(Color(nsColor: (appearsActive ? method.nsColor : .systemGray).badgeForeground))
            .tag(MethodMenuItem.method(method))
            .padding(.leading, 6)
    }

    private func setMethod(_ newMethod: HTTPMethod) {
        guard newMethod != request.method else { return }
        let oldRequest = request
        request.method = newMethod
        windowState.undoRegistrar.register("Change Method", touching: windowState.currentRequestUndoScope, undo: { [oldRequest] in
            self.request = oldRequest
        }, redo: { [request] in
            self.request = request
        })
    }
}

/// Lets the user type a method that isn't in the picker, such as PROPFIND or PURGE.
/// The system draws a prominent button's label in a pale white that's lost on a light accent, so
/// on one the label takes the theme's `accentForeground`. Otherwise it's left to the system.
private struct LightAccentLabel: ViewModifier {
    let theme: Theme

    func body(content: Content) -> some View {
        if theme.hasLightAccent {
            content.foregroundStyle(Color(nsColor: theme.accentForeground))
        } else {
            content
        }
    }
}

private struct CustomMethodPopover: View {
    let initialMethod: String
    /// False when the request has a body, so methods that can't carry one are refused.
    let allowsRequestBody: Bool
    let onCommit: (HTTPMethod) -> Void
    let onCancel: () -> Void

    @State private var text = ""
    @FocusState private var isFieldFocused: Bool

    private var trimmedText: String {
        text.trimmingCharacters(in: .whitespaces)
    }

    private var validationMessage: String? {
        if let message = HTTPMethod.validationMessage(for: trimmedText) {
            return message
        }
        if !allowsRequestBody, HTTPMethod(rawValue: trimmedText)?.allowsRequestBody == false {
            return "\(trimmedText.uppercased()) requests can't have a body. Remove the body first."
        }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Custom Method")
                .font(.headline)
            TextField("PROPFIND", text: $text)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 12, weight: .medium, design: .monospaced))
                .focused($isFieldFocused)
                .onChange(of: text) { _, newValue in
                    let uppercased = newValue.uppercased()
                    if uppercased != newValue {
                        text = uppercased
                    }
                }
                .onSubmit(commit)
                .accessibilityIdentifier("custom-method-field")
            if !trimmedText.isEmpty, let validationMessage {
                Text(validationMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Set", action: commit)
                    .keyboardShortcut(.defaultAction)
                    .disabled(validationMessage != nil)
                    .accessibilityIdentifier("custom-method-set")
            }
        }
        .padding()
        .frame(width: 260)
        .onAppear {
            text = initialMethod
            isFieldFocused = true
        }
    }

    private func commit() {
        guard validationMessage == nil, let method = HTTPMethod(rawValue: trimmedText) else { return }
        onCommit(method)
    }
}

struct RequestToolbarSendButton: View {
    @Binding var request: HTTPRequestModel
    let isHistory: Bool
    let isLoading: Bool
    /// The response is an open event stream; stopping it keeps its events.
    var isStreaming = false
    /// For a connection: its state, nil while it's closed.
    var connectionState: ConnectionSession.State? = nil
    let onSend: () -> Void
    let onCancel: () -> Void
    /// Shows only the icon, for when the window is too small for the full toolbar.
    var isCondensed = false

    @State private var showStopButton = false
    @State private var cooldownTask: Task<Void, Never>?
    @Environment(\.theme) private var theme

    var body: some View {
        Group {
            if request.isConnection {
                connectionButton
            // A stream is long-lived by nature, so its Stop button shows straight away.
            } else if isLoading && (showStopButton || isStreaming) {
                Button(action: onCancel) {
                    label("Stop", systemImage: "stop.fill")
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .tooltip(
                    isStreaming ? "Stop Stream" : "Cancel Request",
                    description: isStreaming ? "Close the stream and keep the events received so far." : "Abandon the request without recording a response.",
                    shortcutAside: "⌘."
                )
                .accessibilityIdentifier("request-stop-button")
            } else {
                Button(action: onSend) {
                    label("Send", systemImage: "paperplane.fill")
                        .modifier(LightAccentLabel(theme: theme))
                }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(isLoading || isMissingURL)
                    .tooltip(
                        isHistory ? "Replay Request" : "Send Request",
                        description: sendDescription,
                        shortcutAside: "⌘↩"
                    )
                    .accessibilityIdentifier("request-send-button")
            }
        }
        .onAppear {
            showStopButton = isLoading
        }
        .onChange(of: isLoading) { _, newValue in
            cooldownTask?.cancel()

            if newValue {
                showStopButton = false
                cooldownTask = Task {
                    try? await Task.sleep(for: .seconds(1))

                    guard !Task.isCancelled else { return }
                    showStopButton = true
                }
            } else {
                showStopButton = false
                cooldownTask = nil
            }
        }
        .onDisappear {
            cooldownTask?.cancel()
            cooldownTask = nil
        }
    }

    /// Connect, or once connecting or connected, Disconnect. ⌘↩ connects; while connected it
    /// sends the selected message instead (the Request menu's item), so Disconnect takes ⌘.
    @ViewBuilder
    private var connectionButton: some View {
        if let connectionState {
            Button(action: onCancel) {
                connectionLabel(connectionState == .connecting ? "Cancel" : "Disconnect", systemImage: "bolt.slash.fill")
            }
            .buttonStyle(.borderedProminent)
            .tint(.red)
            .disabled(connectionState == .closing)
            .tooltip(
                connectionState == .connecting ? "Cancel Connecting" : "Disconnect",
                description: connectionState == .connecting
                    ? "Stop opening the connection without recording it."
                    : "Close the connection and record it in History.",
                shortcutAside: "⌘."
            )
            .accessibilityIdentifier("request-disconnect-button")
        } else {
            Button(action: onSend) {
                connectionLabel("Connect", systemImage: "bolt.horizontal.fill")
                    .modifier(LightAccentLabel(theme: theme))
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(isHistory || isMissingURL || request.kind != .webSocket)
            .tooltip(
                "Connect",
                description: connectDescription,
                shortcutAside: isHistory ? nil : "⌘↩"
            )
            .accessibilityIdentifier("request-connect-button")
        }
    }

    /// Connect, Cancel and Disconnect share the widest one's width, so the toolbar doesn't shift as
    /// a connection opens and closes.
    private func connectionLabel(_ title: String, systemImage: String) -> some View {
        ZStack {
            label("Disconnect", systemImage: "bolt.slash.fill", horizontalPadding: 8)
                .hidden()
                .accessibilityHidden(true)
            label(title, systemImage: systemImage, horizontalPadding: 8)
        }
    }

    private var connectDescription: String {
        if isHistory { return "Open the request to connect." }
        if request.kind != .webSocket { return "This version of Relay can't open this kind of connection." }
        if isMissingURL { return "Enter a ws:// or wss:// URL to connect." }
        return "Open the connection, running its pre-connect scripts first."
    }

    /// `horizontalPadding` gives longer labels, such as Disconnect, room inside the button's ends.
    @ViewBuilder
    private func label(_ title: String, systemImage: String, horizontalPadding: CGFloat = 0) -> some View {
        if isCondensed {
            Image(systemName: systemImage)
                .frame(width: 20)
                .padding(.horizontal, horizontalPadding / 2)
                .accessibilityLabel(title)
        } else {
            HStack(spacing: 4) {
                Image(systemName: systemImage)
                Text(title)
            }
            .padding(.horizontal, horizontalPadding)
            .frame(minWidth: 68)
        }
    }

    private var isMissingURL: Bool {
        request.url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var sendDescription: String {
        if isMissingURL {
            return "Enter a valid url to send a request."
        }
        return isHistory ? "Resend an identical request." : "Send this request and show its response."
    }
}


/// A connection's state beside its URL: grey while closed, amber while opening, green while open,
/// red when the last attempt failed.
private struct ConnectionStateDot: View {
    let requestId: UUID
    @Environment(AppState.self) private var appState
    @Environment(WindowState.self) private var windowState
    @Environment(\.appearsActive) private var appearsActive

    private enum Status {
        case closed, connecting, open, failed

        var color: Color {
            switch self {
            case .closed: .gray
            case .connecting: .orange
            case .open: .green
            case .failed: .red
            }
        }

        var title: String {
            switch self {
            case .closed: "Not Connected"
            case .connecting: "Connecting…"
            case .open: "Connected"
            case .failed: "Connection Failed"
            }
        }
    }

    private var status: Status {
        if !windowState.isViewingHistory, let connection = appState.connection(for: requestId) {
            return connection.state == .connecting ? .connecting : .open
        }
        // The last attempt: a refused handshake, a failed script or a connection that broke.
        guard let response = appState.responses[requestId] else { return .closed }
        if response.statusCode == 0 { return .failed }
        if case .error = response.transcript?.endReason { return .failed }
        return .closed
    }

    var body: some View {
        let status = status
        Circle()
            .fill(appearsActive ? status.color : .gray)
            .frame(width: 8, height: 8)
            .help(status.title)
            .accessibilityLabel(status.title)
            .accessibilityIdentifier("request-connection-state")
    }
}
