import SwiftUI

/// The main window's toolbar indicator while connections are open: their count, and a popover
/// listing them with Show and Disconnect. Connections belong to their requests, not to windows, so
/// this is how to find one whose window was closed.
struct OpenConnectionsButton: View {
    @Environment(AppState.self) private var appState
    @Environment(WindowState.self) private var windowState
    @State private var isShowingList = false

    var body: some View {
        let count = appState.connections.count
        Button {
            isShowingList.toggle()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "bolt.horizontal.fill")
                Text(count.formatted())
                    .monospacedDigit()
            }
        }
        .tooltip(count == 1 ? "1 Open Connection" : "\(count) Open Connections")
        .accessibilityLabel(count == 1 ? "1 open connection" : "\(count) open connections")
        .accessibilityIdentifier("toolbar-connections-button")
        .popover(isPresented: $isShowingList, arrowEdge: .bottom) {
            OpenConnectionsList(onShow: { isShowingList = false })
                .environment(appState)
                .environment(windowState)
        }
    }
}

/// One striped row per connection, laid out like the Variables popover: a click shows the request,
/// and Show and Disconnect are in its overflow menu, with Disconnect All in the bar along the bottom.
private struct OpenConnectionsList: View {
    let onShow: () -> Void
    @Environment(AppState.self) private var appState
    @Environment(WindowState.self) private var windowState

    private static let iconWidth: CGFloat = 18

    var body: some View {
        let connections = appState.activeConnections
        VStack(alignment: .leading, spacing: 0) {
            ListPopoverHeader(title: "Open Connections", count: connections.count, itemName: "connection")

            if connections.isEmpty {
                ListPopoverEmptyState(systemImage: "bolt.horizontal", text: "No connections are open")
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(connections.enumerated()), id: \.element.requestId) { index, item in
                            row(requestId: item.requestId, session: item.session)
                                .listPopoverRow(index: index)
                        }
                    }
                    .padding(.vertical, 6)
                }
                .frame(maxHeight: .infinity)
            }

            ListPopoverFooter {
                Spacer(minLength: 0)
                ListPopoverFooterButton(title: "Disconnect All", systemImage: "bolt.slash") {
                    appState.disconnectAll(code: AppState.normalClosure)
                }
                .disabled(connections.isEmpty)
                .accessibilityIdentifier("toolbar-connections-disconnect-all")
            }
        }
        .frame(width: 380, height: 300, alignment: .top)
        .accessibilityIdentifier("toolbar-connections-list")
    }

    private func row(requestId: UUID, session: ConnectionSession) -> some View {
        let request = appState.requests[requestId] ?? session.request
        let title = request.sidebarTitle(isDraft: appState.isDraft(requestId))
        let workspaceName = appState.workspace(withId: request.workspaceId)?.name
        return HStack(spacing: 8) {
            Circle()
                .fill(session.isOpen ? Color.green : Color.orange)
                .frame(width: 7, height: 7)
                .frame(width: Self.iconWidth, height: 18)
                .accessibilityHidden(true)

            Text(title)
                .font(.system(size: 13, weight: .medium))
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)

            Group {
                if let openedAt = session.openedAt, session.isOpen {
                    TimelineView(.periodic(from: openedAt, by: 1)) { context in
                        Text(TranscriptView.formatDuration(context.date.timeIntervalSince(openedAt)))
                            .monospacedDigit()
                    }
                } else {
                    Text(session.state == .connecting ? "Connecting…" : "Closing…")
                }
            }
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .help(workspaceName.map { "In \($0)" } ?? "")

            OverflowMenuButton(items: [
                OverflowMenuItem(title: "Show Request", systemImage: "arrow.right.circle") {
                    show(requestId, workspaceId: request.workspaceId)
                },
                .separator,
                OverflowMenuItem(title: "Disconnect", systemImage: "bolt.slash", isEnabled: session.state != .closing) {
                    appState.disconnect(requestId)
                },
            ], help: "Actions for \(title)")
            .accessibilityIdentifier("toolbar-connections-row-menu")
        }
        .contentShape(Rectangle())
        .onTapGesture { show(requestId, workspaceId: request.workspaceId) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("toolbar-connections-row")
    }

    /// Selects the request in this window, switching to its workspace first if it's in another.
    private func show(_ requestId: UUID, workspaceId: UUID) {
        if appState.hasWorkspace(workspaceId), workspaceId != windowState.workspaceId {
            windowState.selectWorkspace(workspaceId)
        }
        windowState.selectRequest(requestId)
        onShow()
    }
}
