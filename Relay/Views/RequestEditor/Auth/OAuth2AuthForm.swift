import SwiftUI
import WebKit

struct OAuth2AuthForm: View {
    @Binding var auth: OAuth2Auth
    var editingContext: AuthEditingContext?

    @State private var showsAdvanced = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let editingContext {
                OAuth2TokenPanel(auth: auth, owner: editingContext.owner, variableLayers: editingContext.variableLayers)
            }

            AuthFormCard(title: "Grant") {
                AuthOptionPicker(
                    title: "Grant Type",
                    selection: $auth.grantType,
                    options: OAuth2Auth.GrantType.allCases,
                    label: \.displayName
                )
                if auth.grantType == .authorizationCode {
                    AuthTextField(title: "Authorization URL", text: $auth.authorizationURL, prompt: "https://auth.example.com/authorize")
                }
                AuthTextField(title: "Token URL", text: $auth.tokenURL, prompt: "https://auth.example.com/token")
                if auth.grantType == .authorizationCode {
                    AuthTextField(
                        title: "Redirect URI",
                        text: $auth.redirectURI,
                        prompt: "https://localhost/callback",
                        note: "Must match the provider's registered URI."
                    )
                }
                AuthTextField(title: "Client ID", text: $auth.clientId, prompt: "Client ID")
                AuthSecretField(
                    title: "Client Secret",
                    text: $auth.clientSecret,
                    prompt: auth.grantType == .authorizationCode ? "Optional for public clients" : "Client secret"
                )
                AuthTextField(title: "Scope", text: $auth.scope, prompt: "Space-separated, optional")
                if auth.grantType == .authorizationCode {
                    AuthToggle(title: "Use PKCE", isOn: $auth.usesPKCE, note: "Recommended for every client, and required for most public ones.")
                }
            }

            AuthFormCard(title: "Sending") {
                AuthRadioPicker(
                    title: "Send Token In",
                    selection: $auth.placement,
                    options: OAuth2Auth.Placement.allCases,
                    label: { $0 == .header ? "Header" : "Query Parameter" }
                )
                switch auth.placement {
                case .header:
                    AuthTextField(title: "Header Prefix", text: $auth.headerPrefix, prompt: "Bearer")
                case .query:
                    AuthTextField(title: "Parameter Name", text: $auth.queryParamName, prompt: "access_token")
                }
                AuthToggle(title: "Refresh expired tokens before sending", isOn: $auth.refreshesAutomatically)
                if auth.grantType == .clientCredentials {
                    AuthToggle(title: "Get a token before sending when there's none", isOn: $auth.fetchesAutomatically)
                }
            }

            DisclosureCard(isExpanded: $showsAdvanced) {
                Text("Advanced")
            } content: {
                VStack(alignment: .leading, spacing: 12) {
                    AuthOptionPicker(
                        title: "Client Authentication",
                        selection: $auth.clientAuthentication,
                        options: OAuth2Auth.ClientAuthentication.allCases,
                        label: { $0 == .basicHeader ? "Basic Auth Header" : "In the Request Body" }
                    )
                    if auth.grantType == .authorizationCode, auth.usesPKCE {
                        AuthOptionPicker(title: "Code Challenge Method", selection: $auth.pkceMethod, options: OAuth2Auth.PKCEMethod.allCases, label: \.rawValue)
                    }
                    AuthTextField(title: "Refresh URL", text: $auth.refreshURL, prompt: "The token URL")
                    AuthTextField(title: "Audience", text: $auth.audience, prompt: "Optional")
                    AuthTextField(title: "Resource", text: $auth.resource, prompt: "Optional")
                    if auth.grantType == .authorizationCode {
                        AuthTextField(title: "State", text: $auth.state, prompt: "Generated for each sign-in")
                        AuthKeyValueField(title: "Extra Authorization Parameters", pairs: $auth.authorizationParams)
                    }
                    AuthKeyValueField(title: "Extra Token Request Parameters", pairs: $auth.tokenParams)
                    AuthToggle(title: "Send the ID token instead of the access token", isOn: $auth.sendsIDToken)
                }
                .padding(.top, 8)
                .padding(.bottom, 16)
                .padding(.horizontal, 16)
            }
        }
    }
}

// MARK: - Token Panel

/// The token an OAuth 2 config has, with buttons to get, refresh, copy and clear it.
struct OAuth2TokenPanel: View {
    let auth: OAuth2Auth
    let owner: Level
    let variableLayers: [VariableResolver.Layer]

    @Environment(AppState.self) private var appState
    @State private var isWorking = false
    @State private var errorMessage: String?
    @State private var authorization: OAuth2Authorization?

    private var resolved: OAuth2Auth { appState.resolvedOAuth2(auth, layers: variableLayers) }
    private var token: OAuth2Token? { appState.storedOAuth2Token(for: resolved, owner: owner) }

