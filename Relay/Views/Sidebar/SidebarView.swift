import AppKit
import SwiftUI

/// Sidebar UI state shared with the section headers and add rows, which are hosted inside the
/// outline view's cells and so sit outside `SidebarView`'s own view tree.
@Observable
final class SidebarUIState {
    var isAddingCollectionFromHeader = false
    var isAddingCollectionFromAddRow = false
    var isAddingCollectionFromBottomBar = false
    var newCollectionName = ""
    var newCollectionColor: String?
    var newCollectionIcon: String?
    var isHistoryMenuOpen = false
    var isConfirmingClearHistory = false
    /// The sidebar's last snapshot, reused while no row changes. Outside observation: it's filled
    /// in during `body`.
    @ObservationIgnored let snapshotCache = SidebarSnapshotCache()

    /// While a popover or menu anchored in the outline is open, its row mustn't be reloaded.
    var isInteractionLocked: Bool {
        isAddingCollectionFromHeader || isAddingCollectionFromAddRow || isHistoryMenuOpen
    }

    func dismissCollectionCreation() {
        isAddingCollectionFromHeader = false
        isAddingCollectionFromAddRow = false
        isAddingCollectionFromBottomBar = false
    }

    func resetCollectionCreationDraft() {
        newCollectionName = ""
        newCollectionColor = nil
        newCollectionIcon = nil
    }
}

struct SidebarView: View {
    @Environment(AppState.self) private var appState
    @Environment(WindowState.self) private var windowState
    @Environment(CollectionSettingsNavigation.self) private var itemVariablesNavigation
    @Environment(WorkspaceManagerNavigation.self) private var workspaceManagerNavigation
    @Environment(SettingsNavigation.self) private var settingsNavigation
    @Environment(AgentController.self) private var agent
    @Environment(\.openWindow) private var openWindow
    @Environment(\.displayScale) private var displayScale
    @Environment(\.theme) private var theme
    @State private var ui = SidebarUIState()
    @State private var isAddingWorkspace = false
    @State private var filterText = ""
    /// Here rather than in `AgentSidebarView`, so it's still there after visiting Requests.
    @State private var agentPrompt = ""
    @State private var isShowingAgentHistory = false
    @State private var editingCollection: Collection?
    @State private var addMenuPresenter = NSMenuPresenter()
    @State private var bottomBarTopEdge: CGFloat = 0
    @State private var isScrolledUnderToolbar = false

