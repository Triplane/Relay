import SwiftUI

/// The Workspace Manager's Settings tab for Globals: the defaults under every workspace, collection,
/// folder and request — timeouts, redirects, certificate verification and the proxy. They're the
/// same preferences Settings → Requests and Settings → Network edit, shown here in the form the
/// workspaces' Settings tabs use. Like those panes, changes aren't undoable.
struct GlobalSettingsEditorView: View {
    @Environment(AppState.self) private var appState

    @AppStorage(RequestPreferences.defaultTimeoutKey) private var defaultTimeout = RequestPreferences.fallbackTimeout
    @AppStorage(RequestPreferences.streamingTimeoutKey) private var streamingTimeout = RequestPreferences.fallbackStreamingTimeout
    @AppStorage(ScriptPreferences.timeoutKey) private var scriptTimeout = ScriptPreferences.fallbackTimeout
    @AppStorage(NetworkPreferences.followsRedirectsKey) private var followsRedirects = true
    @AppStorage(NetworkPreferences.maximumRedirectsKey) private var maximumRedirects = NetworkPreferences.fallbackMaximumRedirects
    @AppStorage(NetworkPreferences.followsOriginalMethodKey) private var followsOriginalMethod = false
    @AppStorage(NetworkPreferences.keepsAuthorizationAcrossOriginsKey) private var keepsAuthorizationAcrossOrigins = false
    @AppStorage(NetworkPreferences.verifiesCertificatesKey) private var verifiesCertificates = true
    @AppStorage(ProxyPreferences.modeKey) private var proxyMode = ProxyPreferences.Mode.system
    @AppStorage(ProxyPreferences.kindKey) private var proxyKind = ProxyServer.Kind.http
    @AppStorage(ProxyPreferences.hostKey) private var proxyHost = ""
    @AppStorage(ProxyPreferences.portKey) private var proxyPort = ProxyPreferences.fallbackPort
    @AppStorage(ProxyPreferences.usernameKey) private var proxyUsername = ""
    @AppStorage(ProxyPreferences.bypassKey) private var proxyBypass = ""
    @State private var proxyPassword = ""
    @State private var passwordError: String?
    @State private var isConfirmingReset = false

