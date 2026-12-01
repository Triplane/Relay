import SwiftUI

struct ResponseHeadersView: View {
    let requestMethod: String
    let requestURL: String
    let queryParams: [KeyValuePair]
    let httpVersion: String?
    let requestHeaders: [KeyValuePair]
    let responseStatusCode: Int
    let responseStatusText: String
    let responseHeaders: [KeyValuePair]
    /// The redirects followed on the way to the response, shown between the two in order.
    var redirects: [RedirectHop] = []
    /// The custom proxy the request went through, such as "HTTP proxy 127.0.0.1:8080".
    var proxy: String? = nil
    /// The client certificate presented to the server.
    var clientCertificate: String? = nil

    @State private var isRequestExpanded = true
    @State private var isResponseExpanded = true
    /// The redirects shown expanded, by position; they start collapsed.
    @State private var expandedRedirects: Set<Int> = []

    var body: some View {
        if requestHeaders.isEmpty && responseHeaders.isEmpty && redirects.isEmpty {
            EmptyStateView(
                icon: "list.bullet.rectangle",
                title: "No Headers",
                subtitle: "The request and response contained no headers."
            )
        } else {
            ScrollView {
                VStack(spacing: 12) {
                    // MARK: - Request Headers
                    DisclosureCard(isExpanded: $isRequestExpanded) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Request Headers")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.primary)
                            Text(endpointSummary)
                                .font(.system(size: 11, weight: .regular, design: .monospaced))
                                .foregroundStyle(.secondary)
                            if let proxy {
                                Label("Through \(proxy)", systemImage: "point.3.filled.connected.trianglepath.dotted")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                                    .accessibilityIdentifier("response-headers-proxy")
                            }
                            if let clientCertificate {
                                Label("Presented client certificate “\(clientCertificate)”", systemImage: "person.badge.key")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                                    .accessibilityIdentifier("response-headers-client-certificate")
                            }
                        }
                    } accessory: {
                        headerActions(for: requestHeaders, kind: "Request")
                    } content: {
                        ReadOnlyKeyValueTable(pairs: requestHeaders, keyTitle: "Header", emptyMessage: "No request headers.")
                            .padding(.bottom, 8)
                    }

                    // MARK: - Redirects
                    ForEach(Array(redirects.enumerated()), id: \.offset) { index, hop in
                        redirectCard(hop, at: index)
                    }

                    // MARK: - Response Headers
                    DisclosureCard(isExpanded: $isResponseExpanded) {
                        VStack(alignment: .leading, spacing: 4) {
                            if let last = redirects.last {
                                // Laid out like the redirect cards above it, with the URL the
                                // response actually came from.
                                HStack(spacing: 6) {
                                    Text("Response Headers")
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundStyle(.primary)
                                    HTTPStatusBadge(statusCode: responseStatusCode, isSmall: true, failureDetail: responseStatusText)
                                }
                                Text("\(last.nextMethod) \(last.location)")
                                    .font(.system(size: 11, weight: .regular, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            } else {
                                Text("Response Headers")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(.primary)
                                Text(Self.statusSummary(code: responseStatusCode, text: responseStatusText))
                                    .font(.system(size: 11, weight: .regular, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            }
                        }
                    } accessory: {
                        headerActions(for: responseHeaders, kind: "Response")
                    } content: {
                        ReadOnlyKeyValueTable(pairs: responseHeaders, keyTitle: "Header", emptyMessage: "No response headers.")
                            .padding(.bottom, 8)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 8)
            }
        }
    }

    /// One redirect: its status, the request it answered, and its headers.
    private func redirectCard(_ hop: RedirectHop, at index: Int) -> some View {
        DisclosureCard(isExpanded: redirectExpansion(index)) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text("Redirect \(index + 1)")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.primary)
                    HTTPStatusBadge(statusCode: hop.statusCode, isSmall: true)
                }
                Text("\(hop.method) \(hop.url)")
                    .font(.system(size: 11, weight: .regular, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        } accessory: {
            headerActions(for: hop.headers, kind: "Redirect")
        } content: {
            ReadOnlyKeyValueTable(pairs: hop.headers, keyTitle: "Header", emptyMessage: "No redirect headers.")
                .padding(.bottom, 8)
        }
        .accessibilityIdentifier("response-redirects-hop-\(index)")
    }

    private func redirectExpansion(_ index: Int) -> Binding<Bool> {
        Binding(
            get: { expandedRedirects.contains(index) },
            set: { isExpanded in
                if isExpanded {
                    expandedRedirects.insert(index)
                } else {
                    expandedRedirects.remove(index)
                }
            }
        )
    }

    @ViewBuilder
    private func headerActions(for headers: [KeyValuePair], kind: String) -> some View {
        HeaderActionButton(
            systemImage: "doc.on.doc",
            label: "Copy \(kind) Headers",
            description: "Copy the \(kind.lowercased()) headers to the clipboard.",
            confirmsWithCheckmark: true
        ) {
            copyHeaders(headers)
        }
        .disabled(headers.isEmpty)

        HeaderActionButton(
            systemImage: "square.and.arrow.down",
            label: "Save \(kind) Headers",
            description: "Save the \(kind.lowercased()) headers to a file."
        ) {
            saveHeaders(headers, fileName: "\(kind.lowercased())-headers.txt")
        }
        .disabled(headers.isEmpty)
    }

    private func copyHeaders(_ headers: [KeyValuePair]) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(Self.headerText(headers), forType: .string)
    }

    private func saveHeaders(_ headers: [KeyValuePair], fileName: String) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = fileName
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        try? Data(Self.headerText(headers).utf8).write(to: url, options: .atomic)
    }

