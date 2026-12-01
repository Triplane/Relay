import SwiftUI

/// The Docs tab: a request's documentation, read as rendered Markdown or edited as a form whose
/// fields match an OpenAPI operation's.
struct DocumentationEditorView: View {
    @Binding var documentation: RequestDocumentation
    @Environment(WindowState.self) private var windowState
    @Environment(\.variableTooltipContext) private var variableContext

    @State private var mode: Mode

    enum Mode: String, CaseIterable, Identifiable {
        case edit = "Edit"
        case preview = "Preview"

        var id: String { rawValue }
    }

    init(documentation: Binding<RequestDocumentation>) {
        _documentation = documentation
        // Nothing to read yet, so start where it can be written.
        _mode = State(initialValue: documentation.wrappedValue.isEmpty ? .edit : .preview)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Spacer()

                Picker("Mode", selection: $mode) {
                    ForEach(Mode.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .accessibilityIdentifier("request-docs-mode-picker")

                Spacer()
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)

            Divider()

            switch mode {
            case .preview:
                DocumentationPreview(documentation: resolvedDocumentation)
            case .edit:
                DocumentationForm(documentation: $documentation, onToggleDeprecated: toggleDeprecated)
            }
        }
    }

    /// The preview shows what the request's variables expand to, as a send would.
    private var resolvedDocumentation: RequestDocumentation {
        variableContext?.resolver.resolveDocumentation(documentation) ?? documentation
    }

    /// A discrete edit, so it gets its own undo step; typing is undone by the text fields.
    private func toggleDeprecated(_ isDeprecated: Bool) {
        let old = documentation
        documentation.isDeprecated = isDeprecated
        let new = documentation
        windowState.undoRegistrar.register(isDeprecated ? "Mark as Deprecated" : "Unmark as Deprecated", touching: windowState.currentRequestUndoScope, undo: {
            documentation = old
        }, redo: {
            documentation = new
        })
    }
}

// MARK: - Preview

private struct DocumentationPreview: View {
    let documentation: RequestDocumentation

    var body: some View {
        if documentation.isEmpty {
            VerticallyScrollableContent {
                EmptyStateView(
                    icon: "text.alignleft",
                    title: "No Documentation",
                    subtitle: "Choose Edit to describe what this request does and how to use it."
                )
            }
        } else {
            VerticallyScrollableContent(alignment: .topLeading, padding: 16) {
                VStack(alignment: .leading, spacing: 14) {
                    header

                    if !documentation.description.isBlank {
                        MarkdownView(documentation.description)
                    }

                    if let link = externalLink {
                        Link(destination: link.url) {
                            Label(link.title, systemImage: "arrow.up.right.square")
                        }
                        .help(link.url.absoluteString)
                    } else if !documentation.externalDocs.isEmpty {
                        // A URL that won't open is still shown, so nothing imported is hidden.
                        Label(
                            [documentation.externalDocs.description, documentation.externalDocs.url]
                                .filter { !$0.isEmpty }.joined(separator: " — "),
                            systemImage: "link"
                        )
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                    }
                }
                .frame(maxWidth: 720, alignment: .leading)
                .accessibilityIdentifier("request-docs-preview")
            }
        }
    }

