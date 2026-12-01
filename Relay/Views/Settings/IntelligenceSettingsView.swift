import AuthenticationServices
import SwiftUI

/// Settings → Intelligence: the AI providers Relay can call (OpenAI, Anthropic, Google, xAI,
/// OpenRouter and other OpenAI-compatible APIs). Two levels, like System Settings: the list of providers with Add
/// Provider below it, and a page per provider with its key, status and default model.
///
/// `SettingsView` owns which page is showing (`providerID`), so its back and forward buttons
/// move between the list and a provider's page.
struct IntelligenceSettingsView: View {
    @Environment(IntelligenceController.self) private var intelligence

    /// The provider whose page is showing, or nil for the list. A removed provider shows the list.
    let providerID: UUID?
    let onOpenProvider: (UUID) -> Void

    /// The provider whose first field takes focus, once, after it's added.
    @State private var pendingFocusProviderID: UUID?
    @State private var providerPendingRemoval: IntelligenceProvider?

    var body: some View {
        Group {
            if let providerID, let index = intelligence.providers.firstIndex(where: { $0.id == providerID }) {
                let provider = intelligence.providers[index]
                IntelligenceProviderPage(
                    provider: provider,
                    identifier: Self.identifier(for: provider, at: index),
                    focusRequest: pendingFocusProviderID == provider.id,
                    onFocusRequestFulfilled: { pendingFocusProviderID = nil },
                    onRemove: { providerPendingRemoval = provider }
                )
                .id(provider.id)
            } else if intelligence.providers.isEmpty {
                IntelligenceEmptyState(onAdd: addProvider)
            } else {
                IntelligenceProviderList(
                    onOpen: onOpenProvider,
                    onAdd: addProvider,
                    onRemove: { providerPendingRemoval = $0 }
                )
            }
        }
        .onAppear {
            intelligence.checkUncheckedProviders()
        }
        .confirmationDialog(
            "Remove \(providerPendingRemoval?.displayName ?? "Provider")?",
            isPresented: Binding(
                get: { providerPendingRemoval != nil },
                set: { if !$0 { providerPendingRemoval = nil } }
            ),
            presenting: providerPendingRemoval
        ) { provider in
            Button("Remove", role: .destructive) {
                intelligence.removeProvider(provider.id)
            }
        } message: { _ in
            Text("Its API key is deleted from your keychain.")
        }
    }

    private func addProvider(_ preset: IntelligenceProvider.Preset) {
        let id = intelligence.addProvider(preset)
        pendingFocusProviderID = id
        onOpenProvider(id)
    }

    /// `settings.intelligence.openai`, `.anthropic`, `.google`, `.xai`, `.openrouter`, or
    /// `.provider-<index>` for compatible ones.
    static func identifier(for provider: IntelligenceProvider, at index: Int) -> String {
        switch provider.kind {
        case .openAI: "settings.intelligence.openai"
        case .anthropic: "settings.intelligence.anthropic"
        case .google: "settings.intelligence.google"
        case .xAI: "settings.intelligence.xai"
        case .openRouter: "settings.intelligence.openrouter"
        case .compatible: "settings.intelligence.provider-\(index)"
        }
    }
}

// MARK: - List

/// The first level: the default provider, a row per provider that opens its page, and Add Provider.
private struct IntelligenceProviderList: View {
    @Environment(IntelligenceController.self) private var intelligence

    let onOpen: (UUID) -> Void
    let onAdd: (IntelligenceProvider.Preset) -> Void
    let onRemove: (IntelligenceProvider) -> Void