    var body: some View {
        @Bindable var ui = ui
        @Bindable var windowState = windowState

        ZStack {
            requestsList
            if windowState.sidebarMode == .agent {
                AgentSidebarView(prompt: $agentPrompt, session: agent.session(id: windowState.agentChatId))
            }
        }
        .background {
            if windowState.sidebarMode == .requests {
                SplitViewItemAccessory(
                    edge: .bottom,
                    content: bottomBar
                        .padding(.horizontal, 6)
                        .frame(maxWidth: .infinity)
                        // AppKit draws a one-pixel separator above the accessory's view; leave room
                        // for it so the bar lines up with the editor's status bar.
                        .frame(height: BottomBarMetrics.height - 1 / displayScale)
                        .environment(appState)
                        .environment(windowState),
                    onTopEdgeChange: { bottomBarTopEdge = $0 }
                )
            }
        }
        .background {
            // Hiding the other columns' toolbar background also takes away the edge effect AppKit
            // gives rows scrolled under the sidebar's toolbar, unless a titlebar accessory such
            // as the tab bar is showing. A top accessory brings it back: the stronger hard style
            // once rows pass under it, and soft at the top of the list, where the hard style's
            // separator would otherwise show.
            SplitViewItemAccessory(
                edge: .top,
                scrollEdgeEffectStyle: windowState.sidebarMode == .requests && isScrolledUnderToolbar ? .hard : .soft,
                content: topAccessory
                    .environment(appState)
                    .environment(windowState)
                    .environment(agent)
            )
        }
        .onChange(of: appState.history.isEmpty) { _, isEmpty in
            // History may be cleared from another window.
            guard isEmpty else { return }
            windowState.showsAllSidebarHistory = false
            if windowState.viewingHistoryEntryId != nil {
                clearSidebarSelection()
            }
        }
        .alert("Clear All History?", isPresented: $ui.isConfirmingClearHistory) {
            Button("Clear History", role: .destructive) {
                clearHistory()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("All history entries will be permanently deleted. This can't be undone.")
        }
        .toolbar {
            // Automatic rather than navigation, which would place it past the sidebar in the
            // editor's part of the toolbar, or principal, which SwiftUI lists in the toolbar's
            // centered items, so AppKit centres it in the sidebar. The flexible space after it keeps
            // it at the leading edge, rather than beside the sidebar button, and AppKit hides that
            // space when the sidebar collapses, so the button then sits right after the picker.
            // The toolbar's shared background would fill the item, so the picker has glass of its
            // own.
            ToolbarItem(placement: .automatic) {
                AgentAwareModePicker(selection: $windowState.sidebarMode, chatId: windowState.agentChatId)
                    .glassEffect(theme.glass, in: Capsule())
            }
            .sharedBackgroundVisibility(.hidden)
            ToolbarSpacer(.flexible)
        }
        .sheet(isPresented: $isShowingAgentHistory) {
            AgentHistoryView(
                conversations: agent.history,
                currentId: windowState.agentChatId,
                open: { summary in
                    // Shown once it's read, so it opens at its end.
                    Task {
                        if await agent.open(summary.id) != nil { windowState.agentChatId = summary.id }
                    }
                },
                delete: { conversation in
                    agent.delete(conversation.id)
                    if windowState.agentChatId == conversation.id { windowState.agentChatId = UUID() }
                }
            )
            .systemTheme()
        }
        .sheet(isPresented: $isAddingWorkspace) {
            NewWorkspaceSheet()
                .environment(windowState)
                .systemTheme()
        }
        .sheet(item: $editingCollection) { collection in
            CollectionAppearanceSheet(collection: collection) { name, colorName, iconName in
                guard let workspaceId = windowState.workspaceId else { return }
                appState.updateCollectionAppearance(
                    collection.id,
                    in: workspaceId,
                    name: name,
                    colorName: colorName,
                    iconName: iconName,
                    undoWith: windowState.undoRegistrar
                )
            }
            .systemTheme()
        }

    }

    // MARK: - Requests List

    private var requestsList: some View {
        SidebarOutlineView(
            snapshot: ui.snapshotCache.snapshot(
                workspace: windowState.workspace,
                requests: appState.requests,
                draftIds: appState.draftIds,
                history: appState.history,
                showsAllHistory: windowState.showsAllSidebarHistory,
                filter: filterText,
                connectedIds: Set(appState.connections.filter { $0.value.isOpen }.keys),
                specBadges: windowState.workspace.map { appState.specUpdateBadges(in: $0) } ?? [:],
                workspaceUnavailable: appState.isWorkspaceUnavailable(windowState.workspaceId)
            ),
            selectedKey: selectedKey,
            expandedSections: windowState.expandedSidebarSections,
            expandedNodes: windowState.expandedSidebarNodes,
            isInteractionLocked: ui.isInteractionLocked,
            appState: appState,
            windowState: windowState,
            actions: SidebarActions(
                openInNewWindow: { request in
                    appState.pendingNewWindow = PendingNewWindow(workspaceId: workspaceForNewWindow(showing: request), item: request)
                    openWindow(id: "main")
                },
                editCollectionAppearance: { editingCollection = $0 },
                editItemSettings: { target, tab in
                    itemVariablesNavigation.show(target, tab: tab)
                    openWindow(id: "item-variables")
                },
                sectionMenuItems: { sectionMenuItems($0) }
            ),
            sectionHeader: { sectionHeader($0) },
            unavailableWorkspacePlaceholder: { AnyView(unavailableWorkspacePlaceholder) },
            addRow: { addRow($0) },
            bottomBarTopEdge: bottomBarTopEdge,
            isHidden: windowState.sidebarMode != .requests,
            onScrolledUnderToolbarChange: { isScrolledUnderToolbar = $0 }
        )
        .ignoresSafeArea(edges: .vertical)
    }

    // MARK: - Workspace Menu

    @ViewBuilder
    private var workspaceMenuItems: some View {
        // Plain sections of checkmark toggles: an inline picker inside a section adds menu
        // separators of its own, under the header and around the options.
        Section("Workspace") {
            ForEach(appState.workspaces) { workspace in
                Toggle(isOn: workspaceCheckmark(workspace.id)) {
                    if appState.isWorkspaceUnavailable(workspace.id) {
                        Label(workspace.name, systemImage: "exclamationmark.triangle")
                    } else if appState.isWorkspaceReadOnly(workspace.id) {
                        Label(workspace.name, systemImage: "lock")
                    } else {
                        Text(workspace.name)
                    }
                }
            }
        }

        if let workspace = windowState.workspace {
            Section("Environment") {
                Toggle("No Environment", isOn: environmentCheckmark(nil, in: workspace))
                ForEach(workspace.environments) { environment in
                    Toggle(environment.name, isOn: environmentCheckmark(environment.id, in: workspace))
                }
            }
        }

        Section {
            Button {
                isAddingWorkspace = true
            } label: {
                Label("New Workspace…", systemImage: "plus")
            }

            Button {
                windowState.showOpenWorkspace()
            } label: {
                Label("Open Workspace…", systemImage: "folder")
            }
            
            Button(action: showWorkspaceManager) {
                Label("Edit Workspaces…", systemImage: "slider.horizontal.3")
            }
        }
    }

    /// The workspace menu's symbol: a lock while the window's workspace is read-only, a warning
    /// while it's unavailable.
    private var workspaceMenuSymbol: String {
        if appState.isWorkspaceUnavailable(windowState.workspaceId) { return "exclamationmark.triangle.fill" }
        if appState.isWorkspaceReadOnly(windowState.workspaceId) { return "lock.fill" }
        return "cube.fill"
    }

    private func showWorkspaceManager() {
        if let workspaceId = windowState.workspaceId {
            workspaceManagerNavigation.show(.workspace(workspaceId))
        }
        openWindow(id: "workspace-manager")
    }

    private func showWorkspaceManager(_ destination: WorkspaceManagerDestination) {
        workspaceManagerNavigation.show(destination)
        openWindow(id: "workspace-manager")
    }

    /// Below the toolbar: in Requests mode the workspace menu and its Edit Workspaces shortcut, in
    /// Agent mode the chat's title and History, and in either the banner for files the workspace
    /// can't read. Both rows are the same height, so switching modes doesn't move the content.
    private var topAccessory: some View {
        VStack(spacing: TabBarMetrics.verticalPadding) {
            Group {
                switch windowState.sidebarMode {
                case .requests:
                    workspaceBar
                case .agent:
                    AgentTopBarContainer(chatId: windowState.agentChatId) {
                        windowState.agentChatId = UUID()
                    } showHistory: {
                        isShowingAgentHistory = true
                    }
                }
            }
            .frame(height: TabBarMetrics.height)
            if let workspaceId = windowState.workspaceId, appState.workspaceFileIssues[workspaceId] != nil {
                WorkspaceFileIssuesBanner(workspaceId: workspaceId)
            }
        }
        // The same bar as the request editor's and response inspector's tab bars, so the three
        // line up across the window. In line with the sidebar button in the toolbar above.
        .padding(.horizontal, 8)
        .padding(.vertical, TabBarMetrics.verticalPadding)
    }

    private var workspaceBar: some View {
        HStack(spacing: 6) {
            workspaceMenu
            Button(action: showWorkspaceManager) {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 13, weight: .regular))
                    .frame(width: 28, height: 28)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .glassEffect(theme.glass.interactive(), in: Circle())
            .accessibilityLabel("Edit Workspaces")
            .accessibilityIdentifier("sidebar.workspace.editButton")
            .tooltip("Edit Workspaces", description: "Change variables, auth, certificates and cookies.")
        }
    }

