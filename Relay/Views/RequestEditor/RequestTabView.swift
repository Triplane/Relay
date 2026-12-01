import SwiftUI

enum RequestTab: String, CaseIterable, Identifiable {
    case documentation = "Documentation"
    case params = "Params"
    case auth = "Auth"
    case headers = "Headers"
    case body = "Body"
    case scripts = "Scripts"
    case settings = "Settings"

    var id: String { rawValue }

    /// One sentence on what the tab holds, for its tooltip.
    var tooltipDescription: String {
        switch self {
        case .documentation: "Notes on what this request does and how to use it."
        case .params: "Query parameters added to the request's URL."
        case .auth: "Authentication method for the request."
        case .headers: "Headers sent with the request."
        case .body: "The content sent with the request."
        case .scripts: "Scripts that run before the request is sent or after its response."
        case .settings: "Timeout, redirect and certificate settings for sending the request."
        }
    }

    /// The digit that selects the tab with ⌘, in tab order: ⌘1 for Documentation through ⌘7.
    var shortcutDigit: Character {
        Character(String(Self.allCases.firstIndex(of: self)! + 1))
    }

    /// The full name, for the tab's tooltip, where there's room to spell out the label.
    var title: String {
        switch self {
        case .params: "Parameters"
        case .auth: "Authentication"
        default: rawValue
        }
    }

    /// The full name for a request of `kind`: a connection's Body tab holds its messages.
    func title(for kind: HTTPRequestModel.Kind) -> String {
        kind != .http && self == .body ? "Messages" : title
    }

    /// The tab's label for a request of `kind`.
    func label(for kind: HTTPRequestModel.Kind) -> String {
        kind != .http && self == .body ? "Messages" : rawValue
    }

    /// The tooltip's sentence for a request of `kind`.
    func tooltipDescription(for kind: HTTPRequestModel.Kind) -> String {
        guard kind != .http else { return tooltipDescription }
        switch self {
        case .body: return "Messages saved on the request, to send while it's connected."
        case .scripts: return "Scripts that run before connecting."
        case .settings: return "Timeout, certificate, proxy and WebSocket settings for the connection."
        case .headers: return "Headers sent with the opening handshake."
        default: return tooltipDescription
        }
    }

    var icon: String {
        switch self {
        case .params: "questionmark.circle"
        case .headers: "list.bullet.rectangle"
        case .body: "doc.text"
        case .auth: "lock"
        case .documentation: "text.alignleft"
        case .scripts: "applescript"
        case .settings: "gearshape"
        }
    }

    /// Whether the label is always the icon, even when there's room for the name.
    fileprivate var isIconOnly: Bool {
        self == .documentation || self == .settings
    }

    /// The padding before the label. Badged tabs take more, so the label and the badge after it
    /// sit centred in the capsule instead of crowding its leading edge.
    fileprivate var leadingPadding: CGFloat {
        switch self {
        case .params, .headers, .body, .auth, .scripts, .settings: 23
        case .documentation: 19
        }
    }

    /// The padding after the label: a count or dot badge sits in it, and the others match their
    /// leading padding.
    fileprivate var trailingPadding: CGFloat {
        switch self {
        case .params, .headers, .body, .auth, .scripts, .settings: 25
        case .documentation: 19
        }
    }
}

struct RequestTabView: View {
    @Binding var request: HTTPRequestModel
    @Binding var selectedTab: RequestTab
    @Environment(AppState.self) private var appState
    @Environment(WindowState.self) private var windowState
    @Environment(WorkspaceManagerNavigation.self) private var workspaceManagerNavigation
    @Environment(CollectionSettingsNavigation.self) private var itemVariablesNavigation
    @Environment(\.openWindow) private var openWindow
    @Environment(\.controlActiveState) private var controlActiveState

    var body: some View {
        VStack(spacing: 0) {
            // Tab bar, showing only icons when the pane is too narrow for the labels.
            ViewThatFits(in: .horizontal) {
                tabBar(isCondensed: false)
                tabBar(isCondensed: true)
            }
            .frame(height: TabBarMetrics.height)
            .background(WindowBackgroundMaterial())
            .padding(.vertical, TabBarMetrics.verticalPadding)
            .padding(.horizontal, 8)

            Divider()

            // Tab content
            tabContent
        }
    }

