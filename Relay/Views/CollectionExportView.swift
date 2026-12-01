import AppKit
import SwiftUI

/// What opens the export sheet: the collection or folder, and the format chosen first.
struct CollectionExportRequest: Identifiable {
    let id = UUID()
    var target: ExportTarget
    var format: ExportFormat
}

/// Exports a collection or folder as a Postman collection or an OpenCollection file: a format, the
/// environment a Postman collection carries, whether secrets are included, and what the format
/// leaves out, then a save panel.
struct CollectionExportView: View {
    @Environment(AppState.self) private var appState
    @Environment(WindowState.self) private var windowState
    @Environment(\.theme) private var theme

    let request: CollectionExportRequest

    private enum Phase {
        case loading
        case ready(ExportResult)
        case failed(String)
    }

    /// What the document depends on, so it's exported again when any of it changes.
    private struct Input: Hashable {
        var format: ExportFormat
        var options: ExportOptions
    }

    @State private var format: ExportFormat
    @State private var environmentId: UUID?
    @State private var includesSecrets = false
    @State private var phase: Phase = .loading
    @State private var saveError: String?

    init(request: CollectionExportRequest) {
        self.request = request
        _format = State(initialValue: request.format)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text(isFolder ? "Export Folder" : "Export Collection")
                    .font(.title2.weight(.semibold))
                Text(appState.exportName(for: request.target) ?? "")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            form

            summary

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) {
                    windowState.collectionExport = nil
                }
                .buttonStyle(.beveled)
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("export-cancel")

                Button("Export…", action: save)
                    .buttonStyle(.beveledProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(result == nil)
                    .accessibilityIdentifier("export-confirm")
            }
        }
        .padding(20)
        .frame(width: 520)
        .onAppear {
            environmentId = environmentId ?? appState.exportSource(for: request.target)?.activeEnvironmentId
        }
        .task(id: Input(format: format, options: ExportOptions(includesSecrets: includesSecrets, environmentId: environmentId))) {
            await export()
        }
        .alert(
            "Couldn't Export",
            isPresented: Binding(get: { saveError != nil }, set: { if !$0 { saveError = nil } }),
            presenting: saveError
        ) { _ in
            Button("OK") {}
        } message: { message in
            Text(message)
        }
        .accessibilityIdentifier("export-sheet")
    }

    // MARK: - Form

    private var form: some View {
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
            GridRow {
                Text("Format")
                Picker("Format", selection: $format) {
                    ForEach(ExportFormat.allCases) { format in
                        Text(format.displayName).tag(format)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .accessibilityIdentifier("export-format")
            }

            // Kept in place (hidden) for OpenCollection so switching formats doesn't resize the sheet.
            if !environments.isEmpty {
                GridRow {
                    Text("Environment")
                    BorderlessSelect(
                        selection: $environmentId,
                        options: [nil] + environments.map { Optional($0.id) },
                        accessibilityLabel: "Environment",
                        style: .filled,
                        width: 240
                    ) { id in
                        environments.first { $0.id == id }?.name ?? "None"
                    }
                    .accessibilityIdentifier("export-environment")
                }
                .opacity(format == .postman ? 1 : 0)
                .disabled(format != .postman)
                .accessibilityHidden(format != .postman)
            }

            GridRow {
                Color.clear.frame(width: 0, height: 0)
                Toggle("Include Secret Values", isOn: $includesSecrets)
                    .accessibilityIdentifier("export-include-secrets")
            }
        }
    }

    /// The request count and the warnings card. Both keep their size whatever the export holds, so
    /// the sheet never grows or shrinks as the format or options change.
    private var summary: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(result.map(summaryText) ?? " ")
                .font(.callout)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("export-summary")

            Group {
                switch phase {
                case .loading:
                    placeholderCard {
                        ProgressView()
                            .controlSize(.small)
                    }
                case .failed(let message):
                    placeholderCard {
                        Text(message)
                            .font(.callout)
                            .foregroundStyle(.red)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("export-error")
                    }
                case .ready(let result):
                    warningsCard(result.warnings)
                }
            }
            .frame(height: Self.warningsCardHeight)
        }
    }

    private static let warningsCardHeight: CGFloat = 160

    @ViewBuilder
    private func warningsCard(_ warnings: [ImportWarning]) -> some View {
        if warnings.isEmpty {
            placeholderCard {
                Label("No Warnings", systemImage: "checkmark.circle")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .accessibilityIdentifier("export-warnings")
        } else {
            DisclosureCard {
                Label("\(warnings.count) \(warnings.count == 1 ? "warning" : "warnings")",
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.orange)
            } content: {
                ScrollView {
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
                .frame(maxHeight: .infinity)
            }
            .accessibilityIdentifier("export-warnings")
        }
    }

    /// A card the size of the warnings card with `content` centred in it.
    private func placeholderCard(@ViewBuilder _ content: () -> some View) -> some View {
        content()
            .padding(12)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(theme.cardFill)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .stroke(theme.cardBorder, lineWidth: 1)
            )
    }

    private func summaryText(_ result: ExportResult) -> String {
        var parts = [ExportText.counted(result.requestCount, "request", "requests")]
        if result.folderCount > 0 { parts.append(ExportText.counted(result.folderCount, "folder", "folders")) }
        if result.skippedCount > 0 { parts.append("\(result.skippedCount) left out") }
        return parts.joined(separator: ", ")
    }

    // MARK: - Exporting

    private var isFolder: Bool {
        if case .folder = request.target { return true }
        return false
    }

    private var environments: [WorkspaceEnvironment] {
        appState.exportSource(for: request.target)?.environments ?? []
    }

    private var result: ExportResult? {
        if case .ready(let result) = phase { return result }
        return nil
    }

    private func export() async {
        guard let source = appState.exportSource(for: request.target) else {
            phase = .failed(ExportError.notFound.localizedDescription)
            return
        }
        let format = format
        let options = ExportOptions(includesSecrets: includesSecrets, environmentId: environmentId)
        let outcome = await Task.detached(priority: .userInitiated) {
            Result { try CollectionExporter.export(source, format: format, options: options) }
        }.value
        guard !Task.isCancelled else { return }
        switch outcome {
        case .success(let result): phase = .ready(result)
        case .failure(let error): phase = .failed(error.localizedDescription)
        }
    }

    private func save() {
        guard let result else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = result.fileName
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try Data(result.text.utf8).write(to: url, options: .atomic)
            windowState.collectionExport = nil
        } catch {
            saveError = error.localizedDescription
        }
    }
}
