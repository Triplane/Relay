import SwiftUI

/// The Settings window uses a sidebar for navigation (like Xcode's Settings). Its width is fixed and
/// only the user can change its height, so switching panes never resizes the window.
struct SettingsView: View {
    /// Not private: onboarding's Agents step uses the MCP pane's icon.
    enum Pane: String, CaseIterable, Identifiable {
        case general
        case requests
        case network
        case history
        case code
        case intelligence
        case agent
        case mcp

        var id: String { rawValue }

        var title: String {
            switch self {
            case .general:
                return "General"
            case .requests:
                return "Requests"
            case .network:
                return "Network"
            case .history:
                return "History"
            case .code:
                return "Exporters"
            case .intelligence:
                return "AI Providers"
            case .agent:
                return "Agent"
            case .mcp:
                return "MCP"
            }
        }

        /// An SF Symbol. The sidebar shows the toolbar's `AgentIcon` for Agent and MCP's logo
        /// (`sidebarMCPLogo`) instead; onboarding's Agents step uses MCP's symbol.
        var icon: String {
            switch self {
            case .general:
                return "gear"
            case .requests:
                return "arrow.up.arrow.down"
            case .network:
                return "network"
            case .history:
                return "clock"
            case .code:
                return "curlybraces"
            case .intelligence:
                return "sparkles"
            case .agent:
                return "bubble.left.and.text.bubble.right"
            case .mcp:
                return "point.3.connected.trianglepath.dotted"
            }
        }
    }

    /// Where the detail side is: a pane, or a page inside one (an Intelligence provider). Back and
    /// forward step through these, so they also leave a provider's page for the list.
    struct Location: Hashable {
        var pane: Pane
        var intelligenceProviderID: UUID?
    }

    static let windowWidth: CGFloat = 800
    static let windowHeight: CGFloat = 560
    private static let minWindowHeight: CGFloat = 400
    private static let sidebarWidth: CGFloat = 180
    /// MCP's logo, a template image in the asset catalog, shown in the sidebar instead of its symbol.
    private static let sidebarMCPLogo = "SettingsMCP"
    /// Larger than the symbols' point size: the logo is a thin diagonal shape, so it needs a bigger
    /// box to look as large as they do.
    private static let sidebarMCPLogoSize: CGFloat = 20
    /// The toolbar's Agent icon, at the height it has there.
    private static let sidebarAgentIconHeight: CGFloat = 16

    /// How many visited panes the back/forward buttons remember.
    private static let historyLimit = 20

    /// Visited panes, oldest first; `historyIndex` is where the back/forward buttons currently sit.
    @Environment(IntelligenceController.self) private var intelligence
    @Environment(SettingsNavigation.self) private var navigation
    @State private var history: [Location] = [Location(pane: .general)]
    @State private var historyIndex: Int = 0

    private var location: Location { history[historyIndex] }
    private var selection: Pane { location.pane }

    /// The pane's name, or the provider's on a provider's page.
    private var title: String {
        location.intelligenceProviderID.flatMap { intelligence.provider($0)?.displayName } ?? selection.title
    }

    var body: some View {
        NavigationSplitView {
            List(Pane.allCases, selection: selectionBinding) { pane in
                Group {
                    switch pane {
                    case .agent:
                        Label {
                            Text(pane.title)
                        } icon: {
                            AgentIcon(height: Self.sidebarAgentIconHeight, linesStyle: AnyShapeStyle(.tint.opacity(0.5)))
                        }
                    case .mcp:
                        Label {
                            Text(pane.title)
                        } icon: {
                            Image(Self.sidebarMCPLogo)
                                .renderingMode(.template)
                                .resizable()
                                .scaledToFit()
                                .frame(width: Self.sidebarMCPLogoSize, height: Self.sidebarMCPLogoSize)
                        }
                    default:
                        Label(pane.title, systemImage: pane.icon)
                    }
                }
                .tag(pane)
            }
            .accessibilityIdentifier("settings-sidebar")
            // The window is a fixed size, so collapsing the sidebar would just leave a gap. Removing
            // the toggle only hides the button; the modifier blocks the divider drag and ⌃⌘S too.
            .toolbar(removing: .sidebarToggle)
            .nonCollapsibleSidebar()
            // Must stay outermost: applied before `toolbar(removing:)` the width is ignored and the
            // sidebar falls back to a narrow default. Equal min/ideal/max also disables dragging.
            .navigationSplitViewColumnWidth(min: Self.sidebarWidth, ideal: Self.sidebarWidth, max: Self.sidebarWidth)
        } detail: {
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .navigationSplitViewColumnWidth(Self.windowWidth - Self.sidebarWidth)
                // The window title doubles as the pane heading; in the unified toolbar it sits
                // right after the back/forward buttons, at the detail column's leading edge.
                .navigationTitle(title)
                .toolbar {
                    // A navigation control group renders as one split capsule, like Finder and Xcode.
                    ToolbarItem(placement: .navigation) {
                        ControlGroup {
                            backForwardButtons
                        }
                        .controlGroupStyle(.navigation)
                    }
                }
        }
        .navigationSplitViewStyle(.balanced)
        // Fixed width, like Xcode's Settings; only the height can be resized.
        .frame(width: Self.windowWidth)
        .frame(minHeight: Self.minWindowHeight, idealHeight: Self.windowHeight, maxHeight: .infinity)
        .accessibilityIdentifier("settings-window")
        .onChange(of: intelligence.providers.map(\.id)) { _, ids in
            pruneHistory(keeping: Set(ids))
        }
        .onAppear(perform: applyPendingDestination)
        .onChange(of: navigation.destination) {
            applyPendingDestination()
        }
    }

