import SwiftUI

enum ResponseTab: String, CaseIterable, Identifiable {
    case body = "Body"
    /// A streamed response's messages, such as server-sent events. Shown only for one.
    case events = "Events"
    case headers = "Headers"
    case timeline = "Timeline"
    case tests = "Tests"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .body: "doc.text"
        case .events: "dot.radiowaves.left.and.right"
        case .headers: "list.bullet.rectangle"
        case .timeline: "clock"
        case .tests: "checklist"
        }
    }

    /// The tab's name: a connection's transcript is its messages.
    func title(isConnection: Bool) -> String {
        isConnection && self == .events ? "Messages" : rawValue
    }

    /// One sentence on what the tab shows, for a connection's response.
    func tooltipDescription(isConnection: Bool) -> String {
        guard isConnection else { return tooltipDescription }
        switch self {
        case .events: return "The messages sent and received, as they happened."
        case .headers: return "The headers of the opening handshake, sent and received."
        case .timeline: return "How long each stage of the handshake took."
        default: return tooltipDescription
        }
    }

    /// One sentence on what the tab shows, for its tooltip.
    var tooltipDescription: String {
        switch self {
        case .body: "The content the server sent back."
        case .events: "The events the server streamed, as they arrived."
        case .headers: "The headers sent with the request and received in the response."
        case .timeline: "How long each stage of the request took."
        case .tests: "The results of the request's tests."
        }
    }
}

struct ResponseInspectorView: View {
    @Environment(AppState.self) private var appState
    @Environment(WindowState.self) private var windowState
    @Environment(CollectionSettingsNavigation.self) private var itemVariablesNavigation
    @Environment(WorkspaceManagerNavigation.self) private var workspaceManagerNavigation
    @Environment(\.openWindow) private var openWindow
    /// The tab picked, kept on the window so it can be switched from outside the view.
    private var selectedTab: ResponseTab {
        get { windowState.selectedResponseTab }
        nonmutating set { windowState.selectedResponseTab = newValue }
    }
    /// The user picked a tab during the current send, so a stream opening doesn't switch to Events.
    @State private var pickedTabDuringSend = false
    /// The errors of the GraphQL response on screen, parsed off the main actor.
    @State private var graphQLErrors: (responseId: UUID?, errors: [GraphQLResponseErrors.Entry]) = (nil, [])

    private struct GraphQLErrorsKey: Equatable {
        var responseId: UUID
        var isGraphQL: Bool
    }

