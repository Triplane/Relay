import AppKit
import SwiftUI

private enum WorkspaceManagerTab: String, CaseIterable, Identifiable {
    case variables = "Variables"
    case auth = "Auth"
    case certificates = "Certificates"
    case cookies = "Cookies"
    case settings = "Settings"

    var id: String { rawValue }
}

private enum ManagerSelection: Hashable {
    case globals
    case workspace(UUID)
}

private enum WorkspaceManagerRenameField: Hashable {
    case sidebar(UUID)
}

struct WorkspaceManagerView: View {
    @Environment(AppState.self) private var appState
    @Environment(WorkspaceManagerNavigation.self) private var workspaceManagerNavigation
    @Environment(\.undoManager) private var undoManager
    @FocusState private var focusedRenameField: WorkspaceManagerRenameField?

    @State private var undoRegistrar = UndoRegistrar()
    @State private var selection: ManagerSelection?
    @State private var selectedTab: WorkspaceManagerTab = .variables
    /// The environment shown in the Variables tab; nil shows the workspace's default variables.
    @State private var selectedEnvironmentId: UUID?
    @State private var renamingWorkspaceId: UUID?
    @State private var renamingWorkspaceName = ""
    @State private var titlePopoverWorkspaceId: UUID?
    @State private var titlePopoverName = ""
    @State private var workspacePendingDeletion: Workspace?
    @State private var isConfirmingDelete = false

