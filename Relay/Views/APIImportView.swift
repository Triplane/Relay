import AppKit
import SwiftUI

/// What opens the import sheet: the format the user chose and, for a file dropped on the window,
/// the file and the result of importing it.
struct APIImportRequest: Identifiable {
    let id = UUID()
    var format: ImportFormat
    var file: URL?
    var document: ImportedDocument?
}

/// Imports an OpenAPI spec, a Postman collection or a Postman environment from a file, URL or
/// pasted text. The sheet is for one format at a time; a document of the other format offers to
/// switch. An environment is added to an existing workspace rather than becoming a collection.
struct APIImportView: View {
    @Environment(\.theme) private var theme
    @Environment(AppState.self) private var appState
    @Environment(WindowState.self) private var windowState

    let request: APIImportRequest

    private enum Source: String, CaseIterable, Identifiable {
        case file = "File"
        case url = "URL"
        case paste = "Paste"

        var id: Self { self }
    }

    private enum Phase {
        case idle
        case loading
        case parsed(ImportResult)
        case parsedEnvironment(EnvironmentImport)
        /// `foundFormat` is set when the document is the other format.
        case failed(String, foundFormat: ImportFormat?)
    }

    private enum DestinationKind: Hashable {
        case newWorkspace
        case existingWorkspace
        /// An OpenAPI spec updating a collection imported from it (`AppState.updateCollection`).
        case updateCollection
    }

    @State private var format: ImportFormat
    @State private var source: Source = .file
    @State private var fileURL: URL?
    @State private var urlText = ""
    @State private var pastedText = ""
    @State private var phase: Phase = .idle
    @State private var loadTask: Task<Void, Never>?
    @State private var destinationKind: DestinationKind = .newWorkspace
    @State private var workspaceName = ""
    @State private var targetWorkspaceId: UUID?
    @State private var collectionName = ""
    @State private var targetCollectionId: UUID?
    @State private var keepsFileUpdated = false
    @State private var environmentName = ""
    @State private var isDropTargeted = false
    @State private var isWarningsExpanded = true
    @State private var didAppear = false

    init(request: APIImportRequest) {
        self.request = request
        _format = State(initialValue: request.format)
    }

