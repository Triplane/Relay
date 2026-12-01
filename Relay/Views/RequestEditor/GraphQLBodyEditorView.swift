import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The GraphQL body editor: the query above its variables, in a split resized by dragging the
/// variables bar. The query panel picks the operation and fetches the schema that drives
/// completion in both editors.
struct GraphQLBodyEditorView: View {
    @Environment(\.theme) private var theme
    @Binding var graphQL: GraphQLBody
    /// The request the body belongs to, for fetching its schema.
    var requestId: UUID?

    @Environment(AppState.self) private var appState
    @Environment(WindowState.self) private var windowState

    /// Characters besides names that open completions: variables, directives, arguments, values
    /// and spreads.
    private static let queryTriggers = "$@(:.{ "
    private static let variablesTriggers = "\":{ "

    @GestureState private var resizeTranslation: CGFloat = 0

    /// Room for the query bar and a few lines.
    private static let minimumQueryHeight: CGFloat = 120
    /// Room for the variables bar and a couple of lines.
    private static let minimumVariablesHeight: CGFloat = 90

    var body: some View {
        let document = GraphQLDocument.parse(graphQL.query)
        let schemaState = request.map(appState.graphQLSchemaState(for:)) ?? .idle

        GeometryReader { geometry in
            let variablesHeight = resolvedVariablesHeight(
                proposed: windowState.graphQLVariablesFraction * geometry.size.height - resizeTranslation,
                containerHeight: geometry.size.height
            )
            VStack(spacing: 0) {
                queryPanel(document: document, schemaState: schemaState)
                    .frame(maxHeight: .infinity)
                Divider()
                variablesPanel(document: document, schema: schemaState.schema, containerHeight: geometry.size.height)
                    .frame(height: variablesHeight)
            }
        }
        .codePanelChrome()
        .padding(8)
        .onChange(of: document.namedOperations) { _, names in
            dropStaleOperationName(names)
        }
    }

    private var request: HTTPRequestModel? {
        requestId.flatMap(windowState.request(withId:)).map(windowState.contextualized)
    }

    // MARK: - Query

    private func queryPanel(document: GraphQLDocument, schemaState: GraphQLSchemaState) -> some View {
        CodePanel {
            if document.namedOperations.count > 1 {
                operationPicker(document.namedOperations)
            } else {
                panelLabel("Query")
            }
            Spacer(minLength: 8)
            schemaMenu(schemaState)
        } content: {
            let schema = schemaState.schema
            CodeEditorView(
                text: $graphQL.query,
                language: .graphQL,
                isEditable: true,
                backgroundColor: theme.cardContentBackground,
                completion: { text, caret, explicit in
                    GraphQLCompletion.complete(text, caret: caret, schema: schema, explicit: explicit).map {
                        CodeCompletionResult(items: Array($0.items.prefix(80)), replacementRange: $0.replacementRange)
                    }
                },
                completionTriggerCharacters: Self.queryTriggers
            )
            .variableExpansionTooltip(for: graphQL.query)
            .accessibilityIdentifier("request-graphql-query-editor")
        }
    }

    /// Lists the document's named operations; one no longer in the document stays listed so the
    /// picker shows what will be sent.
    private func operationPicker(_ names: [String]) -> some View {
        var options = names
        if !options.contains(graphQL.operationName) {
            options.insert(graphQL.operationName, at: 0)
        }
        return BorderlessSelect(
            selection: Binding(
                get: { graphQL.operationName },
                set: { setOperationName($0) }
            ),
            options: options,
            accessibilityLabel: "Operation"
        ) { name in
            name.isEmpty ? "Choose Operation" : name
        }
        .help("The operation to run. A document with several operations needs one chosen.")
        .accessibilityIdentifier("request-graphql-operation-picker")
    }

    private func setOperationName(_ name: String) {
        let old = graphQL
        graphQL.operationName = name
        let new = graphQL
        windowState.undoRegistrar.register("Choose Operation", touching: windowState.currentRequestUndoScope, undo: {
            self.graphQL = old
        }, redo: {
            self.graphQL = new
        })
    }