    private var workspaceMenu: some View {
        Menu {
            workspaceMenuItems.labelStyle(.titleAndIcon)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: workspaceMenuSymbol)
                    .foregroundStyle(.secondary)
                Text(windowState.workspace?.name ?? "Workspace")
                    .lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            // As tall as `CapsulePicker`, the tab bars' control.
            .frame(height: 28)
            .contentShape(Capsule())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .glassEffect(theme.glass.interactive(), in: Capsule())
        .accessibilityIdentifier("environment-picker")
        .tooltip(
            "Workspace and Environment",
            description: "Each workspace keeps its own collections, environments, variables, cookies and auth."
        )
    }

    // MARK: - Section Headers

    /// Headers are hosted in the outline view, so they read and write `ui` rather than `@State`.
    private func sectionHeader(_ section: SidebarSection) -> AnyView {
        switch section {
        case .workspace:
            AnyView(WorkspaceSectionHeader(
                title: windowState.workspace?.name ?? "Workspace",
                ui: ui,
                isReadOnly: appState.isWorkspaceReadOnly(windowState.workspaceId),
                createCollection: createCollection
            ))
        case .drafts:
            AnyView(SidebarSectionHeaderLabel(
                SidebarSectionHeader(title: "Drafts") {
                    SidebarHeaderIconButton(
                        systemImage: "doc.badge.plus",
                        help: "New Draft",
                        tooltipDescription: "A scratch request you can save to a collection later.",
                        shortcutAside: "⇧⌘N"
                    ) {
                        createDraft()
                    }
                    .accessibilityIdentifier("sidebar.drafts.newDraftButton")
                }
            ))
        case .history:
            AnyView(HistorySectionHeader(ui: ui))
        }
    }

