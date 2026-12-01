import AppKit
import SwiftUI

struct CurlImportView: View {
    @Environment(AppState.self) private var appState
    @Environment(WindowState.self) private var windowState

    @State private var command = ""
    @State private var didCheckPasteboard = false
    @FocusState private var isEditorFocused: Bool

    private enum Validation {
        case empty
        case valid(CurlImportResult)
        case invalid(String)
    }

    var body: some View {
        HStack(spacing: 0) {
            importerContent
            previewSidebar
        }
        // A fixed size, so a long preview scrolls instead of growing the sheet.
        .frame(width: 960, height: 540)
        .onAppear {
            prefillFromPasteboardIfPossible()
            isEditorFocused = true
        }
    }

    private var importerContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Import from cURL")
                    .font(.title2.weight(.semibold))
                Text("Paste a cURL command to create a new draft in the current workspace.")
                    .foregroundStyle(.secondary)
            }

            TextEditor(text: $command)
                .font(.system(.body, design: .monospaced))
                .scrollContentBackground(.hidden)
                .padding(8)
                .overlay(alignment: .topLeading) {
                    if command.isEmpty {
                        Text("curl -X POST your-website-here…")
                            .font(.system(.body, design: .monospaced))
                            .foregroundStyle(.tertiary)
                            .padding(.leading, 13)
                            .padding(.top, 8)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 180, maxHeight: .infinity)
                .filledFieldBackground(isFocused: isEditorFocused)
                .focused($isEditorFocused)
                .accessibilityLabel("cURL command")
                .accessibilityIdentifier("curl-import-command")

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) {
                    windowState.isShowingCurlImport = false
                }
                .buttonStyle(.beveled)
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("curl-import-cancel")

                Button("Import") {
                    importCommand()
                }
                .buttonStyle(.beveledProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!canImport)
                .accessibilityIdentifier("curl-import-confirm")
            }
        }
        .padding(20)
        .frame(minWidth: 620, maxWidth: .infinity, maxHeight: .infinity)
    }

    private var previewSidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Preview")
                .font(.headline)
                .padding(16)

            if case .empty = validation {
                validationContent
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    validationContent
                        .padding(.horizontal, 16)
                        .padding(.bottom, 16)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: .infinity)
            }
        }
        .frame(width: 340)
        .frame(maxHeight: .infinity)
        .background(SheetSidebarBackground())
        .overlay(alignment: .leading) {
            Rectangle()
                .fill(Color(nsColor: .separatorColor))
                .frame(width: 1)
        }
    }

    @ViewBuilder
    private var validationContent: some View {
        switch validation {
        case .empty:
            EmptyStateView(
                icon: "eye.slash",
                title: "",
                subtitle: ""
            )
            .offset(y: 34)
        case .invalid(let message):
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .font(.callout)
                .foregroundStyle(.red)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("curl-import-error")
        case .valid(let result):
            preview(for: result.request)

            if !result.warnings.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Label("Imported with warnings", systemImage: "exclamationmark.triangle.fill")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(.orange)

                    ForEach(Array(result.warnings.enumerated()), id: \.offset) { _, warning in
                        Text("• \(warning.message)")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("curl-import-warnings")
            }
        }
    }

    private func preview(for request: HTTPRequestModel) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                MethodBadge(method: request.method)
                Text(redactedURL(request.url))
                    .font(.system(.body, design: .monospaced))
                    .lineLimit(2)
                    .textSelection(.enabled)
            }

            Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 7) {
                previewRow("Headers", value: "\(enabledCount(request.headers))")
                previewRow("Query parameters", value: "\(enabledCount(request.queryParams))")
                previewRow("Body", value: request.body.displayName)
                previewRow("Authentication", value: request.auth.displayName)
            }
            .font(.callout)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("curl-import-preview")
    }

    private func previewRow(_ title: String, value: String) -> some View {
        GridRow {
            Text(title)
                .foregroundStyle(.secondary)
            Text(value)
        }
    }

    private var validation: Validation {
        let trimmedCommand = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedCommand.isEmpty else { return .empty }

        do {
            return .valid(try CurlCommandParser.parse(command, workspaceId: targetWorkspaceId))
        } catch {
            return .invalid(error.localizedDescription)
        }
    }

    private var canImport: Bool {
        guard case .valid(let result) = validation else { return false }
        return result.request.workspaceId == targetWorkspaceId
    }

    private func importCommand() {
        guard case .valid(let result) = validation,
              result.request.workspaceId == targetWorkspaceId,
              let draftId = appState.importCurlDraft(
                result.request,
                undoWith: windowState.undoRegistrar
              ) else { return }

        windowState.selectRequest(draftId)
        windowState.isShowingCurlImport = false
    }

    /// The workspace of the window importing the command, or none: the draft is then unassigned
    /// and joins the workspace of the window that edits or sends it.
    private var targetWorkspaceId: UUID {
        windowState.workspace?.id ?? HTTPRequestModel.unassignedWorkspaceId
    }

    private func prefillFromPasteboardIfPossible() {
        guard !didCheckPasteboard else { return }
        didCheckPasteboard = true

        guard let pasteboardText = NSPasteboard.general.string(forType: .string),
              Self.looksLikeCurlCommand(pasteboardText) else { return }
        command = pasteboardText
    }

    private static func looksLikeCurlCommand(_ value: String) -> Bool {
        var parts = value.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: { $0.isWhitespace })
        if parts.first == "$" {
            parts.removeFirst()
        }
        guard let executable = parts.first else {
            return false
        }

        switch executable.lowercased() {
        case "curl", "/usr/bin/curl", "curl.exe":
            return true
        default:
            return false
        }
    }

    private func enabledCount(_ pairs: [KeyValuePair]) -> Int {
        pairs.filter { $0.enabled && !$0.key.isEmpty }.count
    }

    /// Query values and URL user-info can carry credentials, so the preview
    /// deliberately shows only the request endpoint. The query count remains
    /// visible separately below it.
    private func redactedURL(_ value: String) -> String {
        guard var components = URLComponents(string: value) else {
            return manuallyRedactedURL(value)
        }
        components.user = nil
        components.password = nil
        components.query = nil
        components.fragment = nil
        return components.string ?? manuallyRedactedURL(value)
    }

    private func manuallyRedactedURL(_ value: String) -> String {
        var endpoint = String(value.prefix(while: { $0 != "?" && $0 != "#" }))
        let authorityStart: String.Index
        if let scheme = endpoint.range(of: "://") {
            authorityStart = scheme.upperBound
        } else {
            authorityStart = endpoint.startIndex
        }
        let authorityEnd = endpoint[authorityStart...].firstIndex(of: "/") ?? endpoint.endIndex
        if let atSign = endpoint[authorityStart..<authorityEnd].lastIndex(of: "@") {
            endpoint.removeSubrange(authorityStart...atSign)
        }
        return endpoint
    }
}
