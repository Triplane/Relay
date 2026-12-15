import SwiftUI

struct RequestEditorView: View {
    @Environment(AppState.self) private var appState
    @Environment(WindowState.self) private var windowState
    @State private var variableTooltipPresenter = VariableTooltipPresenter()

    var body: some View {
        if let requestId = windowState.currentRequestId,
           windowState.request(withId: requestId) != nil {
            let isHistory = windowState.isViewingHistory
            let isPhantom = windowState.isViewingPhantom
            // A request in a workspace with files it can't read can be sent but not changed.
            let isReadOnly = !isHistory && appState.isRequestReadOnly(requestId)
            // An unassigned draft is shown in this window's workspace; that's only stored once
            // it's actually edited, so merely viewing it changes nothing.
            // While the request is gone (a reload or another window removed it) the getter shows a
            // stand-in, and writes are ignored: only edits to this request's own id get through.
            let requestBinding = Binding<HTTPRequestModel>(
                get: {
                    windowState.contextualized(windowState.request(withId: requestId) ?? HTTPRequestModel(workspaceId: UUID()))
                },
                set: { newValue in
                    guard !isHistory, !isReadOnly, newValue.id == requestId, windowState.request(withId: requestId) != nil else { return }
                    var requestToUpdate = newValue
                    requestToUpdate.enforceMethodForBody()
                    if let stored = windowState.request(withId: requestId), requestToUpdate == windowState.contextualized(stored) {
                        return
                    }
                    // If editing a phantom, promote it to a real draft in-place
                    if isPhantom {
                        windowState.convertPhantomToDraft()
                    }
                    appState.updateRequest(requestToUpdate)
                }
            )

            editorContent(
                requestBinding: requestBinding,
                requestId: windowState.currentRequestId ?? requestId,
                isHistory: isHistory,
                isLoading: appState.loadingRequests.contains(requestId)
                    || (!isHistory && appState.connection(for: requestId)?.state == .connecting),
                onSend: { windowState.sendCurrentRequest() },
                // Stops a stream and keeps its events; before a stream opens, cancels.
                onCancel: { windowState.stopCurrentRequest() }
            )
        } else {
            Color.clear
                .onAppear {
                    windowState.showPhantom()
                }
        }
    }