    var body: some View {
        Form {
            if intelligence.providers.count > 1 {
                Section {
                    Picker("Default Provider", selection: defaultProviderBinding) {
                        ForEach(intelligence.providers) { provider in
                            Text(provider.displayName).tag(Optional(provider.id))
                        }
                    }
                    .accessibilityIdentifier("settings.intelligence.default-provider")
                }
            }

            Section {
                ForEach(Array(intelligence.providers.enumerated()), id: \.element.id) { index, provider in
                    IntelligenceProviderRow(
                        provider: provider,
                        identifier: IntelligenceSettingsView.identifier(for: provider, at: index),
                        isDefault: intelligence.providers.count > 1 && intelligence.defaultProviderID == provider.id,
                        onOpen: { onOpen(provider.id) },
                        onRemove: { onRemove(provider) }
                    )
                }
            } footer: {
                HStack {
                    Spacer()
                    Menu("Add Provider") {
                        ForEach(IntelligenceProvider.Preset.allCases) { preset in
                            Button {
                                onAdd(preset)
                            } label: {
                                Label {
                                    Text(preset == .custom ? "Custom…" : preset.title)
                                } icon: {
                                    IntelligenceProviderLogo.menuIcon(for: preset.logoName)
                                }
                            }
                            .disabled(!intelligence.canAdd(preset))
                        }
                        // macOS 27 hides menu item images by default; this maps to
                        // `preferredImageVisibility = .visible`.
                        .labelStyle(.titleAndIcon)
                    }
                    .fixedSize()
                    .accessibilityIdentifier("settings.intelligence.add")
                }
            }
        }
        .formStyle(.grouped)
    }

    private var defaultProviderBinding: Binding<UUID?> {
        Binding(
            get: { intelligence.defaultProviderID },
            set: { id in
                if let id { intelligence.setDefault(id) }
            }
        )
    }
}

/// The first level while there are no providers: a short heading over six tiles, five presets
/// that each add that provider and open its page, and More…, which drops a menu of every preset.
private struct IntelligenceEmptyState: View {
    @Environment(IntelligenceController.self) private var intelligence

    let onAdd: (IntelligenceProvider.Preset) -> Void

    /// The presets with tiles of their own; the rest are only in More…'s menu.
    static let featured: [IntelligenceProvider.Preset] = [.openAI, .anthropic, .google, .xAI, .openRouter]

    private let columns = Array(
        repeating: GridItem(.fixed(IntelligencePresetTile.width), spacing: 10),
        count: 3
    )

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(spacing: 0) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 40, weight: .light))
                        .foregroundStyle(.tertiary)
                        .padding(.bottom, 14)
                        .accessibilityHidden(true)

                    Text("No Providers")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .padding(.bottom, 4)

                    Text("Choose a provider to connect to Relay.")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.bottom, 24)

                    LazyVGrid(columns: columns, spacing: 10) {
                        ForEach(Self.featured) { preset in
                            IntelligencePresetTile(preset: preset) { onAdd(preset) }
                                .disabled(!intelligence.canAdd(preset))
                        }
                        IntelligenceMoreTile(onAdd: onAdd)
                    }
                    .fixedSize()
                }
                .padding(24)
                // Sits a little above centre, like `EmptyStateView`.
                .padding(.bottom, 40)
                .frame(maxWidth: .infinity, minHeight: proxy.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .accessibilityIdentifier("settings.intelligence.empty")
    }
}

/// A preset in the empty state: its logo over its name, filled like a form card.
private struct IntelligencePresetTile: View {
    let preset: IntelligenceProvider.Preset
    let action: () -> Void

    static let width: CGFloat = 132

    var body: some View {
        Button(action: action) {
            IntelligenceTileLabel(title: preset == .custom ? "Custom…" : preset.title) {
                if let logoName = preset.logoName {
                    Image(logoName)
                        .renderingMode(.template)
                        .resizable()
                        .scaledToFit()
                } else {
                    Image(systemName: "server.rack")
                        .font(.system(size: 18))
                }
            }
        }
        .buttonStyle(IntelligenceTileButtonStyle())
        .accessibilityLabel("Add \(preset.title)")
        .accessibilityIdentifier("settings.intelligence.add.\(preset.rawValue)")
    }
}

/// The empty state's last tile: drops the same menu as Add Provider, with every preset. SwiftUI's
/// `Menu` ignores custom button styles, so the tile presents an `NSMenu` itself.
private struct IntelligenceMoreTile: View {
    @Environment(IntelligenceController.self) private var intelligence

    let onAdd: (IntelligenceProvider.Preset) -> Void

    @State private var isMenuOpen = false
    @State private var menuPresenter = NSMenuPresenter()

    var body: some View {
        Button {
            menuPresenter.present(items) { isMenuOpen = $0 }
        } label: {
            IntelligenceTileLabel(title: "More…") {
                Image(systemName: "ellipsis")
                    .font(.system(size: 18, weight: .medium))
            }
        }
        .buttonStyle(IntelligenceTileButtonStyle(isActive: isMenuOpen))
        .background(MenuAnchorView(anchor: menuPresenter.anchor))
        .accessibilityLabel("More Providers")
        .accessibilityIdentifier("settings.intelligence.add.more")
    }

