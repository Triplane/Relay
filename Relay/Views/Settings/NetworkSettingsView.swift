import SwiftUI

/// Settings → Network: the proxy every request goes through unless its settings connect directly,
/// and the redirect and certificate defaults for requests whose workspace, collection, folders and
/// own settings leave them to inherit (`RequestSettings`).
struct NetworkSettingsView: View {
    @Environment(AppState.self) private var appState
    @AppStorage(ProxyPreferences.modeKey) private var proxyMode = ProxyPreferences.Mode.system
    @AppStorage(ProxyPreferences.kindKey) private var proxyKind = ProxyServer.Kind.http
    @AppStorage(ProxyPreferences.hostKey) private var proxyHost = ""
    @AppStorage(ProxyPreferences.portKey) private var proxyPort = ProxyPreferences.fallbackPort
    @AppStorage(ProxyPreferences.usernameKey) private var proxyUsername = ""
    @AppStorage(ProxyPreferences.bypassKey) private var proxyBypass = ""
    @State private var proxyPassword = ""
    @State private var passwordError: String?
    @AppStorage(NetworkPreferences.followsRedirectsKey) private var followsRedirects = true
    @AppStorage(NetworkPreferences.maximumRedirectsKey) private var maximumRedirects = NetworkPreferences.fallbackMaximumRedirects
    @AppStorage(NetworkPreferences.followsOriginalMethodKey) private var followsOriginalMethod = false
    @AppStorage(NetworkPreferences.keepsAuthorizationAcrossOriginsKey) private var keepsAuthorizationAcrossOrigins = false
    @AppStorage(NetworkPreferences.verifiesCertificatesKey) private var verifiesCertificates = true

    var body: some View {
        Form {
            proxySection

            Section {
                Toggle("Follow Redirects", isOn: $followsRedirects)
                    .accessibilityIdentifier("settings.network.followRedirects")

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Maximum Redirects")
                    }
                    Spacer()
                    TextField("", value: $maximumRedirects, format: .number)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 180)
                        .onChange(of: maximumRedirects) { _, newValue in
                            let clamped = RequestSettings.clampedMaximumRedirects(newValue)
                            if clamped != newValue { maximumRedirects = clamped }
                        }
                        .accessibilityIdentifier("settings.network.maximumRedirects")
                }
                .disabled(!followsRedirects)

                settingToggle(
                    "Follow Original Method",
                    caption: "Repeat the method and body after a 301 or 302 instead of switching to GET.",
                    isOn: $followsOriginalMethod
                )
                .disabled(!followsRedirects)

                settingToggle(
                    "Keep Authorization Across Origins",
                    caption: "Send the Authorization header when a redirect leads to another host, scheme or port.",
                    isOn: $keepsAuthorizationAcrossOrigins
                )
                .disabled(!followsRedirects)
            } header: {
                Text("Redirects")
            }

            Section {
                settingToggle(
                    "Verify Certificates",
                    caption: verifiesCertificates
                        ? "Requests fail when the server's TLS certificate isn't trusted."
                        : "Untrusted certificates are accepted.",
                    isOn: $verifiesCertificates
                )
                .accessibilityIdentifier("settings.network.verifyCertificates")
            } header: {
                Text("Certificates")
            }
        }
        .formStyle(.grouped)
        .onAppear {
            proxyPassword = appState.environment.proxyPasswords.load() ?? ""
        }
    }

    @ViewBuilder
    private var proxySection: some View {
        Section {
            Picker(selection: $proxyMode) {
                Text("System Settings").tag(ProxyPreferences.Mode.system)
                Text("No Proxy").tag(ProxyPreferences.Mode.none)
                Text("Custom").tag(ProxyPreferences.Mode.custom)
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Proxy")
                    Text(modeCaption)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .accessibilityIdentifier("settings.network.proxyMode")

            if proxyMode == .custom {
                Picker("Type", selection: $proxyKind) {
                    ForEach(ProxyServer.Kind.allCases) { kind in
                        Text(kind.displayName).tag(kind)
                    }
                }
                .accessibilityIdentifier("settings.network.proxyKind")

                HStack {
                    Text("Server")
                    Spacer()
                    TextField("", text: $proxyHost, prompt: Text("proxy.example.com"))
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 220)
                        .accessibilityIdentifier("settings.network.proxyHost")
                    Text(":")
                        .foregroundStyle(.secondary)
                    TextField("", value: $proxyPort, format: .number.grouping(.never))
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 70)
                        .onChange(of: proxyPort) { _, newValue in
                            let range = ProxyServer.validPorts
                            let clamped = min(max(newValue, range.lowerBound), range.upperBound)
                            if clamped != newValue { proxyPort = clamped }
                        }
                        .accessibilityIdentifier("settings.network.proxyPort")
                }

                HStack {
                    Text("Username")
                    Spacer()
                    TextField("", text: $proxyUsername, prompt: Text("Optional"))
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 300)
                        .accessibilityIdentifier("settings.network.proxyUsername")
                }

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Password")
                        Text(passwordError ?? "Kept in your keychain.")
                            .font(.caption)
                            .foregroundStyle(passwordError == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(.red))
                    }
                    Spacer()
                    SecureField("", text: $proxyPassword)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 300)
                        .disabled(proxyUsername.isEmpty)
                        .onChange(of: proxyPassword) { _, newValue in
                            do {
                                try appState.environment.proxyPasswords.save(newValue)
                                passwordError = nil
                            } catch {
                                passwordError = error.localizedDescription
                            }
                        }
                        .accessibilityIdentifier("settings.network.proxyPassword")
                }

                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Bypass Proxy For")
                        Text("Separate hosts with commas.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    TextField("", text: $proxyBypass, prompt: Text("localhost, *.internal.example.com"), axis: .vertical)
                        .textFieldStyle(.roundedBorder)
                        .lineLimit(1...4)
                        .frame(width: 300)
                        .accessibilityIdentifier("settings.network.proxyBypass")
                }
            }
        } header: {
            Text("Proxy")
        }
    }

    private var modeCaption: String {
        switch proxyMode {
        case .system: "Uses the proxy in System Settings → Network, including automatic configuration."
        case .none: "Every request connects directly, even when System Settings sets a proxy."
        case .custom: "Every request goes through this proxy."
        }
    }

    private func settingToggle(_ title: String, caption: String, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(caption)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