    @ViewBuilder
    private func editorContent(
        requestBinding: Binding<HTTPRequestModel>,
        requestId: UUID,
        isHistory: Bool,
        isLoading: Bool,
        onSend: @escaping () -> Void,
        onCancel: @escaping () -> Void
    ) -> some View {
        let resolvableRequest = windowState.resolvable(requestBinding.wrappedValue)
        let variableTooltipContext = VariableTooltipContext(
            resolver: appState.variableResolver(for: resolvableRequest),
            presenter: variableTooltipPresenter
        )

        CollapsibleBottomPanel(
            isExpanded: Binding(
                get: { windowState.isRequestEditorBottomPanelExpanded },
                set: { windowState.isRequestEditorBottomPanelExpanded = $0 }
            ),
            panelHeight: Binding(
                get: { windowState.requestEditorBottomPanelHeight },
                set: { windowState.requestEditorBottomPanelHeight = $0 }
            )
        ) {
            VStack(spacing: 0) {
                if isHistory {
                    HistoryRequestOverviewView(
                        request: requestBinding.wrappedValue,
                        // A viewed history entry's response is the window's, not in `responses`.
                        snapshot: windowState.currentResponse?.requestSnapshot
                    )
                } else {
                    if let location = appState.isRequestReadOnly(requestId) ? appState.locateItem(requestId) : nil {
                        WorkspaceFileIssuesBanner(workspaceId: location.workspaceId)
                            .padding([.horizontal, .top], 8)
                    }
                    RequestTabView(
                        request: requestBinding,
                        selectedTab: Binding(
                            get: { windowState.selectedRequestTab },
                            set: { windowState.selectedRequestTab = $0 }
                        )
                    )
                }
            }
        } statusContent: {
            RequestPreviewStatusContent(
                request: requestBinding.wrappedValue,
                isExpanded: windowState.isRequestEditorBottomPanelExpanded,
                showsVariablesButton: !isHistory,
                onToggle: {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        windowState.isRequestEditorBottomPanelExpanded.toggle()
                    }
                }
            )
        } panelContent: {
            RequestPreviewView(request: resolvableRequest)
        }
        .undoRegistrar(windowState.undoRegistrar)
        .toolbar {
            ToolbarItem(placement: .navigation) {
                RequestTitleToolbarView(requestId: requestId)
                    .frame(maxWidth: 220, alignment: .leading)
                    .clipped()
            }.sharedBackgroundVisibility(.hidden)
            // NSToolbar measures an item only when it lays the item out, so content that
            // changes size in place leaves the item stuck at its old width, clipping it.
            // Each layout gets its own items instead, which the toolbar measures afresh.
            switch windowState.requestToolbarLayout {
            case .regular:
                principalToolbarItems(
                    layout: .regular, requestBinding: requestBinding, requestId: requestId,
                    isHistory: isHistory, isLoading: isLoading, onSend: onSend, onCancel: onCancel
                )
            case .condensed:
                principalToolbarItems(
                    layout: .condensed, requestBinding: requestBinding, requestId: requestId,
                    isHistory: isHistory, isLoading: isLoading, onSend: onSend, onCancel: onCancel
                )
            }
        }
        .onAppear {
            enforceMethodForBody(in: requestBinding)
        }
        .onChange(of: requestBinding.wrappedValue.body) { _, _ in
            enforceMethodForBody(in: requestBinding)
        }
        .onDisappear {
            variableTooltipPresenter.dismiss()
        }
        // Outside `.toolbar` so the toolbar's URL field gets the context too: toolbar items take
        // their environment from where the toolbar is declared, not from inside the content.
        .environment(\.variableTooltipContext, variableTooltipContext)
    }

    @ToolbarContentBuilder
    private func principalToolbarItems(
        layout: RequestToolbarLayout,
        requestBinding: Binding<HTTPRequestModel>,
        requestId: UUID,
        isHistory: Bool,
        isLoading: Bool,
        onSend: @escaping () -> Void,
        onCancel: @escaping () -> Void
    ) -> some ToolbarContent {
        ToolbarItemGroup(placement: .principal) {
            RequestToolbarInputsView(
                request: requestBinding,
                requestId: requestId,
                showsSaveToCollection: appState.isDraft(requestId) && !isHistory,
                isHistory: isHistory,
                onSend: onSend,
                isLoading: isLoading,
                isCondensed: layout == .condensed
            )
            .frame(minWidth: 80, maxWidth: .infinity)

            RequestToolbarSendButton(
                request: requestBinding,
                isHistory: isHistory,
                isLoading: isLoading,
                isStreaming: appState.isStreaming(requestId),
                connectionState: isHistory ? nil : appState.connection(for: requestId)?.state,
                onSend: onSend,
                onCancel: onCancel,
                isCondensed: layout == .condensed
            )

            Spacer()
        }

        // At the toolbar's trailing edge. The URL bar is centred with equal room either side, and
        // the title on the leading side is wider than this, so it comes and goes without moving
        // anything. Added and removed whole, so the toolbar measures it afresh each time.
        if !appState.connections.isEmpty {
            ToolbarItem(placement: .primaryAction) {
                OpenConnectionsButton()
            }
        }
    }

    private func enforceMethodForBody(in requestBinding: Binding<HTTPRequestModel>) {
        var request = requestBinding.wrappedValue
        let originalMethod = request.method
        request.enforceMethodForBody()

        if request.method != originalMethod {
            requestBinding.wrappedValue = request
        }
    }
}

private struct RequestPreviewStatusContent: View {
    let request: HTTPRequestModel
    let isExpanded: Bool
    let showsVariablesButton: Bool
    let onToggle: () -> Void
    @Environment(AppState.self) private var appState
    @State private var showsPreviewTitle: Bool

    init(request: HTTPRequestModel, isExpanded: Bool, showsVariablesButton: Bool, onToggle: @escaping () -> Void) {
        self.request = request
        self.isExpanded = isExpanded
        self.showsVariablesButton = showsVariablesButton
        self.onToggle = onToggle
        _showsPreviewTitle = State(initialValue: isExpanded)
    }

