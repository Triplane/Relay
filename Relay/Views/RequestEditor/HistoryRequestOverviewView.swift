import SwiftUI

/// Read-only overview of a request loaded from history. Everything comes from the response's
/// `RequestSnapshot` when there is one, since that is what actually went out (resolved variables,
/// auth, cookies, default headers); otherwise, and for a body the snapshot leaves out because it
/// went as written, from the stored request.
struct HistoryRequestOverviewView: View {
    let request: HTTPRequestModel
    let snapshot: RequestSnapshot?

    @State private var isParamsExpanded = true
    @State private var isHeadersExpanded = true
    @State private var isBodyExpanded = true
    @State private var isVariablesExpanded = true
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(spacing: 0) {
            // Title bar
            HStack(spacing: 8) {
                Text("Request")
                    .font(.system(size: 15, weight: .semibold))
                    .padding(.leading, 8)
                    .accessibilityAddTraits(.isHeader)
                HStack(spacing: 8) {
                    MethodBadge(badge: badge, compact: true)
                        .fixedSize()
                    Text(sentURL)
                        .font(.system(size: Metrics.FontSize.body))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("history-request-endpoint")
                Spacer(minLength: 0)
            }
            .frame(height: TabBarMetrics.height)
            .background(WindowBackgroundMaterial())
            .padding(.vertical, TabBarMetrics.verticalPadding)
            .padding(.horizontal, 8)

            Divider()

            ScrollView {
                VStack(spacing: 12) {
                    // MARK: - Params
                    DisclosureCard(isExpanded: $isParamsExpanded) {
                        cardLabel("Parameters")
                    } content: {
                        ReadOnlyKeyValueTable(
                            pairs: params,
                            keyTitle: "Parameter",
                            emptyMessage: "No query parameters."
                        )
                        .padding(.bottom, 8)
                    }
                    .accessibilityIdentifier("history-request-params-card")

                    // MARK: - Headers
                    DisclosureCard(isExpanded: $isHeadersExpanded) {
                        cardLabel("Headers")
                    } content: {
                        ReadOnlyKeyValueTable(
                            pairs: headers,
                            keyTitle: "Header",
                            emptyMessage: "No request headers."
                        )
                        .padding(.bottom, 8)
                    }
                    .accessibilityIdentifier("history-request-headers-card")

                    // MARK: - Body, or a connection's subprotocols
                    if request.isConnection {
                        DisclosureCard(isExpanded: $isBodyExpanded) {
                            cardLabel("Subprotocols")
                        } content: {
                            ReadOnlyKeyValueTable(
                                pairs: subprotocols.enumerated().map { index, name in
                                    KeyValuePair(key: "\(index + 1)", value: name)
                                },
                                keyTitle: "Order",
                                emptyMessage: "No subprotocols offered."
                            )
                            .padding(.bottom, 8)
                        }
                        .accessibilityIdentifier("history-request-subprotocols-card")
                    } else {
                        DisclosureCard(isExpanded: $isBodyExpanded) {
                            cardLabel("Body")
                        } content: {
                            bodyContent
                        }
                        .accessibilityIdentifier("history-request-body-card")
                    }

                    // MARK: - GraphQL Variables
                    if let variables = graphQLVariables {
                        DisclosureCard(isExpanded: $isVariablesExpanded) {
                            cardLabel("Variables")
                        } content: {
                            bodyText(variables, language: .json)
                                .accessibilityIdentifier("history-request-graphql-variables")
                        }
                        .accessibilityIdentifier("history-request-variables-card")
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 8)
            }
        }
        .accessibilityIdentifier("history-request-overview")
    }

    private func cardLabel(_ title: String, summary: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.primary)
            if let summary {
                Text(summary)
                    .font(.system(size: 11, weight: .regular, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Endpoint

    /// The method sent, or for a connection its protocol.
    private var badge: RequestBadge {
        guard !request.isConnection,
              let method = snapshot.flatMap({ HTTPMethod(rawValue: $0.method) }) else { return RequestBadge(request) }
        return .method(method)
    }

    /// The full URL, query included, as sent.
    private var sentURL: String {
        ResponseHeadersView.buildFullURL(
            from: snapshot?.url ?? request.url,
            queryParams: snapshot?.queryParams ?? request.queryParams
        )
    }

    // MARK: - Params & Headers

    private var params: [KeyValuePair] {
        Self.sentPairs(snapshot?.queryParams ?? request.queryParams)
    }

    private var headers: [KeyValuePair] {
        Self.sentPairs(snapshot?.headers ?? request.headers)
    }

    /// Disabled rows and rows with an empty key are never sent.
    private static func sentPairs(_ pairs: [KeyValuePair]) -> [KeyValuePair] {
        pairs.filter { $0.enabled && !$0.key.isEmpty }
    }

    // MARK: - Body

    /// The body as sent; the snapshot leaves out one that went as written.
    private var sentBody: RequestBody {
        snapshot?.body ?? request.body
    }

    @ViewBuilder
    private var bodyContent: some View {
        switch sentBody {
        case .none:
            ReadOnlyKeyValueTable(pairs: [], emptyMessage: "No request body.")
                .padding(.bottom, 8)
        case .json(let text):
            bodyText(text, language: .json)
        case .formURLEncoded(let pairs):
            ReadOnlyKeyValueTable(
                pairs: Self.sentPairs(pairs),
                keyTitle: "Field",
                emptyMessage: "No form fields."
            )
            .padding(.bottom, 8)
        case .multipartFormData(let parts):
            ReadOnlyKeyValueTable(
                pairs: Self.sentParts(parts).map { part in
                    KeyValuePair(id: part.id, key: part.name, value: part.isFile ? "File: \(part.value)" : part.value)
                },
                keyTitle: "Part",
                emptyMessage: "No form parts."
            )
            .padding(.bottom, 8)
        case .raw(let text, _):
            bodyText(text, language: .plainText)
        case .graphQL(let graphQL):
            // The variables have a card of their own, below this one.
            VStack(alignment: .leading, spacing: 0) {
                if !graphQL.operationName.isEmpty {
                    Text("Operation: \(graphQL.operationName)")
                        .font(.system(size: 11, weight: .regular, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .accessibilityIdentifier("history-request-graphql-operation")
                    Divider()
                }
                bodyText(graphQL.query, language: .graphQL)
            }
        }
    }

    /// A GraphQL body's variables, shown in their own card; nil when there are none.
    private var graphQLVariables: String? {
        guard case .graphQL(let graphQL) = sentBody, graphQL.hasVariables else { return nil }
        return graphQL.variables
    }

    /// A handshake's subprotocols, from the `Sec-WebSocket-Protocol` header it sent.
    private var subprotocols: [String] {
        guard let snapshot else { return request.webSocket?.subprotocols ?? [] }
        guard let header = snapshot.headers.first(where: {
            $0.enabled && $0.key.caseInsensitiveCompare("Sec-WebSocket-Protocol") == .orderedSame
        }) else { return [] }
        return header.value.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    private static func sentParts(_ parts: [MultipartPart]) -> [MultipartPart] {
        RequestEncoding.enabledParts(parts)
    }

    @ViewBuilder
    private func bodyText(_ text: String, language: CodeLanguage) -> some View {
        if text.isEmpty {
            ReadOnlyKeyValueTable(pairs: [], emptyMessage: "The body is empty.")
                .padding(.bottom, 8)
        } else {
            CodeEditorView(
                text: .constant(text),
                language: language,
                isEditable: false,
                backgroundColor: theme.cardContentBackground
            )
            .frame(height: Self.bodyTextHeight(for: text))
            // Filled like a code panel, so code reads the same here as in the editors.
            .codePanelBackground(in: Rectangle())
            .accessibilityIdentifier("history-request-body-text")
        }
    }

    /// The editor scrolls itself, so inside the overview's scroll view it needs a fixed height:
    /// tall enough to show short bodies whole, capped so long ones don't bury the other cards.
    private static func bodyTextHeight(for text: String) -> CGFloat {
        let lineCount = text.reduce(into: 1) { count, character in
            if character.isNewline { count += 1 }
        }
        return min(max(CGFloat(lineCount) * 16 + 16, 64), 320)
    }
}