    /// Goes where another window asked Settings to go, as a visit, so Back returns to the pane
    /// that was showing.
    private func applyPendingDestination() {
        guard let destination = navigation.destination else { return }
        var location = destination
        if let id = location.intelligenceProviderID, intelligence.provider(id) == nil {
            location.intelligenceProviderID = nil
        }
        visit(location)
        navigation.consume(destination)
    }

    @ViewBuilder
    private var backForwardButtons: some View {
        Button(action: goBack) {
            Image(systemName: "chevron.backward")
        }
        .disabled(!canGoBack)
        .help("Back")
        .accessibilityLabel("Back")
        .accessibilityIdentifier("settings-back")
        .keyboardShortcut("[", modifiers: .command)

        Button(action: goForward) {
            Image(systemName: "chevron.forward")
        }
        .disabled(!canGoForward)
        .help("Forward")
        .accessibilityLabel("Forward")
        .accessibilityIdentifier("settings-forward")
        .keyboardShortcut("]", modifiers: .command)
    }

    /// `List` selection is optional, but a settings pane should always be showing; clicking empty
    /// space in the sidebar keeps the current pane instead of blanking the detail side.
    private var selectionBinding: Binding<Pane?> {
        Binding(
            get: { selection },
            set: { newValue in
                if let newValue {
                    select(newValue)
                }
            }
        )
    }

    // MARK: - History

    private var canGoBack: Bool { historyIndex > 0 }
    private var canGoForward: Bool { historyIndex < history.count - 1 }

    /// Picking a pane from the sidebar drops anything the forward button would have gone to, the
    /// way a browser does.
    private func select(_ pane: Pane) {
        guard pane != selection else { return }
        visit(Location(pane: pane))
    }

    private func visit(_ location: Location) {
        guard location != self.location else { return }
        if canGoForward {
            history.removeSubrange((historyIndex + 1)...)
        }
        history.append(location)
        if history.count > Self.historyLimit {
            history.removeFirst(history.count - Self.historyLimit)
        }
        historyIndex = history.count - 1
    }

    private func goBack() {
        guard canGoBack else { return }
        historyIndex -= 1
    }

    private func goForward() {
        guard canGoForward else { return }
        historyIndex += 1
    }

    private func pruneHistory(keeping ids: Set<UUID>) {
        (history, historyIndex) = Self.pruned(history, index: historyIndex, keeping: ids)
    }

    /// A removed provider's pages become the provider list (repeats merged), so back and forward
    /// never land on a page that's gone, and removing the provider being shown returns to the list.
    static func pruned(_ history: [Location], index: Int, keeping ids: Set<UUID>) -> ([Location], Int) {
        var pruned: [Location] = []
        var prunedIndex = 0
        for (offset, var entry) in history.enumerated() {
            if let id = entry.intelligenceProviderID, !ids.contains(id) {
                entry.intelligenceProviderID = nil
            }
            if pruned.last != entry {
                pruned.append(entry)
            }
            if offset <= index {
                prunedIndex = pruned.count - 1
            }
        }
        return (pruned, prunedIndex)
    }

    @ViewBuilder
    private var detail: some View {
        switch selection {
        case .general:
            GeneralSettingsView()
        case .requests:
            RequestsSettingsView()
        case .network:
            NetworkSettingsView()
        case .history:
            HistorySettingsView()
        case .code:
            GeneratorSettingsView()
        case .intelligence:
            IntelligenceSettingsView(providerID: location.intelligenceProviderID) { id in
                visit(Location(pane: .intelligence, intelligenceProviderID: id))
            }
        case .agent:
            AgentSettingsView()
        case .mcp:
            MCPSettingsView()
        }
    }
}