    private var items: [OverflowMenuItem] {
        IntelligenceProvider.Preset.allCases.map { preset in
            OverflowMenuItem(
                title: preset == .custom ? "Custom…" : preset.title,
                systemImage: "server.rack",
                image: IntelligenceProviderLogo.menuImage(for: preset.logoName),
                alwaysShowsImage: true,
                isEnabled: intelligence.canAdd(preset),
                action: { onAdd(preset) }
            )
        }
    }
}

/// A tile's icon over its title.
private struct IntelligenceTileLabel<Icon: View>: View {
    let title: String
    @ViewBuilder let icon: () -> Icon

    var body: some View {
        VStack(spacing: 8) {
            icon()
                .frame(width: 24, height: 24)
                .accessibilityHidden(true)

            Text(title)
                .font(.system(size: 12, weight: .medium))
                .lineLimit(1)
        }
        .foregroundStyle(.primary)
        .frame(width: IntelligencePresetTile.width, height: 76)
        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

/// A tile filled like a form card, highlighted on hover, while pressed and while `isActive` (its
/// menu is open).
private struct IntelligenceTileButtonStyle: ButtonStyle {
    var isActive = false

    func makeBody(configuration: Configuration) -> some View {
        Tile(configuration: configuration, isActive: isActive)
    }

    // Hover state needs a real view for its storage.
    private struct Tile: View {
        let configuration: Configuration
        let isActive: Bool
        @Environment(\.isEnabled) private var isEnabled
        @State private var isHovered = false

        var body: some View {
            configuration.label
                .opacity(isEnabled ? 1 : 0.4)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(.background.secondary)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(overlayFill)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(.quaternary, lineWidth: 1)
                )
                .onHover { isHovered = $0 }
        }

        private var overlayFill: Color {
            guard isEnabled else { return .clear }
            if configuration.isPressed || isActive { return Color.primary.opacity(0.1) }
            return isHovered ? Color.primary.opacity(0.05) : .clear
        }
    }
}

/// A provider in the list: its logo, name and status. Clicking it opens its page.
private struct IntelligenceProviderRow: View {
    @Environment(IntelligenceController.self) private var intelligence

    let provider: IntelligenceProvider
    let identifier: String
    let isDefault: Bool
    let onOpen: () -> Void
    let onRemove: () -> Void

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: 8) {
                IntelligenceProviderLogo(provider: provider)
                    .foregroundStyle(.primary)
                Text(provider.displayName)
                if isDefault {
                    DefaultBadge()
                }
                Spacer(minLength: 12)
                IntelligenceStatusLabel(providerID: provider.id, short: true)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Image(systemName: "chevron.forward")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("Make Default") { intelligence.setDefault(provider.id) }
                .disabled(intelligence.defaultProviderID == provider.id)
            Divider()
            Button("Remove…", action: onRemove)
        }
        .accessibilityIdentifier("\(identifier).row")
    }
}

/// The provider's logo as a template image in the current foreground style (the primary text
/// color unless the caller sets another); a custom provider gets a generic server symbol.
struct IntelligenceProviderLogo: View {
    /// An asset from `IntelligenceProvider.logoName`.
    let logoName: String?
    var size: CGFloat = 18

    init(logoName: String?, size: CGFloat = 18) {
        self.logoName = logoName
        self.size = size
    }

    init(provider: IntelligenceProvider) {
        self.init(logoName: provider.logoName)
    }

