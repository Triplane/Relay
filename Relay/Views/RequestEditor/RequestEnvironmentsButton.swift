import SwiftUI

/// The request editor's Environments button, in its bottom bar beside Variables: a menu that
/// switches the request's workspace's active environment, or adds one.
struct RequestEnvironmentsButton: View {
    let request: HTTPRequestModel

    @Environment(AppState.self) private var appState
    @Environment(WorkspaceManagerNavigation.self) private var workspaceManagerNavigation
    @Environment(\.openWindow) private var openWindow
    @Environment(\.undoRegistrar) private var undoRegistrar

    @State private var isAdding = false
    @State private var newName = ""

    private var workspace: Workspace? {
        appState.workspaces.first { $0.id == request.workspaceId }
    }

    var body: some View {
        NSMenuButton(
            items: menuItems,
            help: "Environments",
            tooltip: Tooltip(
                title: "Environments",
                description: activeEnvironmentDescription
            ),
            menuEdge: .top
        ) {
            // As tall as the request summary beside it.
            Image(systemName: "square.3.layers.3d")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 26, height: 26)
                .contentShape(Rectangle())
        }
        .accessibilityIdentifier("request-environments-button")
        .disabled(workspace == nil)
        .popover(isPresented: $isAdding, arrowEdge: .top) {
            addPopover
        }
    }

    private var activeEnvironmentDescription: String {
        guard let workspace else { return "Switch the active environment." }
        if let environment = appState.activeEnvironment(in: workspace) {
            return "Using \(environment.name). Switch the active environment or add one."
        }
        return "No environment is active. Switch the active environment or add one."
    }

    // MARK: - Menu

    private var menuItems: [OverflowMenuItem] {
        guard let workspace else { return [] }
        let activeId = appState.activeEnvironment(in: workspace)?.id
        let workspaceId = workspace.id

        var items = [
            OverflowMenuItem(title: "No Environment", isChecked: activeId == nil) {
                appState.setActiveEnvironment(nil, in: workspaceId)
            }
        ]
        if !workspace.environments.isEmpty {
            items.append(.separator)
            items += workspace.environments.map { environment in
                OverflowMenuItem(title: environment.name, isChecked: environment.id == activeId) {
                    appState.setActiveEnvironment(environment.id, in: workspaceId)
                }
            }
        }
        items.append(.separator)
        items.append(OverflowMenuItem(title: "Manage Environments…") {
            workspaceManagerNavigation.show(.environments(workspaceId, environmentId: nil))
            openWindow(id: "workspace-manager")
        })
        items.append(OverflowMenuItem(title: "Add Environment…") {
            newName = workspace.environments.isEmpty ? "Development" : "New Environment"
            isAdding = true
        })
        return items
    }

    // MARK: - Adding

    private var addPopover: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("New Environment")
                .font(.headline)
            TextField("Name", text: $newName)
                .textFieldStyle(.roundedBorder)
                .frame(width: 240)
                .onSubmit(addEnvironment)
                .accessibilityIdentifier("request-environments-add-name")
            HStack {
                Button("Cancel") { isAdding = false }
                Spacer()
                Button("Add", action: addEnvironment)
                    .buttonStyle(.borderedProminent)
                    .disabled(trimmedName.isEmpty)
            }
        }
        .padding()
    }

    private var trimmedName: String {
        newName.trimmingCharacters(in: .whitespaces)
    }

    /// Adds the environment, makes it active and opens it in the Workspace Manager, where its
    /// variables are filled in.
    private func addEnvironment() {
        guard !trimmedName.isEmpty, let workspaceId = workspace?.id else { return }
        isAdding = false
        guard let id = appState.createEnvironment(in: workspaceId, name: trimmedName, undoWith: undoRegistrar) else { return }
        appState.setActiveEnvironment(id, in: workspaceId)
        workspaceManagerNavigation.show(.environments(workspaceId, environmentId: id))
        openWindow(id: "workspace-manager")
    }
}