private struct GeneralSettingsView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(RelayApp.AppearanceMode.storageKey) private var appearanceMode: String = RelayApp.AppearanceMode.defaultMode.rawValue
    @AppStorage(CodeTheme.storageKey) private var codeTheme: CodeTheme = .defaultTheme
    @AppStorage(Theme.storageKey(for: .light)) private var lightThemeId = Theme.defaultTheme(for: .light).id
    @AppStorage(Theme.storageKey(for: .dark)) private var darkThemeId = Theme.defaultTheme(for: .dark).id
    @AppStorage(OnboardingPreferences.hasCompletedKey) private var hasCompletedOnboarding = false
    @AppStorage(DeveloperPreferences.showsMenuKey) private var showsDeveloperMenu = false

    var body: some View {
        Form {
            Section {
                HStack(alignment: .top) {
                    Text("Appearance")
                    Spacer()
                    AppearancePicker(selection: $appearanceMode, accessibilityIdentifier: "settings.general.appearance")
                }

                // The window shows whichever theme matches its appearance, so only that
                // appearance's picker is offered: the one Appearance names, or under Auto the
                // system's current one. Settings follows the same appearance as the main window.
                switch Theme.Appearance(colorScheme) {
                case .light:
                    HStack(alignment: .top) {
                        Text("Light Theme")
                        Spacer()
                        ThemePicker(appearance: .light, selection: $lightThemeId, accessibilityIdentifier: "settings.general.lightTheme")
                    }
                case .dark:
                    HStack(alignment: .top) {
                        Text("Dark Theme")
                        Spacer()
                        ThemePicker(appearance: .dark, selection: $darkThemeId, accessibilityIdentifier: "settings.general.darkTheme")
                    }
                }

                // Every theme has a light and a dark variant; the one shown follows the appearance.
                CodeThemePicker(selection: $codeTheme)
                    .accessibilityIdentifier("settings.general.codeTheme")
            } footer: {
                // A footer sits outside the grouped box, so the preview stands on its own in the
                // same card as the request preview's bottom panel, in the main window's theme.
                CodeThemePreview()
                    .selectedTheme()
                    .frame(height: CodeThemePreview.fullHeight)
                // Footers are inset to line up with row text; this lines the card up with the
                // grouped boxes instead.
                .modifier(GroupedBoxWidth())
                .accessibilityIdentifier("settings.general.codeThemePreview")
            }

            Section("Onboarding") {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Reset Onboarding")
                        Text("Shows the welcome screen the next time Relay launches.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Reset") {
                        hasCompletedOnboarding = false
                    }
                    .disabled(!hasCompletedOnboarding)
                    .accessibilityIdentifier("settings.general.resetOnboarding")
                }
            }

            #if RELAY_DIRECT
            // The downloaded version's update settings (RelayDirect/).
            UpdateSettingsSection()
            #endif

            Section("Advanced") {
                Toggle("Show Developer Menu", isOn: $showsDeveloperMenu)
                    .accessibilityIdentifier("settings.general.developerMenu")
            }
        }
        .formStyle(.grouped)
    }
}

private struct RequestsSettingsView: View {
    @Environment(AppState.self) private var appState
    @State private var isConfirmingDeleteDrafts = false
    @AppStorage(RequestPreferences.defaultMethodKey) private var defaultMethod: String = HTTPMethod.get.rawValue
    @AppStorage(RequestPreferences.defaultTimeoutKey) private var defaultTimeout: Double = RequestPreferences.fallbackTimeout
    @AppStorage(RequestPreferences.usesDefaultUserAgentKey) private var usesDefaultUserAgent = true
    @AppStorage(RequestPreferences.defaultUserAgentKey) private var defaultUserAgent = RequestPreferences.fallbackUserAgent
    @AppStorage(RequestPreferences.streamingTimeoutKey) private var streamingTimeout: Double = RequestPreferences.fallbackStreamingTimeout
    @AppStorage(ScriptPreferences.timeoutKey) private var scriptTimeout: Double = ScriptPreferences.fallbackTimeout

