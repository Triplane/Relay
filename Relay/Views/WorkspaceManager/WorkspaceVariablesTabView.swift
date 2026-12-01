import SwiftUI

/// The Workspace Manager's Variables tab for a workspace: its default variables and each
/// environment's, picked from a footer bar that also creates and manages environments. The active
/// environment is chosen from the workspace menu or Request → Environment.
/// Every edit goes through `AppState`, so undo works across all of them.
struct WorkspaceVariablesTabView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.undoRegistrar) private var undoRegistrar

    let workspaceId: UUID
    /// The environment being edited, or nil for the workspace's default variables. Kept by the
    /// Workspace Manager so it can deep-link here.
    @Binding var selectedEnvironmentId: UUID?

    @State private var isRenaming = false
    @State private var renameText = ""
    @State private var pendingDeletion: WorkspaceEnvironment?

    private var environments: [WorkspaceEnvironment] {
        appState.workspaces.first(where: { $0.id == workspaceId })?.environments ?? []
    }

    /// The selected environment; nil (the default variables) when none is selected or it's gone.
    private var shownEnvironment: WorkspaceEnvironment? {
        guard let selectedEnvironmentId else { return nil }
        return environments.first { $0.id == selectedEnvironmentId }
    }

    var body: some View {
        VStack(spacing: 0) {
            Group {
                if let environment = shownEnvironment {
                    WorkspaceVariablesEditorView(scope: .environment(workspaceId: workspaceId, environmentId: environment.id))
                } else {
                    WorkspaceVariablesEditorView(scope: .workspace(workspaceId))
                }
            }
            .id(shownEnvironment?.id)
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            footer
        }
        .alert("Delete Environment?", isPresented: deletionBinding, presenting: pendingDeletion) { environment in
            Button("Delete", role: .destructive) {
                appState.deleteEnvironment(environment.id, in: workspaceId, undoWith: undoRegistrar)
            }
            Button("Cancel", role: .cancel) {}
        } message: { environment in
            Text("“\(environment.name)” and its variables will be deleted.")
        }
    }

    // MARK: - Footer

    private var footer: some View {
        HStack(spacing: 4) {
            BorderlessSelect(
                selection: shownSelection,
                sections: [
                    BorderlessSelectSection(options: [nil]),
                    BorderlessSelectSection(options: environments.map { Optional($0.id) })
                ].filter { !$0.options.isEmpty },
                accessibilityLabel: "Environment",
                title: { title(for: $0) }
            )
            .accessibilityIdentifier("workspace-manager-environments-picker")
            .popover(isPresented: $isRenaming, arrowEdge: .top) {
                if let environment = shownEnvironment {
                    renamePopover(for: environment)
                }
            }

            if let environment = shownEnvironment {
                CodePanelMenuButton(
                    systemImage: "ellipsis",
                    label: "Environment Options",
                    items: menuItems(for: environment)
                )
                .accessibilityIdentifier("workspace-manager-environments-menu")
            }

            Spacer(minLength: 8)

            CodePanelIconButton(
                systemImage: "plus",
                label: "New Environment",
                tooltipDescription: "Add a named set of variables, such as Staging or Production.",
                action: addEnvironment
            )
            .accessibilityIdentifier("workspace-manager-environments-add")
        }
        .padding(.horizontal, 8)
        .frame(height: BottomBarMetrics.height)
        .background(.bar)
        .overlay(alignment: .top) {
            Divider()
        }
    }

    private func menuItems(for environment: WorkspaceEnvironment) -> [OverflowMenuItem] {
        let index = environments.firstIndex(where: { $0.id == environment.id }) ?? 0
        return [
            OverflowMenuItem(title: "Rename…", systemImage: "pencil") {
                renameText = environment.name
                isRenaming = true
            },
            OverflowMenuItem(title: "Duplicate", systemImage: "plus.square.on.square") {
                if let id = appState.duplicateEnvironment(environment.id, in: workspaceId, undoWith: undoRegistrar) {
                    selectedEnvironmentId = id
                }
            },
            .separator,
            OverflowMenuItem(title: "Move Up", systemImage: "arrow.up", isEnabled: index > 0) {
                appState.moveEnvironment(environment.id, in: workspaceId, to: index - 1, undoWith: undoRegistrar)
            },
            OverflowMenuItem(title: "Move Down", systemImage: "arrow.down", isEnabled: index < environments.count - 1) {
                appState.moveEnvironment(environment.id, in: workspaceId, to: index + 1, undoWith: undoRegistrar)
            },
            .separator,
            OverflowMenuItem(title: "Delete…", systemImage: "trash") {
                pendingDeletion = environment
            },
        ]
    }

    private func renamePopover(for environment: WorkspaceEnvironment) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Rename Environment")
                .font(.headline)
            TextField("Name", text: $renameText)
                .textFieldStyle(.roundedBorder)
                .frame(width: 240)
                .onSubmit { commitRename(environment) }
            HStack {
                Button("Cancel") { isRenaming = false }
                Spacer()
                Button("Save") { commitRename(environment) }
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding()
    }

    // MARK: - Actions

    private func addEnvironment() {
        let name = environments.isEmpty ? "Development" : "New Environment"
        if let id = appState.createEnvironment(in: workspaceId, name: name, undoWith: undoRegistrar) {
            selectedEnvironmentId = id
            renameText = name
            isRenaming = true
        }
    }

    private func commitRename(_ environment: WorkspaceEnvironment) {
        isRenaming = false
        appState.renameEnvironment(environment.id, in: workspaceId, to: renameText, undoWith: undoRegistrar)
    }

    // MARK: - Bindings

    private func title(for environmentId: UUID?) -> String {
        guard let environmentId else { return "Default" }
        return environments.first { $0.id == environmentId }?.name ?? "Default"
    }

    private var shownSelection: Binding<UUID?> {
        Binding(
            get: { shownEnvironment?.id },
            set: { selectedEnvironmentId = $0 }
        )
    }

    private var deletionBinding: Binding<Bool> {
        Binding(
            get: { pendingDeletion != nil },
            set: { if !$0 { pendingDeletion = nil } }
        )
    }
}
