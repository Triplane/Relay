import SwiftUI

struct RequestTitleToolbarView: View {
    let requestId: UUID

    @Environment(AppState.self) private var appState
    @Environment(WindowState.self) private var windowState
    @Environment(\.appearsActive) private var appearsActive

    @State private var showingRenamePopover = false
    @State private var editingName = ""
    @FocusState private var isNameFieldFocused: Bool

    // MARK: - Computed Properties

    private var request: HTTPRequestModel? {
        windowState.request(withId: requestId)
    }

    private var isDraft: Bool {
        appState.isDraft(requestId) || windowState.isViewingPhantom
    }

    private var isHistory: Bool {
        windowState.isViewingHistory
    }

    private var collection: Collection? {
        guard !isDraft && !isHistory else { return nil }
        return appState.collectionForRequest(requestId)
    }

    private var iconSystemName: String {
        if isHistory {
            return "clock"
        }
        if isDraft {
            return "doc.text"
        }
        return collectionIconSystemName(for: collection?.iconName)
    }

    private var iconColor: Color {
        // Matches the sidebar icons and method badges, which gray out while the window is inactive.
        if !appearsActive {
            return .gray
        }
        if isDraft || isHistory {
            return .secondary
        }
        return collectionIconColor(for: collection?.colorName) ?? .secondary
    }

    private var requestName: String {
        guard let request else { return "Untitled Request" }
        return isDraft ? request.draftToolbarTitle : request.requestToolbarTitle
    }

    private var subtitle: String {
        if isHistory {
            return "History"
        }
        if isDraft {
            return "Drafts"
        }
        return collection?.name ?? "Collection"
    }

    // MARK: - Body

    var body: some View {
        Button {
            guard !isHistory else { return }
            editingName = request?.name ?? requestName
            showingRenamePopover = true
        } label: {
            fullLabel
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .popover(isPresented: $showingRenamePopover) {
            renamePopover
        }
    }

    // MARK: - Label Variants

    private var fullLabel: some View {
        HStack(spacing: 4) {
            iconImage
            VStack(alignment: .leading, spacing: 1) {
                Text(requestName)
                    .font(.headline)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .dimsWhenWindowInactive()
        }
    }
    
    
    private var iconImage: some View {
        Image(systemName: iconSystemName)
            // A collection's icon matches its row in the sidebar (`SidebarItemRow`).
            .font(isDraft || isHistory ? .system(size: 16) : .system(size: 18, weight: .medium))
            .foregroundStyle(iconColor)
            .frame(width: 28, height: 28)
    }

    // MARK: - Rename Popover

    private var renamePopover: some View {
        VStack(spacing: 12) {
            Text("Rename Request")
                .font(.headline)
            TextField("Request name", text: $editingName)
                .textFieldStyle(.roundedBorder)
                .focused($isNameFieldFocused)
                .onSubmit {
                    commitRename()
                }
            HStack {
                Button("Cancel") {
                    showingRenamePopover = false
                }
                .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Rename") {
                    commitRename()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(editingName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding()
        .frame(width: 260)
        .onAppear {
            isNameFieldFocused = true
        }
    }

    private func commitRename() {
        let trimmed = editingName.trimmingCharacters(in: .whitespacesAndNewlines)
        // Naming the placeholder request makes it a draft, as editing it does.
        if windowState.isViewingPhantom { windowState.convertPhantomToDraft() }
        guard !trimmed.isEmpty, var updatedRequest = appState.requests[requestId] else {
            showingRenamePopover = false
            return
        }
        let oldRequest = updatedRequest
        updatedRequest.name = trimmed
        updatedRequest.updatedAt = Date()
        appState.updateRequest(
            updatedRequest,
            oldValue: oldRequest,
            actionName: "Rename Request",
            undoWith: windowState.undoRegistrar
        )
        showingRenamePopover = false
    }
}
