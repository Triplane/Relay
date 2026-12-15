import SwiftUI

/// Edits the request settings a request, folder, collection or workspace sets: its timeout,
/// redirect handling and certificate verification. Each field either inherits, showing the value
/// it gets and where from, or sets its own. Picking an option is an undo step; typed numbers are
/// undone by the text field.
struct RequestSettingsEditorView<LeadingCard: View>: View {
    @Binding var settings: RequestSettings
    /// The levels above, outermost first.
    let inherited: [RequestSettingsLevel]
    let isEditable: Bool
    /// Opens the level a field inherits from.
    let onEditLevel: ((Level) -> Void)?
    /// A WebSocket request's own settings, shown above the inherited ones. Redirects don't apply
    /// to a WebSocket's handshake, so they're hidden for one.
    let webSocket: Binding<WebSocketConfig>?
    /// A card shown above the settings, such as the Workspace Manager's Storage section.
    let leadingCard: LeadingCard

    init(
        settings: Binding<RequestSettings>,
        inherited: [RequestSettingsLevel],
        isEditable: Bool = true,
        onEditLevel: ((Level) -> Void)? = nil,
        webSocket: Binding<WebSocketConfig>? = nil,
        @ViewBuilder leadingCard: () -> LeadingCard = { EmptyView() }
    ) {
        _settings = settings
        self.inherited = inherited
        self.isEditable = isEditable
        self.onEditLevel = onEditLevel
        self.webSocket = webSocket
        self.leadingCard = leadingCard()
    }

    @Environment(\.undoRegistrar) private var undoRegistrar
    // Read so the inherited labels follow Settings → Requests and Settings → Network as they change.
    @AppStorage(RequestPreferences.defaultTimeoutKey) private var defaultTimeout = RequestPreferences.fallbackTimeout
    @AppStorage(NetworkPreferences.followsRedirectsKey) private var followsRedirects = true
    @AppStorage(NetworkPreferences.maximumRedirectsKey) private var maximumRedirects = NetworkPreferences.fallbackMaximumRedirects
    @AppStorage(NetworkPreferences.followsOriginalMethodKey) private var followsOriginalMethod = false
    @AppStorage(NetworkPreferences.keepsAuthorizationAcrossOriginsKey) private var keepsAuthorizationAcrossOrigins = false
    @AppStorage(NetworkPreferences.verifiesCertificatesKey) private var verifiesCertificates = true

    /// Settings → Network's defaults, under every level.
    private var defaults: ResolvedRequestSettings {
        _ = (defaultTimeout, followsRedirects, maximumRedirects, followsOriginalMethod, keepsAuthorizationAcrossOrigins, verifiesCertificates)
        return .defaults()
    }

    private var inheritedValues: ResolvedRequestSettings { inherited.resolved(over: defaults) }
    private var effective: ResolvedRequestSettings { inheritedValues.applying(settings) }