    var body: some View {
        AuthFormCard(title: "Access Token") {
            TimelineView(.periodic(from: .now, by: 30)) { context in
                headerStatus(at: context.date)
            }
            .padding(.trailing, 4)
        } content: {
            TimelineView(.periodic(from: .now, by: 30)) { context in
                status(at: context.date)
            }
            .padding(.leading, authFormTextInset)

            HStack(spacing: 8) {
                Button("Get New Access Token", action: getToken)
                    .buttonStyle(.beveledProminent)
                    .disabled(isWorking)
                    .accessibilityIdentifier("oauth2-get-token")
                if let refreshToken = token?.refreshToken {
                    Button("Refresh") { refresh(refreshToken) }
                        .buttonStyle(.beveled)
                        .disabled(isWorking)
                }
                if token != nil {
                    Button("Clear") {
                        errorMessage = nil
                        appState.clearOAuth2Token(for: resolved, owner: owner)
                    }
                    .buttonStyle(.beveled)
                    .disabled(isWorking)
                }
                if isWorking {
                    ProgressView().controlSize(.small)
                }
            }
        }
        .sheet(item: $authorization) { authorization in
            OAuth2AuthorizationSheet(authorization: authorization) { outcome in
                self.authorization = nil
                switch outcome {
                case .code(let code):
                    run { try await appState.exchangeOAuth2Code(code, codeVerifier: authorization.codeVerifier, for: authorization.auth, owner: owner) }
                case .failure(let message):
                    errorMessage = message
                case nil:
                    break
                }
            }
            .systemTheme()
        }
    }

    /// The expiry and a status symbol, at the header's trailing edge. They're sized at their ideal
    /// width but given a 1pt height, centred on the title, so whether they show, and which symbol
    /// it is, never changes the header's height.
    private func headerStatus(at now: Date) -> some View {
        HStack(spacing: 6) {
            if let token {
                Text(expiry(of: token, at: now))
                    .foregroundStyle(.secondary)
                    .help(token.expiresAt?.formatted(date: .abbreviated, time: .shortened) ?? "")
            }
            Group {
                if errorMessage != nil {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                } else if let token {
                    let isUsable = token.isUsable(at: now, margin: 0)
                    Image(systemName: isUsable ? "checkmark.seal.fill" : "clock.badge.exclamationmark")
                        .foregroundStyle(isUsable ? .green : .orange)
                        .help(isUsable ? "Valid" : "Expired")
                }
            }
        }
        .lineLimit(1)
        .fixedSize()
        .frame(height: 1)
    }

    /// The token's rows are always laid out, empty and invisible while there's no token, so the
    /// card keeps its height as a token comes and goes and the form below doesn't move. Without a
    /// token, its message is centred over them.
    private func status(at now: Date) -> some View {
        let value = token?.value(for: auth)
        return ZStack(alignment: .leading) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text(value.map(masked) ?? "–")
                        .font(.system(.callout, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    CopyIconButton(label: "Copy Token") { value ?? "" }
                        .disabled(value == nil)
                }
                // Two lines of space, with the scope, or an error, drawn over them: text that wraps
                // measures a point taller than `lineLimit(2, reservesSpace: true)` reserves.
                Text(verbatim: "–\n–")
                    .hidden()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .overlay(alignment: .topLeading) {
                        if let errorMessage, token != nil {
                            Text(errorMessage)
                                .foregroundStyle(.red)
                                .lineLimit(2)
                                .truncationMode(.tail)
                                .help(errorMessage)
                                .textSelection(.enabled)
                        } else if let scope = token?.scope, !scope.isEmpty {
                            Text("Scope: \(scope)")
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                    }
                    .font(.caption)
            }
            .opacity(token == nil ? 0 : 1)
            .accessibilityHidden(token == nil)

            if token == nil {
                Group {
                    if let errorMessage {
                        Text(errorMessage)
                            .foregroundStyle(.red)
                            .help(errorMessage)
                            .textSelection(.enabled)
                    } else {
                        Text(auth.grantType == .clientCredentials && auth.fetchesAutomatically
                             ? "No token yet. One is fetched when you send a request."
                             : "No token yet.")
                            .foregroundStyle(.secondary)
                    }
                }
                .lineLimit(2)
                .truncationMode(.tail)
            }
        }
    }

    private func expiry(of token: OAuth2Token, at now: Date) -> String {
        guard let expiresAt = token.expiresAt else { return "No expiry given" }
        let relative = expiresAt.formatted(.relative(presentation: .named))
        return expiresAt > now ? "Expires \(relative)" : "Expired \(relative)"
    }

    private func masked(_ value: String) -> String {
        guard value.count > 12 else { return String(repeating: "•", count: value.count) }
        return "\(value.prefix(6))…\(value.suffix(4))"
    }