    var body: some View {
        let plan = currentPlan

        HStack(spacing: 0) {
            importerContent(plan: plan)
            previewSidebar(plan: plan)
        }
        // A fixed size, so a long preview scrolls instead of growing the sheet.
        .frame(width: 960, height: 600)
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first, ImportLoader.isSupportedFile(url, for: format) else { return false }
            openFile(url)
            return true
        } isTargeted: { isDropTargeted = $0 }
        .onAppear(perform: prepare)
        .onDisappear { loadTask?.cancel() }
        .onChange(of: source) { _, newSource in
            reloadForSource(newSource)
        }
        .onChange(of: pastedText) { _, text in
            guard source == .paste else { return }
            load(.text(text), debounce: true)
        }
        .onChange(of: targetWorkspaceId) { _, _ in chooseCollectionToUpdate() }
        .onChange(of: canUpdateCollection) { _, canUpdate in
            if !canUpdate, destinationKind == .updateCollection { destinationKind = .existingWorkspace }
        }
    }

    // MARK: - Importer

    private func importerContent(plan: ImportPlan?) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            TitleAndCenteredLayout(spacing: 12) {
                Text(format.importTitle)
                    .font(.title2.weight(.semibold))
                    .lineLimit(1)

                CapsulePicker(selection: $source, leadingPadding: { _ in 26 }, trailingPadding: { _ in 26 }) { source in
                    Text(source.rawValue)
                }
                .fixedSize()
                .accessibilityIdentifier("openapi-import-source")
            }

            sourceInput
                .frame(maxWidth: .infinity, minHeight: 180, maxHeight: .infinity)

            Divider()

            if parsedEnvironment != nil {
                environmentDestinationForm
            } else {
                destinationForm(plan: plan)
            }

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) {
                    windowState.apiImport = nil
                }
                .buttonStyle(.beveled)
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("openapi-import-cancel")

                Button(destinationKind == .updateCollection ? "Update" : "Import") {
                    performImport(plan)
                }
                .buttonStyle(.beveledProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(plan == nil && environmentImport == nil)
                .accessibilityIdentifier("openapi-import-confirm")
            }
        }
        .padding(20)
        .frame(minWidth: 620, maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private var sourceInput: some View {
        switch source {
        case .file:
            fileDropZone
        case .url:
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    InsetTextField("URL", text: $urlText, prompt: format.urlPlaceholder, style: .filled, onSubmit: fetchURL)
                        .accessibilityIdentifier("openapi-import-url-field")

                    Button(action: fetchURL) {
                        Text("Fetch")
                            // The filled field's height, so the two sit level.
                            .frame(minHeight: InsetTextFieldSupport.filledHeight)
                    }
                    .buttonStyle(.beveled)
                    .disabled(remoteURL == nil || isLoading)
                    .accessibilityIdentifier("openapi-import-fetch")
                }
                Text(format.urlNote)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .frame(maxHeight: .infinity)
        case .paste:
            CodeEditorView(
                text: $pastedText,
                language: pastedLanguage,
                isEditable: true,
                backgroundColor: theme.cardContentBackground
            )
            .overlay(alignment: .topLeading) {
                if pastedText.isEmpty {
                    Text(format.pastePlaceholder)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(.tertiary)
                        .padding(.leading, LineNumberGutterView.textLeadingOffset)
                        .padding(.top, 8)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .codePanelChrome()
            .accessibilityLabel(format.documentLabel)
            .accessibilityIdentifier("openapi-import-text")
        }
    }

    /// JSON documents are highlighted; YAML has no grammar, so it stays plain.
    private var pastedLanguage: CodeLanguage {
        let first = pastedText.first { !$0.isWhitespace }
        return first == "{" || first == "[" ? .json : .plainText
    }

    private var fileDropZone: some View {
        VStack(spacing: 10) {
            Image(systemName: fileURL == nil ? "doc.badge.arrow.up" : (isFolder ? "folder" : "doc.text"))
                .font(.system(size: 28, weight: .regular))
                .foregroundStyle(.secondary)
                .symbolRenderingMode(.hierarchical)

            if let fileURL {
                Text(fileURL.lastPathComponent)
                    .font(.headline)
                    .lineLimit(1)
                    .truncationMode(.middle)
            } else {
                Text(format.dropPrompt)
                    .foregroundStyle(.secondary)
            }

            Button(fileURL == nil ? format.chooseTitle : format.chooseAnotherTitle, action: chooseFile)
                .buttonStyle(.beveled)
                .accessibilityIdentifier("openapi-import-file-button")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Filled and outlined like Settings → Intelligence's preset tiles.
        .background {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(.background.secondary)
        }
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(isDropTargeted ? theme.accentColor.opacity(0.08) : Color.clear)
        }
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(theme.accentColor, lineWidth: 1)
            } else {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(.quaternary, lineWidth: 1)
            }
        }
    }

    private func destinationForm(plan: ImportPlan?) -> some View {
        // Centred rather than baseline-aligned: the name field and the workspace select are the
        // same height but have different baselines, so the label would jump when switching.
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
            GridRow {
                Text("Import into")
                Picker("Import into", selection: $destinationKind) {
                    Text("New workspace").tag(DestinationKind.newWorkspace)
                    Text("Existing workspace").tag(DestinationKind.existingWorkspace)
                    if canUpdateCollection {
                        Text("Update existing collection")
                            .tag(DestinationKind.updateCollection)
                            .accessibilityIdentifier("import-destination-update")
                    }
                }
                .pickerStyle(.radioGroup)
                .horizontalRadioGroupLayout()
                .labelsHidden()
                .accessibilityIdentifier("openapi-import-destination")
            }

            GridRow {
                // Reserve the longer label's width so the column doesn't resize when switching.
                ZStack(alignment: .leading) {
                    Text("Workspace name").hidden()
                    Text(destinationKind == .newWorkspace ? "Workspace name" : "Workspace")
                }
                switch destinationKind {
                case .newWorkspace:
                    InsetTextField("Workspace name", text: $workspaceName, prompt: specTitle ?? "Imported API", style: .filled)
                        .accessibilityIdentifier("openapi-import-workspace-name")
                case .existingWorkspace, .updateCollection:
                    workspacePicker
                        .accessibilityIdentifier("openapi-import-workspace-picker")
                }
            }

            GridRow {
                ZStack(alignment: .leading) {
                    Text("Collection name").hidden()
                    Text(destinationKind == .updateCollection ? "Collection" : "Collection name")
                }
                if destinationKind == .updateCollection {
                    collectionPicker
                        .accessibilityIdentifier("openapi-import-collection-picker")
                } else {
                    InsetTextField("Collection name", text: $collectionName, prompt: specTitle ?? "Imported API", style: .filled)
                        .accessibilityIdentifier("openapi-import-collection-name")
                }
            }

            if canKeepFileUpdated {
                GridRow {
                    Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                    Toggle("Keep Updated from This File", isOn: $keepsFileUpdated)
                        .accessibilityIdentifier("openapi-import-keep-updated")
                }
            }
        }
    }

    /// The target workspace's collections with requests imported from a spec.
    private var updatableCollections: [Collection] {
        guard let workspace = appState.workspaces.first(where: { $0.id == targetWorkspaceId }) else { return [] }
        return workspace.collections.filter { appState.hasImportedRequests($0.id) }
    }

    private var collectionPicker: some View {
        BorderlessSelect(
            selection: $targetCollectionId,
            options: updatableCollections.map { Optional($0.id) },
            accessibilityLabel: "Collection",
            style: .filled,
            width: 280
        ) { id in
            updatableCollections.first { $0.id == id }?.name ?? "Choose Collection"
        }
    }

    /// Whether the document can update a collection: an OpenAPI spec, with a workspace holding a
    /// collection imported from one.
    private var canUpdateCollection: Bool {
        guard case .parsed(let result) = phase, result.specDigest != nil else { return false }
        return appState.workspaces.contains { workspace in
            workspace.collections.contains { appState.hasImportedRequests($0.id) }
        }
    }

    /// Whether the collection can follow the chosen file: an OpenAPI spec from a file, going into a
    /// workspace kept in a folder.
    private var canKeepFileUpdated: Bool {
        guard source == .file, fileURL != nil, destinationKind != .newWorkspace,
              case .parsed(let result) = phase, result.specDigest != nil else { return false }
        return appState.canLinkSpecFile(in: targetWorkspaceId)
    }

    /// Preselects the collection to update: one linked to the spec's URL, else one of the spec's
    /// name, else the first.
    private func chooseCollectionToUpdate() {
        let candidates = updatableCollections
        if let targetCollectionId, candidates.contains(where: { $0.id == targetCollectionId }) { return }
        guard case .parsed(let result) = phase else {
            targetCollectionId = candidates.first?.id
            return
        }
        let url = SpecURLPolicy.link(for: result.sourceURL)
        targetCollectionId = (url.flatMap { url in candidates.first { $0.source?.url == url } }
            ?? candidates.first { $0.name == result.title }
            ?? candidates.first)?.id
    }

    private var environmentDestinationForm: some View {
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
            GridRow {
                Text("Workspace")
                workspacePicker
                    .accessibilityIdentifier("openapi-import-environment-workspace-picker")
            }

            GridRow {
                Text("Environment name")
                InsetTextField(
                    "Environment name",
                    text: $environmentName,
                    prompt: specTitle ?? PostmanEnvironmentImporter.defaultName,
                    style: .filled
                )
                .accessibilityIdentifier("openapi-import-environment-name")
            }
        }
    }

    private var workspacePicker: some View {
        BorderlessSelect(
            selection: $targetWorkspaceId,
            options: appState.workspaces.map { Optional($0.id) },
            accessibilityLabel: "Workspace",
            style: .filled,
            width: 280
        ) { id in
            appState.workspaces.first { $0.id == id }?.name ?? "Choose Workspace"
        }
    }

    // MARK: - Preview

    private func previewSidebar(plan: ImportPlan?) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Preview")
                .font(.headline)
                .padding(16)

            switch phase {
            case .idle:
                EmptyStateView(icon: "eye.slash", title: "", subtitle: "")
                    .offset(y: 34)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .loading:
                ProgressView()
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .failed(let message, let foundFormat):
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        Label(message, systemImage: "exclamationmark.triangle.fill")
                            .font(.callout)
                            .foregroundStyle(.red)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .accessibilityElement(children: .combine)
                            .accessibilityIdentifier("openapi-import-error")

                        if let foundFormat {
                            Button(foundFormat.switchTitle) {
                                switchFormat(to: foundFormat)
                            }
                            .accessibilityIdentifier("openapi-import-switch-format")
                        }
                    }
                    .padding(.horizontal, 16)
                }
            case .parsed(let result):
                ScrollView {
                    preview(result: result, plan: plan)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 16)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            case .parsedEnvironment(let environmentImport):
                ScrollView {
                    environmentPreview(environmentImport)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 16)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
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

    private func preview(result: ImportResult, plan: ImportPlan?) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text(result.title)
                    .font(.title3.weight(.semibold))
                    .lineLimit(2)
                Text([result.formatDescription, result.apiVersion.map { "v\($0)" }].compactMap { $0 }.joined(separator: " · "))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                if result.format == .openAPI {
                    previewRow("Server", value: result.baseURL ?? "None")
                }
                previewRow("Requests", value: "\(result.requests.count)")
                previewRow("Folders", value: "\(result.folderCount)")
                if result.skippedRequestCount > 0 {
                    previewRow("Skipped", value: "\(result.skippedRequestCount)")
                }
                previewRow("Auth", value: authSummary(result))
                if !result.environments.isEmpty {
                    previewRow("Environments", value: result.environments.map(\.name).joined(separator: ", "))
                }
            }
            .font(.callout)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("openapi-import-preview")

            if let plan, !plan.importedVariables.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text(destinationKind == .newWorkspace ? "Workspace Variables" : "Collection Variables")
                        .font(.callout.weight(.semibold))
                    ForEach(plan.importedVariables) { variable in
                        Text(variable.key)
                            .font(.system(.callout, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    ForEach(plan.shadowedVariables, id: \.key) { shadowed in
                        Text("\(shadowed.key) is also set by \(shadowed.environmentNames.joined(separator: ", ")), which wins while active.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            warningsCard(result.warnings)

            if let plan {
                operationList(plan)
            }
        }
    }

    @ViewBuilder
    private func warningsCard(_ warnings: [ImportWarning]) -> some View {
        if !warnings.isEmpty {
            DisclosureCard(isExpanded: $isWarningsExpanded) {
                Label("\(warnings.count) \(warnings.count == 1 ? "warning" : "warnings")",
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.orange)
            } content: {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(warnings.enumerated()), id: \.offset) { _, warning in
                        Text(warning.message)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .accessibilityIdentifier("openapi-import-warnings")
        }
    }

    private func environmentPreview(_ environmentImport: EnvironmentImport) -> some View {
        let environment = environmentImport.environment
        let workspace = appState.workspaces.first { $0.id == targetWorkspaceId }
        let clashes = workspace?.environments.contains { $0.name == environmentDisplayName(environmentImport) } == true
        return VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text(environment.name)
                    .font(.title3.weight(.semibold))
                    .lineLimit(2)
                Text("Postman Environment")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                previewRow("Variables", value: "\(environment.variables.count)")
                previewRow("Workspace", value: workspace?.name ?? "None")
            }
            .font(.callout)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("openapi-import-preview")

            if clashes {
                Text("The workspace already has an environment with this name. Both will be kept.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            warningsCard(environmentImport.warnings)

            if !environment.variables.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(environment.variables) { variable in
                        Text(variable.key)
                            .font(.system(.callout, design: .monospaced))
                            .foregroundStyle(variable.enabled ? .secondary : .tertiary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
            }
        }
    }

    private enum OperationListRow: Identifiable {
        case folder(id: UUID, name: String, depth: Int)
        case request(HTTPRequestModel, depth: Int)

        var id: UUID {
            switch self {
            case .folder(let id, _, _): id
            case .request(let request, _): request.id
            }
        }
    }

    private func operationList(_ plan: ImportPlan) -> some View {
        let requestsById = Dictionary(plan.requests.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var rows: [OperationListRow] = []
        func flatten(_ items: [CollectionItem], depth: Int) {
            for item in items {
                switch item {
                case .folder(let folder):
                    rows.append(.folder(id: folder.id, name: folder.name, depth: depth))
                    flatten(folder.children, depth: depth + 1)
                case .request(let id):
                    if let request = requestsById[id] { rows.append(.request(request, depth: depth)) }
                }
            }
        }
        flatten(plan.collection.items, depth: 0)

        return LazyVStack(alignment: .leading, spacing: 4) {
            ForEach(rows) { row in
                switch row {
                case .folder(_, let name, let depth):
                    Label(name, systemImage: "folder")
                        .font(.callout.weight(.semibold))
                        .lineLimit(1)
                        .padding(.top, 6)
                        .padding(.leading, CGFloat(depth) * 12)
                case .request(let request, let depth):
                    operationRow(request)
                        .padding(.leading, CGFloat(depth) * 12)
                }
            }
        }
    }

    private func operationRow(_ request: HTTPRequestModel) -> some View {
        HStack(spacing: 6) {
            MethodBadge(method: request.method, compact: true)
                .frame(width: 34, alignment: .leading)
            Text(request.name)
                .font(.callout)
                .lineLimit(1)
                .truncationMode(.tail)
        }
    }

    private func previewRow(_ title: String, value: String) -> some View {
        GridRow {
            Text(title)
                .foregroundStyle(.secondary)
            Text(value)
                .lineLimit(2)
                .truncationMode(.middle)
                .textSelection(.enabled)
        }
    }

    private func authSummary(_ result: ImportResult) -> String {
        guard case .custom(let config) = result.rootAuth else { return "None" }
        return destinationKind == .newWorkspace ? config.displayName : "\(config.displayName), on the collection"
    }

    // MARK: - State

    private var specTitle: String? {
        switch phase {
        case .parsed(let result): result.title
        case .parsedEnvironment(let environmentImport): environmentImport.environment.name
        default: nil
        }
    }

    private var parsedEnvironment: EnvironmentImport? {
        if case .parsedEnvironment(let environmentImport) = phase { return environmentImport }
        return nil
    }

    /// The parsed environment, renamed as the form asks, once there's a workspace to add it to.
    private var environmentImport: EnvironmentImport? {
        guard var environmentImport = parsedEnvironment,
              appState.workspaces.contains(where: { $0.id == targetWorkspaceId }) else { return nil }
        environmentImport.environment.name = environmentDisplayName(environmentImport)
        return environmentImport
    }

    private func environmentDisplayName(_ environmentImport: EnvironmentImport) -> String {
        let name = environmentName.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? environmentImport.environment.name : name
    }

    private var isLoading: Bool {
        if case .loading = phase { return true }
        return false
    }

    /// Whether the chosen file is a folder (an OpenCollection kept as files).
    private var isFolder: Bool {
        fileURL.map(OpenCollectionFolderReader.isDirectory) ?? false
    }

    private var remoteURL: URL? {
        let trimmed = urlText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https", url.host != nil else { return nil }
        return url
    }

    private var currentPlan: ImportPlan? {
        guard case .parsed(let result) = phase else { return nil }
        switch destinationKind {
        case .newWorkspace:
            return .newWorkspace(result, collectionName: collectionName)
        case .existingWorkspace:
            guard let workspace = appState.workspaces.first(where: { $0.id == targetWorkspaceId }) else { return nil }
            return .existingWorkspace(result, workspace: workspace, collectionName: collectionName)
        case .updateCollection:
            // The preview shows the spec as an import would lay it out.
            guard let workspace = appState.workspaces.first(where: { $0.id == targetWorkspaceId }),
                  let targetCollectionId, workspace.collections.contains(where: { $0.id == targetCollectionId }) else { return nil }
            return .existingWorkspace(result, workspace: workspace, collectionName: collectionName)
        }
    }

    private func prepare() {
        guard !didAppear else { return }
        didAppear = true
        targetWorkspaceId = windowState.workspaceId ?? appState.workspaces.first?.id

        if let file = request.file {
            fileURL = file
            if let document = request.document {
                showResult(document)
            } else {
                load(.local(file))
            }
        } else if let text = NSPasteboard.general.string(forType: .string),
                  ImportFormatDetector.looksImportable(text, as: format) {
            source = .paste
            pastedText = text
        }
    }

    private func reloadForSource(_ newSource: Source) {
        loadTask?.cancel()
        phase = .idle
        switch newSource {
        case .file:
            if let fileURL { load(.local(fileURL)) }
        case .url:
            // Downloads only happen when the user asks, via Fetch or Return.
            break
        case .paste:
            load(.text(pastedText))
        }
    }

    /// Reloads the current source as the other format, after it turned out to be one.
    private func switchFormat(to newFormat: ImportFormat) {
        format = newFormat
        switch source {
        case .file:
            if let fileURL { load(.local(fileURL)) }
        case .url:
            fetchURL()
        case .paste:
            load(.text(pastedText))
        }
    }

    private func openFile(_ url: URL) {
        fileURL = url
        if source != .file {
            // Switching tabs reloads the file through `reloadForSource`.
            source = .file
        } else {
            load(.local(url))
        }
    }

    private func chooseFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = ImportLoader.supportedTypes(for: format)
        panel.allowsMultipleSelection = false
        // An OpenCollection is usually a folder (Bruno's own layout).
        panel.canChooseDirectories = format == .openCollection
        panel.message = format.openPanelMessage
        guard panel.runModal() == .OK, let url = panel.url else { return }
        openFile(url)
    }

    private func fetchURL() {
        guard let remoteURL else { return }
        load(.remote(remoteURL))
    }

    private func load(_ specSource: ImportSource, debounce: Bool = false) {
        loadTask?.cancel()
        if case .text(let text) = specSource, text.allSatisfy(\.isWhitespace) {
            phase = .idle
            return
        }

        loadTask = Task {
            if debounce {
                try? await Task.sleep(for: .milliseconds(400))
                guard !Task.isCancelled else { return }
            }
            phase = .loading
            do {
                let document = try await ImportLoader.importDocument(specSource, expecting: format)
                guard !Task.isCancelled else { return }
                showResult(document)
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                var foundFormat: ImportFormat?
                if case .formatMismatch(let found, _) = error as? ImportError {
                    foundFormat = found
                }
                phase = .failed(error.localizedDescription, foundFormat: foundFormat)
            }
        }
    }

    private func showResult(_ document: ImportedDocument) {
        switch document {
        case .collection(let result):
            phase = .parsed(result)
            chooseCollectionToUpdate()
        case .environment(let environmentImport): phase = .parsedEnvironment(environmentImport)
        }
        isWarningsExpanded = document.warnings.count <= 5
    }

    private func performImport(_ plan: ImportPlan?) {
        if let environmentImport, let targetWorkspaceId {
            appState.addEnvironment(
                environmentImport.environment,
                to: targetWorkspaceId,
                actionName: environmentImport.actionName,
                undoWith: windowState.undoRegistrar
            )
            windowState.selectWorkspace(targetWorkspaceId)
            windowState.apiImport = nil
            return
        }
        guard var plan, case .parsed(let result) = phase else { return }

        if destinationKind == .updateCollection {
            updateCollection(from: result)
            return
        }
        let linkedFile = canKeepFileUpdated && keepsFileUpdated ? fileURL : nil
        if let linkedFile, let targetWorkspaceId {
            plan.collection.source?.path = appState.specFilePath(for: linkedFile, in: targetWorkspaceId)
        }

        let collectionId: UUID
        switch destinationKind {
        case .newWorkspace:
            let name = workspaceName.trimmingCharacters(in: .whitespacesAndNewlines)
            let workspace = Workspace(
                name: name.isEmpty ? result.title : name,
                collections: [plan.collection],
                variables: plan.variables,
                environments: plan.environments,
                auth: plan.workspaceAuth
            )
            appState.importWorkspace(
                workspace,
                requests: plan.requests,
                activatingEnvironment: plan.activeEnvironmentId,
                selectingIn: windowState,
                actionName: result.actionName,
                undoWith: windowState.undoRegistrar
            )
            collectionId = plan.collection.id
        case .existingWorkspace:
            guard let targetWorkspaceId,
                  let insertedId = appState.importCollection(
                    plan.collection,
                    requests: plan.requests,
                    environments: plan.environments,
                    activatingEnvironment: plan.activeEnvironmentId,
                    into: targetWorkspaceId,
                    actionName: result.actionName,
                    undoWith: windowState.undoRegistrar
                  ) else { return }
            windowState.selectWorkspace(targetWorkspaceId)
            collectionId = insertedId
            if let linkedFile {
                appState.didImportLinkedSpecFile(linkedFile, to: insertedId, in: targetWorkspaceId)
            }
        case .updateCollection:
            return
        }
        if source == .url {
            appState.recordSpecImport(collectionId, from: result)
        }

        revealImportedCollection(collectionId)
        windowState.apiImport = nil
    }

    /// Update Existing Collection: applies the spec to the chosen collection as one undo step,
    /// linking it to the spec's URL, or to the file when Keep Updated from This File is on.
    private func updateCollection(from result: ImportResult) {
        guard let targetWorkspaceId, let targetCollectionId else { return }
        var link: OpenAPISync.SpecLink?
        if source == .url, let url = SpecURLPolicy.link(for: result.sourceURL) {
            link = .url(url)
        } else if canKeepFileUpdated, keepsFileUpdated, let fileURL {
            link = appState.specFileLink(for: fileURL, in: targetWorkspaceId, collectionId: targetCollectionId)
        }
        guard let report = appState.updateCollection(targetCollectionId, from: result, link: link, undoWith: windowState.undoRegistrar) else {
            return
        }
        if source == .url {
            appState.recordSpecImport(targetCollectionId, from: result)
        }
        windowState.selectWorkspace(targetWorkspaceId)
        windowState.apiImport = nil
        windowState.present(report.wasUpToDate
            ? .upToDate(report.summary)
            : .updated(SpecUpdate(collectionId: targetCollectionId, report: report, spec: result)))
    }

    /// Expands the new collection and the chain of first folders, and opens the first request.
    private func revealImportedCollection(_ collectionId: UUID) {
        windowState.expandedSidebarSections.insert(SidebarSection.workspace.rawValue)
        windowState.setSidebarNodeExpanded(collectionId, expanded: true)

        let collection = appState.workspaces.lazy.flatMap(\.collections).first { $0.id == collectionId }
        var item = collection?.items.first
        while case .folder(let folder) = item {
            windowState.setSidebarNodeExpanded(folder.id, expanded: true)
            item = folder.children.first
        }
        if case .request(let requestId) = item {
            windowState.selectRequest(requestId)
        }
    }
}

// MARK: - Header Layout

/// The title at the leading edge and a view centred across the row, moved right only as far as it
/// takes to clear a long title.
private struct TitleAndCenteredLayout: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let height = sizes.map(\.height).max() ?? 0
        let minimumWidth = sizes.map(\.width).reduce(0, +) + spacing * CGFloat(max(sizes.count - 1, 0))
        return CGSize(width: proposal.width ?? minimumWidth, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else { return }
        let centeredSize = subviews[1].sizeThatFits(.unspecified)
        let titleWidth = min(subviews[0].sizeThatFits(.unspecified).width,
                             max(bounds.width - centeredSize.width - spacing, 0))
        subviews[0].place(
            at: CGPoint(x: bounds.minX, y: bounds.midY),
            anchor: .leading,
            proposal: ProposedViewSize(width: titleWidth, height: bounds.height)
        )
        let centeredX = bounds.midX - centeredSize.width / 2
        let x = min(max(centeredX, bounds.minX + titleWidth + spacing), bounds.maxX - centeredSize.width)
        subviews[1].place(at: CGPoint(x: x, y: bounds.midY), anchor: .leading, proposal: .unspecified)
    }
}

// MARK: - Format Copy

private extension ImportFormat {
    var importTitle: String {
        switch self {
        case .openAPI: "Import OpenAPI"
        case .postman: "Import Postman"
        case .openCollection: "Import OpenCollection"
        }
    }

    var importSummary: String {
        switch self {
        case .openAPI: "Turn an OpenAPI 3.0 or 3.1 spec (JSON or YAML) into a collection of requests."
        case .postman: "Turn a Postman Collection v2.0 or v2.1 (JSON) into a collection of requests, or a Postman environment into a Relay environment."
        case .openCollection: "Turn a Bruno collection (OpenCollection YAML) into a collection of requests and its environments."
        }
    }

    /// The button that reopens the current source in this format's importer.
    var switchTitle: String {
        switch self {
        case .openAPI: "Import as OpenAPI Spec"
        case .postman: "Import as Postman Collection"
        case .openCollection: "Import as OpenCollection"
        }
    }

    var documentLabel: String {
        switch self {
        case .openAPI: "Spec"
        case .postman: "Collection"
        case .openCollection: "Collection"
        }
    }

    var dropPrompt: String {
        switch self {
        case .openAPI: "Drop an OpenAPI spec (.json, .yaml)"
        case .postman: "Drop a Postman collection or environment (.json)"
        case .openCollection: "Drop a Bruno collection folder or OpenCollection file (.yml)"
        }
    }

    var chooseTitle: String {
        self == .openCollection ? "Choose…" : "Choose File…"
    }

    var chooseAnotherTitle: String {
        self == .openCollection ? "Choose Another…" : "Choose Another File…"
    }

    var openPanelMessage: String {
        switch self {
        case .openAPI: "Choose an OpenAPI spec"
        case .postman: "Choose a Postman collection or environment"
        case .openCollection: "Choose a Bruno collection folder or an OpenCollection file"
        }
    }

    var urlPlaceholder: String {
        switch self {
        case .openAPI: "https://example.com/openapi.json"
        case .postman: "https://example.com/collection.json"
        case .openCollection: "https://example.com/collection.yml"
        }
    }

    var urlNote: String {
        switch self {
        case .openAPI: "Relative server URLs in the spec are resolved against this address."
        case .postman: "Use the address of the collection's raw JSON file."
        case .openCollection: "Use the address of a single-file collection's raw YAML."
        }
    }

    var pastePlaceholder: String {
        switch self {
        case .openAPI: "openapi: 3.1.0\ninfo:\n  title: …\npaths:\n  …"
        case .postman: "{\n  \"info\": { \"name\": …, \"schema\": … },\n  \"item\": [ … ]\n}"
        case .openCollection: "opencollection: 1.0.0\ninfo:\n  name: …\nitems:\n  …"
        }
    }
}