    var body: some View {
        HStack(spacing: 8) {
            if showsPreviewTitle {
                Text("Preview")
                    .font(.system(size: Metrics.FontSize.body, weight: .semibold))
                    .fixedSize()
                    .padding(.leading, 4)
                    .transition(.move(edge: .leading).combined(with: .opacity))
            }

            // The variables buttons sit close to the summary, whose hover highlight already pads it.
            HStack(spacing: 2) {
                Button(action: onToggle) {
                    HStack(spacing: 8) {
                        MethodBadge(badge: RequestBadge(request), compact: true)
                            .fixedSize()

                        Text(!request.url.isEmpty ? request.url : "Empty Request")
                            .font(.system(size: Metrics.FontSize.secondary))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 5)
                    .contentShape(Rectangle())
                }
                .buttonStyle(SubtleIconButtonStyle())
                .help(isExpanded ? "Hide Bottom Panel" : "Show Bottom Panel")
                .accessibilityLabel(isExpanded ? "Hide Bottom Panel" : "Show Bottom Panel")
                .accessibilityIdentifier("request-editor-preview-summary-toggle")

                if showsVariablesButton {
                    HStack(spacing: 0) {
                        RequestVariablesButton(request: request)
                        RequestEnvironmentsButton(request: request)
                    }
                }
            }

            Spacer(minLength: 0)
        }
        .task(id: isExpanded) {
            guard showsPreviewTitle != isExpanded else { return }

            try? await Task.sleep(for: .milliseconds(160))
            guard !Task.isCancelled else { return }
            
            withAnimation(.easeInOut(duration: 0.16)) {
                showsPreviewTitle = isExpanded
            }
        }
    }
}

private struct RequestPreviewView: View {
    @Environment(\.theme) private var theme
    @Environment(AppState.self) private var appState
    @Environment(SettingsNavigation.self) private var settingsNavigation
    @Environment(\.openWindow) private var openWindow
    @AppStorage(RequestPreferences.usesDefaultUserAgentKey) private var usesDefaultUserAgent = true
    @AppStorage(RequestPreferences.defaultUserAgentKey) private var defaultUserAgent = RequestPreferences.fallbackUserAgent
    @AppStorage(CodeGeneratorPreferences.selectedGeneratorKey) private var selectedGeneratorId = CodeGeneratorPreferences.defaultGeneratorId
    @AppStorage(CodeGeneratorPreferences.selectedWebSocketGeneratorKey) private var selectedWebSocketGeneratorId = CodeGeneratorPreferences.defaultWebSocketGeneratorId
    @AppStorage(CodeGeneratorPreferences.resolvesVariablesKey) private var resolvesVariables = true
    @AppStorage(CodeGeneratorPreferences.revealsCredentialsKey) private var revealsCredentials = true

    let request: HTTPRequestModel

    /// The last generated preview. Generation runs the script off the main actor, so typing in the
    /// editor never waits for it; until the next result lands, the pane keeps showing this one.
    @State private var generated: GeneratedPreview?

    /// How long edits to the same request have to pause before the preview is generated again.
    private static let regenerationDelay: Duration = .milliseconds(120)

    var body: some View {
        let input = previewInput
        let preview = displayedPreview(for: input)

        CodePanel {
            BorderlessSelect(
                selection: pickerSelection,
                sections: menuSections,
                accessibilityLabel: "Preview format",
                title: { title(for: $0) }
            )

            Spacer(minLength: 8)

            CodePanelMenuButton(
                systemImage: "gearshape",
                label: "Preview Options",
                tooltipDescription: "Show or hide vars and credentials.",
                items: [
                    OverflowMenuItem(title: "Reveal Variables", isChecked: resolvesVariables) {
                        resolvesVariables.toggle()
                    },
                    OverflowMenuItem(title: "Reveal Credentials", isChecked: revealsCredentials) {
                        revealsCredentials.toggle()
                    },
                    .separator,
                    OverflowMenuItem(title: "Configure Exporters…") {
                        settingsNavigation.show(SettingsView.Location(pane: .code))
                        openWindow(id: "settings")
                    },
                ]
            )
            .accessibilityIdentifier("request-preview-options")

            CodePanelSeparator()

            CodePanelIconButton(
                systemImage: "doc.on.doc",
                label: "Copy Preview",
                tooltipDescription: "Copy the \(codeName) to the clipboard.",
                confirmsWithCheckmark: true,
                action: copyPreview
            )

            CodePanelIconButton(
                systemImage: "square.and.arrow.down",
                label: "Save Preview",
                tooltipDescription: "Save the \(codeName) to a file.",
                action: savePreview
            )
        } content: {
            CodeEditorView(
                text: .constant(preview.text),
                language: preview.isError ? .plainText : CodeLanguage.named(generator?.manifest.language ?? ""),
                isEditable: false,
                backgroundColor: theme.cardContentBackground
            )
            .accessibilityIdentifier("request-preview-code-editor")
        }
        .task(id: input) {
            await regenerate(for: input)
        }
    }

