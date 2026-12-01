import SwiftUI

/// A model the Agent can use, from one of the providers in Settings → Intelligence.
nonisolated struct AgentModelOption: Identifiable, Hashable, Sendable {
    let providerID: UUID
    /// The model as its provider's `/models` lists it.
    let model: ProviderModel
    let providerName: String
    /// The provider's logo, from `IntelligenceProvider.logoName`; nil for a custom provider.
    let logoName: String?
    /// The company behind an OpenRouter model, which groups the picker's rows.
    var vendor: String?

    /// The model's name to show.
    var name: String { AgentModelCatalog.displayName(model) }

    /// What the row says about the model, such as "200K · $3/M".
    var detail: String { AgentModelCatalog.detail(model) }

    var selection: AgentModelSelection { AgentModelSelection(providerID: providerID, modelID: model.id) }

    /// Two providers can offer the same model, so it's keyed by both.
    var id: String { Self.id(providerID, model.id) }

    static func id(_ providerID: UUID, _ modelID: String) -> String {
        "\(providerID.uuidString)\u{1F}\(modelID)"
    }
}

/// The model picker in the Agent prompt field's bottom strip, beside the send button: the chosen
/// model's provider logo and name. A click opens `AgentModelPickerSheet`.
/// Its one subview at its natural width, up to `maximum`, narrower still if that's all there is.
/// `.frame(maxWidth:)` would always take the maximum, and `.fixedSize` could never shrink.
private struct MaximumWidthLayout: Layout {
    var maximum: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews.first?.sizeThatFits(ProposedViewSize(width: min(proposal.width ?? maximum, maximum), height: proposal.height)) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

struct AgentModelPickerButton: View {
    let model: AgentModelOption?
    let action: () -> Void

    /// Past this, a long model name is cut off at the end.
    private static let maximumNameWidth: CGFloat = 160

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let model {
                    IntelligenceProviderLogo(logoName: model.logoName, size: 13)
                }
                MaximumWidthLayout(maximum: Self.maximumNameWidth) {
                    Text(verbatim: model?.name ?? String(localized: "Choose Model"))
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .bold))
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6)
            // As tall as the send button beside it.
            .frame(height: 22)
            .contentShape(RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(SubtleIconButtonStyle())
        .accessibilityLabel("Model")
        .accessibilityValue(model?.name ?? "")
        .accessibilityIdentifier("sidebar.agent.modelPicker")
        .tooltip("Model", description: model.map { "\($0.name) from \($0.providerName)." })
    }
}

/// The models the Agent can use from the providers in Settings → Intelligence, in an
/// `AgentPickerSheet`: recent ones, then a section per provider (OpenRouter's per vendor), or the
/// ranked results of a search. Opening it refreshes lists that are missing or out of date.
struct AgentModelPickerSheet: View {
    let currentId: AgentModelOption.ID?
    let choose: (AgentModelOption) -> Void
    @Environment(IntelligenceController.self) private var intelligence
    @Environment(SettingsNavigation.self) private var settingsNavigation
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let options = AgentModelCatalog.options(providers: intelligence.providers, models: intelligence.models)
        let recents = intelligence.agentRecentModels
        AgentPickerSheet(
            searchPrompt: "Search Models",
            items: options,
            currentId: currentId,
            sections: { AgentModelCatalog.sections($0, recents: recents, query: $1) },
            emptyTitle: isLoading ? "Loading Models…" : "No Models",
            emptySymbol: "cpu",
            emptyDescription: emptyDescription,
            emptyActions: {
                if !isLoading {
                    Button("Open Settings", action: openIntelligenceSettings)
                        .buttonStyle(.beveled)
                        .accessibilityIdentifier("sidebar.agent.models.openSettings")
                }
            },
            choose: choose,
            row: { model, isSelected in
                HStack(spacing: 8) {
                    IntelligenceProviderLogo(logoName: model.logoName, size: 16)
                    Text(verbatim: model.name)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 0)
                    // The logo already says which provider it's from.
                    if !model.detail.isEmpty {
                        AgentPickerDetail(text: model.detail, isSelected: isSelected)
                    }
                    // The model in use, which the selection may have moved away from.
                    Image(systemName: "checkmark")
                        .font(.system(size: 10, weight: .semibold))
                        .opacity(model.id == currentId ? 1 : 0)
                        .accessibilityHidden(model.id != currentId)
                }
            },
            accessibilityPrefix: "sidebar.agent.models",
            footer: {
                if isLoading, !options.isEmpty {
                    loadingFooter
                }
            }
        )
        .task {
            intelligence.refreshModelsIfNeeded()
        }
    }

    /// Settings is a plain `Window` scene (see `RelayApp`), so `SettingsLink` can't open it.
    private func openIntelligenceSettings() {
        settingsNavigation.show(SettingsView.Location(pane: .intelligence))
        openWindow(id: "settings")
        dismiss()
    }

    private var isLoading: Bool {
        intelligence.providers.contains { intelligence.status(of: $0.id) == .checking }
    }

    private var emptyDescription: String? {
        guard !isLoading else { return nil }
        return intelligence.providers.isEmpty
            ? "Connect a provider in Settings."
            : "Check your providers in Settings."
    }

    private var loadingFooter: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.small)
                Text("Loading Models…")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .frame(height: 28)
        }
        .accessibilityIdentifier("sidebar.agent.models.loading")
    }
}
