import AppKit
import SwiftUI

/// Shown in place of a workspace that can't be read at all: its folder is missing, or its
/// `relay-workspace.json` is unreadable or from a newer Relay. Offers to find the folder again (or
/// show a Relay-stored one in Finder) and to remove the workspace. The sidebar shows it where its
/// collections would be, and each Workspace Manager tab in place of its content.
struct UnavailableWorkspaceView: View {
    enum Style {
        /// In the sidebar, like the collections empty state.
        case sidebar
        /// Filling a Workspace Manager tab.
        case panel
    }

    @Environment(AppState.self) private var appState
    let workspaceId: UUID
    var style: Style = .sidebar
    @State private var isConfirmingRemoval = false
    @State private var errorMessage: String?

    private var workspace: Workspace? { appState.workspace(withId: workspaceId) }
    private var isFolder: Bool { appState.workspaceFolders[workspaceId] != nil }
    private var canRemove: Bool { appState.workspaces.count > 1 }

    var body: some View {
        content
            .alert(isFolder ? "Remove \(workspace?.name ?? "Workspace") from Relay?" : "Delete \(workspace?.name ?? "Workspace")?", isPresented: $isConfirmingRemoval) {
                Button(isFolder ? "Remove" : "Move to Trash", role: .destructive) { remove() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(isFolder
                     ? "Relay forgets the workspace. Its folder is kept."
                     : "The workspace's folder in Relay's storage moves to the Trash. This can't be undone in Relay.")
            }
            .alert("Couldn't Locate Workspace", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
                Button("OK") {}
            } message: {
                Text(errorMessage ?? "")
            }
    }

    @ViewBuilder
    private var content: some View {
        let body = VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 24, weight: .medium))
                .foregroundStyle(.orange)
                .symbolRenderingMode(.hierarchical)

            VStack(spacing: 4) {
                Text("\(workspace?.name ?? "This workspace") is unavailable")
                    .font(.headline)
                Text(appState.unavailableWorkspaces[workspaceId]?.message ?? "")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            .multilineTextAlignment(.center)
            // The sidebar sizes its row from `fittingSize`, which needs the wrapped height. A
            // panel fills a split view column without scrolling, where a fixed height would be
            // measured at zero width (thousands of points) and enforced as the column's minimum,
            // pushing the window's content up past the toolbar.
            .fixedSize(horizontal: false, vertical: style == .sidebar)
            .frame(maxWidth: style == .sidebar ? 220 : 360)
            .accessibilityIdentifier("workspace-storage-unavailable-message")

            HStack(spacing: 8) {
                if isFolder {
                    Button("Locate…") { locate() }
                        .accessibilityIdentifier("workspace-storage-locate-button")
                } else {
                    Button("Show in Finder") { showInFinder() }
                        .accessibilityIdentifier("workspace-storage-reveal-button")
                }
                Button(isFolder ? "Remove from Relay" : "Delete", role: .destructive) {
                    isConfirmingRemoval = true
                }
                .disabled(!canRemove)
                .help(canRemove ? "" : "Relay needs at least one workspace. Create another first.")
                .accessibilityIdentifier("workspace-storage-remove-button")
            }
            .buttonStyle(.glass)
            .controlSize(.regular)
        }

        switch style {
        case .sidebar:
            body
                .padding(.horizontal, 16)
                .padding(.vertical, 18)
                .frame(maxWidth: .infinity)
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(.quaternary, lineWidth: 1)
                }
                .padding(.vertical, 6)
                .padding(.trailing, 8)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("workspace-storage-unavailable")
        case .panel:
            body
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("workspace-storage-unavailable")
        }
    }

    private func locate() {
        guard let url = WorkspaceFolderPanels.chooseFolderToLocate(workspaceName: workspace?.name ?? "the workspace") else { return }
        Task {
            if let message = await appState.locateWorkspace(workspaceId, at: url) {
                errorMessage = message
            }
        }
    }

    private func showInFinder() {
        guard let url = appState.folderURL(of: workspaceId) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    private func remove() {
        Task {
            do {
                try await appState.removeUnavailableWorkspace(workspaceId)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}

/// "2 files in Payments API can't be read": shown while a workspace has files it can't read, which
/// make it read-only. Opens the list of files and what's wrong with each.
struct WorkspaceFileIssuesBanner: View {
    @Environment(AppState.self) private var appState
    let workspaceId: UUID
    @State private var isShowingList = false

    private var issues: [WorkspaceFileIssue] { appState.workspaceFileIssues[workspaceId] ?? [] }

    var body: some View {
        if !issues.isEmpty {
            Button {
                isShowingList = true
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "lock.fill")
                        .foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(title)
                            .font(.system(size: 12, weight: .semibold))
                        Text("Read-only until they're fixed.")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.08)))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.orange.opacity(0.3), lineWidth: 1))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("workspace-file-issues-banner")
            .popover(isPresented: $isShowingList, arrowEdge: .trailing) {
                WorkspaceFileIssuesList(workspaceId: workspaceId)
            }
        }
    }

    private var title: String {
        let name = appState.workspace(withId: workspaceId)?.name ?? "this workspace"
        return issues.count == 1 ? "1 file in \(name) can't be read" : "\(issues.count) files in \(name) can't be read"
    }
}

/// The files a workspace can't read, with what's wrong with each and a way to show them in Finder.
struct WorkspaceFileIssuesList: View {
    @Environment(AppState.self) private var appState
    let workspaceId: UUID

    private var issues: [WorkspaceFileIssue] { appState.workspaceFileIssues[workspaceId] ?? [] }
    private var root: URL? { appState.folderURL(of: workspaceId) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Files That Can't Be Read")
                    .font(.headline)
                Text("This workspace is read-only until they're fixed.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(12)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(issues.enumerated()), id: \.element.id) { index, issue in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(issue.path)
                                    .font(.system(size: 12, design: .monospaced))
                                    .textSelection(.enabled)
                                Text(issue.message)
                                    .font(.system(size: 12))
                                    .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 8)
                            Button {
                                reveal(issue)
                            } label: {
                                Image(systemName: "magnifyingglass")
                            }
                            .buttonStyle(.borderless)
                            .help("Show in Finder")
                            .accessibilityIdentifier("workspace-file-issues-reveal")
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(index.isMultiple(of: 2) ? Color.clear : Color.primary.opacity(0.04))
                    }
                }
            }
            .frame(maxHeight: 260)

            Divider()

            HStack {
                Spacer()
                Button("Show Folder in Finder") {
                    if let root { NSWorkspace.shared.activateFileViewerSelecting([root]) }
                }
                .disabled(root == nil)
                .accessibilityIdentifier("workspace-file-issues-reveal-folder")
            }
            .padding(10)
        }
        .frame(width: 400)
        .accessibilityIdentifier("workspace-file-issues-list")
    }

    private func reveal(_ issue: WorkspaceFileIssue) {
        guard let root else { return }
        let path = issue.path.hasSuffix("/") ? String(issue.path.dropLast()) : issue.path
        NSWorkspace.shared.activateFileViewerSelecting([root.appendingPathComponent(path)])
    }
}