    @ViewBuilder
    private var header: some View {
        let hasSummary = !documentation.summary.isBlank
        let hasMetadata = documentation.isDeprecated || !documentation.operationId.isEmpty || !documentation.tags.isEmpty

        if hasSummary || hasMetadata {
            VStack(alignment: .leading, spacing: 8) {
                if hasSummary {
                    Text(documentation.summary.trimmingCharacters(in: .whitespacesAndNewlines))
                        .font(.title3.weight(.semibold))
                        .strikethrough(documentation.isDeprecated)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }

                if hasMetadata {
                    FlowRow {
                        if documentation.isDeprecated {
                            DocumentationTag("Deprecated", tint: .orange)
                        }
                        if !documentation.operationId.isEmpty {
                            Text(documentation.operationId)
                                .font(.system(.callout, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                                .help("Operation ID")
                        }
                        ForEach(documentation.tags, id: \.self) { tag in
                            DocumentationTag(tag)
                        }
                    }
                }
            }
        }
    }

    private var externalLink: (url: URL, title: String)? {
        let docs = documentation.externalDocs
        guard let url = URL(string: docs.url.trimmingCharacters(in: .whitespaces)),
              let scheme = url.scheme?.lowercased(), ["http", "https", "mailto"].contains(scheme) else { return nil }
        let title = docs.description.trimmingCharacters(in: .whitespacesAndNewlines)
        return (url, title.isEmpty ? docs.url : title)
    }
}

private struct DocumentationTag: View {
    let title: String
    var tint: Color?

    init(_ title: String, tint: Color? = nil) {
        self.title = title
        self.tint = tint
    }

    var body: some View {
        Text(title)
            .font(.caption.weight(.medium))
            .foregroundStyle(tint.map(AnyShapeStyle.init) ?? AnyShapeStyle(.secondary))
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(
                Capsule().fill(tint.map { AnyShapeStyle($0.opacity(0.15)) } ?? AnyShapeStyle(.quaternary.opacity(0.6)))
            )
    }
}

// MARK: - Form

private struct DocumentationForm: View {
    @Binding var documentation: RequestDocumentation
    let onToggleDeprecated: (Bool) -> Void

    /// Tags as typed, so a trailing comma or space survives until the next tag is written.
    @State private var tagsText: String

    init(documentation: Binding<RequestDocumentation>, onToggleDeprecated: @escaping (Bool) -> Void) {
        _documentation = documentation
        self.onToggleDeprecated = onToggleDeprecated
        _tagsText = State(initialValue: documentation.wrappedValue.tags.joined(separator: ", "))
    }

    var body: some View {
        VerticallyScrollableContent(alignment: .topLeading, padding: 12) {
            VStack(alignment: .leading, spacing: 12) {
                AuthFormCard(title: "Description") {
                    textField("Summary", text: $documentation.summary, prompt: "A short summary of what the request does")
                        .accessibilityIdentifier("request-docs-summary")

                    AuthTextArea(
                        title: "Details",
                        text: $documentation.description,
                        minHeight: 160
                    )
                    .accessibilityIdentifier("request-docs-description")
                }

                AuthFormCard(title: "Reference") {
                    textField("Operation ID", text: $documentation.operationId, prompt: "listPets")
                        .accessibilityIdentifier("request-docs-operation-id")

                    textField("Tags", text: $tagsText, prompt: "pets, store", note: "Separate tags with commas.")
                        .accessibilityIdentifier("request-docs-tags")
                        .onChange(of: tagsText) { _, newValue in
                            let tags = Self.tags(from: newValue)
                            if tags != documentation.tags { documentation.tags = tags }
                        }
                        .onChange(of: documentation.tags) { _, newValue in
                            // Only an outside change (undo, another window) rewrites the text.
                            if Self.tags(from: tagsText) != newValue {
                                tagsText = newValue.joined(separator: ", ")
                            }
                        }

                    AuthToggle(
                        title: "Mark as Deprecated",
                        isOn: Binding(get: { documentation.isDeprecated }, set: { onToggleDeprecated($0) })
                    )
                    .accessibilityIdentifier("request-docs-deprecated")
                }

                AuthFormCard(title: "External Documentation") {
                    textField("URL", text: $documentation.externalDocs.url, prompt: "https://example.com/docs")
                        .accessibilityIdentifier("request-docs-external-url")
                    textField("Title", text: $documentation.externalDocs.description, prompt: "Find out more")
                        .accessibilityIdentifier("request-docs-external-title")
                }
            }
            .frame(maxWidth: 720, alignment: .leading)
        }
    }

    private func textField(_ title: String, text: Binding<String>, prompt: String, note: String? = nil) -> some View {
        AuthFormField(title: title, note: note) {
            InsetTextField(title, text: text, prompt: prompt, style: .filled)
                .variableExpansionTooltip(for: text.wrappedValue)
        }
    }

    private static func tags(from text: String) -> [String] {
        text.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }
}

private extension String {
    var isBlank: Bool {
        allSatisfy(\.isWhitespace)
    }
}
