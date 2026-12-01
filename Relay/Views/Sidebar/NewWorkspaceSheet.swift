import AppKit
import SwiftUI

/// The sidebar's New Workspace… sheet: a name, and whether the workspace lives in Relay's own
/// storage or in a folder of the user's, which they can put under git. A folder workspace is
/// written there straight away (`AppState.createWorkspace(name:inFolder:…)`), so nothing passes
/// through Relay's storage first.
struct NewWorkspaceSheet: View {
    @Environment(WindowState.self) private var windowState
    @Environment(\.dismiss) private var dismiss

    enum Location: Hashable {
        case relay
        case folder
    }

    @State private var name = ""
    @State private var location: Location = .relay
    @State private var folderURL: URL?
    @State private var focusesName = true
    @State private var isCreating = false
    @State private var errorMessage: String?

    private var trimmedName: String { name.trimmingCharacters(in: .whitespaces) }
    /// Whether In a Folder is selected. The folder row dims its own text, which SwiftUI doesn't do
    /// for disabled text.
    private var isUsingFolder: Bool { location == .folder }

    var body: some View {
        VStack(spacing: 0) {
            Text("New Workspace")
                .font(.system(size: 15, weight: .semibold))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20)
                .padding(.top, 18)
                .padding(.bottom, 14)

            form
                .padding(.horizontal, 20)
                .padding(.bottom, 18)

            Divider()

            HStack(spacing: 8) {
                if isCreating {
                    ProgressView().controlSize(.small)
                }
                Spacer()
                Button("Cancel") { dismiss() }
                    .buttonStyle(.beveled)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("new-workspace-cancel-button")
                Button("Create") { create() }
                    .buttonStyle(.beveledProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(trimmedName.isEmpty)
                    .accessibilityIdentifier("new-workspace-create-button")
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
            .disabled(isCreating)
        }
        .frame(width: 440)
        .alert("Couldn't Create Workspace", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("OK") {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private var form: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 12) {
            GridRow {
                Text("Name")
                    .gridColumnAlignment(.trailing)
                InsetTextField(
                    "Name",
                    text: $name,
                    prompt: "New Workspace",
                    style: .filled,
                    focusRequest: focusesName,
                    onFocusRequestFulfilled: { focusesName = false },
                    onSubmit: create
                )
                .accessibilityIdentifier("new-workspace-name")
            }

            GridRow {
                Text("Location")
                VStack(alignment: .leading, spacing: 8) {
                    Picker("Location", selection: $location) {
                        Text("In Relay").tag(Location.relay)
                        Text("In a Folder").tag(Location.folder)
                    }
                    .pickerStyle(.radioGroup)
                    .labelsHidden()
                    .accessibilityIdentifier("new-workspace-location")

                    // Always shown, disabled while In Relay, so the sheet keeps its height.
                    folderRow
                        .disabled(!isUsingFolder)
                }
            }
            .disabled(isCreating)
        }
    }

    private var folderRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: "folder")
                    .foregroundStyle(isUsingFolder ? .secondary : .tertiary)
                Group {
                    if let folderURL {
                        Text((folderURL.path as NSString).abbreviatingWithTildeInPath)
                            .foregroundStyle(isUsingFolder ? .primary : .tertiary)
                            .help(folderURL.path)
                    } else {
                        Text("No Folder Chosen")
                            .foregroundStyle(isUsingFolder ? .secondary : .tertiary)
                    }
                }
                .font(Font(InsetTextFieldSupport.font))
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("new-workspace-folder-path")

                Button("Choose…") { chooseFolder() }
                    .buttonStyle(.beveled)
                    .controlSize(.small)
                    .accessibilityIdentifier("new-workspace-folder-button")
            }
            // A filled `InsetTextField`'s height, inset and fill, without its rings: the box isn't a control.
            .padding(.leading, InsetTextFieldSupport.horizontalInset + 2)
            .padding(.trailing, InsetTextFieldSupport.horizontalInset)
            .frame(height: InsetTextFieldSupport.filledHeight)
            .filledFieldBackground(isFocused: false, showsRings: false)
            Text("Saves requests as files you can check into Git.")
                .font(.system(size: 11))
                .foregroundStyle(isUsingFolder ? .secondary : .tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Actions

    @discardableResult
    private func chooseFolder() -> URL? {
        let suggestedName = trimmedName.isEmpty ? "New Workspace" : trimmedName
        guard let url = WorkspaceFolderPanels.chooseFolderForNewWorkspace(workspaceName: suggestedName) else { return nil }
        folderURL = url
        return url
    }

    private func create() {
        let name = trimmedName
        guard !name.isEmpty, !isCreating else { return }
        switch location {
        case .relay:
            windowState.createWorkspace(name: name)
            dismiss()
        case .folder:
            // Create without a folder asks for one first.
            guard let folderURL = folderURL ?? chooseFolder() else { return }
            isCreating = true
            Task {
                defer { isCreating = false }
                do {
                    try await windowState.createWorkspace(name: name, inFolder: folderURL)
                    dismiss()
                } catch {
                    errorMessage = error.localizedDescription
                }
            }
        }
    }
}