    private func tabBar(isCondensed: Bool) -> some View {
        HStack(spacing: 0) {
            Spacer()
                .frame(width: 1, height: 1)
            // Labels are text only to save room, except Documentation and Settings, which are always
            // icons.
            CapsulePicker(
                selection: $selectedTab,
                isCondensed: isCondensed,
                icon: \.icon,
                tooltip: tooltip(for:),
                leadingPadding: \.leadingPadding,
                trailingPadding: \.trailingPadding
            ) { tab in
                Group {
                    if tab.isIconOnly {
                        Image(systemName: tab.icon)
                            .font(.system(size: 12, weight: .medium))
                            .accessibilityLabel(tab.rawValue)
                    } else {
                        Text(tab.label(for: request.kind))
                            .font(.default)
                    }
                }
                .overlay(alignment: .trailing) {
                    badgeView(for: tab)
                }
            }
            Spacer(minLength: 0)
        }
    }

    // MARK: - Badges

    /// The tab's badge: a count of enabled rows, or a dot when the tab has something set. Nil for
    /// tabs without one.
    private func badge(for tab: RequestTab) -> Tooltip.Badge? {
        switch tab {
        case .params:
            .count(request.queryParams.filter { $0.enabled && !$0.key.isEmpty }.count)
        case .headers:
            .count(request.headers.filter { $0.enabled && !$0.key.isEmpty }.count)
        case .body:
            request.isConnection
                ? (request.webSocket?.messages.isEmpty == false ? .count(request.webSocket?.messages.count ?? 0) : nil)
                : (request.body != .none ? .dot : nil)
        case .auth:
            appState.effectiveAuth(for: request).isAuthenticated ? .dot : nil
        case .scripts:
            request.scripts.hasRunnableScript ? .dot : nil
        case .settings:
            request.settings.isEmpty && !(request.webSocket?.hasCustomSettings ?? false) ? nil : .dot
        case .documentation:
            nil
        }
    }

    /// Names the tab, which matters most when condensed to icons, with its badge after the name.
    /// The tooltip shows the full count rather than the tab's "+".
    private func tooltip(for tab: RequestTab) -> Tooltip {
        let badge: Tooltip.Badge? = switch badge(for: tab) {
        case .count(0): nil
        case let badge: badge
        }
        return Tooltip(title: tab.title(for: request.kind), description: tab.tooltipDescription(for: request.kind), shortcutAside: "⌘\(tab.shortcutDigit)", badge: badge)
    }

    /// Badged tabs always draw their badge, hidden while empty, so the label doesn't shift.
    @ViewBuilder
    private func badgeView(for tab: RequestTab) -> some View {
        let isSelected = tab == selectedTab
        switch tab {
        case .params, .headers:
            if case .count(let count) = badge(for: tab) {
                countBadge(count, isSelected: isSelected)
            }
        case .body where request.isConnection:
            let count = if case .count(let count) = badge(for: tab) { count } else { 0 }
            countBadge(count, isSelected: isSelected)
        case .body, .auth, .scripts, .settings:
            dotBadge(visible: badge(for: tab) == .dot, isSelected: isSelected)
        case .documentation:
            EmptyView()
        }
    }

    @ViewBuilder
    private func countBadge(_ count: Int, isSelected: Bool) -> some View {
        Text("\(count < 10 ? String(count) : "+")")
            .font(.system(size: 10, weight: .semibold).monospacedDigit())
            .padding(.horizontal, 4.5)
            .padding(.vertical, 1)
            .background(
                Capsule()
                    .fill(.primary.opacity(isSelected ? 0.2 : 0.4))
            )
            .opacity(count > 0 ? 1 : 0)
            .offset(x: 19, y: 0.5)
    }

    @ViewBuilder
    private func dotBadge(visible: Bool, isSelected: Bool) -> some View {
        // Unselected labels use `labelColor`, which is already translucent, so use the
        // opaque text colour to match the selected tab's white. Inactive windows keep
        // the inherited style so the dot dims with the picker.
        let usesTextColor = !isSelected && controlActiveState == .key
        Circle()
            .fill(usesTextColor ? AnyShapeStyle(Color(nsColor: .textColor).opacity(0.6)) : AnyShapeStyle(.primary.opacity(0.8)))
            .frame(width: 7, height: 7)
            .opacity(visible ? 1 : 0)
            .offset(x: 13, y: 0.5)
    }