    /// A section header's context menu.
    private func sectionMenuItems(_ section: SidebarSection) -> [OverflowMenuItem] {
        switch section {
        case .workspace:
            guard let workspaceId = windowState.workspaceId else { return [] }
            let isUnavailable = appState.isWorkspaceUnavailable(workspaceId)
            return [
                OverflowMenuItem(
                    title: "New Collection",
                    systemImage: "folder.badge.plus",
                    isEnabled: !appState.isWorkspaceReadOnly(workspaceId)
                ) {
                    ui.isAddingCollectionFromHeader = true
                },
                .separator,
                OverflowMenuItem(title: "Edit Workspace…", systemImage: "slider.horizontal.3") {
                    showWorkspaceManager(.workspace(workspaceId))
                },
                .separator,
                OverflowMenuItem(title: "Edit Variables…", systemImage: "xmark.triangle.circle.square", isEnabled: !isUnavailable) {
                    showWorkspaceManager(.workspaceVariables(workspaceId))
                },
                OverflowMenuItem(title: "Edit Auth…", systemImage: "lock", isEnabled: !isUnavailable) {
                    showWorkspaceManager(.workspaceAuth(workspaceId))
                },
                OverflowMenuItem(title: "Edit Certificates…", systemImage: "checkmark.seal", isEnabled: !isUnavailable) {
                    showWorkspaceManager(.workspaceCertificates(workspaceId))
                },
                OverflowMenuItem(title: "Change Location…", systemImage: "externaldrive", isEnabled: !isUnavailable) {
                    showWorkspaceManager(.workspaceSettings(workspaceId))
                },
            ]
        case .drafts:
            return [
                OverflowMenuItem(title: "New Draft", systemImage: "doc.badge.plus") {
                    createDraft()
                },
                OverflowMenuItem(title: "New WebSocket Draft", systemImage: "point.3.connected.trianglepath.dotted") {
                    windowState.createDraft(kind: .webSocket)
                },
                .separator,
                OverflowMenuItem(title: "Request Settings…", systemImage: "gearshape") {
                    settingsNavigation.show(SettingsView.Location(pane: .requests))
                    openWindow(id: "settings")
                },
            ]
        case .history:
            return [
                OverflowMenuItem(title: "Clear All History", systemImage: "trash", isEnabled: !appState.history.isEmpty) {
                    ui.isConfirmingClearHistory = true
                },
            ]
        }
    }

    // MARK: - Hosted Rows

    @ViewBuilder
    private var unavailableWorkspacePlaceholder: some View {
        if let workspaceId = windowState.workspaceId {
            UnavailableWorkspaceView(workspaceId: workspaceId)
        }
    }

    /// Hosted in the outline view like the headers, so state goes through `ui`.
    private func addRow(_ section: SidebarSection) -> AnyView {
        switch section {
        case .workspace:
            AnyView(NewCollectionRow(ui: ui, createCollection: createCollection))
        case .drafts:
            AnyView(
                SidebarAddRow(title: "New Draft", action: createDraft)
                    .accessibilityIdentifier("sidebar.drafts.newDraftRow")
            )
        case .history:
            AnyView(EmptyView())
        }
    }

    private func clearHistory() {
        if windowState.viewingHistoryEntryId != nil {
            clearSidebarSelection()
        }
        appState.clearHistory()
    }

    // MARK: - Bottom Bar

