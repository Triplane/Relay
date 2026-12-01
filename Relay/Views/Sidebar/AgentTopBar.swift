import SwiftUI

/// The sidebar's top bar in Agent mode, in place of the workspace menu: the chat's title and
/// New Chat and History buttons. It sits in the same `TabBarMetrics` row, so it lines up with the editor's and
/// inspector's tab bars. History opens `AgentHistoryView`.
struct AgentTopBar: View {
    let title: String
    var canStartNewChat = false
    var newChat: () -> Void = {}
    var showHistory: () -> Void = {}
    @Environment(\.theme) private var theme
    /// The title's width on one line, and the width it's given.
    @State private var fullWidth: CGFloat = 0
    @State private var shownWidth: CGFloat = 0

    /// From the bar's edge to the title, so the title lines up with the conversation's text.
    private static let titleInset: CGFloat = 4

    var body: some View {
        HStack(spacing: 8) {
            // Before the spacer, which would otherwise take a share of the room a title needs.
            titleLabel
                .layoutPriority(1)
            Spacer(minLength: 0)
            newChatButton
            historyButton
        }
    }

    private var titleLabel: some View {
        Text(verbatim: title)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.primary)
            .lineLimit(1)
            .truncationMode(.tail)
            // Compares the title's full width with the room it has, so the tooltip only appears
            // when there's more to read, like an expansion tooltip.
            .background {
                Text(verbatim: title)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                    .fixedSize()
                    .hidden()
                    .onGeometryChange(for: CGFloat.self, of: \.size.width) { fullWidth = $0 }
            }
            .onGeometryChange(for: CGFloat.self, of: \.size.width) { shownWidth = $0 }
            .padding(.leading, Self.titleInset)
            .tooltip(title, isEnabled: isTitleTruncated)
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("sidebar.agent.title")
    }

    private var isTitleTruncated: Bool {
        fullWidth > shownWidth + 0.5
    }

    private var newChatButton: some View {
        Button(action: newChat) {
            Image(systemName: "square.and.pencil")
                .font(.system(size: 13, weight: .regular))
                .frame(width: 28, height: 28)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .glassEffect(theme.glass.interactive(), in: Circle())
        .disabled(!canStartNewChat)
        .accessibilityLabel("New Chat Thread")
        .accessibilityIdentifier("sidebar.agent.newChatButton")
        .tooltip("New Chat Thread")
    }

    private var historyButton: some View {
        Button(action: showHistory) {
            HStack(spacing: 5) {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.system(size: 12, weight: .regular))
                    .foregroundStyle(.secondary)
                Text("History")
            }
            .padding(.horizontal, 10)
            // As tall as the workspace menu it replaces.
            .frame(height: 28)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .glassEffect(theme.glass.interactive(), in: Capsule())
        .fixedSize()
        .accessibilityIdentifier("sidebar.agent.historyButton")
        .tooltip("History", description: "Open an earlier agent thread.")
    }
}

/// `AgentTopBar` for the window's chat. Its own view, so that a chat changing updates only this.
struct AgentTopBarContainer: View {
    let chatId: UUID
    let newChat: () -> Void
    let showHistory: () -> Void
    @Environment(AgentController.self) private var agent

    var body: some View {
        let session = agent.session(id: chatId)
        AgentTopBar(
            title: session.conversation.title,
            canStartNewChat: session.hasMessages,
            newChat: newChat,
            showHistory: showHistory
        )
    }
}
