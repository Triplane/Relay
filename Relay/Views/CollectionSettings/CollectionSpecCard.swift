import AppKit
import SwiftUI

/// Collection Settings' Spec card, above a collection's request settings when it has requests
/// imported from an OpenAPI spec: the spec's URL, the file it keeps updated from (in a folder
/// workspace), and Detach from Spec. Changing the link is an undo step; nothing is fetched or
/// applied here.
struct CollectionSpecCard: View {
    @Environment(AppState.self) private var appState
    @Environment(\.undoRegistrar) private var undoRegistrar
    let collectionId: UUID
    let isEditable: Bool

    @State private var urlText = ""
    @State private var errorMessage: String?

    private var placement: (workspace: Workspace, collection: Collection)? {
        appState.collectionPlacement(collectionId)
    }

    private var source: SpecSource? { placement?.collection.source }

    var body: some View {
        AuthFormCard(title: "Spec") {
            AuthFormField(title: "URL") {
                InsetTextField(
                    "URL",
                    text: $urlText,
                    prompt: "https://example.com/openapi.yaml",
                    style: .filled,
                    onSubmit: commitURL,
                    onFocusChange: { focused in if !focused { commitURL() } },
                    isEditable: isEditable
                )
                .accessibilityIdentifier("collection-settings-spec-url")
            }

            if let workspaceId = placement?.workspace.id, appState.canLinkSpecFile(in: workspaceId) || source?.path != nil {
                AuthFormField(title: "File") {
                    HStack(spacing: 8) {
                        Text(source?.path ?? "None")
                            .foregroundStyle(source?.path == nil ? .secondary : .primary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(FilledBevelBackground(fill: Color.primary.opacity(0.05)))
                            .accessibilityIdentifier("collection-settings-spec-path")
                        Button("Choose…", action: chooseFile)
                            .buttonStyle(.beveled)
                            .disabled(!isEditable || !appState.canLinkSpecFile(in: workspaceId))
                            .accessibilityIdentifier("collection-settings-spec-choose")
                    }
                }
            }

            HStack {
                Button("Detach from Spec") {
                    appState.detachFromSpec(collectionId, undoWith: undoRegistrar)
                    urlText = ""
                }
                .buttonStyle(.beveled)
                .disabled(!isEditable || source?.isLinked != true)
                .accessibilityIdentifier("collection-settings-spec-detach")
                Spacer()
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("collection-settings-spec-card")
        .onAppear { urlText = source?.url ?? "" }
        .onChange(of: source?.url) { _, url in urlText = url ?? "" }
        .alert("Couldn't Link Spec", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("OK") {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func commitURL() {
        let trimmed = urlText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != (source?.url ?? "") else { return }
        if case .failure(let error) = appState.setSpecURL(of: collectionId, to: trimmed, undoWith: undoRegistrar) {
            errorMessage = error.message
            urlText = source?.url ?? ""
        }
    }

    /// Chooses the spec file the collection keeps updated from, and updates it from that file now.
    private func chooseFile() {
        guard let workspaceId = placement?.workspace.id else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = ImportLoader.supportedTypes(for: .openAPI)
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        if let location = appState.specFileLocation(of: collectionId) {
            panel.directoryURL = location.deletingLastPathComponent()
        } else {
            panel.directoryURL = appState.folderURL(of: workspaceId)
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            do {
                let (text, baseURL) = try await ImportLoader.load(.file(url))
                guard let link = appState.specFileLink(for: url, in: workspaceId, collectionId: collectionId) else { return }
                let spec = try await Task.detached { try OpenAPIImporter.importSpec(text, sourceURL: baseURL) }.value
                if let report = appState.updateCollection(collectionId, from: spec, link: link, undoWith: undoRegistrar),
                   !report.wasUpToDate {
                    appState.notice = AppNotice(message: report.summary, systemImage: "arrow.triangle.2.circlepath")
                }
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}