    // MARK: - Tab Content

    @ViewBuilder
    private var tabContent: some View {
        switch selectedTab {
        case .params:
            ParamsEditorView(params: $request.queryParams)
        case .headers:
            HeadersEditorView(headers: $request.headers)
        case .body:
            if request.kind == .webSocket {
                WebSocketMessagesEditorView(request: $request)
            } else if request.isConnection {
                VerticallyScrollableContent {
                    EmptyStateView(
                        icon: "exclamationmark.triangle",
                        title: "Unsupported Connection",
                        subtitle: "Made in a newer version of Relay."
                    )
                }
            } else {
                BodyEditorView(request: $request)
            }
        case .auth:
            let levels = appState.authLevels(for: request)
            if request.isConnection, case .digest = Array(levels).effectiveAuth.auth {
                Label("Digest auth isn't supported for WebSocket requests: connecting fails until another type is chosen.", systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.top, 8)
                    .accessibilityIdentifier("request-websocket-digest-notice")
            }
            AuthEditorView(
                auth: $request.auth,
                inheritedAuth: Array(levels.dropLast()).effectiveAuth,
                inheritLabel: "Inherit from Parent",
                inheritanceContext: AuthInheritanceContext(levels: levels),
                onEditInheritanceSource: openInheritedAuthSettings,
                editingContext: AuthEditingContext(owner: .request(request.id), variableLayers: appState.variableLayers(for: request))
            )
            .id(request.id)
        case .documentation:
            DocumentationEditorView(documentation: $request.documentation)
                .id(request.id)
        case .scripts:
            @Bindable var windowState = windowState
            let owner = ScriptOwner.request(request.id)
            ScriptsEditorView(
                scripts: $request.scripts,
                owner: owner,
                isEditable: !windowState.isViewingHistory && !appState.isRequestReadOnly(request.id),
                offersApproval: !windowState.isViewingHistory,
                inherited: appState.inheritedScriptLevels(for: owner),
                reveal: $windowState.scriptReveal,
                onSetEnabled: { appState.setScriptsEnabled(of: $0, $1, undoWith: windowState.undoRegistrar) },
                onEditLevel: openScriptLevel,
                connectionPhaseOnly: request.isConnection
            )
            .id(request.id)
        case .settings:
            RequestSettingsEditorView(
                settings: $request.settings,
                inherited: Array(appState.requestSettingsLevels(for: request).dropLast()),
                isEditable: !windowState.isViewingHistory && !appState.isRequestReadOnly(request.id),
                onEditLevel: openInheritedSettings,
                webSocket: request.kind == .webSocket ? Binding(
                    get: { request.webSocket ?? WebSocketConfig() },
                    set: { request.webSocket = $0 }
                ) : nil
            )
            .id(request.id)
        }
    }

    private func openInheritedSettings(_ owner: Level) {
        switch owner {
        case .workspace(let id):
            workspaceManagerNavigation.show(.workspaceSettings(id))
            openWindow(id: "workspace-manager")
        case .collection(let id):
            itemVariablesNavigation.show(.collection(id), tab: .settings)
            openWindow(id: "item-variables")
        case .folder(let id):
            itemVariablesNavigation.show(.folder(id), tab: .settings)
            openWindow(id: "item-variables")
        case .request, .globals:
            return
        }
    }

    private func openScriptLevel(_ owner: ScriptOwner) {
        switch owner {
        case .collection(let id):
            itemVariablesNavigation.show(.collection(id), tab: .scripts)
            openWindow(id: "item-variables")
        case .folder(let id):
            itemVariablesNavigation.show(.folder(id), tab: .scripts)
            openWindow(id: "item-variables")
        case .request:
            return
        }
    }

    private func openInheritedAuthSettings(_ owner: Level) {
        switch owner {
        case .globals:
            workspaceManagerNavigation.show(.globalAuth)
            openWindow(id: "workspace-manager")
        case .workspace(let id):
            workspaceManagerNavigation.show(.workspaceAuth(id))
            openWindow(id: "workspace-manager")
        case .collection(let id):
            itemVariablesNavigation.show(.collection(id), tab: .auth)
            openWindow(id: "item-variables")
        case .folder(let id):
            itemVariablesNavigation.show(.folder(id), tab: .auth)
            openWindow(id: "item-variables")
        case .request:
            return
        }
    }
}