    private var bottomBar: some View {
        @Bindable var ui = ui

        return HStack(spacing: 6) {
            // Plus menu: New Draft / New Collection / Import. A `Menu` won't take the glass circle style, so
            // a plain glass button drops the menu itself.
            Button {
                addMenuPresenter.present(
                    [
                        OverflowMenuItem(title: "New Draft", systemImage: "doc.badge.plus") {
                            createDraft()
                        },
                        OverflowMenuItem(title: "New WebSocket Draft", systemImage: "point.3.connected.trianglepath.dotted") {
                            windowState.createDraft(kind: .webSocket)
                        },
                        OverflowMenuItem(
                            title: "New Collection",
                            systemImage: "folder.badge.plus",
                            isEnabled: !appState.isWorkspaceReadOnly(windowState.workspaceId)
                        ) {
                            ui.isAddingCollectionFromBottomBar = true
                        },
                        .separator,
                        .submenu("Import", systemImage: "square.and.arrow.down", items: [
                            OverflowMenuItem(
                                title: "Relay Collection…",
                                systemImage: "folder.badge.plus",
                                isEnabled: !appState.isWorkspaceReadOnly(windowState.workspaceId)
                            ) {
                                windowState.showImportRelayCollection()
                            },
                            OverflowMenuItem(title: "Relay Workspace…", systemImage: "square.stack") {
                                windowState.showImportRelayWorkspace()
                            },
                            .separator,
                            OverflowMenuItem(title: "cURL Command…", systemImage: "terminal") {
                                windowState.showCurlImport()
                            },
                            OverflowMenuItem(title: "OpenAPI Spec…", systemImage: "doc.text") {
                                windowState.showAPIImport(.openAPI)
                            },
                            OverflowMenuItem(title: "Postman Collection…", systemImage: "envelope") {
                                windowState.showAPIImport(.postman)
                            },
                            OverflowMenuItem(title: "OpenCollection…", systemImage: "folder") {
                                windowState.showAPIImport(.openCollection)
                            },
                        ]),
                    ],
                    from: .top
                )
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 15, weight: .regular))
                    .padding(2)
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .background(MenuAnchorView(anchor: addMenuPresenter.anchor))
            .tooltip("Add", description: "Create a new draft or collection, or import requests.")
            .accessibilityLabel("New Draft, Collection or Import")
            .popover(isPresented: $ui.isAddingCollectionFromBottomBar) {
                CollectionCreationForm(ui: ui, create: createCollection)
            }

            // Filter field
            HStack(spacing: 4) {
                Image(systemName: "line.3.horizontal.decrease.circle")
                    .foregroundStyle(.secondary)
                    .font(.system(size: 13))

                TextField("Filter", text: $filterText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))

                if !filterText.isEmpty {
                    Button {
                        filterText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                            .font(.system(size: 12))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 6)
            .glassEffect(theme.glass)
        }
    }

    // MARK: - Selection

    private var selectedKey: SidebarNodeKey? {
        if let historyId = windowState.viewingHistoryEntryId {
            return .history(historyId)
        }
        guard let requestId = windowState.currentRequestId else { return nil }
        return appState.isDraft(requestId) ? .draft(requestId) : .request(requestId)
    }

    /// Checked for the current workspace; choosing it selects it.
    private func workspaceCheckmark(_ workspaceId: UUID) -> Binding<Bool> {
        Binding(
            get: { windowState.workspaceId == workspaceId },
            set: { isOn in
                if isOn { selectWorkspace(workspaceId) }
            }
        )
    }

    /// Checked for the workspace's active environment (nil for none); choosing it makes it active.
    private func environmentCheckmark(_ environmentId: UUID?, in workspace: Workspace) -> Binding<Bool> {
        Binding(
            get: { appState.activeEnvironment(in: workspace)?.id == environmentId },
            set: { isOn in
                if isOn { appState.setActiveEnvironment(environmentId, in: workspace.id) }
            }
        )
    }

    // MARK: - Actions

    private func createDraft() {
        windowState.createDraft()
    }

    private func createCollection() {
        let name = ui.newCollectionName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, let workspaceId = windowState.workspaceId else { return }
        appState.createCollection(in: workspaceId, name: name, colorName: ui.newCollectionColor, iconName: ui.newCollectionIcon, undoWith: windowState.undoRegistrar)
        ui.resetCollectionCreationDraft()
        ui.dismissCollectionCreation()
    }

    private func clearSidebarSelection() {
        windowState.viewingHistoryEntryId = nil
        windowState.currentRequestId = nil
    }

    private func selectWorkspace(_ workspaceId: UUID) {
        windowState.selectWorkspace(workspaceId)
    }

    /// A new window for a collection request shows that request's workspace; one for a draft or a
    /// history entry, which every workspace lists, shows this window's.
    private func workspaceForNewWindow(showing item: NewWindowRequest) -> UUID? {
        if case .request(let id) = item, let workspaceId = appState.requests[id]?.workspaceId,
           appState.hasWorkspace(workspaceId) {
            return workspaceId
        }
        return windowState.workspaceId
    }
}

// MARK: - Hosted Header Views

/// Styles a section header the way a sidebar `List` would, since the outline view hosts it
/// outside a `List`.
private struct SidebarSectionHeaderLabel<Content: View>: View {
    let content: Content

