import SwiftUI

/// What a window's sidebar shows, chosen with the switch in the toolbar or from the View menu.
enum SidebarMode: CaseIterable, Identifiable {
    case requests
    case agent

    var id: Self { self }

    var title: String {
        switch self {
        case .requests: "Requests"
        case .agent: "Agent"
        }
    }

    var tooltipDescription: String {
        switch self {
        case .requests: "View and manage collections and drafts."
        case .agent: "Drive the app with a coding agent."
        }
    }

    @ViewBuilder
    var icon: some View {
        switch self {
        case .requests:
            Image(systemName: "list.bullet")
                .font(.system(size: 15))
        case .agent:
            AgentIcon(height: 16)
        }
    }

    /// The digit of its ⌥⌘ shortcut. ⌘1–⌘7 belong to the request editor's tabs.
    var shortcutDigit: Character {
        switch self {
        case .requests: "1"
        case .agent: "2"
        }
    }
}

/// The Agent's icon: lines under a star in the primary style. Also Settings' Agent pane's icon.
struct AgentIcon: View {
    var height: CGFloat
    /// The lines' style. Secondary in the toolbar; Settings' sidebar passes a lighter accent, since
    /// `.secondary` there resolves to gray rather than to the tinted star's color.
    var linesStyle: AnyShapeStyle = AnyShapeStyle(.secondary)

    var body: some View {
        // Two template images, since one can only take a single color. They share a canvas, so
        // they line up.
        ZStack {
            Image("SidebarAgentLines")
                .resizable()
                .scaledToFit()
                .foregroundStyle(linesStyle)
            Image("SidebarAgentStar")
                .resizable()
                .scaledToFit()
        }
        .frame(height: height)
    }
}

/// The toolbar's switch between the sidebar's modes. A button per mode rather than a segmented
/// picker, whose segments can't have tooltips of their own.
struct SidebarModePicker: View {
    @Binding var selection: SidebarMode
    /// A dot on the Agent button while the agent is waiting on an approval out of view.
    var isAgentWaiting = false
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: 0) {
            ForEach(SidebarMode.allCases) { mode in
                button(for: mode)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sidebar.modePicker")
    }

    private func button(for mode: SidebarMode) -> some View {
        let isSelected = selection == mode
        let shortcut = "⌥⌘\(mode.shortcutDigit)"

        return Button {
            selection = mode
        } label: {
            mode.icon
                .frame(width: 38, height: 36)
                .overlay(alignment: .topTrailing) {
                    if mode == .agent, isAgentWaiting {
                        Circle()
                            .fill(theme.accentColor)
                            .frame(width: 7, height: 7)
                            .padding(.top, 7)
                            .padding(.trailing, 8)
                            .accessibilityLabel("Waiting for Approval")
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(SidebarModeButtonStyle(isSelected: isSelected))
        .accessibilityLabel(mode.title)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
        .tooltip(mode.title, description: mode.tooltipDescription, shortcutAside: shortcut)
    }
}

private struct SidebarModeButtonStyle: ButtonStyle {
    let isSelected: Bool

    func makeBody(configuration: Configuration) -> some View {
        Content(configuration: configuration, isSelected: isSelected)
    }

    // Hover state lives in a real View so SwiftUI gives it storage; a ButtonStyle isn't a view.
    private struct Content: View {
        let configuration: Configuration
        let isSelected: Bool
        @Environment(\.controlActiveState) private var controlActiveState
        @State private var isHovered = false

        var body: some View {
            configuration.label
                .foregroundStyle(controlActiveState == .key ? .primary : .secondary)
                .background {
                    Capsule()
                        .fill(Color.primary.opacity(fillOpacity))
                        .padding(4)
                        // Here rather than around the change of mode, which would hold the bottom
                        // bar on screen over the prompt field until the animation ended.
                        .animation(.easeInOut(duration: 0.05), value: isSelected)
                }
                .onHover { isHovered = $0 }
        }

        private var fillOpacity: Double {
            if isSelected {
                if configuration.isPressed { return 0.25 }
                return isHovered ? 0.2 : 0.15
            }
            if configuration.isPressed { return 0.15 }
            return isHovered ? 0.08 : 0
        }
    }
}

/// `SidebarModePicker` with its dot worked out from the window's chat. Its own view, so that a chat
/// changing doesn't update the whole sidebar.
struct AgentAwareModePicker: View {
    @Binding var selection: SidebarMode
    let chatId: UUID
    @Environment(AgentController.self) private var agent

    var body: some View {
        SidebarModePicker(
            selection: $selection,
            isAgentWaiting: selection != .agent && agent.session(id: chatId).hasPendingApproval
        )
    }
}