    var body: some View {
        VerticallyScrollableContent(alignment: .topLeading, padding: 12) {
            VStack(alignment: .leading, spacing: 12) {
                leadingCard

                if let webSocket {
                    WebSocketSettingsCard(config: webSocket)
                }

                AuthFormCard(title: "Timeout") {
                    numberField(
                        title: webSocket == nil ? "Request Timeout" : "Handshake Timeout",
                        field: \.timeout,
                        resolved: \.timeout,
                        unit: "seconds",
                        format: Self.seconds,
                        parse: { Double($0).flatMap { $0 > 0 && $0.isFinite ? $0 : nil } },
                        note: webSocket == nil
                            ? "How long to wait for the server before the request fails."
                            : "How long to wait for the server to accept the connection.",
                        identifier: "request-settings-timeout"
                    )
                }

                if webSocket == nil {
                    AuthFormCard(title: "Redirects") {
                        toggleField(title: "Follow Redirects", field: \.followsRedirects, resolved: \.followsRedirects, identifier: "request-settings-follow-redirects")
                        Group {
                            numberField(
                                title: "Maximum Redirects",
                                field: \.maximumRedirects,
                                resolved: \.maximumRedirects,
                                unit: "redirects",
                                format: { String($0) },
                                parse: { Int($0).flatMap { $0 > 0 ? $0 : nil } },
                                note: "The request will automatically fail after max redirects is reached.",
                                identifier: "request-settings-maximum-redirects"
                            )
                            toggleField(
                                title: "Follow Original Method",
                                field: \.followsOriginalMethod,
                                resolved: \.followsOriginalMethod,
                                note: "Keeps the method and body after a 301 or 302 redirect instead of switching to GET.",
                                identifier: "request-settings-original-method"
                            )
                            toggleField(
                                title: "Keep Authorization Across Origins",
                                field: \.keepsAuthorizationAcrossOrigins,
                                resolved: \.keepsAuthorizationAcrossOrigins,
                                note: "Sends the Authorization header when a redirect leads to another host, scheme or port.",
                                identifier: "request-settings-keep-authorization"
                            )
                        }
                        .disabled(!effective.followsRedirects)
                    }
                }

                AuthFormCard(title: "Connection") {
                    toggleField(
                        title: "Use Proxy",
                        field: \.usesProxy,
                        resolved: \.usesProxy,
                        note: effective.usesProxy
                            ? "Send through the proxy in Settings → Network, if there is one."
                            : "Connect directly, without the proxy in Settings → Network or System Settings.",
                        identifier: "request-settings-use-proxy"
                    )
                    toggleField(
                        title: "Verify Certificates",
                        field: \.verifiesCertificates,
                        resolved: \.verifiesCertificates,
                        note: effective.verifiesCertificates
                            ? "Fail the request when the server's TLS certificate isn't trusted."
                            : "Untrusted certificates are accepted.",
                        identifier: "request-settings-verify-certificates"
                    )
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .disabled(!isEditable)
        }
        .accessibilityIdentifier("request-settings")
    }

    // MARK: - Fields

    private enum Choice: Hashable {
        case inherit
        case on
        case off
        case custom
    }

    private func toggleField(
        title: String,
        field: WritableKeyPath<RequestSettings, Bool?>,
        resolved resolvedField: KeyPath<ResolvedRequestSettings, Bool>,
        note: String? = nil,
        identifier: String
    ) -> some View {
        let selection = Binding<Choice>(
            get: { settings[keyPath: field].map { $0 ? .on : .off } ?? .inherit },
            set: { choice in
                let value: Bool? = switch choice {
                case .on: true
                case .off: false
                case .inherit, .custom: nil
                }
                set(field, to: value, actionName: "Change \(title)")
            }
        )
        return AuthFormField(title: title, note: note) {
            HStack(spacing: 8) {
                BorderlessSelect(
                    selection: selection,
                    options: [.inherit, .on, .off],
                    accessibilityLabel: title,
                    style: .filled,
                    sizesToWidestOption: true
                ) { choice in
                    switch choice {
                    case .inherit: inheritLabel(Self.onOff(inheritedValues[keyPath: resolvedField]), field: field)
                    case .on: "On"
                    case .off: "Off"
                    case .custom: ""
                    }
                }
                .fixedSize()
                .accessibilityIdentifier(identifier)
                editSourceButton(for: field)
            }
        }
    }

    private func numberField<Value: Hashable>(
        title: String,
        field: WritableKeyPath<RequestSettings, Value?>,
        resolved resolvedField: KeyPath<ResolvedRequestSettings, Value>,
        unit: String,
        format: @escaping (Value) -> String,
        parse: @escaping (String) -> Value?,
        note: String,
        identifier: String
    ) -> some View {
        let inheritedValue = inheritedValues[keyPath: resolvedField]
        let selection = Binding<Choice>(
            get: { settings[keyPath: field] == nil ? .inherit : .custom },
            set: { choice in
                set(field, to: choice == .custom ? inheritedValue : nil, actionName: "Change \(title)")
            }
        )
        return AuthFormField(title: title, note: note) {
            HStack(spacing: 8) {
                BorderlessSelect(
                    selection: selection,
                    options: [.inherit, .custom],
                    accessibilityLabel: title,
                    style: .filled,
                    sizesToWidestOption: true
                ) { choice in
                    choice == .inherit ? inheritLabel("\(format(inheritedValue)) \(unit)", field: field) : "Custom"
                }
                .fixedSize()
                .accessibilityIdentifier(identifier)

                if let value = settings[keyPath: field] {
                    SettingNumberField(
                        title: title,
                        value: value,
                        format: format,
                        parse: parse,
                        onChange: { settings[keyPath: field] = $0 }
                    )
                    .frame(width: 90)
                    .accessibilityIdentifier("\(identifier)-value")
                    Text(unit)
                        .foregroundStyle(.secondary)
                } else {
                    editSourceButton(for: field)
                }
            }
        }
    }

    /// "Default (On, from Collection “API”)": what an inheriting field gets and where from.
    private func inheritLabel<Value>(_ value: String, field: KeyPath<RequestSettings, Value?>) -> String {
        guard let source = inherited.source(of: field) else { return "Default (\(value))" }
        return "Inherit (\(value), from \(Self.describe(source)))"
    }

    @ViewBuilder
    private func editSourceButton<Value>(for field: KeyPath<RequestSettings, Value?>) -> some View {
        if settings[keyPath: field] == nil, let source = inherited.source(of: field), let onEditLevel {
            Button("Edit…") { onEditLevel(source.owner) }
                .buttonStyle(.link)
                .help("Edit the settings of \(Self.describe(source))")
        }
    }

    private func set<Value: Equatable>(_ field: WritableKeyPath<RequestSettings, Value?>, to value: Value?, actionName: String) {
        guard settings[keyPath: field] != value else { return }
        let old = settings
        settings[keyPath: field] = value
        let new = settings
        undoRegistrar?.register(actionName, undo: { settings = old }, redo: { settings = new })
    }

    // MARK: - Formatting

    private static func describe(_ level: RequestSettingsLevel) -> String {
        switch level.owner {
        case .workspace: "Workspace “\(level.name)”"
        case .collection: "Collection “\(level.name)”"
        case .folder: "Folder “\(level.name)”"
        case .request: "the request"
        case .globals: "Settings"
        }
    }

    private static func onOff(_ value: Bool) -> String { value ? "On" : "Off" }

    private static func seconds(_ value: TimeInterval) -> String {
        value.rounded() == value ? String(Int(value)) : String(value)
    }
}

/// A number typed into a field. It keeps the text as typed, writing each value that parses, and
/// shows a new value when one arrives from elsewhere, such as an undo.
struct SettingNumberField<Value: Hashable>: View {
    let title: String
    let value: Value
    let format: (Value) -> String
    let parse: (String) -> Value?
    let onChange: (Value) -> Void

    @State private var text = ""

    var body: some View {
        InsetTextField(title, text: $text, style: .filled)
            .onAppear { text = format(value) }
            .onChange(of: value) { _, newValue in
                if parse(text) != newValue { text = format(newValue) }
            }
            .onChange(of: text) { _, newText in
                if let parsed = parse(newText.trimmingCharacters(in: .whitespaces)), parsed != value {
                    onChange(parsed)
                }
            }
    }
}