    init(_ content: Content) {
        self.content = content
    }

    var body: some View {
        content
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}

private struct WorkspaceSectionHeader: View {
    let title: String
    @Bindable var ui: SidebarUIState
    var isReadOnly = false
    let createCollection: () -> Void

    var body: some View {
        SidebarSectionHeaderLabel(
            SidebarSectionHeader(title: title, isAccessoryPinned: ui.isAddingCollectionFromHeader) {
                SidebarHeaderIconButton(
                    systemImage: "folder.badge.plus",
                    help: "New Collection",
                    tooltipDescription: "Group related requests in this workspace.",
                    shortcutAside: "⇧⌘C",
                    isActive: ui.isAddingCollectionFromHeader,
                ) {
                    ui.isAddingCollectionFromHeader = true
                }
                .popover(isPresented: $ui.isAddingCollectionFromHeader) {
                    CollectionCreationForm(ui: ui, create: createCollection)
                }
                .disabled(isReadOnly)
                .accessibilityIdentifier("sidebar.workspace.newCollectionButton")
            }
        )
    }
}

private struct HistorySectionHeader: View {
    @Bindable var ui: SidebarUIState

    var body: some View {
        SidebarSectionHeaderLabel(
            SidebarSectionHeader(title: "History", isAccessoryPinned: ui.isHistoryMenuOpen) {
                OverflowMenuButton(
                    items: [
                        OverflowMenuItem(title: "Clear All History", systemImage: "trash") {
                            ui.isConfirmingClearHistory = true
                        },
                    ],
                    help: "History Options",
                    onMenuOpenChange: { ui.isHistoryMenuOpen = $0 }
                )
                .accessibilityIdentifier("sidebar.history.moreButton")
            }
        )
    }
}

/// The workspace section's last row, which opens the Create Collection popover.
private struct NewCollectionRow: View {
    @Bindable var ui: SidebarUIState
    let createCollection: () -> Void

    @Environment(AppState.self) private var appState
    @Environment(WindowState.self) private var windowState

    var body: some View {
        SidebarAddRow(title: "New Collection", isActive: ui.isAddingCollectionFromAddRow) {
            ui.isAddingCollectionFromAddRow = true
        }
        .popover(isPresented: $ui.isAddingCollectionFromAddRow) {
            CollectionCreationForm(ui: ui, create: createCollection)
        }
        .disabled(appState.isWorkspaceReadOnly(windowState.workspaceId))
        .accessibilityIdentifier("sidebar.workspace.newCollectionRow")
    }
}

/// The "Create Collection" popover, shared by the header, the New Collection row and the bottom bar.
private struct CollectionCreationForm: View {
    @Bindable var ui: SidebarUIState
    let create: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            HStack(alignment: .center, spacing: 8) {
                Button {
                    ui.dismissCollectionCreation()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .heavy))
                        .foregroundStyle(.white)
                        .padding(4)
                        .background(.secondary)
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)

                Text("Create Collection")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.primary)
                Spacer()
            }
            .padding(.bottom, 0)
            .padding(.horizontal, 16)
            .padding(.top, 16)

            Divider()

            HStack(spacing: 8) {
                Image(systemName: collectionIconSystemName(for: ui.newCollectionIcon))
                    .foregroundStyle(collectionIconColor(for: ui.newCollectionColor) ?? .primary)
                    .font(.system(size: 18, weight: .semibold))
                    .frame(width: 24, height: 24)
                TextField("Name", text: $ui.newCollectionName)
                    .textFieldStyle(.roundedBorder)
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 0)
            .padding(.top, 2)

            CollectionAppearancePicker(
                selectedColorName: $ui.newCollectionColor,
                selectedIconName: $ui.newCollectionIcon
            )
            .padding(.vertical, 4)
            .padding(.top, 0)

            HStack {
                Button("Cancel") {
                    ui.dismissCollectionCreation()
                }
                .buttonStyle(.bordered)
                Spacer()
                Button("Create") {
                    create()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(ui.newCollectionName.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding(.horizontal, 16)
            .padding(.top, 0)
            .padding(.bottom, 16)
        }
        .frame(width: 340)
        .onDisappear {
            ui.resetCollectionCreationDraft()
        }
    }
}

extension String {
    func truncated(to maxLength: Int) -> String {
        guard self.count > maxLength else { return self }
        guard maxLength > 1 else { return "..." }
        return String(self.prefix(maxLength - 1)) + "..."
    }
}
