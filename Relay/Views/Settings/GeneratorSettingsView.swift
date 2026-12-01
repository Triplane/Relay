import SwiftUI
import AppKit

/// Manages the code generators available in the request preview.
///
/// Unlike the other settings panes this one is not a `Form` — it hosts a list beside a code editor
/// and fills whatever room the Settings window's detail column gives it. Files that didn't load
/// are listed too, so they can be fixed or deleted here.
struct GeneratorSettingsView: View {
    @Environment(\.theme) private var theme
    @Environment(AppState.self) private var appState
    @State private var selection: Selection?
    @State private var editingSource: String = ""
    @State private var isDirty = false
    @State private var failure: ActionFailure?

    private static let listWidth: CGFloat = 220

    /// A loaded generator, by id, or a file that didn't load, by `LoadIssue.id`.
    enum Selection: Hashable {
        case generator(String)
        case issue(String)
    }

    /// A save, duplicate or delete that didn't happen, for the alert.
    private struct ActionFailure {
        var title: String
        var message: String
    }

    private var registry: CodeGeneratorRegistry { appState.codeGenerators }

    var body: some View {
        // The Settings window has a fixed width, so the columns are fixed too. A resizable
        // `HSplitView` here reports a width of its own choosing, which pushes the detail column
        // wider than the window and shifts the whole Settings sidebar off-screen.
        GeometryReader { proxy in
            // The toolbar draws no background of its own, only a scroll edge effect over a scroll
            // view beneath it, and the list's covers just its own column. A hard edge effect from a
            // scroll view the size of the pane, which never scrolls, puts one across the whole width.
            ScrollView {
                HStack(spacing: 0) {
                    generatorList
                        .frame(width: Self.listWidth)

                    // A hairline where a split view's divider would be; the columns are fixed, so
                    // there's nothing to drag.
                    Rectangle()
                        .fill(.separator)
                        .frame(width: 1)

                    editor
                        .frame(maxWidth: .infinity)
                }
                .frame(width: proxy.size.width, height: proxy.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollEdgeEffectStyle(.hard, for: .top)
        }
        .onAppear(perform: selectInitialGenerator)
        // Settings can open before the registry has finished loading from disk, which would
        // otherwise leave the list populated but nothing selected.
        .onChange(of: registry.generators.count) { _, _ in
            selectInitialGenerator()
        }
        .onChange(of: selection) { _, _ in loadSelection() }
        .alert(
            failure?.title ?? "",
            isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } }),
            presenting: failure
        ) { _ in
            Button("OK") {}
        } message: { failure in
            Text(failure.message)
        }
    }

    // MARK: - List

    private var generatorList: some View {
        VStack(spacing: 0) {
            List(selection: $selection) {
                // HTTP and WebSocket generators are separate sets, as the preview lists them.
                ForEach(CodeGenerator.Kind.allCases, id: \.self) { kind in
                    let generators = registry.generators(for: kind)
                    if !generators.isEmpty {
                        Section(kind.displayName) {
                            ForEach(generators) { generator in
                                row(for: generator)
                            }
                        }
                    }
                }
                if !registry.loadIssues.isEmpty {
                    Section("Couldn’t Load") {
                        ForEach(registry.loadIssues) { issue in
                            row(for: issue)
                        }
                    }
                }
            }
            .accessibilityIdentifier("generator-settings-list")

            Divider()

            HStack(spacing: 2) {
                NSMenuButton(
                    items: [
                        OverflowMenuItem(title: "New HTTP Generator") { newGenerator(kind: .http) },
                        OverflowMenuItem(title: "New WebSocket Generator") { newGenerator(kind: .webSocket) },
                    ],
                    help: "New Generator",
                    menuEdge: .top
                ) {
                    Image(systemName: "plus")
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 22)
                        .contentShape(Rectangle())
                }
                .accessibilityIdentifier("generator-settings-new")
                listButton("doc.on.doc", label: "Duplicate Generator") {
                    if let selectedGenerator { duplicate(selectedGenerator) }
                }
                .disabled(selectedGenerator == nil)
                listButton("minus", label: "Delete Generator", action: deleteSelection)
                    .disabled(selectedStorageId == nil)
                Spacer()
                listButton("folder", label: "Reveal in Finder", action: revealInFinder)
            }
            .padding(.horizontal, 6)
            .frame(height: 30)
        }
    }

    private func row(for generator: CodeGenerator) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(generator.manifest.name)
            if !generator.manifest.group.isEmpty {
                Text(generator.manifest.group)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if !generator.isBuiltIn {
                Text("Custom")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .tag(Selection.generator(generator.id))
        .contextMenu {
            Button("Duplicate") { duplicate(generator) }
            if let storageId = generator.storageId {
                Divider()
                Button("Delete", role: .destructive) { delete(storageId: storageId) }
            }
        }
    }

    private func row(for issue: CodeGeneratorRegistry.LoadIssue) -> some View {
        Label {
            Text(issue.fileName)
                .lineLimit(1)
                .truncationMode(.middle)
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.yellow)
        }
        .help(issue.message)
        .tag(Selection.issue(issue.id))
        .accessibilityIdentifier("generator-settings-issue")
        .contextMenu {
            if let storageId = issue.storageId {
                Button("Delete", role: .destructive) { delete(storageId: storageId) }
            }
        }
    }

    private func listButton(_ systemImage: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .foregroundStyle(.secondary)
                .frame(width: 24, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(SubtleIconButtonStyle())
        .help(label)
        .accessibilityLabel(label)
    }

    // MARK: - Editor

    @ViewBuilder
    private var editor: some View {
        if let generator = selectedGenerator {
            editorPanel(
                title: generator.manifest.name,
                note: generator.isBuiltIn ? "Built-in" : nil,
                message: nil,
                isEditable: true
            )
        } else if let issue = selectedIssue {
            // A built-in that didn't load is a bug in Relay, not something to edit here.
            editorPanel(title: issue.fileName, note: nil, message: issue.message, isEditable: issue.storageId != nil && issue.source != nil)
        } else {
            EmptyStateView(
                icon: "curlybraces",
                title: "No Generator Selected",
                subtitle: "Choose a generator to view or edit its source."
            )
        }
    }

    private func editorPanel(title: String, note: String?, message: String?, isEditable: Bool) -> some View {
        CodePanel {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                if let note {
                    Text(note)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            // Lines the name up with the text of a `BorderlessSelect` in the same slot.
            .padding(.leading, 6)

            Spacer(minLength: 8)

            if isDirty {
                Button("Revert", action: loadSelection)
                    .controlSize(.small)
                Button("Save", action: save)
                    .controlSize(.small)
                    .keyboardShortcut("s")
                    .padding(.trailing, 4)
            }
        } content: {
            VStack(spacing: 0) {
                if let message {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.yellow)
                        Text(message)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .font(.system(size: 12))
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("generator-settings-issue-message")
                    Divider()
                }
                CodeEditorView(
                    text: $editingSource,
                    language: .javascript,
                    isEditable: isEditable,
                    backgroundColor: theme.cardContentBackground
                )
                .accessibilityIdentifier("generator-settings-editor")
                .onChange(of: editingSource) { _, newValue in
                    isDirty = newValue != selectedSource
                }
            }
        }
        .codePanelChrome()
        .padding(8)
    }

    // MARK: - Actions

    private var selectedGenerator: CodeGenerator? {
        guard case .generator(let id) = selection else { return nil }
        return registry[id]
    }

    private var selectedIssue: CodeGeneratorRegistry.LoadIssue? {
        guard case .issue(let id) = selection else { return nil }
        return registry.loadIssues.first { $0.id == id }
    }

    /// The source as saved, which the editor compares against to tell whether it's been edited.
    private var selectedSource: String {
        selectedGenerator?.source ?? selectedIssue?.source ?? ""
    }

    /// The user file behind the selection, which is what Delete removes.
    private var selectedStorageId: String? {
        selectedGenerator?.storageId ?? selectedIssue?.storageId
    }

    private func selectInitialGenerator() {
        guard selection == nil, let first = registry.generators.first else { return }
        selection = .generator(first.id)
        loadSelection()
    }

    private func loadSelection() {
        editingSource = selectedSource
        isDirty = false
    }

    /// Shows what was saved under `id`: the generator, or the file if it didn't load.
    private func select(savedId id: String) {
        if let generator = registry[id], generator.storageId == id {
            selection = .generator(id)
        } else if let issue = registry.loadIssues.first(where: { $0.storageId == id }) {
            selection = .issue(issue.id)
        } else {
            selection = registry[id].map { .generator($0.id) }
        }
        loadSelection()
    }

    /// Saving a built-in writes a user copy that shadows it, which is what makes "edit the shipped
    /// cURL generator" work without ever mutating the bundle. Saving a user generator whose `id`
    /// was edited renames its file.
    private func save() {
        let source = editingSource
        let fallbackId: String
        let storageId: String?
        if let generator = selectedGenerator {
            fallbackId = generator.storageId ?? generator.id
            storageId = generator.storageId
        } else if let issue = selectedIssue, let issueStorageId = issue.storageId {
            fallbackId = issueStorageId
            storageId = issueStorageId
        } else {
            return
        }
        Task {
            do {
                let id = try await registry.save(source: source, fallbackId: fallbackId, replacing: storageId)
                select(savedId: id)
            } catch {
                failure = ActionFailure(title: "Couldn’t Save Generator", message: error.localizedDescription)
            }
        }
    }

    private func newGenerator(kind: CodeGenerator.Kind) {
        let id = registry.uniqueId(startingFrom: kind == .http ? "my-generator" : "my-websocket-generator")
        let source = kind == .http ? Self.httpTemplate(id: id) : Self.webSocketTemplate(id: id)
        Task {
            do {
                let saved = try await registry.save(source: source, fallbackId: id)
                select(savedId: saved)
            } catch {
                failure = ActionFailure(title: "Couldn’t Create Generator", message: error.localizedDescription)
            }
        }
    }

    private static func httpTemplate(id: String) -> String {
        """
        var manifest = {
          id: '\(id)',
          name: 'My Generator',
          group: 'Custom',
          language: 'plaintext',
          fileExtension: 'txt',
          order: 1000
        };

        // `req` is the resolved request; `r` is Relay's helper namespace.
        // Duplicate a built-in generator to see the full API in use.
        function generate(req, r) {
          var b = r.builder('\\n');
          b.add(req.method + ' ' + req.url);
          for (var i = 0; i < req.headers.length; i++) {
            b.add(req.headers[i].name + ': ' + req.headers[i].value);
          }
          return b.join();
        }
        """
    }

    private static func webSocketTemplate(id: String) -> String {
        """
        var manifest = {
          id: '\(id)',
          name: 'My WebSocket Generator',
          group: 'Custom',
          language: 'plaintext',
          fileExtension: 'txt',
          order: 1000,
          kind: 'websocket'
        };

        // `req` is the resolved WebSocket request; `r` is Relay's helper namespace.
        // `req.webSocket` holds its subprotocols, saved messages, ping interval and maximum
        // message size. Duplicate a built-in WebSocket generator to see the full API in use.
        function generate(req, r) {
          var b = r.builder('\\n');
          b.add('Connect to ' + req.url);
          var headers = r.allHeaders(req);
          for (var i = 0; i < headers.length; i++) {
            b.add(headers[i].name + ': ' + headers[i].value);
          }
          var messages = req.webSocket.messages;
          for (var j = 0; j < messages.length; j++) {
            b.add('Send ' + messages[j].name + ' (' + messages[j].format + '): ' + messages[j].text);
          }
          return b.join();
        }
        """
    }

    private func duplicate(_ generator: CodeGenerator) {
        Task {
            do {
                let id = try await registry.duplicate(generator)
                select(savedId: id)
            } catch {
                failure = ActionFailure(title: "Couldn’t Duplicate Generator", message: error.localizedDescription)
            }
        }
    }

    private func deleteSelection() {
        if let selectedStorageId { delete(storageId: selectedStorageId) }
    }

    private func delete(storageId: String) {
        // Deleting from the context menu can target a row other than the one being edited,
        // whose selection and unsaved edits should be left alone.
        let wasSelected = storageId == selectedStorageId
        let previousId = selectedGenerator?.id
        Task {
            do {
                try await registry.delete(storageId: storageId)
            } catch {
                failure = ActionFailure(title: "Couldn’t Delete Generator", message: error.localizedDescription)
                return
            }
            guard wasSelected else { return }
            // Deleting a shadowing copy restores the built-in under the same id.
            if let previousId, registry[previousId] != nil {
                selection = .generator(previousId)
            } else {
                selection = registry.generators.first.map { .generator($0.id) }
            }
            loadSelection()
        }
    }

    private func revealInFinder() {
        Task {
            let url = await StorageService.shared.generatorsURL
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
    }
}
