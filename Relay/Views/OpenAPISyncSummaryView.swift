import SwiftUI

/// What an update from an OpenAPI spec kept: requests the user edited whose operation changed in
/// the spec, each with Reset to Spec, and requests whose operation the spec dropped, each with
/// Delete. The spec is still loaded, so resetting needs no second file pick.
struct OpenAPISyncSummaryView: View {
    @Environment(AppState.self) private var appState
    @Environment(WindowState.self) private var windowState

    let update: SpecUpdate

    /// Rows already reset or deleted here, so their buttons go.
    @State private var handled: Set<UUID> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Updated from Spec")
                    .font(.title2.weight(.semibold))
                Text(update.report.summary)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("openapi-update-summary")
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if !keptEdited.isEmpty {
                        section("Changed in Spec, Kept Your Edits", items: keptEdited) { item in
                            Button("Reset to Spec") { reset([item.id]) }
                                .buttonStyle(.beveled)
                                .accessibilityIdentifier("openapi-update-reset")
                        }
                    }
                    if !keptRemoved.isEmpty {
                        section("Removed from Spec, Kept", items: keptRemoved) { item in
                            Button("Delete", role: .destructive) { delete(item.id) }
                                .buttonStyle(.beveled)
                                .accessibilityIdentifier("openapi-update-delete")
                        }
                    }
                    if !update.report.warnings.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Label("\(update.report.warnings.count) \(update.report.warnings.count == 1 ? "warning" : "warnings")",
                                  systemImage: "exclamationmark.triangle.fill")
                                .font(.callout.weight(.semibold))
                                .foregroundStyle(.orange)
                            ForEach(Array(update.report.warnings.enumerated()), id: \.offset) { _, warning in
                                Text(warning.message)
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("openapi-update-warnings")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 360)

            HStack {
                if keptEdited.count > 1 {
                    Button("Reset All") { reset(keptEdited.map(\.id)) }
                        .buttonStyle(.beveled)
                        .accessibilityIdentifier("openapi-update-reset-all")
                }
                Spacer()
                Button("Done") { windowState.specUpdateSummary = nil }
                    .buttonStyle(.beveledProminent)
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("openapi-update-done")
            }
        }
        .padding(20)
        .frame(width: 520)
        .accessibilityIdentifier("openapi-update-sheet")
    }

    /// Kept requests that are still there and not yet handled here.
    private var keptEdited: [OpenAPISyncReport.Item] {
        update.report.keptEdited.filter { !handled.contains($0.id) && appState.requests[$0.id] != nil }
    }

    private var keptRemoved: [OpenAPISyncReport.Item] {
        update.report.keptRemoved.filter { !handled.contains($0.id) && appState.requests[$0.id] != nil }
    }

    private func section(
        _ title: String,
        items: [OpenAPISyncReport.Item],
        @ViewBuilder action: @escaping (OpenAPISyncReport.Item) -> some View
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.callout.weight(.semibold))
            ForEach(items) { item in
                HStack(spacing: 8) {
                    MethodBadge(method: item.method, compact: true)
                        .frame(width: 34, alignment: .leading)
                    Text(appState.requests[item.id]?.sidebarTitle(isDraft: false) ?? item.name)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 8)
                    action(item)
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("openapi-update-row")
            }
        }
    }

    private func reset(_ ids: [UUID]) {
        let reset = appState.resetRequestsToSpec(ids, from: update.spec, undoWith: windowState.undoRegistrar)
        handled.formUnion(reset)
    }

    private func delete(_ id: UUID) {
        appState.deleteRequest(id, undoWith: windowState.undoRegistrar)
        handled.insert(id)
    }
}
