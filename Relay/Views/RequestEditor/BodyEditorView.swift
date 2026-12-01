import SwiftUI

struct BodyEditorView: View {
    @Environment(\.theme) private var theme
    /// The whole request, so a body type change can keep the body it leaves; the GraphQL editor
    /// also fetches its schema with the request's URL and auth.
    @Binding var request: HTTPRequestModel
    @Environment(WindowState.self) private var windowState

    private var body_: RequestBody {
        get { request.body }
        nonmutating set { request.body = newValue }
    }

    @State private var jsonText: String = ""
    @State private var rawText: String = ""
    @State private var rawContentType: String = RequestBody.defaultRawContentType
    @State private var formPairs: [KeyValuePair] = []
    @State private var multipartParts: [MultipartPart] = []
    @State private var graphQLBody = GraphQLBody()

    var body: some View {
        VStack(spacing: 0) {
            // Body type picker
            HStack {
                Picker("Body Type", selection: Binding(
                    get: { body_.bodyType },
                    set: { (newType: RequestBody.BodyType) in
                        let old = (request.body, request.inactiveBodies)
                        request.switchBody(to: newType)
                        let new = (request.body, request.inactiveBodies)
                        windowState.undoRegistrar.register("Change Body Type", touching: windowState.currentRequestUndoScope, undo: {
                            self.setBodies(old)
                        }, redo: {
                            self.setBodies(new)
                        })
                    }
                )) {
                    ForEach(RequestBody.BodyType.allCases) { type in
                        Text(type.rawValue).tag(type)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)

            Divider()

            // Body content
            bodyContent
        }
        .onAppear { syncFromModel() }
        .onChange(of: body_) { _, _ in syncFromModel() }
    }

    @ViewBuilder
    private var bodyContent: some View {
        switch body_ {
        case .none:
            VerticallyScrollableContent {
                EmptyStateView(
                    icon: "DocWithSlash",
                    usesSystemIcon: false,
                    title: "No Body",
                    subtitle: "This request has no body. Select a body type above."
                )
            }
        case .json:
            CodePanel {
                Text("JSON")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    // Lines the label up with the text of a `BorderlessSelect` in the same slot.
                    .padding(.leading, 6)

                Spacer(minLength: 8)

                CodePanelIconButton(
                    systemImage: "wand.and.stars",
                    label: "Beautify JSON",
                    tooltipDescription: "Indent the JSON and sort its keys.",
                    action: beautifyJSON
                )
            } content: {
                CodeEditorView(
                    text: $jsonText,
                    language: .json,
                    isEditable: true,
                    backgroundColor: theme.cardContentBackground
                )
                .variableExpansionTooltip(for: jsonText)
                .accessibilityIdentifier("request-body-editor")
                .onChange(of: jsonText) { _, newValue in
                    body_ = .json(newValue)
                }
            }
            .codePanelChrome()
            .padding(8)
        case .formURLEncoded:
            KeyValueEditorView(
                pairs: $formPairs,
                keyPlaceholder: "Field",
                valuePlaceholder: "Value",
                itemName: "Field"
            )
            .onChange(of: formPairs) { _, newValue in
                body_ = .formURLEncoded(newValue)
            }
        case .multipartFormData:
            MultipartEditorView(parts: $multipartParts)
                .onChange(of: multipartParts) { _, newValue in
                    body_ = .multipartFormData(newValue)
                }
        case .graphQL:
            GraphQLBodyEditorView(
                graphQL: Binding(
                    get: {
                        if case .graphQL(let graphQL) = body_ { return graphQL }
                        return graphQLBody
                    },
                    set: { body_ = .graphQL($0) }
                ),
                requestId: request.id
            )
        case .raw:
            CodePanel {
                Text("Content-Type:")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    // Lines the label up with the text of a `BorderlessSelect` in the same slot.
                    .padding(.leading, 6)
                InsetTextField("text/plain", text: $rawContentType)
                    .frame(width: 200, height: 28)
                    .variableExpansionTooltip(for: rawContentType)
                    .onChange(of: rawContentType) { _, newValue in
                        body_ = .raw(rawText, contentType: newValue)
                    }

                Spacer(minLength: 8)
            } content: {
                CodeEditorView(
                    text: $rawText,
                    language: .plainText,
                    isEditable: true,
                    backgroundColor: theme.cardContentBackground
                )
                .variableExpansionTooltip(for: rawText)
                .accessibilityIdentifier("request-body-editor")
                .onChange(of: rawText) { _, newValue in
                    body_ = .raw(newValue, contentType: rawContentType)
                }
            }
            .codePanelChrome()
            .padding(8)
        }
    }

    // MARK: - Sync

    private func syncFromModel() {
        switch body_ {
        case .none:
            break
        case .json(let text):
            if jsonText != text { jsonText = text }
        case .formURLEncoded(let pairs):
            if formPairs != pairs { formPairs = pairs }
        case .multipartFormData(let parts):
            if multipartParts != parts { multipartParts = parts }
        case .raw(let text, let contentType):
            if rawText != text { rawText = text }
            if rawContentType != contentType { rawContentType = contentType }
        case .graphQL(let graphQL):
            if graphQLBody != graphQL { graphQLBody = graphQL }
        }
    }

    /// Sets the body and the kept inactive ones in a single write.
    private func setBodies(_ bodies: (body: RequestBody, inactive: [RequestBody])) {
        var updated = request
        updated.body = bodies.body
        updated.inactiveBodies = bodies.inactive
        request = updated
    }

    private func beautifyJSON() {
        guard let str = JSONFormatter.format(jsonText) else { return }
        let oldText = jsonText
        let oldBody = body_
        jsonText = str
        body_ = .json(str)
        let newBody = body_
        windowState.undoRegistrar.register("Beautify JSON", touching: windowState.currentRequestUndoScope, undo: {
            self.jsonText = oldText
            self.body_ = oldBody
        }, redo: {
            self.jsonText = str
            self.body_ = newBody
        })
    }
}