    /// With at most one operation the server picks it, so a name left over from an operation
    /// that was renamed or removed would only make the request fail.
    private func dropStaleOperationName(_ names: [String]) {
        guard !graphQL.operationName.isEmpty, names.count <= 1, !names.contains(graphQL.operationName) else { return }
        graphQL.operationName = ""
    }

    // MARK: - Schema

    private func schemaMenu(_ state: GraphQLSchemaState) -> some View {
        NSMenuButton(items: schemaMenuItems(state), help: "Schema", tooltip: schemaTooltip(state)) {
            // Laid out like a subtle `BorderlessSelect`.
            HStack(spacing: 6) {
                schemaStatusIcon(state)
                Text(schemaStatusTitle(state))
                    .foregroundStyle(.secondary)
                Image(systemName: "chevron.down")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .font(.system(size: 13))
            .padding(.horizontal, 6)
            .frame(height: 32)
            .contentShape(Rectangle())
        }
        .disabled(requestId == nil)
        .accessibilityIdentifier("request-graphql-schema-menu")
    }

    @ViewBuilder
    private func schemaStatusIcon(_ state: GraphQLSchemaState) -> some View {
        switch state {
        case .idle:
            EmptyView()
        case .loading:
            ProgressView()
                .controlSize(.mini)
        case .loaded:
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
                .font(.system(size: 11))
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .font(.system(size: 11))
        }
    }

    private func schemaStatusTitle(_ state: GraphQLSchemaState) -> String {
        switch state {
        case .idle: "Fetch Schema"
        case .loading: "Fetching Schema…"
        case .loaded(_, let fetchedAt): "Schema · \(Self.age(of: fetchedAt))"
        case .failed: "Schema Failed"
        }
    }

    private func schemaTooltip(_ state: GraphQLSchemaState) -> Tooltip {
        switch state {
        case .idle:
            Tooltip(title: "Schema", description: "Fetch the server's schema by introspection to complete fields, arguments and types.")
        case .loading:
            Tooltip(title: "Schema", description: "Sending the introspection query.")
        case .loaded(let schema, let fetchedAt):
            Tooltip(title: "Schema", description: "\(schema.types.count) types, fetched \(Self.age(of: fetchedAt)).")
        case .failed(let message):
            Tooltip(title: "Couldn’t Get the Schema", description: message)
        }
    }

    private func schemaMenuItems(_ state: GraphQLSchemaState) -> [OverflowMenuItem] {
        guard let requestId else { return [] }
        let isLoading = if case .loading = state { true } else { false }
        let hasURL = request.flatMap(appState.graphQLSchemaKey(for:)) != nil
        var items = [
            OverflowMenuItem(
                title: state.schema == nil ? "Fetch Schema" : "Fetch Schema Again",
                systemImage: "arrow.down.circle",
                isEnabled: hasURL && !isLoading
            ) {
                // A schema is cached by workspace, so an unassigned draft joins this window's first.
                windowState.assignWorkspaceIfNeeded(requestId)
                if let request = windowState.request(withId: requestId) {
                    // `resolvable`, so a history entry fetches with its collection's auth.
                    appState.fetchGraphQLSchema(for: windowState.resolvable(request))
                }
            },
            OverflowMenuItem(title: "Load Schema from File…", systemImage: "doc", isEnabled: hasURL && !isLoading) {
                chooseSchemaFile(for: requestId)
            }
        ]
        if state.schema != nil {
            items.append(.separator)
            items.append(OverflowMenuItem(title: "Forget Schema", systemImage: "trash") {
                if let request { appState.forgetGraphQLSchema(for: request) }
            })
        }
        return items
    }

    private func chooseSchemaFile(for requestId: UUID) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.json]
        panel.message = "Choose an introspection result: the JSON a server returns for the introspection query."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        windowState.assignWorkspaceIfNeeded(requestId)
        guard let request else { return }
        appState.loadGraphQLSchema(from: url, for: request)
    }

    private static func age(of date: Date) -> String {
        Date().timeIntervalSince(date) < 60 ? "just now" : date.formatted(.relative(presentation: .named))
    }

    // MARK: - Variables

    private func variablesPanel(document: GraphQLDocument, schema: GraphQLSchema?, containerHeight: CGFloat) -> some View {
        let operation = selectedOperation(in: document)
        return CodePanel {
            panelLabel("Variables")
                // Leaves the bar to the resize handle behind it.
                .allowsHitTesting(false)
            Spacer(minLength: 8)
            CodePanelIconButton(
                systemImage: "curlybraces",
                label: "Generate from Operation",
                tooltipDescription: "Fill in the operation's variables, with placeholder values by type, keeping values already set."
            ) {
                if let operation { generateVariables(for: operation, schema: schema) }
            }
            .disabled(operation?.variables.isEmpty ?? true)
            .accessibilityIdentifier("request-graphql-generate-variables")
        } content: {
            CodeEditorView(
                text: $graphQL.variables,
                language: .json,
                isEditable: true,
                backgroundColor: theme.cardContentBackground,
                completion: { text, caret, explicit in
                    GraphQLVariablesCompletion.complete(text, caret: caret, operation: operation, schema: schema, explicit: explicit).map {
                        CodeCompletionResult(items: Array($0.items.prefix(80)), replacementRange: $0.replacementRange)
                    }
                },
                completionTriggerCharacters: Self.variablesTriggers
            )
            .variableExpansionTooltip(for: graphQL.variables)
            .accessibilityIdentifier("request-graphql-variables-editor")
        }
        // Behind the bar's controls, so all of the bar but its button drags the split.
        .background(alignment: .top) {
            resizeHandle(containerHeight: containerHeight)
                .frame(height: BottomBarMetrics.height)
        }
    }

    // MARK: - Split

    /// The variables bar resizes the split, like the request editor's bottom panel.
    private func resizeHandle(containerHeight: CGFloat) -> some View {
        Color.clear
            .contentShape(Rectangle())
            .onHover { isHovering in
                if isHovering {
                    NSCursor.resizeUpDown.set()
                } else {
                    NSCursor.arrow.set()
                }
            }
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .global)
                    .updating($resizeTranslation) { value, state, _ in
                        state = value.translation.height
                    }
                    .onEnded { value in
                        guard containerHeight > 0 else { return }
                        let height = resolvedVariablesHeight(
                            proposed: windowState.graphQLVariablesFraction * containerHeight - value.translation.height,
                            containerHeight: containerHeight
                        )
                        windowState.graphQLVariablesFraction = height / containerHeight
                    }
            )
            .accessibilityHidden(true)
    }

    private func resolvedVariablesHeight(proposed: CGFloat, containerHeight: CGFloat) -> CGFloat {
        let maximum = max(0, containerHeight - Self.minimumQueryHeight)
        let minimum = min(Self.minimumVariablesHeight, maximum)
        return min(max(proposed, minimum), maximum)
    }

    /// The operation that will run: the chosen one, or the document's only one.
    private func selectedOperation(in document: GraphQLDocument) -> GraphQLOperation? {
        if !graphQL.operationName.isEmpty {
            return document.operation(named: graphQL.operationName)
        }
        return document.operations.count == 1 ? document.operations.first : nil
    }

    private func generateVariables(for operation: GraphQLOperation, schema: GraphQLSchema?) {
        let generated = GraphQLVariablesTemplate.make(for: operation, schema: schema, existing: graphQL.variables)
        guard generated != graphQL.variables else { return }
        let old = graphQL
        graphQL.variables = generated
        let new = graphQL
        windowState.undoRegistrar.register("Generate Variables", touching: windowState.currentRequestUndoScope, undo: {
            self.graphQL = old
        }, redo: {
            self.graphQL = new
        })
    }

    private func panelLabel(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 13))
            .foregroundStyle(.secondary)
            // Lines the label up with the text of a `BorderlessSelect` in the same slot.
            .padding(.leading, 6)
    }
}