    var body: some View {
        VerticallyScrollableContent(alignment: .topLeading, padding: 12) {
            VStack(alignment: .leading, spacing: 12) {

                AuthFormCard(title: "Timeouts", dividesRows: true) {
                    secondsField(
                        title: "Request Timeout",
                        value: $defaultTimeout,
                        range: RequestPreferences.validTimeouts,
                        note: "How long to wait for the server before the request fails.",
                        identifier: "global-settings-timeout"
                    )
                    secondsField(
                        title: "Streaming Idle Timeout",
                        value: $streamingTimeout,
                        range: RequestPreferences.validStreamingTimeouts,
                        note: "How long an event stream can go without sending anything before it ends.",
                        identifier: "global-settings-streaming-timeout"
                    )
                    secondsField(
                        title: "Script Timeout",
                        value: $scriptTimeout,
                        range: ScriptPreferences.validTimeouts,
                        note: "The longest a script phase can run, including timers and requests it sends.",
                        identifier: "global-settings-script-timeout"
                    )
                }

                AuthFormCard(title: "Redirects") {
                    onOffField(title: "Follow Redirects", isOn: $followsRedirects, identifier: "global-settings-follow-redirects")
                    Group {
                        AuthFormField(title: "Maximum Redirects", note: "The request will automatically fail after max redirects is reached.") {
                            HStack(spacing: 8) {
                                SettingNumberField(
                                    title: "Maximum Redirects",
                                    value: maximumRedirects,
                                    format: { String($0) },
                                    parse: { Int($0).flatMap { RequestSettings.validMaximumRedirects.contains($0) ? $0 : nil } },
                                    onChange: { maximumRedirects = $0 }
                                )
                                .frame(width: 90)
                                .accessibilityIdentifier("global-settings-maximum-redirects")
                                Text("redirects")
                                    .foregroundStyle(.secondary)
                            }
                        }
                        onOffField(
                            title: "Follow Original Method",
                            isOn: $followsOriginalMethod,
                            note: "Repeat the method and body after a 301 or 302 instead of switching to GET",
                            identifier: "global-settings-original-method"
                        )
                        onOffField(
                            title: "Keep Authorization Across Origins",
                            isOn: $keepsAuthorizationAcrossOrigins,
                            note: "Send the Authorization header when a redirect leads to another host, scheme or port.",
                            identifier: "global-settings-keep-authorization"
                        )
                    }
                    .disabled(!followsRedirects)
                }

                AuthFormCard(title: "Connection") {
                    onOffField(
                        title: "Verify Certificates",
                        isOn: $verifiesCertificates,
                        note: verifiesCertificates
                            ? "Fail the request when the server's TLS certificate isn't trusted."
                            : "Untrusted certificates are accepted.",
                        identifier: "global-settings-verify-certificates"
                    )
                }

                proxyCard

                Button("Reset to Defaults…") {
                    isConfirmingReset = true
                }
                .buttonStyle(.beveled)
                .accessibilityIdentifier("global-settings-reset-button")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear {
            proxyPassword = appState.environment.proxyPasswords.load() ?? ""
        }
        .alert("Reset Settings to Defaults?", isPresented: $isConfirmingReset) {
            Button("Reset", role: .destructive) { resetToDefaults() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("These settings return to their defaults. This can't be undone.")
        }
        .accessibilityIdentifier("global-settings")
    }

    // MARK: - Proxy

    private var proxyCard: some View {
        AuthFormCard(title: "Proxy") {
            AuthFormField(title: "Proxy", note: modeNote) {
                BorderlessSelect(
                    selection: $proxyMode,
                    options: ProxyPreferences.Mode.allCases,
                    accessibilityLabel: "Proxy",
                    style: .filled,
                    sizesToWidestOption: true
                ) { mode in
                    switch mode {
                    case .system: "System Settings"
                    case .none: "No Proxy"
                    case .custom: "Custom"
                    }
                }
                .fixedSize()
                .accessibilityIdentifier("global-settings-proxy-mode")
            }

            if proxyMode == .custom {
                AuthFormField(title: "Type") {
                    BorderlessSelect(
                        selection: $proxyKind,
                        options: ProxyServer.Kind.allCases,
                        accessibilityLabel: "Proxy Type",
                        style: .filled,
                        sizesToWidestOption: true
                    ) { $0.displayName }
                    .fixedSize()
                    .accessibilityIdentifier("global-settings-proxy-kind")
                }

                AuthFormField(title: "Server") {
                    HStack(spacing: 8) {
                        InsetTextField("Server", text: $proxyHost, prompt: "proxy.example.com", style: .filled)
                            .accessibilityIdentifier("global-settings-proxy-host")
                        Text(":")
                            .foregroundStyle(.secondary)
                        SettingNumberField(
                            title: "Port",
                            value: proxyPort,
                            format: { String($0) },
                            parse: { Int($0).flatMap { ProxyServer.validPorts.contains($0) ? $0 : nil } },
                            onChange: { proxyPort = $0 }
                        )
                        .frame(width: 80)
                        .accessibilityIdentifier("global-settings-proxy-port")
                    }
                }

                AuthFormField(title: "Username") {
                    InsetTextField("Username", text: $proxyUsername, prompt: "Optional", style: .filled)
                        .accessibilityIdentifier("global-settings-proxy-username")
                }

                AuthFormField(title: "Password", note: passwordError ?? "Kept in your keychain.") {
                    InsetTextField("Password", text: passwordBinding, style: .filled, masking: .revealOnHover)
                        .disabled(proxyUsername.isEmpty)
                        .accessibilityIdentifier("global-settings-proxy-password")
                }

                AuthFormField(title: "Bypass Proxy For", note: "Separate hosts with commas.") {
                    InsetTextField("Bypass Proxy For", text: $proxyBypass, prompt: "localhost, *.internal.example.com", style: .filled)
                        .accessibilityIdentifier("global-settings-proxy-bypass")
                }
            }
        }
    }

    private var modeNote: String {
        switch proxyMode {
        case .system: "Uses the proxy in System Settings → Network, including automatic configuration."
        case .none: "Every request connects directly, even when System Settings sets a proxy."
        case .custom: "Every request goes through this proxy."
        }
    }

    /// The proxy password, saved to the keychain as it's typed.
    private var passwordBinding: Binding<String> {
        Binding(
            get: { proxyPassword },
            set: { newValue in
                proxyPassword = newValue
                do {
                    try appState.environment.proxyPasswords.save(newValue)
                    passwordError = nil
                } catch {
                    passwordError = error.localizedDescription
                }
            }
        )
    }

    // MARK: - Reset

    /// The `UserDefaults` keys this page edits. Removing them puts each back to its default.
    private static let preferenceKeys = [
        RequestPreferences.defaultTimeoutKey,
        RequestPreferences.streamingTimeoutKey,
        ScriptPreferences.timeoutKey,
        NetworkPreferences.followsRedirectsKey,
        NetworkPreferences.maximumRedirectsKey,
        NetworkPreferences.followsOriginalMethodKey,
        NetworkPreferences.keepsAuthorizationAcrossOriginsKey,
        NetworkPreferences.verifiesCertificatesKey,
        ProxyPreferences.modeKey,
        ProxyPreferences.kindKey,
        ProxyPreferences.hostKey,
        ProxyPreferences.portKey,
        ProxyPreferences.usernameKey,
        ProxyPreferences.bypassKey,
    ]

    private func resetToDefaults() {
        for key in Self.preferenceKeys {
            UserDefaults.standard.removeObject(forKey: key)
        }
        // Saving an empty password deletes the keychain item.
        passwordBinding.wrappedValue = ""
    }

    // MARK: - Fields

    private func onOffField(title: String, isOn: Binding<Bool>, note: String? = nil, identifier: String) -> some View {
        AuthFormField(title: title, note: note) {
            BorderlessSelect(
                selection: isOn,
                options: [true, false],
                accessibilityLabel: title,
                style: .filled,
                sizesToWidestOption: true
            ) { $0 ? "On" : "Off" }
            .fixedSize()
            .accessibilityIdentifier(identifier)
        }
    }

    private func secondsField(
        title: String,
        value: Binding<TimeInterval>,
        range: ClosedRange<TimeInterval>,
        note: String,
        identifier: String
    ) -> some View {
        AuthFormRow(title: title, note: note) {
            SettingNumberField(
                title: title,
                value: value.wrappedValue,
                format: { $0.rounded() == $0 ? String(Int($0)) : String($0) },
                parse: { Double($0).flatMap { $0.isFinite && range.contains($0) ? $0 : nil } },
                onChange: { value.wrappedValue = $0 }
            )
            .frame(width: 90)
            .accessibilityIdentifier(identifier)
            Text("seconds")
                .foregroundStyle(.secondary)
        }
    }
}