    private func getToken() {
        errorMessage = nil
        let resolved = resolved
        switch resolved.grantType {
        case .clientCredentials:
            run { try await appState.fetchOAuth2Token(resolved, owner: owner) }
        case .authorizationCode:
            do {
                authorization = try OAuth2Authorization(auth: resolved, randomBytes: appState.environment.authSigning.randomBytes)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func refresh(_ refreshToken: String) {
        errorMessage = nil
        let resolved = resolved
        run { try await appState.refreshOAuth2Token(resolved, owner: owner, refreshToken: refreshToken) }
    }

    private func run(_ operation: @escaping () async throws -> OAuth2Token) {
        isWorking = true
        Task {
            do {
                _ = try await operation()
            } catch {
                errorMessage = error.localizedDescription
            }
            isWorking = false
        }
    }
}

// MARK: - Authorization

/// One sign-in: the URL to open, and the state and PKCE verifier to check the result against.
struct OAuth2Authorization: Identifiable {
    let id = UUID()
    let auth: OAuth2Auth
    let url: URL
    let state: String
    let codeVerifier: String?

    init(auth: OAuth2Auth, randomBytes: (Int) -> Data) throws {
        guard !auth.redirectURI.trimmingCharacters(in: .whitespaces).isEmpty else {
            throw AuthError("Set the redirect URI registered with the provider before signing in.")
        }
        let state = auth.state.isEmpty ? randomBytes(16).base64URLEncodedString() : auth.state
        let verifier = auth.usesPKCE ? PKCE.makeVerifier(randomBytes: randomBytes) : nil
        self.auth = auth
        self.state = state
        self.codeVerifier = verifier
        self.url = try OAuth2Client.authorizationURL(
            for: auth,
            state: state,
            codeChallenge: verifier.map { PKCE.challenge(for: $0, method: auth.pkceMethod) }
        )
    }
}

/// Signs in to the authorization server in an embedded browser and catches its redirect.
struct OAuth2AuthorizationSheet: View {
    let authorization: OAuth2Authorization
    /// The redirect's outcome, or nil when the user cancels.
    let onFinish: (OAuth2Redirect.Outcome?) -> Void

    @State private var pageTitle = ""
    @State private var isLoading = true
    @State private var loadError: String?

    /// Sign-ins share one browser store, so a provider session lasts between token requests.
    static let dataStore = WKWebsiteDataStore(forIdentifier: UUID(uuidString: "6A2E0C79-3D7C-4C55-9B0B-1E0E3A5A0A21")!)

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "lock.fill")
                    .foregroundStyle(.secondary)
                Text(authorization.url.host() ?? "")
                    .font(.headline)
                if !pageTitle.isEmpty {
                    Text(pageTitle)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                if isLoading {
                    ProgressView().controlSize(.small)
                }
                Menu {
                    Button("Clear Browser Session") {
                        Self.dataStore.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast) {}
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("Sign-ins stay signed in between token requests. Clear the session to sign in as someone else.")
                Button("Cancel") { onFinish(nil) }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(12)

            Divider()

            if let loadError {
                EmptyStateView(icon: "exclamationmark.triangle", title: "Couldn't Load the Sign-In Page", subtitle: loadError)
            } else {
                OAuth2WebView(
                    url: authorization.url,
                    redirectURI: authorization.auth.redirectURI,
                    onRedirect: { url in onFinish(OAuth2Redirect.outcome(of: url, expectedState: authorization.state)) },
                    onTitle: { pageTitle = $0 },
                    onLoading: { isLoading = $0 },
                    onError: { loadError = $0 }
                )
            }
        }
        .frame(minWidth: 520, idealWidth: 620, minHeight: 600, idealHeight: 720)
    }
}

/// A web view that cancels any navigation to the redirect URI and reports it instead. Server
/// redirects and custom schemes both pass through the navigation policy, so this sees them before
/// they load (or fail to).
private struct OAuth2WebView: NSViewRepresentable {
    let url: URL
    let redirectURI: String
    let onRedirect: (URL) -> Void
    let onTitle: (String) -> Void
    let onLoading: (Bool) -> Void
    let onError: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = OAuth2AuthorizationSheet.dataStore
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        context.coordinator.titleObservation = webView.observe(\.title) { webView, _ in
            Task { @MainActor in context.coordinator.parent.onTitle(webView.title ?? "") }
        }
        webView.load(URLRequest(url: url))
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        context.coordinator.parent = self
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var parent: OAuth2WebView
        var titleObservation: NSKeyValueObservation?
        private var finished = false

        init(_ parent: OAuth2WebView) {
            self.parent = parent
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard let url = navigationAction.request.url, OAuth2Redirect.matches(url, redirectURI: parent.redirectURI) else {
                return .allow
            }
            if !finished {
                finished = true
                parent.onRedirect(url)
            }
            return .cancel
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            parent.onLoading(true)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            parent.onLoading(false)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            parent.onLoading(false)
            guard !finished, (error as NSError).code != NSURLErrorCancelled, (error as NSError).code != 102 else { return }
            parent.onError(error.localizedDescription)
        }
    }
}