    // MARK: - Generation

    /// Names the previewed code in the copy and save tooltips, e.g. "cURL code".
    private var codeName: String {
        guard let generator else { return "code" }
        return "\(generator.manifest.name) code"
    }

    /// The kind of generator the request needs: the picker lists only those. Nil for a connection
    /// type this build doesn't know.
    private var kind: CodeGenerator.Kind? {
        CodeGenerator.Kind(request)
    }

    /// The remembered choice for the request's kind.
    private var selection: Binding<String> {
        kind == .webSocket ? $selectedWebSocketGeneratorId : $selectedGeneratorId
    }

    /// The generator shown, which is the remembered one unless it's gone or of another kind.
    private var pickerSelection: Binding<String> {
        let selection = selection
        return Binding(
            get: { generator?.id ?? selection.wrappedValue },
            set: { selection.wrappedValue = $0 }
        )
    }

    /// The chosen generator, else the kind's default, else its first: never one of another kind.
    private var generator: CodeGenerator? {
        guard let kind else { return nil }
        let registry = appState.codeGenerators
        return [selection.wrappedValue, CodeGeneratorPreferences.defaultGeneratorId(for: kind)]
            .lazy
            .compactMap { registry[$0] }
            .first { $0.manifest.kind == kind }
            ?? registry.generators(for: kind).first
    }

    /// What the preview is generated from. Building the export reads app state, so it happens here
    /// on the main actor, where observation tracks it; it's cheap next to running the script.
    private var previewInput: PreviewInput {
        guard let kind else {
            return .unavailable(Preview(text: "Code export isn’t available for this connection type.", isError: true))
        }
        guard let generator else {
            let text = kind == .http ? "No code generators are available." : "No WebSocket code generators are available."
            return .unavailable(Preview(text: text, isError: true))
        }
        guard let export = appState.exportRequest(
            for: request,
            resolvingVariables: resolvesVariables,
            revealingCredentials: revealsCredentials,
            defaultUserAgent: usesDefaultUserAgent ? defaultUserAgent : nil
        ) else {
            return .unavailable(Preview(text: CodeGeneratorError.invalidRequest.message, isError: true))
        }
        return .generate(generator, export)
    }

    private func displayedPreview(for input: PreviewInput) -> Preview {
        switch input {
        case .unavailable(let preview):
            return preview
        case .generate:
            return generated?.preview ?? Preview(text: "", isError: false)
        }
    }

    private func regenerate(for input: PreviewInput) async {
        guard case .generate(let generator, let export) = input, generated?.input != input else { return }

        // Typing changes the request on every keystroke, so wait for a pause before generating. A
        // different request or format is shown straight away.
        if let generated, generated.requestId == request.id, generated.generatorId == generator.id {
            do {
                try await Task.sleep(for: Self.regenerationDelay)
            } catch {
                return
            }
        }

        let preview = await Self.render(generator, export: export, runtime: appState.codeGenerators.runtime)
        guard !Task.isCancelled else { return }
        generated = GeneratedPreview(input: input, requestId: request.id, generatorId: generator.id, preview: preview)
    }

    /// The preview for `input`, generating it afresh if the pane hasn't caught up with it yet.
    private func currentPreview(for input: PreviewInput) async -> Preview {
        switch input {
        case .unavailable(let preview):
            return preview
        case .generate(let generator, let export):
            if let generated, generated.input == input { return generated.preview }
            return await Self.render(generator, export: export, runtime: appState.codeGenerators.runtime)
        }
    }