    var body: some View {
        if let response = windowState.currentResponse {
            VStack(spacing: 0) {
                // Combined status badge + tab bar, condensing both together when the
                // pane is too narrow to show them in full.
                ViewThatFits(in: .horizontal) {
                    tabBar(response: response, isCondensed: false)
                    tabBar(response: response, isCondensed: true)
                }
                .frame(height: TabBarMetrics.height)
                .background(WindowBackgroundMaterial())
                .padding(.vertical, TabBarMetrics.verticalPadding)
                .padding(.horizontal, 8)

                Divider()

                // Tab content
                tabContent(response: response)
            }
            // A stream or connection opening, or a recorded one coming into view, shows its messages.
            .onChange(of: response.id, initial: true) {
                guard response.transcript != nil else { return }
                if !(windowState.isCurrentRequestLoading && pickedTabDuringSend) {
                    selectedTab = .events
                }
            }
            .onChange(of: windowState.isCurrentRequestLoading) { _, isLoading in
                if isLoading { pickedTabDuringSend = false }
            }
        } else if windowState.isCurrentRequestLoading || windowState.currentConnection != nil {
            VStack(spacing: 12) {
                ProgressView()
                    .controlSize(.large)
                Text(windowState.currentConnection != nil ? "Connecting…" : "Sending request…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .top) { tabBarDivider }
        } else {
            VStack(spacing: 8) {
                PlaceholderImage("Satellite", width: 112)
                    .padding(.bottom, 24)
                Text("Awaiting Response")
                    .font(.system(size: 18).weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(isConnection ? "Connect to see its messages" : "Send a request to see its response")
                    .font(.system(size: 13).weight(.regular))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .top) { tabBarDivider }
        }
    }

    /// Whether the request on screen is a connection, whose transcript is the response.
    private var isConnection: Bool {
        windowState.currentRequest?.isConnection == true
    }

    /// The tabs for `response`: Events only for a transcript, and for a connection, no Body and
    /// Tests only when scripts ran.
    private func tabs(for response: HTTPResponseModel) -> [ResponseTab] {
        ResponseTab.allCases.filter { tab in
            switch tab {
            case .events: response.transcript != nil
            case .body: !isConnection
            case .tests: !isConnection || response.scriptReport != nil
            case .headers, .timeline: true
            }
        }
    }

    /// Where the divider under the tab bar would be, so the request editor's continues across
    /// the inspector while there's no response.
    private var tabBarDivider: some View {
        Divider()
            .padding(.top, TabBarMetrics.bandHeight)
    }

    private func tabBar(
        response: HTTPResponseModel,
        isCondensed: Bool
    ) -> some View {
        HStack(spacing: 8) {
            HTTPStatusBadge(
                statusCode: response.statusCode,
                isCondensed: isCondensed,
                failureTitle: response.failureTitle,
                failureDetail: response.statusText
            )
            if let live = windowState.currentLiveStream {
                StreamingCapsule(isStopping: live.state == .stopping, isCondensed: isCondensed)
            }
            if response.connection?.acceptedUntrustedCertificate == true {
                UntrustedCertificateCapsule(isCondensed: isCondensed)
            }
            CapsulePicker(
                selection: tabSelection(for: response),
                items: tabs(for: response),
                isCondensed: isCondensed,
                icon: \.icon,
                tooltip: { tooltip(for: $0, response: response) },
                // Text-only tabs match the picker's 19 pt leading padding; capsules bring their own.
                trailingPadding: { capsuleText(for: $0, response: response) == nil ? 19 : 8 }
            ) { tab in
                // Text only, like the request editor's tabs; icons show only when condensed.
                HStack(spacing: 6) {
                    Text(tab.title(isConnection: isConnection))
                        .font(.default)
                    if let text = capsuleText(for: tab, response: response) {
                        if tab == .tests, response.scriptReport?.hasFailures == true {
                            // A failing test is easy to miss behind a passing status, so it's red.
                            Text(text)
                                .font(.system(size: 8, weight: .bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1)
                                .background(Capsule().fill(Color.red))
                        } else {
                            // Coloured like the request editor's count badges: the tab's own text
                            // colour, on a fill of it that's lighter on the selected tab.
                            Text(text)
                                .font(.system(size: 8, weight: .bold))
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1)
                                .background(
                                    Capsule()
                                        .fill(.primary.opacity(tab == selectedTab ? 0.2 : 0.4))
                                )
                        }
                    }
                }
            }
            .layoutPriority(9.0)
            Spacer(minLength: 0)
            // At the trailing edge, apart from the status and tabs.
            if let connection = windowState.currentConnection, connection.state != .connecting {
                StreamingCapsule(isStopping: connection.state == .closing, isCondensed: isCondensed, isConnection: true)
            }
            // At the trailing edge, apart from the status and tabs.
            if let redirects = response.redirects, !redirects.isEmpty {
                RedirectsCapsule(redirects: redirects, finalStatusCode: response.statusCode, isCondensed: isCondensed) {
                    tabSelection(for: response).wrappedValue = .headers
                }
            }
        }
    }

    /// The tab shown: Events falls back to Body for a response that didn't stream, and a
    /// connection, which has no body, shows its messages, or its headers when it has none.
    private func visibleTab(for response: HTTPResponseModel) -> ResponseTab {
        let available = tabs(for: response)
        if available.contains(selectedTab) { return selectedTab }
        if selectedTab == .events || selectedTab == .tests { return available.contains(.body) ? .body : (available.contains(.events) ? .events : .headers) }
        return available.contains(.events) ? .events : .headers
    }

    private func tabSelection(for response: HTTPResponseModel) -> Binding<ResponseTab> {
        Binding(
            get: { visibleTab(for: response) },
            set: { tab in
                selectedTab = tab
                if windowState.isCurrentRequestLoading { pickedTabDuringSend = true }
            }
        )
    }

    /// The capsule after a tab's name: Timeline's total duration, how many events streamed, and
    /// how many tests passed.
    private func capsuleText(for tab: ResponseTab, response: HTTPResponseModel) -> String? {
        switch tab {
        case .events:
            return response.transcript.map { (isConnection ? $0.messageCount : $0.eventCount).formatted() }
        case .timeline:
            return response.timing.formattedTotal
        case .tests:
            guard let report = response.scriptReport else { return nil }
            if report.countedTotal > 0 {
                return "\(report.passedCount)/\(report.countedTotal)"
            }
            return report.errors.isEmpty ? nil : "!"
        case .body, .headers:
            return nil
        }
    }

    /// Names the tab, which matters most when condensed to icons, with the same capsule as its tab.
    private func tooltip(for tab: ResponseTab, response: HTTPResponseModel) -> Tooltip {
        Tooltip(
            title: tab.title(isConnection: isConnection),
            description: tab.tooltipDescription(isConnection: isConnection),
            badge: capsuleText(for: tab, response: response).map { .text($0) }
        )
    }

    @ViewBuilder
    private func tabContent(response: HTTPResponseModel) -> some View {
        switch visibleTab(for: response) {
        case .body where windowState.currentLiveStream != nil:
            EmptyStateView(
                icon: "dot.radiowaves.left.and.right",
                title: "Streaming",
                subtitle: "The raw body appears when the stream ends. Events arrive in the Events tab."
            )
        case .body where response.statusCode == 0 && response.bodyData.isEmpty
            && response.connection?.failedCertificateVerification != true
            && response.connection?.neededClientCertificate != true:
            // Nothing arrived, so the body is where the reason goes.
            EmptyStateView(
                icon: "exclamationmark.triangle",
                title: response.failureTitle ?? "Connection Failure",
                subtitle: response.statusText
            )
        case .body:
            VStack(spacing: 0) {
                if response.statusCode == 0, response.connection?.failedCertificateVerification == true {
                    CertificateFailureBanner(message: response.statusText, turnOffVerification: turnOffVerificationAction)
                        .padding([.horizontal, .top], 8)
                }
                if response.statusCode == 0, response.connection?.neededClientCertificate == true {
                    ClientCertificateBanner(message: response.statusText, openCertificates: openCertificatesAction)
                        .padding([.horizontal, .top], 8)
                }
                if !graphQLErrors.errors.isEmpty, graphQLErrors.responseId == response.id {
                    GraphQLErrorsBanner(errors: graphQLErrors.errors)
                        .padding([.horizontal, .top], 8)
                }
                ResponseBodyView(response: response)
            }
            .task(id: GraphQLErrorsKey(responseId: response.id, isGraphQL: isGraphQLRequest)) {
                await loadGraphQLErrors(for: response)
            }
        case .headers:
            ResponseHeadersView(
                requestMethod: response.requestSnapshot?.method ?? "",
                requestURL: response.requestSnapshot?.url ?? "",
                queryParams: response.requestSnapshot?.queryParams ?? [],
                httpVersion: response.httpVersion,
                requestHeaders: response.requestSnapshot?.headers ?? [],
                responseStatusCode: response.statusCode,
                responseStatusText: response.statusText,
                responseHeaders: response.headers,
                redirects: response.redirects ?? [],
                proxy: response.connection?.proxy,
                clientCertificate: response.connection?.clientCertificate
            )
        case .events:
            if let transcript = response.transcript {
                if isConnection {
                    connectionTranscript(transcript, response: response)
                } else {
                    let live = windowState.currentLiveStream
                    TranscriptView(
                        transcript: transcript,
                        liveStartedAt: live?.startedAt,
                        isStopping: live?.state == .stopping,
                        byteCount: live?.byteCount ?? response.size,
                        duration: response.timing.contentTransfer
                    )
                    .id(response.id)
                }
            }
        case .timeline:
            ResponseTimelineView(
                timing: response.timing,
                responseSize: response.formattedSize,
                isStream: response.transcript != nil,
                redirects: response.redirects ?? [],
                finalStatusCode: response.statusCode
            )
        case .tests:
            ResponseTestsView(report: response.scriptReport, onReveal: reveal)
                .id(response.id)
        }
    }

    /// A connection's messages, live while it's open, with a notice when the request has changed
    /// since it connected.
    @ViewBuilder
    private func connectionTranscript(_ transcript: MessageTranscript, response: HTTPResponseModel) -> some View {
        let connection = windowState.currentConnection
        VStack(spacing: 0) {
            if response.statusCode == 0 || response.statusCode >= 300, response.connection?.failedCertificateVerification == true {
                CertificateFailureBanner(message: response.statusText, turnOffVerification: turnOffVerificationAction)
                    .padding([.horizontal, .top], 8)
            }
            if connection?.needsReconnect == true, let id = windowState.currentRequestId {
                ReconnectBanner {
                    appState.connect(id, undoWith: windowState.undoRegistrar)
                }
                .padding([.horizontal, .top], 8)
            }
            TranscriptView(
                transcript: transcript,
                mode: .messages,
                liveStartedAt: connection?.openedAt,
                isStopping: connection?.state == .closing,
                byteCount: response.size,
                duration: transcript.messages.last?.offset ?? 0,
                lastPingRoundTrip: connection?.lastPingRoundTrip,
                onClear: connection.flatMap { _ in windowState.currentRequestId }.map { id in { appState.clearTranscript(id) } }
            )
            .id(response.id)
        }
    }

    /// Turns certificate verification off for the request on screen, as an undo step. Nil in
    /// history, or once the request already turns it off.
    private var turnOffVerificationAction: (() -> Void)? {
        guard !windowState.isViewingHistory,
              let id = windowState.currentRequestId,
              let request = appState.requests[id],
              request.settings.verifiesCertificates != false else { return nil }
        return {
            var settings = request.settings
            settings.verifiesCertificates = false
            appState.setRequestSettings(of: .request(id), to: settings, undoWith: windowState.undoRegistrar)
        }
    }

    /// Opens the Certificates tab of the workspace on screen.
    private var openCertificatesAction: (() -> Void)? {
        guard let workspaceId = windowState.workspaceId else { return nil }
        return {
            workspaceManagerNavigation.show(.workspaceCertificates(workspaceId))
            openWindow(id: "workspace-manager")
        }
    }

    /// Whether the request on screen has a GraphQL body, whose errors get a banner.
    private var isGraphQLRequest: Bool {
        guard case .graphQL = windowState.currentRequest?.body else { return false }
        return true
    }

    private func loadGraphQLErrors(for response: HTTPResponseModel) async {
        guard isGraphQLRequest else {
            graphQLErrors = (response.id, [])
            return
        }
        let data = response.bodyData
        let errors = await Task.detached(priority: .userInitiated) { GraphQLResponseErrors.parse(data) }.value
        guard !Task.isCancelled else { return }
        graphQLErrors = (response.id, errors)
    }

    /// Shows a script line: the request's own in its Scripts tab, a collection's or folder's in
    /// Collection Settings.
    private func reveal(_ origin: ScriptOrigin, line: Int?) {
        let target = ScriptRevealTarget(owner: origin.owner, phase: origin.phase, line: line)
        switch origin.owner {
        case .request(let id):
            // A history entry is shown under its own id, so point at the request on screen.
            windowState.selectedRequestTab = .scripts
            windowState.scriptReveal = ScriptRevealTarget(owner: .request(windowState.currentRequestId ?? id), phase: origin.phase, line: line)
        case .collection(let id):
            itemVariablesNavigation.show(.collection(id), tab: .scripts, revealing: target)
            openWindow(id: "item-variables")
        case .folder(let id):
            itemVariablesNavigation.show(.folder(id), tab: .scripts, revealing: target)
            openWindow(id: "item-variables")
        }
    }
}


/// Beside the status badge while a response streams or a connection is open.
private struct StreamingCapsule: View {
    let isStopping: Bool
    let isCondensed: Bool
    var isConnection = false

    private var title: String {
        if isConnection { return isStopping ? "Closing" : "Connected" }
        return isStopping ? "Stopping" : "Streaming"
    }

    var body: some View {
        HStack(spacing: 5) {
            if isConnection && !isStopping {
                Circle()
                    .fill(.green)
                    .frame(width: 7, height: 7)
            } else {
                ProgressView()
                    .controlSize(.mini)
            }
            if !isCondensed {
                Text(title)
                    .font(.system(size: 11, weight: .medium))
            }
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 8)
        .frame(height: 22)
        .background(Capsule().fill(Color.primary.opacity(0.08)))
        .fixedSize()
        .tooltip(title, description: isConnection
            ? nil
            : "The response is an event stream that's still open. Stop it to keep what arrived.")
        .accessibilityIdentifier(isConnection ? "response-messages-connected" : "response-events-streaming")
    }
}

/// Above a connection's messages when the request's URL, headers, auth or handshake settings have
/// changed since it connected: they apply from the next connection.
private struct ReconnectBanner: View {
    let reconnect: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "arrow.triangle.2.circlepath")
                .foregroundStyle(.secondary)
            // Not `fixedSize(vertical:)`, which would make this the column's minimum height at
            // zero width (about 1,000pt) and push the main window's content up past the toolbar.
            Text("The request has changed since it connected. Reconnect to apply the changes.")
                .font(.callout)
            Spacer(minLength: 8)
            Button("Reconnect", action: reconnect)
                .controlSize(.small)
                .accessibilityIdentifier("response-messages-reconnect")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.06)))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("response-messages-reconnect-banner")
    }
}

/// Beside the status badge when the response came through redirects; shows them in Headers.
private struct RedirectsCapsule: View {
    let redirects: [RedirectHop]
    let finalStatusCode: Int
    let isCondensed: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: "arrow.turn.up.right")
                    .font(.system(size: 10, weight: .semibold))
                Text(isCondensed ? redirects.count.formatted() : title)
                    .font(.system(size: 11, weight: .medium))
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 8)
            .frame(height: 22)
            .background(Capsule().fill(Color.primary.opacity(0.08)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .tooltip(title, description: "\(chain).")
        .accessibilityLabel(title)
        .accessibilityIdentifier("response-redirects-capsule")
    }

    private var title: String {
        redirects.count == 1 ? "1 Redirect" : "\(redirects.count.formatted()) Redirects"
    }

    /// The statuses in order, ending with the final one, such as "301 → 302 → 200".
    private var chain: String {
        (redirects.map { String($0.statusCode) } + [String(finalStatusCode)]).joined(separator: " → ")
    }
}
