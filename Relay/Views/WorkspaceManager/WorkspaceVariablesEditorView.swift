import SwiftUI

/// Variables editor used by the Workspace Manager and the Variables window. Edits the global
/// variables, or a workspace's, environment's, collection's or folder's, routing writes through
/// the matching `AppState` mutator so that undo/redo is registered consistently.
struct WorkspaceVariablesEditorView: View {
    enum Scope: Hashable {
        case globals
        case workspace(UUID)
        case environment(workspaceId: UUID, environmentId: UUID)
        case collection(UUID)
        case folder(UUID)
    }

    @Environment(AppState.self) private var appState
    @Environment(\.undoRegistrar) private var undoRegistrar

    let scope: Scope

    var body: some View {
        KeyValueEditorView(
            pairs: pairsBinding,
            keyPlaceholder: "Variable",
            valuePlaceholder: "Value",
            itemName: "Variable",
            lockedValuePrompt: { pair in
                pair.isValueMissing ? "No value on this Mac" : nil
            },
            showsSecretToggle: true
        )
        .padding(.bottom, 8)
    }

    private var pairsBinding: Binding<[KeyValuePair]> {
        Binding(
            get: { currentPairs },
            set: { newValue in
                switch scope {
                case .globals:
                    appState.setVariables(at: .global, to: newValue, undoWith: undoRegistrar)
                case .workspace(let id):
                    appState.setVariables(at: .workspace(id), to: newValue, undoWith: undoRegistrar)
                case .environment(let workspaceId, let environmentId):
                    appState.setEnvironmentVariables(environmentId, in: workspaceId, to: newValue, undoWith: undoRegistrar)
                case .collection(let id):
                    appState.setVariables(at: .collection(id), to: newValue, undoWith: undoRegistrar)
                case .folder(let id):
                    appState.setVariables(at: .folder(id), to: newValue, undoWith: undoRegistrar)
                }
            }
        )
    }

    private var currentPairs: [KeyValuePair] {
        switch scope {
        case .globals:
            return appState.globals.variables
        case .workspace(let id):
            return appState.workspaces.first(where: { $0.id == id })?.variables ?? []
        case .environment(let workspaceId, let environmentId):
            return appState.environment(environmentId, in: workspaceId)?.variables ?? []
        case .collection(let id):
            return appState.collection(withId: id)?.variables ?? []
        case .folder(let id):
            return appState.collectionItem(withId: id)?.variables ?? []
        }
    }
}