    /// The generated code, or an explanation of why there is none. A generator that throws — which
    /// includes one the user is midway through editing — must never blank the pane silently.
    /// The runtime blocks its caller while the script runs, so this keeps it off the main actor.
    private static func render(
        _ generator: CodeGenerator,
        export: ExportRequest,
        runtime: ScriptRuntime
    ) async -> Preview {
        await Task.detached(priority: .userInitiated) {
            do {
                let result = try runtime.generate(generator, request: export)
                guard !result.logs.isEmpty else { return Preview(text: result.code, isError: false) }
                let logs = result.logs.map { "// \($0)" }.joined(separator: "\n")
                return Preview(text: logs + "\n\n" + result.code, isError: false)
            } catch let error as CodeGeneratorError {
                return Preview(
                    text: "\(generator.manifest.name) could not generate this request.\n\n\(error.message)",
                    isError: true
                )
            } catch {
                return Preview(text: error.localizedDescription, isError: true)
            }
        }.value
    }

    // MARK: - Picker

    private var menuSections: [BorderlessSelectSection<String>] {
        guard let kind else { return [] }
        return appState.codeGenerators.groups(for: kind).map { group in
            BorderlessSelectSection(
                group.name.isEmpty ? nil : group.name,
                options: group.generators.map(\.id)
            )
        }
    }

    private func title(for id: String) -> String {
        appState.codeGenerators[id]?.manifest.name ?? id
    }

    // MARK: - Actions

    private func copyPreview() {
        let input = previewInput
        Task {
            let text = await currentPreview(for: input).text
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
    }

    private func savePreview() {
        let input = previewInput
        let panel = NSSavePanel()
        panel.nameFieldStringValue = suggestedFileName
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            let text = await currentPreview(for: input).text
            try? Data(text.utf8).write(to: url, options: .atomic)
        }
    }

    private var suggestedFileName: String {
        let name = request.name.isEmpty ? "request" : request.name
        let sanitized = name
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        return "\(sanitized).\(generator?.manifest.fileExtension ?? "txt")"
    }
}

private nonisolated struct Preview: Hashable, Sendable {
    var text: String
    var isError: Bool
}

private enum PreviewInput: Hashable {
    /// There's nothing to generate: no generator, or a request that can't be exported.
    case unavailable(Preview)
    case generate(CodeGenerator, ExportRequest)
}

private struct GeneratedPreview {
    let input: PreviewInput
    let requestId: UUID
    let generatorId: String
    let preview: Preview
}

// MARK: - Save to Collection Popover

struct SaveToCollectionPopover: View {
    let draftId: UUID
    @Environment(AppState.self) private var appState
    @Environment(WindowState.self) private var windowState
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Save to Collection")
                .font(.headline)
                .padding(.bottom, 6)
                .padding(.leading, 8)
            Divider()
                .padding(.bottom, 4)
            if let workspace = windowState.workspace {
                if workspace.collections.isEmpty {
                    Text("No collections yet. Create one first.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding()
                } else {
                    ForEach(workspace.collections) { collection in
                        SaveToCollectionRow(collectionName: collection.name) {
                            appState.saveDraftToCollection(
                                draftId,
                                collectionId: collection.id,
                                workspaceId: workspace.id,
                                undoWith: windowState.undoRegistrar
                            )
                            dismiss()
                        }
                    }
                }
            } else {
                Text("No workspace selected.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding()
            }
        }
        .padding(.top, 16)
        .padding(.leading, 8)
        .padding(.bottom, 8)
        .padding(.trailing, 8)
        .frame(minWidth: 200)
    }
}

private struct SaveToCollectionRow: View {
    let collectionName: String
    let onSelect: () -> Void

    @State private var isHovered = false
    @Environment(\.theme) private var theme

    var body: some View {
        Button(action: onSelect) {
            HStack {
                Image(systemName: "folder")
                    .fontWeight(.semibold)
                Text(collectionName)
                Spacer()
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .foregroundStyle(isHovered ? AnyShapeStyle(Color(nsColor: theme.accentForeground)) : AnyShapeStyle(.primary))
            .background(isHovered ? theme.accentColor : .clear)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovered = hovering
        }
    }
}
