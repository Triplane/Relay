import SwiftUI

/// Cookie manager used inside the Workspace Manager. Shows a workspace's cookie jar
/// grouped by domain, with a per-workspace toggle for automatic cookie handling.
/// All mutations route through `AppState` so undo/redo behaves like the Variables tab.
struct WorkspaceCookiesEditorView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.undoRegistrar) private var undoRegistrar
    @Environment(\.theme) private var theme

    let workspaceId: UUID

    @State private var editingCookie: StoredCookie?
    @State private var collapsedDomains: Set<String> = []

    private var jar: CookieJar {
        appState.cookieJar(for: workspaceId)
    }

    private var domains: [String] {
        Set(jar.cookies.map(\.domain)).sorted {
            $0.localizedCaseInsensitiveCompare($1) == .orderedAscending
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            controlBar
            Divider()
            if jar.cookies.isEmpty {
                emptyState
            } else {
                ScrollView {
                    VStack(spacing: 12) {
                        ForEach(domains, id: \.self) { domain in
                            domainCard(domain)
                        }
                    }
                    .padding(16)
                }
            }
        }
        .sheet(item: $editingCookie) { cookie in
            CookieDetailSheet(cookie: cookie) { updated in
                appState.upsertCookie(updated, in: workspaceId, undoWith: undoRegistrar)
                editingCookie = nil
            } onCancel: {
                editingCookie = nil
            }
        }
    }

    // MARK: - Control bar

    private var controlBar: some View {
        HStack(spacing: 12) {
            Toggle("Enable cookies", isOn: Binding(
                get: { jar.enabled },
                set: { appState.setCookieHandlingEnabled($0, for: workspaceId, undoWith: undoRegistrar) }
            ))
            .toggleStyle(.switch)
            .accessibilityIdentifier("workspace-cookies-toggle")

            Spacer()

            Button {
                appState.upsertCookie(StoredCookie(), in: workspaceId, undoWith: undoRegistrar)
            } label: {
                Label("Add Cookie", systemImage: "plus")
            }
            .accessibilityIdentifier("workspace-cookies-add")

            Button(role: .destructive) {
                appState.clearCookies(for: workspaceId, undoWith: undoRegistrar)
            } label: {
                Label("Clear All", systemImage: "trash")
            }
            .disabled(jar.cookies.isEmpty)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private var emptyState: some View {
        EmptyStateView(
            icon: "Cookie",
            usesSystemIcon: false,
            title: "No cookies yet",
            subtitle: jar.enabled
                ? "Cookies set by responses in this workspace will appear here."
                : "Turn on automatic cookies, or add one manually."
        )
    }

    // MARK: - Domain card

    private func domainCard(_ domain: String) -> some View {
        let cookies = jar.cookies
            .filter { $0.domain == domain }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        return DisclosureCard(isExpanded: expansionBinding(for: domain)) {
            HStack(spacing: 6) {
                Text(domain.isEmpty ? "(no domain)" : domain)
                    .font(.system(size: 13, weight: .semibold))
                Text("\(cookies.count)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(Capsule().fill(.quaternary))
            }
        } content: {
            VStack(spacing: 0) {
                ForEach(Array(cookies.enumerated()), id: \.element.id) { item in
                    cookieRow(item.element, isStriped: !item.offset.isMultiple(of: 2))
                }
            }
            .padding(.vertical, 4)
        }
    }

    private func cookieRow(_ cookie: StoredCookie, isStriped: Bool) -> some View {
        HStack(spacing: 8) {
            InsetTextField("Name", text: fieldBinding(cookie, \.name))

            InsetTextField("Value", text: fieldBinding(cookie, \.value))

            if cookie.isExpired {
                Text("Expired")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 3)
                    .padding(.vertical, 2)
                    .frame(width: 50, alignment: .center)
                    .background(Color.orange.opacity(0.1))
                    .overlay(
                        RoundedRectangle(cornerRadius: 4)
                            .stroke(Color.orange.opacity(0.3), lineWidth: 3)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 4))
            }

            Button {
                editingCookie = currentCookie(cookie.id) ?? cookie
            } label: {
                Image(systemName: "slider.horizontal.3")
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(SubtleIconButtonStyle())
            .help("Edit cookie attributes")

            Button {
                appState.deleteCookie(cookie.id, in: workspaceId, undoWith: undoRegistrar)
            } label: {
                Image(systemName: "minus.circle")
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(SubtleIconButtonStyle())
        }
        .padding(.vertical, 2)
        .padding(.horizontal, 8)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(isStriped ? theme.cardStripe : Color.clear)
        )
    }

    // MARK: - Bindings

    private func currentCookie(_ id: UUID) -> StoredCookie? {
        appState.cookieJars[workspaceId]?.cookies.first { $0.id == id }
    }

    private func fieldBinding(_ cookie: StoredCookie, _ keyPath: WritableKeyPath<StoredCookie, String>) -> Binding<String> {
        Binding(
            get: { currentCookie(cookie.id)?[keyPath: keyPath] ?? cookie[keyPath: keyPath] },
            set: { newValue in
                var updated = currentCookie(cookie.id) ?? cookie
                updated[keyPath: keyPath] = newValue
                appState.upsertCookie(updated, in: workspaceId, undoWith: undoRegistrar)
            }
        )
    }

    private func expansionBinding(for domain: String) -> Binding<Bool> {
        Binding(
            get: { !collapsedDomains.contains(domain) },
            set: { expanded in
                if expanded { collapsedDomains.remove(domain) } else { collapsedDomains.insert(domain) }
            }
        )
    }
}

// MARK: - Cookie attribute editor

private struct CookieDetailSheet: View {
    @State private var draft: StoredCookie
    @State private var hasExpiry: Bool
    let onSave: (StoredCookie) -> Void
    let onCancel: () -> Void

    init(cookie: StoredCookie, onSave: @escaping (StoredCookie) -> Void, onCancel: @escaping () -> Void) {
        _draft = State(initialValue: cookie)
        _hasExpiry = State(initialValue: cookie.expires != nil)
        self.onSave = onSave
        self.onCancel = onCancel
    }

    private let sameSiteOptions = ["None", "Lax", "Strict"]

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section("Identity") {
                    TextField("Domain", text: $draft.domain, prompt: Text("example.com"))
                    TextField("Path", text: $draft.path, prompt: Text("/"))
                    TextField("Name", text: $draft.name)
                    TextField("Value", text: $draft.value)
                }

                Section("Expiry") {
                    Toggle("Has expiry date", isOn: $hasExpiry)
                    if hasExpiry {
                        DatePicker("Expires", selection: Binding(
                            get: { draft.expires ?? Date().addingTimeInterval(86_400) },
                            set: { draft.expires = $0 }
                        ))
                    } else {
                        Text("Session cookie")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Section("Attributes") {
                    Toggle("Secure (HTTPS only)", isOn: $draft.isSecure)
                    Toggle("HTTP only", isOn: $draft.isHTTPOnly)
                    Toggle("Host-only (no Domain attribute)", isOn: $draft.hostOnly)
                    Picker("SameSite", selection: Binding(
                        get: { draft.sameSite ?? "None" },
                        set: { draft.sameSite = $0 == "None" ? nil : $0 }
                    )) {
                        ForEach(sameSiteOptions, id: \.self) { Text($0).tag($0) }
                    }
                }
            }
            .formStyle(.grouped)

            Divider()

            HStack {
                Button("Cancel", role: .cancel) { onCancel() }
                Spacer()
                Button("Save") {
                    var result = draft
                    if !hasExpiry { result.expires = nil }
                    if result.path.trimmingCharacters(in: .whitespaces).isEmpty { result.path = "/" }
                    // Stored as a captured cookie would be, so a later Set-Cookie for it merges.
                    result.domain = result.normalizedDomain
                    onSave(result)
                }
                .buttonStyle(.borderedProminent)
                .disabled(draft.name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding(12)
        }
        .frame(width: 420, height: 520)
    }
}