    var body: some View {
        Form {
            Section("Requests") {
                Picker("Default Method", selection: $defaultMethod) {
                    ForEach(HTTPMethod.standard) { method in
                        Text(method.rawValue).tag(method.rawValue)
                    }
                }

                HStack {
                    Text("Default Timeout")
                    Spacer()
                    TextField("", value: $defaultTimeout, format: .number)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 180)
                        .onChange(of: defaultTimeout) { _, newValue in
                            let range = RequestPreferences.validTimeouts
                            let clamped = newValue.isFinite
                                ? min(max(newValue, range.lowerBound), range.upperBound)
                                : RequestPreferences.fallbackTimeout
                            if clamped != newValue { defaultTimeout = clamped }
                        }
                    Text("seconds")
                        .foregroundStyle(.secondary)
                }

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Streaming Idle Timeout")
                        Text("How long an event stream can go without sending anything before it ends.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    TextField("", value: $streamingTimeout, format: .number)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 180)
                        .onChange(of: streamingTimeout) { _, newValue in
                            let range = RequestPreferences.validStreamingTimeouts
                            let clamped = newValue.isFinite
                                ? min(max(newValue, range.lowerBound), range.upperBound)
                                : RequestPreferences.fallbackStreamingTimeout
                            if clamped != newValue { streamingTimeout = clamped }
                        }
                        .accessibilityIdentifier("settings.requests.streamingTimeout")
                    Text("seconds")
                        .foregroundStyle(.secondary)
                }
            }

            Section("Scripts") {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Script Timeout")
                        Text("The longest a script phase can run, including timers and requests it sends.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    TextField("", value: $scriptTimeout, format: .number)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 180)
                        .onChange(of: scriptTimeout) { _, newValue in
                            let range = ScriptPreferences.validTimeouts
                            let clamped = newValue.isFinite
                                ? min(max(newValue, range.lowerBound), range.upperBound)
                                : ScriptPreferences.fallbackTimeout
                            if clamped != newValue { scriptTimeout = clamped }
                        }
                        .accessibilityIdentifier("settings.requests.scriptTimeout")
                    Text("seconds")
                        .foregroundStyle(.secondary)
                }
            }

            Section("User Agent") {
                Toggle("Use Default User Agent", isOn: $usesDefaultUserAgent)

                HStack {
                    Text("User Agent")
                    Spacer()
                    TextField("", text: $defaultUserAgent)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 300)
                        .disabled(!usesDefaultUserAgent)
                }
            }

            Section("Drafts") {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Delete All Drafts")
                        Text("Permanently removes every draft request.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Delete…", role: .destructive) {
                        isConfirmingDeleteDrafts = true
                    }
                    .disabled(appState.draftIds.isEmpty)
                    .accessibilityIdentifier("settings.requests.deleteAllDrafts")
                }
            }
        }
        .formStyle(.grouped)
        .alert("Delete All Drafts?", isPresented: $isConfirmingDeleteDrafts) {
            Button("Delete Drafts", role: .destructive) {
                appState.deleteAllDrafts()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("All drafts will be permanently deleted. This can't be undone.")
        }
    }
}

private struct HistorySettingsView: View {
    @Environment(AppState.self) private var appState
    @State private var isConfirmingClearHistory = false
    @AppStorage(HistoryPreferences.maxEntriesKey) private var maxHistoryEntries: Int = HistoryPreferences.fallbackMaxEntries

    var body: some View {
        Form {
            Section("History") {
                Stepper("Max History Entries: \(maxHistoryEntries)", value: $maxHistoryEntries, in: HistoryPreferences.validMaxEntries, step: 10)
                    .controlSize(.small)
                    .onChange(of: maxHistoryEntries) {
                        appState.trimHistory()
                    }

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Clear All History")
                        Text("Permanently removes every history entry.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Clear…", role: .destructive) {
                        isConfirmingClearHistory = true
                    }
                    .disabled(appState.history.isEmpty)
                    .accessibilityIdentifier("settings.history.clearAllHistory")
                }
            }
            .padding(.top, 2)
        }
        .formStyle(.grouped)
        // Main windows showing a history entry deselect it themselves when history empties.
        .alert("Clear All History?", isPresented: $isConfirmingClearHistory) {
            Button("Clear History", role: .destructive) {
                appState.clearHistory()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("All history entries will be permanently deleted. This can't be undone.")
        }
    }
}

/// Widens a grouped form's section footer to its section's box: a footer is inset by
/// `rowTextInset` on each side to line up with the text in the rows above it.
private struct GroupedBoxWidth: ViewModifier {
    static let rowTextInset: CGFloat = 10

    func body(content: Content) -> some View {
        BoxWidthLayout(inset: Self.rowTextInset) { content }
    }

    /// Proposes its content the width it's given plus `inset` each side, and places the content
    /// that far out on each side, while taking up only the width it was given.
    private struct BoxWidthLayout: Layout {
        let inset: CGFloat

        func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
            guard let subview = subviews.first else { return .zero }
            let size = subview.sizeThatFits(widened(proposal))
            return CGSize(width: max(0, size.width - inset * 2), height: size.height)
        }

        func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
            subviews.first?.place(
                at: CGPoint(x: bounds.minX - inset, y: bounds.minY),
                proposal: ProposedViewSize(width: bounds.width + inset * 2, height: bounds.height)
            )
        }

        private func widened(_ proposal: ProposedViewSize) -> ProposedViewSize {
            ProposedViewSize(width: proposal.width.map { $0 + inset * 2 }, height: proposal.height)
        }
    }
}
