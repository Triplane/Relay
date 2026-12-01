import AppKit
import SwiftUI

/// The Workspace Manager's Storage section, above a workspace's request settings: where the
/// workspace lives — in Relay's own storage or a folder of the user's, which they can put under git —
/// and moving it between the two.
struct WorkspaceStorageCard: View {
    @Environment(AppState.self) private var appState
    @Environment(\.undoRegistrar) private var undoRegistrar
    let workspaceId: UUID
    @State private var isMoving = false
    @State private var errorMessage: String?

    private var workspace: Workspace? { appState.workspace(withId: workspaceId) }
    private var location: WorkspaceLocation { appState.location(of: workspaceId) }

    var body: some View {
        AuthFormCard(title: "Storage") {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: location.isFolder ? "folder" : "internaldrive")
                    .font(.system(size: 18))
                    .foregroundStyle(.secondary)
                    .frame(width: 24)
                VStack(alignment: .leading, spacing: 2) {
                    switch location {
                    case .relay:
                        Text("In Relay")
                            .font(.system(size: 13, weight: .medium))
                    case .folder(let path):
                        Text(path)
                            .font(.system(size: 13, weight: .medium))
                            .textSelection(.enabled)
                            .lineLimit(2)
                            .truncationMode(.middle)
                        Text("Secrets stay on this Mac.")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("workspace-storage-location")
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            // The location sits in a box with the filled fields' fill.
            .background(FilledBevelBackground(fill: Color.primary.opacity(0.05)))
            // `AuthFormCard`'s 8pt top padding suits a field's caption; a boxed row needs the
            // same 16pt it gets at the sides and bottom.
            .padding(.top, 8)

            HStack(spacing: 8) {
                switch location {
                case .relay:
                    Button("Move to Folder…") { moveToFolder() }
                        .buttonStyle(.beveled)
                        .accessibilityIdentifier("workspace-storage-move-button")
                case .folder:
                    Button("Move Back into Relay") { moveBack() }
                        .buttonStyle(.beveled)
                        .accessibilityIdentifier("workspace-storage-move-back-button")
                }
                Button("Reveal in Finder") { reveal() }
                    .buttonStyle(.beveled)
                    .disabled(appState.folderURL(of: workspaceId) == nil)
                    .accessibilityIdentifier("workspace-storage-reveal-button")
                if isMoving {
                    ProgressView().controlSize(.small)
                }
            }
            .disabled(isMoving || appState.isWorkspaceReadOnly(workspaceId))
        }
        .alert("Couldn't Move Workspace", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("OK") {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func moveToFolder() {
        guard let url = WorkspaceFolderPanels.chooseFolderForMove(workspaceName: workspace?.name ?? "Workspace") else { return }
        perform { try await appState.moveWorkspaceToFolder(workspaceId, url: url, undoWith: undoRegistrar) }
    }

    private func moveBack() {
        perform { try await appState.moveWorkspaceIntoRelay(workspaceId, undoWith: undoRegistrar) }
    }

    private func perform(_ move: @escaping () async throws -> Void) {
        isMoving = true
        Task {
            defer { isMoving = false }
            do {
                try await move()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func reveal() {
        guard let url = appState.folderURL(of: workspaceId) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }
}