    var body: some View {
        Group {
            if let logoName {
                Image(logoName)
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
            } else {
                Image(systemName: "server.rack")
                    .font(.system(size: size * 0.72))
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    /// The logo for a menu item. Menus draw an item's image at its own size and ignore frames,
    /// so the 24pt asset is copied at 16pt; still a template, so the menu colors it like its text.
    static func menuIcon(for logoName: String?) -> Image {
        guard let image = menuImage(for: logoName) else { return Image(systemName: "server.rack") }
        return Image(nsImage: image)
    }

    /// `menuIcon`'s image for an `NSMenu`, or nil without a logo.
    static func menuImage(for logoName: String?) -> NSImage? {
        guard let logoName, let asset = NSImage(named: logoName),
              let image = asset.copy() as? NSImage else { return nil }
        image.size = NSSize(width: 16, height: 16)
        image.isTemplate = true
        return image
    }
}

private struct DefaultBadge: View {
    var body: some View {
        Text("Default")
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(.quaternary, in: Capsule())
    }
}

/// A provider's status as a colored dot and text. `short` is for the list, where a failure
/// reads "Not Connected" (with the reason as its tooltip) and a missing key "No API Key".
private struct IntelligenceStatusLabel: View {
    @Environment(IntelligenceController.self) private var intelligence

    let providerID: UUID
    var short = false

    var body: some View {
        if intelligence.signingInProviderID == providerID {
            label("Signing In…", color: .yellow)
        } else {
            switch intelligence.status(of: providerID) {
            case .unchecked:
                if short, let provider = intelligence.provider(providerID), provider.requiresKey, !intelligence.hasKey(providerID) {
                    label("No API Key", color: .secondary)
                } else {
                    label("Not Connected", color: .secondary)
                }
            case .checking:
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.mini)
                    Text("Checking…")
                }
            case .connected(let count):
                label(count == 1 ? "Connected · 1 Model" : "Connected · \(count) Models", color: .green)
            case .failed(let message):
                if short {
                    label("Not Connected", color: .red)
                        .help(message)
                } else {
                    label(message, color: .red)
                }
            }
        }
    }

    private func label(_ text: String, color: Color) -> some View {
        // A long failure message wraps; the dot stays on its first line.
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Circle()
                .fill(color)
                .frame(width: 8, height: 8)
                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
            Text(text)
                .multilineTextAlignment(.trailing)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Provider page

/// The second level: one provider's name and base URL (compatible providers), key, status and
/// default model, with Make Default and Remove below the last card.
private struct IntelligenceProviderPage: View {
    @Environment(IntelligenceController.self) private var intelligence
    @Environment(\.webAuthenticationSession) private var webAuthenticationSession

    let provider: IntelligenceProvider
    let identifier: String
    let focusRequest: Bool
    let onFocusRequestFulfilled: () -> Void
    let onRemove: () -> Void

    @State private var nameDraft = ""
    @State private var baseURLDraft = ""
    @State private var keyDraft = ""
    /// OpenRouter without a key: whether the user chose to paste one rather than sign in.
    @State private var isEnteringKey = false
    @State private var keyFocusRequest = false

    private static let fieldWidth: CGFloat = 320

    private var hasKey: Bool { intelligence.hasKey(provider.id) }
    private var isSigningIn: Bool { intelligence.signingInProviderID == provider.id }

    var body: some View {
        Form {
            if provider.isEditable {
                Section {
                    row("Name") {
                        InsetTextField(
                            "Name",
                            text: $nameDraft,
                            prompt: "Custom Provider",
                            style: .filled,
                            onSubmit: applyName,
                            onFocusChange: { if !$0 { applyName() } }
                        )
                        .accessibilityIdentifier("\(identifier).name")
                    }

                    row("Base URL") {
                        InsetTextField(
                            "Base URL",
                            text: $baseURLDraft,
                            prompt: "https://api.example.com/v1",
                            style: .filled,
                            focusRequest: focusRequest && provider.baseURL.isEmpty,
                            onFocusRequestFulfilled: onFocusRequestFulfilled,
                            onSubmit: applyBaseURL,
                            onFocusChange: { if !$0 { applyBaseURL() } }
                        )
                        .accessibilityIdentifier("\(identifier).base-url")
                    }
                }
            }

            Section {
                if provider.kind == .openRouter {
                    openRouterKeyRow
                } else {
                    row("API Key") {
                        keyField
                    }
                }

                row("Status") {
                    HStack(spacing: 8) {
                        Spacer(minLength: 0)
                        IntelligenceStatusLabel(providerID: provider.id)
                            .foregroundStyle(.secondary)
                        Button("Check") { intelligence.checkConnection(provider.id) }
                            .buttonStyle(.beveled)
                            .disabled(!canCheck)
                            .accessibilityIdentifier("\(identifier).check")
                    }
                }
                .accessibilityIdentifier("\(identifier).status")
            } footer: {
                if let warning = intelligence.keyStorageWarning {
                    Text(warning)
                        .foregroundStyle(.orange)
                }
            }

            Section {
                row("Default Model") {
                    KeyCompletionTextField(
                        text: modelBinding,
                        placeholder: "Model",
                        isEnabled: true,
                        suggestionProvider: modelSuggestions,
                        style: .filled
                    )
                    .accessibilityIdentifier("\(identifier).model")
                }
            } footer: {
                // Below the last card rather than in one, like Add Provider under the list.
                HStack {
                    if intelligence.providers.count > 1 {
                        if intelligence.defaultProviderID == provider.id {
                            Text("Default Provider")
                                .foregroundStyle(.secondary)
                        } else {
                            Button("Make Default") { intelligence.setDefault(provider.id) }
                                .buttonStyle(.beveled)
                                .accessibilityIdentifier("\(identifier).make-default")
                        }
                    }
                    if intelligence.agentConsents.contains(provider.id) {
                        Button("Revoke Agent Access") { intelligence.revokeAgentConsent(provider.id) }
                            .buttonStyle(.beveled)
                            .accessibilityIdentifier("\(identifier).revoke-agent-consent")
                    }
                    Spacer()
                    Button("Remove Provider…", action: onRemove)
                        .buttonStyle(.beveled)
                        .accessibilityIdentifier("\(identifier).remove")
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            nameDraft = provider.name
            baseURLDraft = provider.baseURL
        }
        .onChange(of: provider.name) { _, name in nameDraft = name }
        .onChange(of: provider.baseURL) { _, baseURL in baseURLDraft = baseURL }
        .onChange(of: hasKey) { _, hasKey in
            if hasKey { isEnteringKey = false }
        }
        .onChange(of: focusRequest, initial: true) { _, requested in
            // OpenRouter's first control is a button, not a field, and a stored key's field
            // can't be edited, so unless the base URL wants it there's nothing to focus.
            let focusesBaseURL = provider.isEditable && provider.baseURL.isEmpty
            if requested, provider.kind == .openRouter || (hasKey && !focusesBaseURL) {
                onFocusRequestFulfilled()
            }
        }
    }

    // MARK: - Rows

    /// A titled row whose control is `fieldWidth` wide, or as wide as it needs with
    /// `fitsControl`, for buttons that would otherwise truncate.
    private func row<Control: View>(
        _ title: String,
        fitsControl: Bool = false,
        @ViewBuilder control: () -> Control
    ) -> some View {
        HStack {
            Text(title)
            Spacer()
            if fitsControl {
                control()
                    .fixedSize()
            } else {
                control()
                    .frame(width: Self.fieldWidth, alignment: .trailing)
            }
        }
    }

    private var keyField: some View {
        let field = InsetTextField(
            "API Key",
            text: $keyDraft,
            prompt: hasKey ? "Saved in Keychain" : (provider.requiresKey ? "Required" : "Optional"),
            style: .filled,
            masking: .revealOnHover,
            focusRequest: focusRequest && !(provider.isEditable && provider.baseURL.isEmpty),
            onFocusRequestFulfilled: onFocusRequestFulfilled,
            onSubmit: saveKey,
            onFocusChange: { if !$0 { saveKey() } },
            // A stored key is never shown, so it's replaced by removing it and typing another.
            isEditable: !hasKey
        )
        return Group {
            if hasKey {
                field.trailingAccessory {
                    Button {
                        intelligence.removeKey(for: provider.id)
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .frame(width: 22, height: 22)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(SubtleIconButtonStyle())
                    .help("Remove Key")
                    .accessibilityLabel("Remove Key")
                    .accessibilityIdentifier("\(identifier).remove-key")
                }
            } else {
                field
            }
        }
        .accessibilityIdentifier("\(identifier).api-key")
    }

    /// OpenRouter gets its key by signing in or by pasting one, never both at once: a choice
    /// while there's no key, the field once the user picks pasting, and the stored key after.
    /// Every state is as tall as the filled field, so switching between them doesn't move the
    /// rows below.
    private var openRouterKeyRow: some View {
        openRouterKeyRowContent
            .frame(minHeight: InsetTextFieldSupport.filledHeight)
    }

    @ViewBuilder
    private var openRouterKeyRowContent: some View {
        if isSigningIn {
            row("Account") {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Button("Cancel") { intelligence.cancelSignIn() }
                        .buttonStyle(.beveled)
                        .accessibilityIdentifier("\(identifier).cancel-sign-in")
                }
            }
        } else if hasKey {
            row("API Key") {
                HStack(spacing: 8) {
                    Text("Saved in Keychain")
                        .foregroundStyle(.secondary)
                    Button("Remove Key") { intelligence.removeKey(for: provider.id) }
                        .buttonStyle(.beveled)
                        .accessibilityIdentifier("\(identifier).remove-key")
                }
            }
        } else if isEnteringKey {
            row("API Key") {
                HStack(spacing: 8) {
                    InsetTextField(
                        "API Key",
                        text: $keyDraft,
                        prompt: "Required",
                        style: .filled,
                        masking: .revealOnHover,
                        focusRequest: keyFocusRequest,
                        onFocusRequestFulfilled: { keyFocusRequest = false },
                        onSubmit: saveKey,
                        onFocusChange: { if !$0, isEnteringKey { saveKey() } }
                    )
                    .accessibilityIdentifier("\(identifier).api-key")
                    Button("Cancel") {
                        isEnteringKey = false
                        keyDraft = ""
                    }
                    .buttonStyle(.beveled)
                    .accessibilityIdentifier("\(identifier).cancel-api-key")
                }
            }
        } else {
            row("Account", fitsControl: true) {
                HStack(spacing: 12) {
                    Button("Use API Key Instead") {
                        isEnteringKey = true
                        keyFocusRequest = true
                    }
                    .buttonStyle(.link)
                    .accessibilityIdentifier("\(identifier).use-api-key")
                    Button("Sign In with OpenRouter…", action: signIn)
                        .buttonStyle(.beveledProminent)
                        .accessibilityIdentifier("\(identifier).sign-in")
                }
            }
        }
    }

    private var canCheck: Bool {
        intelligence.status(of: provider.id) != .checking
            && !provider.baseURL.isEmpty
            && (!provider.requiresKey || hasKey)
    }

    // MARK: - Model

    private var modelBinding: Binding<String> {
        Binding(
            get: { provider.defaultModel ?? "" },
            set: { model in
                var updated = provider
                updated.defaultModel = model
                intelligence.update(updated)
            }
        )
    }

    /// The listed models containing the query, those starting with it first. OpenRouter lists
    /// hundreds, so the panel shows at most `suggestionLimit`.
    private func modelSuggestions(for query: String) -> [KeyCompletionSuggestion] {
        let models = (intelligence.models[provider.id] ?? []).map(\.id)
        let query = query.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return models.prefix(Self.suggestionLimit).map(KeyCompletionSuggestion.init) }
        let matches = models.filter { $0.localizedCaseInsensitiveContains(query) }
        if matches.count == 1, matches[0] == query { return [] }
        let prefixed = matches.filter { $0.lowercased().hasPrefix(query.lowercased()) }
        let others = matches.filter { !$0.lowercased().hasPrefix(query.lowercased()) }
        return (prefixed + others).prefix(Self.suggestionLimit).map(KeyCompletionSuggestion.init)
    }

    private static let suggestionLimit = 100

    // MARK: - Actions

    private func applyName() {
        guard nameDraft != provider.name else { return }
        var updated = provider
        updated.name = nameDraft.trimmingCharacters(in: .whitespaces)
        intelligence.update(updated)
    }

    private func applyBaseURL() {
        let trimmed = baseURLDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != provider.baseURL else { return }
        var updated = provider
        updated.baseURL = trimmed
        intelligence.update(updated)
        if !trimmed.isEmpty, !provider.requiresKey || hasKey {
            intelligence.checkConnection(provider.id)
        }
    }

    private func saveKey() {
        guard !keyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        intelligence.setKey(keyDraft, for: provider.id)
        keyDraft = ""
    }

    private func signIn() {
        let session = webAuthenticationSession
        intelligence.startSignInWithOpenRouter(provider.id) { url, scheme in
            do {
                return try await session.authenticate(
                    using: url,
                    callbackURLScheme: scheme,
                    preferredBrowserSession: .shared
                )
            } catch let error as ASWebAuthenticationSessionError where error.code == .canceledLogin {
                throw CancellationError()
            }
        }
    }
}
