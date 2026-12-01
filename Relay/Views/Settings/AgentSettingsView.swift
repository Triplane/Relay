import SwiftUI

/// Settings → Agent: optional tools for the sidebar's Agent.
struct AgentSettingsView: View {
    /// App Review guideline 5.1.2(i): each tool is off until the user opts in, and these say who
    /// gets what wherever it can be switched on.
    static let docSearchNote: LocalizedStringKey = "Lets the agent search public documentation."

    /// Names the provider of the Agent's chosen model, when it has web search of its own.
    static func webSearchNote(for provider: IntelligenceProvider?) -> Text {
        if let provider, provider.supportsHostedWebSearch {
            Text("Use \(provider.displayName)'s web search. May incur additional fees.")
        } else {
            Text("Use the provider's web search. May incur additional fees.")
        }
    }

    @Environment(IntelligenceController.self) private var intelligence
    @AppStorage(IntelligencePreferences.agentDocSearchKey) private var isDocSearchEnabled = false
    @AppStorage(IntelligencePreferences.agentWebSearchKey) private var isWebSearchEnabled = false

    var body: some View {
        Form {
            Section("Tools") {
                Toggle(isOn: $isDocSearchEnabled) {
                    Text("Enable Algolia Docs Search")
                    Text(Self.docSearchNote)
                }
                .toggleStyle(.checkbox)
                .accessibilityIdentifier("settings.agent.doc-search")

                Toggle(isOn: $isWebSearchEnabled) {
                    Text("Enable Web Search")
                    Self.webSearchNote(for: intelligence.agentProvider)
                }
                .toggleStyle(.checkbox)
                .accessibilityIdentifier("settings.agent.web-search")
            }
        }
        .formStyle(.grouped)
    }
}

/// The prompt field's "+" popover: the same settings as Settings → Agent's Tools section.
struct AgentToolsPopover: View {
    @Environment(IntelligenceController.self) private var intelligence
    @AppStorage(IntelligencePreferences.agentDocSearchKey) private var isDocSearchEnabled = false
    @AppStorage(IntelligencePreferences.agentWebSearchKey) private var isWebSearchEnabled = false

    /// The chosen model's provider, when it has no web search of its own.
    private var providerWithoutWebSearch: IntelligenceProvider? {
        guard let provider = intelligence.agentProvider, !provider.supportsHostedWebSearch else { return nil }
        return provider
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            row("Algolia Docs Search", note: Text(AgentSettingsView.docSearchNote), isOn: $isDocSearchEnabled, identifier: "sidebar.agent.toolSettings.docSearch")
            row(
                "Web Search",
                note: providerWithoutWebSearch.map { Text("Not available with \($0.displayName).") } ?? AgentSettingsView.webSearchNote(for: intelligence.agentProvider),
                isOn: $isWebSearchEnabled,
                identifier: "sidebar.agent.toolSettings.webSearch"
            )
            .disabled(providerWithoutWebSearch != nil)
        }
        .padding(12)
        .frame(width: 280)
        .accessibilityIdentifier("sidebar.agent.toolSettings")
    }

    private func row(_ title: LocalizedStringKey, note: Text, isOn: Binding<Bool>, identifier: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                note
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Toggle(title, isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .accessibilityIdentifier(identifier)
        }
    }
}

extension IntelligenceController {
    /// The provider of the Agent's chosen model.
    var agentProvider: IntelligenceProvider? {
        resolvedAgentModel.flatMap { provider($0.providerID) }
    }
}
