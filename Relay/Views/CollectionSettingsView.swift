import SwiftUI

/// The Collection Settings window: edits the variables, auth, scripts and request settings of a
/// workspace's collections and folders. The sidebar lists the collections and their folders; the "Edit Variables…" and "Edit
/// Auth…" items in the main sidebar open it on a particular one. It has its own undo stack, like
/// the Workspace Manager.
struct CollectionSettingsView: View {
    @Environment(AppState.self) private var appState
    @Environment(CollectionSettingsNavigation.self) private var navigation
    @Environment(WorkspaceManagerNavigation.self) private var workspaceManagerNavigation
    @Environment(\.undoManager) private var undoManager
    @Environment(\.openWindow) private var openWindow

    @State private var undoRegistrar = UndoRegistrar()
    @State private var selection: CollectionSettingsTarget?
    @State private var selectedTab: ItemSettingsTab = .variables
    @State private var expandedIds: Set<UUID> = []
    @State private var variableTooltipPresenter = VariableTooltipPresenter()
    /// The workspace of the last target the window was opened on, so it stays put if that target
    /// is deleted rather than jumping to whichever workspace another window shows.
    @State private var shownWorkspaceId: UUID?

    /// The workspace holding the selection, else the one last shown, else the last-active one.
    private var workspace: Workspace? {
        if let selection, let location = location(of: selection) {
            return appState.workspaces.first { $0.id == location.workspaceId }
        }
        return appState.workspace(withId: shownWorkspaceId) ?? appState.workspace(withId: appState.activeWorkspaceId)
    }