    /// Headers as `Name: value` lines, in the order they were sent or received.
    static func headerText(_ headers: [KeyValuePair]) -> String {
        headers.map { "\($0.key): \($0.value)" }.joined(separator: "\n") + "\n"
    }

    private var endpointSummary: String {
        let resolvedURL = Self.buildFullURL(from: requestURL, queryParams: queryParams)
        var summary = "\(requestMethod) \(resolvedURL)"
        if let version = httpVersion {
            summary += " \(version)"
        }
        return summary
    }

    /// A status line such as "301 Moved Permanently", from a code and Foundation's reason phrase.
    static func statusSummary(code: Int, text: String) -> String {
        // A send that failed carries a sentence, such as a script's error, which capitalizing
        // would mangle.
        if code == 0 { return text.isEmpty ? "0" : text }
        let reasonPhrase = text == "no error"
            ? "OK"
            : text.capitalized
        return "\(code) \(reasonPhrase)"
    }

    static func buildFullURL(from urlString: String, queryParams: [KeyValuePair]) -> String {
        let trimmed = RequestEncoding.withDefaultScheme(urlString.trimmingCharacters(in: .whitespacesAndNewlines))
        guard var components = URLComponents(string: trimmed) else { return trimmed }

        let enabledParams = queryParams.filter { $0.enabled && !$0.key.isEmpty }
        if !enabledParams.isEmpty {
            var queryItems = components.queryItems ?? []
            for param in enabledParams {
                queryItems.append(URLQueryItem(name: param.key, value: param.value))
            }
            components.queryItems = queryItems
        }

        return components.url?.absoluteString ?? trimmed
    }
}

/// An icon-only action in a headers card title row.
private struct HeaderActionButton: View {
    let systemImage: String
    let label: String
    let description: String
    /// Briefly swaps the icon for a green checkmark after the action, to confirm a copy.
    var confirmsWithCheckmark = false
    let action: () -> Void

    @State private var confirmation = CheckmarkConfirmation()

    var body: some View {
        Button {
            action()
            if confirmsWithCheckmark { confirmation.trigger() }
        } label: {
            ConfirmableIcon(systemImage: systemImage, isConfirming: confirmation.isShowing)
                .font(.system(size: 12))
                .frame(width: 26, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(SubtleIconButtonStyle())
        .tooltip(label, description: description)
        .accessibilityLabel(label)
    }
}
