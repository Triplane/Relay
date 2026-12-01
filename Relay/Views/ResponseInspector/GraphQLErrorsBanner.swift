import SwiftUI

/// Lists a GraphQL response's errors above its body, since the status badge usually says 200.
struct GraphQLErrorsBanner: View {
    let errors: [GraphQLResponseErrors.Entry]

    @State private var isExpanded = false

    /// Errors shown before "Show All".
    private static let collapsedCount = 3

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                Text(errors.count == 1 ? "1 GraphQL error" : "\(errors.count) GraphQL errors")
                    .font(.system(size: 12, weight: .semibold))
                Spacer(minLength: 0)
                if errors.count > Self.collapsedCount {
                    Button(isExpanded ? "Show Fewer" : "Show All") { isExpanded.toggle() }
                        .buttonStyle(.link)
                        .font(.system(size: 11))
                        .accessibilityIdentifier("response-graphql-errors-toggle")
                }
            }
            ForEach(Array(visibleErrors.enumerated()), id: \.offset) { _, error in
                VStack(alignment: .leading, spacing: 1) {
                    Text(error.message)
                        .font(.system(size: 12))
                        .textSelection(.enabled)
                        // Not `fixedSize(vertical:)`: that makes the banner's minimum height the
                        // errors wrapped at zero width (thousands of points), which the main
                        // window's split view enforces on the inspector, pushing the window's
                        // content up past the toolbar. They still wrap, since the body below takes
                        // what's left over.
                    if let path = error.path {
                        Text(path)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.red.opacity(0.08)))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.red.opacity(0.3), lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("response-graphql-errors-banner")
    }

    private var visibleErrors: ArraySlice<GraphQLResponseErrors.Entry> {
        isExpanded ? errors[...] : errors.prefix(Self.collapsedCount)
    }
}