    var body: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 200, ideal: 240, max: 320)
        } detail: {
            detail
                // Removing the toolbar's title also removes the soft scroll edge effect, so content
                // scrolled under the toolbar would show through it unblurred. The hard style still
                // draws.
                .scrollEdgeEffectStyle(.hard, for: .top)
                .navigationSplitViewColumnWidth(min: 460, ideal: 600, max: .infinity)
        }
        .toolbar {
            ToolbarItem(placement: .navigation) {
                titleView
                    .frame(width: Self.titleWidth, alignment: .leading)
            }.sharedBackgroundVisibility(.hidden)

            ToolbarItem(placement: .principal) {
                settingsTabs
            }
        }
        .toolbar(removing: .title)
        // Wide enough for the toolbar to show the tabs: with the title capped at
        // `titleWidth`, the centred picker moves into the overflow menu below 740.
        .frame(minWidth: 750, minHeight: 420)
        .accessibilityIdentifier("item-variables-window")
        .undoRegistrar(undoRegistrar)
        .onAppear {
            undoRegistrar.undoManager = undoManager
            applyPendingTarget()
            if selection == nil, let first = workspace?.collections.first {
                selection = .collection(first.id)
            }
        }
        .onChange(of: undoManager) { _, newValue in
            undoRegistrar.undoManager = newValue
        }
        .onChange(of: navigation.target) { _, _ in
            applyPendingTarget()
        }
        .onChange(of: appState.workspaces) { _, _ in
            if let selection, location(of: selection) == nil {
                self.selection = nil
            }
        }
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        List(selection: $selection) {
            if let workspace {
                Section(workspace.name) {
                    ForEach(workspace.collections) { collection in
                        collectionRow(collection)
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .accessibilityIdentifier("item-variables-sidebar")
        .overlay {
            if workspace?.collections.isEmpty ?? true {
                Text("No Collections")
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func collectionRow(_ collection: Collection) -> some View {
        let label = row(
            title: collection.name,
            systemImage: collectionIconSystemName(for: collection.iconName),
            color: collectionIconColor(for: collection.colorName),
            variables: collection.variables,
            auth: collection.auth,
            scripts: collection.scripts,
            settings: collection.settings
        )
        .tag(CollectionSettingsTarget.collection(collection.id))

        if collection.items.contains(where: \.isFolder) {
            DisclosureGroup(isExpanded: expansion(collection.id)) {
                FolderRows(items: collection.items, color: collectionIconColor(for: collection.colorName), expansion: expansion)
            } label: {
                label
            }
        } else {
            label
        }
    }

    // MARK: - Detail

    @ViewBuilder
    private var detail: some View {
        if let selection, let location = location(of: selection) {
            // A workspace with files it can't read shows its items without letting them change.
            let isReadOnly = appState.isWorkspaceReadOnly(location.workspaceId)
            VStack(spacing: 0) {
                if appState.workspaceFileIssues[location.workspaceId] != nil {
                    WorkspaceFileIssuesBanner(workspaceId: location.workspaceId)
                        .padding([.horizontal, .top], 12)
                }
                switch selectedTab {
                case .variables:
                    WorkspaceVariablesEditorView(scope: scope(for: selection))
                        .disabled(isReadOnly)
                        .id(selection)
                case .auth:
                    authEditor(for: selection.authOwner)
                        .disabled(isReadOnly)
                        .id(selection)
                case .scripts:
                    scriptsEditor(for: selection.scriptOwner, isEditable: !isReadOnly)
                        .id(selection)
                case .settings:
                    settingsEditor(for: selection.settingsOwner, isEditable: !isReadOnly, specCollectionId: specCollectionId(for: selection))
                        .id(selection)
                }
            }
        } else {
            EmptyStateView(
                icon: "tray.2",
                title: "No Collection Selected",
                subtitle: "Select a collection or folder to edit its settings."
            )
        }
    }

    private func authEditor(for owner: Level) -> some View {
        AuthEditorView(
            auth: Binding(
                get: { appState.authPolicy(of: owner) ?? .inherit },
                set: { appState.setAuth(of: owner, to: $0, undoWith: undoRegistrar) }
            ),
            inheritedAuth: appState.inheritedAuth(for: owner),
            inheritLabel: "Inherit from Parent",
            inheritanceContext: appState.authInheritanceContext(for: owner),
            onEditInheritanceSource: editInheritedAuth,
            editingContext: AuthEditingContext(owner: owner, variableLayers: appState.variableLayers(forScope: owner))
        )
        .environment(\.variableTooltipContext, VariableTooltipContext(
            resolver: VariableResolver(layers: appState.variableLayers(forScope: owner)),
            presenter: variableTooltipPresenter
        ))
    }

    private func scriptsEditor(for owner: ScriptOwner, isEditable: Bool) -> some View {
        @Bindable var navigation = navigation
        return ScriptsEditorView(
            scripts: Binding(
                get: { appState.scripts(of: owner) ?? ScriptSet() },
                // Typing is undone by the text view, so each keystroke isn't a separate step.
                set: { appState.setScripts(of: owner, to: $0) }
            ),
            owner: owner,
            isEditable: isEditable,
            inherited: appState.inheritedScriptLevels(for: owner),
            reveal: $navigation.scriptReveal,
            onSetEnabled: { appState.setScriptsEnabled(of: $0, $1, undoWith: undoRegistrar) },
            onEditLevel: { level in
                switch level {
                case .collection(let id): navigation.show(.collection(id), tab: .scripts)
                case .folder(let id): navigation.show(.folder(id), tab: .scripts)
                case .request: break
                }
            }
        )
    }

    /// The collection whose Spec card shows above its settings: one with imported requests.
    private func specCollectionId(for selection: CollectionSettingsTarget) -> UUID? {
        guard case .collection(let id) = selection, appState.hasImportedRequests(id) else { return nil }
        return id
    }

    private func settingsEditor(for owner: Level, isEditable: Bool, specCollectionId: UUID?) -> some View {
        RequestSettingsEditorView(
            settings: Binding(
                get: { appState.requestSettings(of: owner) ?? RequestSettings() },
                // Picking an option registers its own undo step; typing is undone by the field.
                set: { appState.setRequestSettings(of: owner, to: $0) }
            ),
            inherited: Array(appState.requestSettingsLevels(for: owner).dropLast()),
            isEditable: isEditable,
            onEditLevel: { level in
                switch level {
                case .collection(let id): navigation.show(.collection(id), tab: .settings)
                case .folder(let id): navigation.show(.folder(id), tab: .settings)
                case .workspace(let id):
                    workspaceManagerNavigation.show(.workspaceSettings(id))
                    openWindow(id: "workspace-manager")
                case .request, .globals: break
                }
            },
            leadingCard: {
                if let specCollectionId {
                    CollectionSpecCard(collectionId: specCollectionId, isEditable: isEditable)
                        .environment(\.undoRegistrar, undoRegistrar)
                }
            }
        )
    }

    private func editInheritedAuth(_ owner: Level) {
        switch owner {
        case .collection(let id):
            navigation.show(.collection(id), tab: .auth)
        case .folder(let id):
            navigation.show(.folder(id), tab: .auth)
        case .workspace(let id):
            workspaceManagerNavigation.show(.workspaceAuth(id))
            openWindow(id: "workspace-manager")
        case .globals:
            workspaceManagerNavigation.show(.globalAuth)
            openWindow(id: "workspace-manager")
        case .request:
            break
        }
    }

    private var settingsTabs: some View {
        Picker("Collection Settings", selection: $selectedTab) {
            ForEach(ItemSettingsTab.allCases) { tab in
                // Settings is an icon, as in the request editor's tabs.
                if tab == .settings {
                    Image(systemName: "gearshape")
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
        .accessibilityIdentifier("item-settings-tabs")
    }

    /// The width the toolbar's title always takes, truncating a longer name. Fixed so the tabs stay
    /// put as the selection changes, and capped because a long name would push into them and the
    /// toolbar would move them into its overflow menu.
    private static let titleWidth: CGFloat = 160

    @ViewBuilder
    private var titleView: some View {
        if let selection, let name = path(of: selection).last {
            Text(name)
                .font(.headline)
                .lineLimit(1)
                .truncationMode(.tail)
                .help(name)
        }
    }

    // MARK: - Helpers

    private func scope(for target: CollectionSettingsTarget) -> WorkspaceVariablesEditorView.Scope {
        switch target {
        case .collection(let id): .collection(id)
        case .folder(let id): .folder(id)
        }
    }

    /// The workspace and collection holding a target, or nil if it's gone.
    private func location(of target: CollectionSettingsTarget) -> (workspaceId: UUID, collectionId: UUID)? {
        switch target {
        case .collection(let id):
            for workspace in appState.workspaces where workspace.collections.contains(where: { $0.id == id }) {
                return (workspace.id, id)
            }
            return nil
        case .folder(let id):
            guard let location = appState.locateItem(id),
                  appState.collectionItem(withId: id)?.isFolder == true else { return nil }
            return (location.workspaceId, location.collectionId)
        }
    }

    /// Names from the collection down to the target.
    private func path(of target: CollectionSettingsTarget) -> [String] {
        guard let location = location(of: target),
              let collection = appState.collection(withId: location.collectionId) else { return [] }
        switch target {
        case .collection:
            return [collection.name]
        case .folder(let id):
            let folders = collection.items.folderPath(to: id) ?? []
            let name = appState.collectionItem(withId: id)?.name ?? ""
            return [collection.name] + folders.map(\.name) + [name]
        }
    }

    private func applyPendingTarget() {
        guard let target = navigation.target else { return }
        navigation.consume(target)
        guard let location = location(of: target) else { return }
        selection = target
        shownWorkspaceId = location.workspaceId
        selectedTab = navigation.tab
        // Reveal it: expand its collection and every folder above it.
        expandedIds.insert(location.collectionId)
        if case .folder(let id) = target,
           let folders = appState.collection(withId: location.collectionId)?.items.folderPath(to: id) {
            expandedIds.formUnion(folders.map(\.id))
        }
    }

    private func expansion(_ id: UUID) -> Binding<Bool> {
        Binding(
            get: { expandedIds.contains(id) },
            set: { isExpanded in
                if isExpanded { expandedIds.insert(id) } else { expandedIds.remove(id) }
            }
        )
    }
}

/// The folders in a collection tree, nested in disclosure groups.
private struct FolderRows: View {
    let items: [CollectionItem]
    let color: Color?
    let expansion: (UUID) -> Binding<Bool>

    var body: some View {
        ForEach(items.filter(\.isFolder)) { folder in
            let label = row(title: folder.name ?? "", systemImage: "folder", color: color, variables: folder.variables, auth: folder.folder?.auth ?? .inherit, scripts: folder.folder?.scripts ?? ScriptSet(), settings: folder.folder?.settings ?? RequestSettings())
                .tag(CollectionSettingsTarget.folder(folder.id))
            if folder.children.contains(where: \.isFolder) {
                DisclosureGroup(isExpanded: expansion(folder.id)) {
                    FolderRows(items: folder.children, color: color, expansion: expansion)
                } label: {
                    label
                }
            } else {
                label
            }
        }
    }
}

/// A sidebar row: icon, name, whether it has scripts or sets its own auth or request settings, and
/// how many variables are enabled.
private func row(
    title: String,
    systemImage: String,
    color: Color?,
    variables: [KeyValuePair],
    auth: AuthPolicy,
    scripts: ScriptSet,
    settings: RequestSettings
) -> some View {
    CollectionSettingsRow(title: title, systemImage: systemImage, color: color, variables: variables, auth: auth, scripts: scripts, settings: settings)
}

/// Styled like `SidebarItemRow` in the main window: the same icon size, weight and colour, dropping
/// to gray while the window is inactive.
private struct CollectionSettingsRow: View {
    let title: String
    let systemImage: String
    let color: Color?
    let variables: [KeyValuePair]
    let auth: AuthPolicy
    let scripts: ScriptSet
    let settings: RequestSettings

    @Environment(\.appearsActive) private var appearsActive

    var body: some View {
        let count = variables.filter { $0.enabled && !$0.key.trimmingCharacters(in: .whitespaces).isEmpty }.count
        HStack(spacing: 6) {
            Image(systemName: systemImage)
                .foregroundStyle(appearsActive ? (color ?? .primary) : .gray)
                .font(.system(size: 18, weight: .medium))
            Text(title)
                .lineLimit(1)
            Spacer()
            if !settings.isEmpty {
                Image(systemName: "gearshape")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .help("Sets request settings")
                    .accessibilityLabel("Sets request settings")
            }
            if scripts.hasRunnableScript {
                Image(systemName: "applescript")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .help("Has scripts")
                    .accessibilityLabel("Has scripts")
            }
            if auth != .inherit {
                Image(systemName: auth == .none || auth == .custom(.none) ? "lock.slash" : "lock.fill")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .help(auth == .none || auth == .custom(.none) ? "Turns auth off" : "Sets \(auth.displayName)")
                    .accessibilityLabel(auth == .none || auth == .custom(.none) ? "No auth" : auth.displayName)
            }
            if count > 0 {
                Text("\(count)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("\(count) \(count == 1 ? "variable" : "variables")")
            }
        }
    }
}
