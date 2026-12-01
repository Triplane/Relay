import AppKit
import SwiftUI

/// Whose auth an editor edits and the variables its values resolve with, for auth that acts on
/// the resolved config from the editor, such as getting an OAuth 2 token.
struct AuthEditingContext {
    var owner: Level
    var variableLayers: [VariableResolver.Layer]
}

/// Edits an auth policy: inherit, no auth, or one of the auth types with its settings. Used for
/// requests, folders, collections, workspaces and globals.
///
/// Give it an `.id` for whatever it edits: it remembers each type's settings while open, so
/// switching type and back restores them, and that memory belongs to one owner.
struct AuthEditorView: View {
    @Binding var auth: AuthPolicy
    var inheritedAuth: EffectiveAuth?
    /// The inherit option's label; nil hides it (globals have nothing to inherit from).
    var inheritLabel: String? = "Inherit from Parent"
    var inheritanceContext: AuthInheritanceContext?
    var onEditInheritanceSource: ((Level) -> Void)?
    var editingContext: AuthEditingContext?

    @Environment(\.undoRegistrar) private var undoRegistrar

    /// Each type's settings as last set while this editor was open.
    @State private var lastConfigs: [AuthConfig.Kind: AuthConfig] = [:]

    private enum Selection: Hashable {
        case none
        case inherit
        case kind(AuthConfig.Kind)
        /// Auth from a newer Relay; shown but not selectable.
        case unsupported
    }

    private var selection: Selection {
        switch auth {
        case .inherit:
            return inheritLabel == nil ? .none : .inherit
        case .none:
            return .none
        case .custom(let config):
            if config.isUnsupported { return .unsupported }
            return config.kind.map(Selection.kind) ?? .none
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Spacer()
                Picker("Authentication", selection: selectionBinding) {
                    Label(" No Auth", systemImage: "lock.slash")
                        .tag(Selection.none)
                    if let inheritLabel {
                        Label(" " + inheritLabel, systemImage: "arrow.triangle.2.circlepath")
                            .tag(Selection.inherit)
                    }
                    ForEach(AuthConfig.Kind.menuGroups, id: \.self) { group in
                        Divider()
                        ForEach(group) { kind in
                            Label(" " + kind.displayName, systemImage: kind.systemImage)
                                .tag(Selection.kind(kind))
                        }
                    }
                    if selection == .unsupported {
                        Divider()
                        Label(" Unsupported Auth", systemImage: "questionmark.diamond")
                            .tag(Selection.unsupported)
                            .selectionDisabled()
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .frame(minWidth: 240)
                .accessibilityIdentifier("auth-type-picker")
                Spacer()
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)

            Divider()

            content
        }
    }

    private var selectionBinding: Binding<Selection> {
        Binding(
            get: { selection },
            set: { newSelection in
                guard newSelection != selection else { return }
                let oldAuth = auth
                if case .custom(let config) = oldAuth, let kind = config.kind {
                    lastConfigs[kind] = config
                }
                switch newSelection {
                case .none:
                    auth = .none
                case .inherit:
                    auth = inheritLabel == nil ? .none : .inherit
                case .kind(let kind):
                    auth = .custom(lastConfigs[kind] ?? kind.emptyConfig)
                case .unsupported:
                    return
                }
                let newAuth = auth
                undoRegistrar?.register("Change Auth", undo: {
                    self.auth = oldAuth
                }, redo: {
                    self.auth = newAuth
                })
            }
        )
    }

    @ViewBuilder
    private var content: some View {
        switch selection {
        case .inherit:
            VerticallyScrollableContent(padding: 12) {
                inheritContent
            }
        case .none:
            VerticallyScrollableContent(padding: 12) {
                EmptyStateView(
                    icon: "lock.slash",
                    title: "No Authentication",
                    subtitle: "Requests will be sent without any authentication."
                )
            }
        case .unsupported:
            VerticallyScrollableContent(padding: 12) {
                EmptyStateView(
                    icon: "questionmark.diamond",
                    title: "Unsupported Authentication",
                    subtitle: "Made in a newer version of Relay and not sent."
                )
            }
        case .kind:
            VerticallyScrollableContent(alignment: .topLeading, padding: 12) {
                form
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    @ViewBuilder
    private var inheritContent: some View {
        let effective = inheritedAuth ?? EffectiveAuth(auth: .none, source: .none)
        if let inheritanceContext {
            VStack(spacing: 20) {
                // An inherited OAuth 2 token is managed here too, resolved with this item's
                // variables, as a send from here would be.
                if case .oauth2(let oauth2) = effective.auth, let owner = effective.owner, let editingContext {
                    OAuth2TokenPanel(auth: oauth2, owner: owner, variableLayers: editingContext.variableLayers)
                        .frame(maxWidth: 410)
                        .padding(.top, 8)
                }
                AuthInheritancePathView(
                    effectiveAuth: effective,
                    context: inheritanceContext,
                    onEditSource: onEditInheritanceSource
                )
            }
        } else {
            EmptyStateView(
                icon: effective.isAuthenticated ? "lock.fill" : "lock.slash",
                title: effective.isAuthenticated ? "Inherited \(effective.auth.displayName)" : "No Inherited Authentication",
                subtitle: "Authentication is inherited from higher settings."
            )
        }
    }

    // MARK: - Forms

    @ViewBuilder
    private var form: some View {
        switch auth.customAuth {
        case .none, .unsupported:
            EmptyView()
        case .bearer:
            BearerAuthForm(token: Binding(
                get: { if case .custom(.bearer(let token)) = auth { token } else { "" } },
                set: { auth = .custom(.bearer(token: $0)) }
            ))
        case .basic:
            BasicAuthForm(
                username: Binding(
                    get: { if case .custom(.basic(let username, _)) = auth { username } else { "" } },
                    set: { username in
                        guard case .custom(.basic(_, let password)) = auth else { return }
                        auth = .custom(.basic(username: username, password: password))
                    }
                ),
                password: Binding(
                    get: { if case .custom(.basic(_, let password)) = auth { password } else { "" } },
                    set: { password in
                        guard case .custom(.basic(let username, _)) = auth else { return }
                        auth = .custom(.basic(username: username, password: password))
                    }
                )
            )
        case .apiKey(let apiKey):
            APIKeyAuthForm(auth: binding(for: apiKey))
        case .jwt(let jwt):
            JWTAuthForm(auth: binding(for: jwt))
        case .awsSigV4(let aws):
            AWSSigV4AuthForm(auth: binding(for: aws))
        case .oauth1(let oauth1):
            OAuth1AuthForm(auth: binding(for: oauth1))
        case .hawk(let hawk):
            HawkAuthForm(auth: binding(for: hawk))
        case .digest(let digest):
            DigestAuthForm(auth: binding(for: digest))
        case .ntlm(let ntlm):
            NTLMAuthForm(auth: binding(for: ntlm))
        case .oauth2(let oauth2):
            OAuth2AuthForm(auth: binding(for: oauth2), editingContext: editingContext)
        }
    }

    /// A binding to the current payload of `payload`'s type, which writes back into the policy.
    private func binding<Payload: AuthPayload>(for payload: Payload) -> Binding<Payload> {
        Binding(
            get: { auth.customAuth.payload as? Payload ?? payload },
            set: { auth = .custom($0.config) }
        )
    }
}