    var body: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 220, ideal: 260, max: 320)
        } detail: {
            detail
                // Removing the toolbar's title also removes the soft scroll edge effect, so content
                // scrolled under the toolbar would show through it unblurred. The hard style still
                // draws.
                .scrollEdgeEffectStyle(.hard, for: .top)
                .navigationSplitViewColumnWidth(min: 520, ideal: 680, max: .infinity)
        }
        .toolbar {
            ToolbarItem(placement: .navigation) {
                toolbarTitleView
                    .frame(width: Self.titleWidth, alignment: .leading)
            }.sharedBackgroundVisibility(.hidden)

            ToolbarItem(placement: .principal) {
                workspaceTabs
            }
        }
        .toolbar(removing: .title)
        // Wide enough for the toolbar to show the tabs: with the title capped at
        // `titleWidth`, the centred picker moves into the overflow menu below 860.
        .frame(minWidth: 870, minHeight: 480)
        .accessibilityIdentifier("workspace-manager-window")
        .undoRegistrar(undoRegistrar)
        .onAppear {
            undoRegistrar.undoManager = undoManager
            syncSelection(preferActiveWorkspace: workspaceManagerNavigation.destination == nil)
            applyPendingDestination()
        }
        .onChange(of: undoManager) { _, newValue in
            undoRegistrar.undoManager = newValue
        }
        .onChange(of: appState.workspaces) { _, _ in
            syncSelection(preferActiveWorkspace: false)
        }
        .onChange(of: workspaceManagerNavigation.destination) { _, _ in
            applyPendingDestination()
        }
        .alert(
            workspacePendingDeletion.map { appState.workspaceFolders[$0.id] != nil } == true ? "Remove Workspace from Relay?" : "Delete Workspace?",
            isPresented: $isConfirmingDelete,
            presenting: workspacePendingDeletion
        ) { workspace in
            if appState.workspaceFolders[workspace.id] != nil {
                Button("Remove", role: .destructive) {
                    deleteWorkspace(workspace)
                }
            } else {
                Button(appState.isWorkspaceUnavailable(workspace.id) ? "Move to Trash" : "Delete", role: .destructive) {
                    deleteWorkspace(workspace)
                }
            }
            Button("Cancel", role: .cancel) { }
        } message: { workspace in
            if appState.workspaceFolders[workspace.id] != nil {
                Text("Relay forgets \"\(workspace.name)\". Its folder and files are kept.")
            } else if appState.isWorkspaceUnavailable(workspace.id) {
                Text("\"\(workspace.name)\" can't be read. Its folder in Relay's storage moves to the Trash.")
            } else {
                Text("This will delete \"\(workspace.name)\" and its collections.")
            }
        }
    }

    private var sidebar: some View {
        List(selection: $selection) {
            Section {
                globalsRow
                    .tag(ManagerSelection.globals)
            }

            Section("Workspaces") {
                ForEach(appState.workspaces) { workspace in
                    workspaceRow(workspace)
                        .tag(ManagerSelection.workspace(workspace.id))
                }
            }
        }
        .listStyle(.sidebar)
        .accessibilityIdentifier("workspace-manager-sidebar")
        .modifier(WorkspaceManagerBottomBar(bottomBar: sidebarBottomBar))
    }

    private var globalsRow: some View {
        HStack(spacing: 8) {
            Image(systemName: "globe")
                .foregroundStyle(.secondary)
            Text("Globals")
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityIdentifier("workspace-manager-globals-row")
    }

    @ViewBuilder
    private func workspaceRow(_ workspace: Workspace) -> some View {
        HStack(spacing: 8) {
            Image(systemName: workspaceRowSymbol(workspace.id))
                .foregroundStyle(appState.isWorkspaceUnavailable(workspace.id) ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))

            ZStack(alignment: .leading) {
                Text(workspace.name)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .opacity(renamingWorkspaceId == workspace.id ? 0 : 1)

                if renamingWorkspaceId == workspace.id {
                    TextField("Name", text: $renamingWorkspaceName)
                        .textFieldStyle(.roundedBorder)
                        .focused($focusedRenameField, equals: .sidebar(workspace.id))
                        .onAppear {
                            // Focusing a text field selects all its text.
                            focusedRenameField = .sidebar(workspace.id)
                        }
                        .onSubmit {
                            commitSidebarRename(workspace)
                        }
                        .onExitCommand {
                            cancelSidebarRename()
                        }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .contextMenu {
            Button {
                beginSidebarRename(workspace)
            } label: {
                Label("Rename", systemImage: "pencil")
            }

            Divider()

            Button(role: .destructive) {
                requestDelete(workspace)
            } label: {
                if appState.workspaceFolders[workspace.id] != nil {
                    Label("Remove from Relay", systemImage: "minus.circle")
                } else {
                    Label("Delete", systemImage: "trash")
                }
            }
            .disabled(appState.workspaces.count <= 1)
        }
    }

    private func workspaceRowSymbol(_ id: UUID) -> String {
        if appState.isWorkspaceUnavailable(id) { return "exclamationmark.triangle.fill" }
        if appState.isWorkspaceReadOnly(id) { return "lock.fill" }
        return appState.workspaceFolders[id] != nil ? "folder.fill" : "cube.fill"
    }

    private var sidebarBottomBar: some View {
        HStack {
            Button {
                createWorkspace()
            } label: {
                Label("Add Workspace", systemImage: "plus")
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .frame(height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(SubtleIconButtonStyle())
            .accessibilityIdentifier("workspace-manager-add-workspace")

            Spacer()
        }
    }

    @ViewBuilder
    private var detail: some View {
        switch selection {
        case .globals:
            tabContent
                .id("globals")
        case .workspace(let id):
            if appState.isWorkspaceUnavailable(id) {
                // Every tab: there's nothing to show or edit until it's found or removed.
                UnavailableWorkspaceView(workspaceId: id, style: .panel)
                    .id(id)
            } else if let workspace = appState.workspaces.first(where: { $0.id == id }) {
                VStack(spacing: 0) {
                    if appState.workspaceFileIssues[id] != nil {
                        WorkspaceFileIssuesBanner(workspaceId: id)
                            .padding([.horizontal, .top], 12)
                    }
                    tabContent
                }
                .id(workspace.id)
            } else {
                Color.clear
            }
        case .none:
            Color.clear
        }
    }

    @ViewBuilder
    private var toolbarTitleView: some View {
        switch selection {
        case .globals:
            HStack(spacing: 4) {
                Text("Globals")
                    .font(.headline)
                    .lineLimit(1)
            }
        case .workspace(let id):
            if let workspace = appState.workspaces.first(where: { $0.id == id }) {
                titleButton(for: workspace)
            } else {
                EmptyView()
            }
        case .none:
            EmptyView()
        }
    }

    /// The width the toolbar's title always takes: the name, truncated if it's longer, and its
    /// chevron. Fixed so the tabs stay put as the selection changes, and capped because a long
    /// name would push into them and the toolbar would move them into its overflow menu.
    private static let titleWidth: CGFloat = 176

    private func titleButton(for workspace: Workspace) -> some View {
        Button {
            beginTitlePopoverRename(workspace)
        } label: {
            HStack(spacing: 4) {
                Text(workspace.name)
                    .font(.headline)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Image(systemName: "chevron.down")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
        }
        .buttonStyle(.plain)
        .help(workspace.name)
        .accessibilityIdentifier("workspace-manager-title-button")
        .popover(isPresented: titlePopoverBinding(for: workspace.id)) {
            titleRenamePopover(for: workspace)
        }
    }

    private var workspaceTabs: some View {
        Picker("Workspace Settings", selection: $selectedTab) {
            ForEach(WorkspaceManagerTab.allCases) { tab in
                // Settings is an icon, as in the request editor's tabs.
                if tab == .settings {
                    Image(systemName: "gearshape")
                        .accessibilityLabel(tab.rawValue)
                        .help(tab.rawValue)
                        .tag(tab)
                } else if tab == .certificates {
                    // Short, to save room in the toolbar.
                    Text("Certs")
                        .accessibilityLabel(tab.rawValue)
                        .help(tab.rawValue)
                        .tag(tab)
                } else {
                    Text(tab.rawValue).tag(tab)
                }
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .tint(.accentColor)
        .fixedSize()
        .accessibilityIdentifier("workspace-manager-tabs")
    }

    private func titleRenamePopover(for workspace: Workspace) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Rename Workspace")
                .font(.headline)

            TextField("Name", text: $titlePopoverName)
                .textFieldStyle(.roundedBorder)
                .frame(width: 240)
                .onSubmit {
                    commitTitlePopoverRename(workspace)
                }

            HStack {
                Button("Cancel") {
                    cancelTitlePopoverRename()
                }
                Spacer()
                Button("Save") {
                    commitTitlePopoverRename(workspace)
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding()
    }

    /// Whether the selected workspace is read-only: its folder has files Relay can't read, so its
    /// variables, auth, certificates and request settings can't be changed. Cookies stay on this Mac
    /// and can.
    private var isSelectionReadOnly: Bool {
        guard case .workspace(let id) = selection else { return false }
        return appState.isWorkspaceReadOnly(id)
    }

    @ViewBuilder
    private var tabContent: some View {
        switch selectedTab {
        case .variables:
            variablesTabContent
                .disabled(isSelectionReadOnly)
        case .auth:
            authTabContent
                .disabled(isSelectionReadOnly)
        case .settings:
            settingsTabContent
        case .certificates:
            certificatesTabContent
                .disabled(isSelectionReadOnly)
        case .cookies:
            cookiesTabContent
        }
    }

    @ViewBuilder
    private var certificatesTabContent: some View {
        switch selection {
        case .globals:
            WorkspaceCertificatesEditorView(scope: .globals)
        case .workspace(let id):
            if appState.workspaces.contains(where: { $0.id == id }) {
                WorkspaceCertificatesEditorView(scope: .workspace(id))
                    .id(selection)
            }
        case .none:
            Color.clear
        }
    }

    @ViewBuilder
    private var settingsTabContent: some View {
        switch selection {
        case .workspace(let id):
            if appState.workspaces.contains(where: { $0.id == id }) {
                RequestSettingsEditorView(
                    settings: Binding(
                        get: { appState.requestSettings(of: .workspace(id)) ?? RequestSettings() },
                        // Picking an option registers its own undo step; typing is undone by the field.
                        set: { appState.setRequestSettings(of: .workspace(id), to: $0) }
                    ),
                    inherited: [],
                    isEditable: !appState.isWorkspaceReadOnly(id),
                    leadingCard: {
                        WorkspaceStorageCard(workspaceId: id)
                            .environment(\.undoRegistrar, undoRegistrar)
                    }
                )
                .id(selection)
            }
        case .globals:
            GlobalSettingsEditorView()
        case .none:
            Color.clear
        }
    }

    @ViewBuilder
    private var variablesTabContent: some View {
        switch selection {
        case .globals:
            WorkspaceVariablesEditorView(scope: .globals)
        case .workspace(let id):
            WorkspaceVariablesTabView(workspaceId: id, selectedEnvironmentId: $selectedEnvironmentId)
        case .none:
            Color.clear
        }
    }

    @ViewBuilder
    private var authTabContent: some View {
        switch selection {
        case .globals:
            AuthEditorView(
                auth: globalAuthBinding,
                inheritedAuth: nil,
                inheritLabel: nil,
                editingContext: AuthEditingContext(owner: .globals, variableLayers: appState.variableLayers(forScope: .globals))
            )
            .id(selection)
        case .workspace(let id):
            if appState.workspaces.contains(where: { $0.id == id }) {
                AuthEditorView(
                    auth: workspaceAuthBinding(for: id),
                    inheritedAuth: appState.inheritedAuth(for: .workspace(id)),
                    inheritLabel: "Inherit from Global Settings",
                    inheritanceContext: appState.authInheritanceContext(for: .workspace(id)),
                    onEditInheritanceSource: { owner in
                        guard owner == .globals else { return }
                        selection = .globals
                        selectedTab = .auth
                    },
                    editingContext: AuthEditingContext(owner: .workspace(id), variableLayers: appState.variableLayers(forScope: .workspace(id)))
                )
                .id(selection)
            }
        case .none:
            Color.clear
        }
    }

    @ViewBuilder
    private var cookiesTabContent: some View {
        switch selection {
        case .workspace(let id):
            WorkspaceCookiesEditorView(workspaceId: id)
        case .globals:
            EmptyStateView(
                icon: "Cookie",
                usesSystemIcon: false,
                title: "Cookies are scoped to a workspace",
                subtitle: "Select a workspace to manage its cookies."
            )
        case .none:
            Color.clear
        }
    }

    private var globalAuthBinding: Binding<AuthPolicy> {
        Binding(
            get: { appState.globals.auth },
            set: { appState.setAuth(of: .globals, to: $0, undoWith: undoRegistrar) }
        )
    }

    private func workspaceAuthBinding(for workspaceId: UUID) -> Binding<AuthPolicy> {
        Binding(
            get: {
                appState.workspaces.first(where: { $0.id == workspaceId })?.auth ?? .inherit
            },
            set: { newValue in
                appState.setAuth(of: .workspace(workspaceId), to: newValue, undoWith: undoRegistrar)
            }
        )
    }

    /// Keeps the selection valid. Opening without a destination prefers the workspace of the main
    /// window the user was last in; after that the manager keeps its own selection, and doesn't
    /// follow workspace switches in main windows.
    private func syncSelection(preferActiveWorkspace: Bool) {
        if preferActiveWorkspace, let activeWorkspaceId = appState.activeWorkspaceId {
            selection = .workspace(activeWorkspaceId)
            return
        }

        if case .workspace(let id) = selection,
           appState.workspaces.contains(where: { $0.id == id }) {
            return
        }

        if case .globals = selection {
            return
        }

        if let activeWorkspaceId = appState.activeWorkspaceId {
            selection = .workspace(activeWorkspaceId)
        } else {
            selection = .globals
        }
    }

    private func applyPendingDestination() {
        guard let destination = workspaceManagerNavigation.destination else { return }

        switch destination {
        case .globalAuth:
            selectedTab = .auth
            selection = .globals
        case .globalVariables:
            selectedTab = .variables
            selection = .globals
        case .globalCertificates:
            selectedTab = .certificates
            selection = .globals
        case .workspace(let id), .workspaceAuth(let id), .environments(let id, _), .workspaceVariables(let id), .workspaceSettings(let id), .workspaceCertificates(let id):
            guard appState.workspaces.contains(where: { $0.id == id }) else {
                workspaceManagerNavigation.consume(destination)
                syncSelection(preferActiveWorkspace: true)
                return
            }
            selection = .workspace(id)
            if case .workspace = destination {
                // Keep the tab the manager is on.
            } else if case .environments(_, let environmentId) = destination {
                selectedTab = .variables
                selectedEnvironmentId = environmentId ?? appState.activeEnvironment(forWorkspace: id)?.id
            } else if case .workspaceVariables = destination {
                selectedTab = .variables
                selectedEnvironmentId = nil
            } else if case .workspaceSettings = destination {
                selectedTab = .settings
            } else if case .workspaceCertificates = destination {
                selectedTab = .certificates
            } else {
                selectedTab = .auth
            }
        }
        workspaceManagerNavigation.consume(destination)
    }

    private func createWorkspace() {
        let workspace = appState.createWorkspace(name: "New Workspace", selectingIn: nil, undoWith: undoRegistrar)
        selection = .workspace(workspace.id)
    }

    private func beginSidebarRename(_ workspace: Workspace) {
        selection = .workspace(workspace.id)
        titlePopoverWorkspaceId = nil
        renamingWorkspaceId = workspace.id
        renamingWorkspaceName = workspace.name
    }

    private func commitSidebarRename(_ workspace: Workspace) {
        let name = committedName(from: renamingWorkspaceName, fallback: workspace.name)

        focusedRenameField = nil
        renamingWorkspaceId = nil
        renamingWorkspaceName = ""

        guard name != workspace.name else { return }
        appState.renameWorkspace(workspace, to: name, undoWith: undoRegistrar)
    }

    private func cancelSidebarRename() {
        focusedRenameField = nil
        renamingWorkspaceId = nil
        renamingWorkspaceName = ""
    }

    private func beginTitlePopoverRename(_ workspace: Workspace) {
        cancelSidebarRename()
        titlePopoverName = workspace.name
        titlePopoverWorkspaceId = workspace.id
    }

    private func commitTitlePopoverRename(_ workspace: Workspace) {
        let name = committedName(from: titlePopoverName, fallback: workspace.name)
        titlePopoverWorkspaceId = nil
        titlePopoverName = ""

        guard name != workspace.name else { return }
        appState.renameWorkspace(workspace, to: name, undoWith: undoRegistrar)
    }

    private func cancelTitlePopoverRename() {
        titlePopoverWorkspaceId = nil
        titlePopoverName = ""
    }

    private func requestDelete(_ workspace: Workspace) {
        guard appState.workspaces.count > 1 else { return }
        workspacePendingDeletion = workspace
        isConfirmingDelete = true
    }

    private func deleteWorkspace(_ workspace: Workspace) {
        guard appState.workspaces.count > 1 else { return }
        let deletedSelection: Bool
        if case .workspace(let id) = selection, id == workspace.id {
            deletedSelection = true
        } else {
            deletedSelection = false
        }

        // No main window is involved: windows showing it move to the first workspace, and undo
        // brings it back without switching any of them. One that can't be read at all has nothing
        // a save could delete, so it's removed directly.
        if appState.isWorkspaceUnavailable(workspace.id) {
            Task { try? await appState.removeUnavailableWorkspace(workspace.id) }
        } else {
            appState.deleteWorkspace(workspace, restoringSelectionIn: nil, undoWith: undoRegistrar)
        }

        if deletedSelection {
            selection = appState.activeWorkspaceId.map { .workspace($0) } ?? .globals
        }

        if titlePopoverWorkspaceId == workspace.id {
            cancelTitlePopoverRename()
        }

        if renamingWorkspaceId == workspace.id {
            cancelSidebarRename()
        }
    }

    private func committedName(from draft: String, fallback: String) -> String {
        let trimmedName = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmedName.isEmpty ? fallback : trimmedName
    }

    private func titlePopoverBinding(for workspaceId: UUID) -> Binding<Bool> {
        Binding(
            get: { titlePopoverWorkspaceId == workspaceId },
            set: { isPresented in
                if isPresented {
                    if let workspace = appState.workspaces.first(where: { $0.id == workspaceId }) {
                        beginTitlePopoverRename(workspace)
                    }
                } else if titlePopoverWorkspaceId == workspaceId {
                    cancelTitlePopoverRename()
                }
            }
        )
    }

}

private struct WorkspaceManagerBottomBar<Bar: View>: ViewModifier {
    let bottomBar: Bar

    func body(content: Content) -> some View {
        if #available(macOS 26, *) {
            content.safeAreaBar(edge: .bottom, spacing: 0) {
                bottomBar
                    .padding(.horizontal, 8)
                    .frame(maxWidth: .infinity)
                    .frame(height: BottomBarMetrics.height)
            }
        } else {
            content.safeAreaInset(edge: .bottom, spacing: 0) {
                bottomBar
                    .padding(.horizontal, 8)
                    .frame(maxWidth: .infinity)
                    .frame(height: BottomBarMetrics.height)
                    .background(WindowBackgroundMaterial())
            }
        }
    }
}
