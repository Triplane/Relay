import SwiftUI
import UniformTypeIdentifiers

/// The Workspace Manager's Certificates tab, for globals or a workspace: client certificates
/// (PKCS#12) presented to the hosts they're for, and CA certificates trusted for them on top of the
/// system's roots. A workspace's are used before the globals'. Edits are undo steps.
struct WorkspaceCertificatesEditorView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.undoRegistrar) private var undoRegistrar

    let scope: CertificateScope

    @State private var editingClient: ClientCertificateDraft?
    @State private var editingTrusted: TrustedCertificate?
    @State private var isImportingTrusted = false
    @State private var importError: String?

    private var certificates: CertificateSettings {
        appState.certificates(of: scope) ?? CertificateSettings()
    }

    var body: some View {
        VStack(spacing: 0) {
            controlBar
            Divider()
            if certificates.isEmpty {
                EmptyStateView(
                    icon: "checkmark.seal",
                    title: "No Certificates",
                    subtitle: "Add a client or CA certificate for servers that require one."
                )
            } else {
                ScrollView {
                    VStack(spacing: 12) {
                        if !certificates.clientCertificates.isEmpty {
                            clientCard
                        }
                        if !certificates.trustedCertificates.isEmpty {
                            trustedCard
                        }
                    }
                    .padding(16)
                }
            }
        }
        .sheet(item: $editingClient) { draft in
            ClientCertificateSheet(draft: draft) { certificate in
                save(client: certificate)
                editingClient = nil
            } onCancel: {
                editingClient = nil
            }
        }
        .sheet(item: $editingTrusted) { certificate in
            TrustedCertificateSheet(certificate: certificate) { updated in
                var settings = certificates
                if let index = settings.trustedCertificates.firstIndex(where: { $0.id == updated.id }) {
                    settings.trustedCertificates[index] = updated
                }
                appState.setCertificates(settings, of: scope, actionName: "Edit CA Certificate", undoWith: undoRegistrar)
                editingTrusted = nil
            } onCancel: {
                editingTrusted = nil
            }
        }
        .fileImporter(isPresented: $isImportingTrusted, allowedContentTypes: CertificateFileTypes.trusted, allowsMultipleSelection: false) { result in
            importTrusted(result)
        }
        .alert("Couldn't Add the Certificate", isPresented: Binding(get: { importError != nil }, set: { if !$0 { importError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(importError ?? "")
        }
    }

    // MARK: - Control bar

    private var controlBar: some View {
        HStack(spacing: 12) {
            Spacer()
            Menu {
                Button("Client Certificate…") {
                    editingClient = ClientCertificateDraft()
                }
                .accessibilityIdentifier("workspace-certificates-add-client")
                Button("CA Certificate…") {
                    isImportingTrusted = true
                }
                .accessibilityIdentifier("workspace-certificates-add-ca")
            } label: {
                Label("Add Certificate", systemImage: "plus")
            }
            .fixedSize()
            .accessibilityIdentifier("workspace-certificates-add")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    // MARK: - Lists

    private var clientCard: some View {
        DisclosureCard {
            Text("Client Certificates")
                .font(.system(size: 13, weight: .semibold))
        } content: {
            VStack(spacing: 0) {
                ForEach(certificates.clientCertificates) { certificate in
                    CertificateRow(
                        name: certificate.name,
                        hosts: certificate.hosts,
                        subject: certificate.subject,
                        expiresAt: certificate.expiresAt,
                        isLocked: certificate.isLocked,
                        isEnabled: Binding(
                            get: { certificate.isEnabled },
                            set: { isEnabled in
                                var updated = certificate
                                updated.isEnabled = isEnabled
                                save(client: updated, actionName: isEnabled ? "Turn On Certificate" : "Turn Off Certificate")
                            }
                        ),
                        onEdit: { editingClient = ClientCertificateDraft(certificate) },
                        onRemove: { remove(clientId: certificate.id) }
                    )
                }
            }
            .padding(.vertical, 4)
        }
        .accessibilityIdentifier("workspace-certificates-client-list")
    }

    private var trustedCard: some View {
        DisclosureCard {
            Text("CA Certificates")
                .font(.system(size: 13, weight: .semibold))
        } content: {
            VStack(spacing: 0) {
                ForEach(certificates.trustedCertificates) { certificate in
                    CertificateRow(
                        name: certificate.name,
                        hosts: certificate.hosts,
                        subject: certificate.subject,
                        expiresAt: certificate.expiresAt,
                        isLocked: false,
                        isEnabled: Binding(
                            get: { certificate.isEnabled },
                            set: { isEnabled in
                                var settings = certificates
                                guard let index = settings.trustedCertificates.firstIndex(where: { $0.id == certificate.id }) else { return }
                                settings.trustedCertificates[index].isEnabled = isEnabled
                                appState.setCertificates(settings, of: scope, actionName: isEnabled ? "Turn On Certificate" : "Turn Off Certificate", undoWith: undoRegistrar)
                            }
                        ),
                        onEdit: { editingTrusted = certificate },
                        onRemove: {
                            var settings = certificates
                            settings.trustedCertificates.removeAll { $0.id == certificate.id }
                            appState.setCertificates(settings, of: scope, actionName: "Remove CA Certificate", undoWith: undoRegistrar)
                        }
                    )
                }
            }
            .padding(.vertical, 4)
        }
        .accessibilityIdentifier("workspace-certificates-ca-list")
    }

    // MARK: - Editing

    private func save(client certificate: ClientCertificate, actionName: String? = nil) {
        var settings = certificates
        if let index = settings.clientCertificates.firstIndex(where: { $0.id == certificate.id }) {
            settings.clientCertificates[index] = certificate
            appState.setCertificates(settings, of: scope, actionName: actionName ?? "Edit Client Certificate", undoWith: undoRegistrar)
        } else {
            settings.clientCertificates.append(certificate)
            appState.setCertificates(settings, of: scope, actionName: "Add Client Certificate", undoWith: undoRegistrar)
        }
    }

    private func remove(clientId: UUID) {
        var settings = certificates
        settings.clientCertificates.removeAll { $0.id == clientId }
        appState.setCertificates(settings, of: scope, actionName: "Remove Client Certificate", undoWith: undoRegistrar)
    }

    /// Adds every certificate in the chosen file, trusted for every host until edited.
    private func importTrusted(_ result: Result<[URL], Error>) {
        do {
            guard let url = try result.get().first else { return }
            let ders = try ClientIdentityLoader.certificates(inPEMOrDER: try CertificateFileTypes.read(url))
            var settings = certificates
            for der in ders {
                let summary = ClientIdentityLoader.summary(ofDER: der)
                let name = summary?.subject.nonEmptyName ?? url.deletingPathExtension().lastPathComponent
                settings.trustedCertificates.append(TrustedCertificate(name: name, der: der, subject: summary?.subject ?? "", expiresAt: summary?.expiresAt))
            }
            appState.setCertificates(settings, of: scope, actionName: ders.count == 1 ? "Add CA Certificate" : "Add CA Certificates", undoWith: undoRegistrar)
        } catch {
            importError = error.localizedDescription
        }
    }
}

// MARK: - Row

private struct CertificateRow: View {
    let name: String
    let hosts: [String]
    let subject: String
    let expiresAt: Date?
    let isLocked: Bool
    @Binding var isEnabled: Bool
    let onEdit: () -> Void
    let onRemove: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Toggle("Enabled", isOn: $isEnabled)
                .toggleStyle(.checkbox)
                .labelsHidden()
                .help(isEnabled ? "Turn off this certificate" : "Turn on this certificate")
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(name)
                        .font(.system(size: 13, weight: .medium))
                    if isLocked {
                        badge("Encrypted on another Mac", color: .orange)
                    } else if let expiresAt, expiresAt < Date() {
                        badge("Expired", color: .orange)
                    }
                }
                Text(hosts.isEmpty ? "All hosts" : hosts.joined(separator: ", "))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                Text(details)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            .opacity(isEnabled ? 1 : 0.6)
            Spacer(minLength: 0)
            Button("Edit…", action: onEdit)
                .controlSize(.small)
            Button(action: onRemove) {
                Image(systemName: "trash")
            }
            .buttonStyle(.borderless)
            .help("Remove \(name)")
            .accessibilityLabel("Remove \(name)")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var details: String {
        var parts: [String] = []
        if !subject.isEmpty, subject != name { parts.append(subject) }
        if let expiresAt { parts.append("Expires \(expiresAt.formatted(date: .abbreviated, time: .omitted))") }
        return parts.joined(separator: " · ")
    }

    private func badge(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(Capsule().fill(color.opacity(0.12)))
    }
}

// MARK: - Client certificate sheet

/// A client certificate being added or edited.
struct ClientCertificateDraft: Identifiable {
    let id: UUID
    var name = ""
    var hosts = ""
    var pkcs12: Data?
    var fileName = ""
    var passphrase = ""
    var isEnabled = true
    var isNew = true

    init() {
        id = UUID()
    }

    init(_ certificate: ClientCertificate) {
        id = certificate.id
        name = certificate.name
        hosts = certificate.hosts.joined(separator: ", ")
        pkcs12 = certificate.pkcs12Data
        passphrase = certificate.isLocked ? "" : certificate.passphrase
        isEnabled = certificate.isEnabled
        isNew = false
        if certificate.isLocked { pkcs12 = nil }
    }
}

private struct ClientCertificateSheet: View {
    @State var draft: ClientCertificateDraft
    let onSave: (ClientCertificate) -> Void
    let onCancel: () -> Void

    @State private var isImporting = false
    @State private var error: String?

    init(draft: ClientCertificateDraft, onSave: @escaping (ClientCertificate) -> Void, onCancel: @escaping () -> Void) {
        _draft = State(initialValue: draft)
        self.onSave = onSave
        self.onCancel = onCancel
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(draft.isNew ? "Add Client Certificate" : "Edit Client Certificate")
                .font(.headline)

            AuthFormField(title: "PKCS#12 File", note: "A .p12 or .pfx file holding the certificate and its private key.") {
                HStack {
                    Text(draft.pkcs12 == nil ? "No file chosen" : (draft.fileName.isEmpty ? "Imported" : draft.fileName))
                        .foregroundStyle(draft.pkcs12 == nil ? .secondary : .primary)
                        .lineLimit(1)
                    Spacer()
                    Button(draft.pkcs12 == nil ? "Choose…" : "Replace…") { isImporting = true }
                        .accessibilityIdentifier("workspace-certificates-choose-file")
                }
            }

            AuthSecretField(title: "Passphrase", text: $draft.passphrase, prompt: "Passphrase")

            AuthTextField(
                title: "Hosts",
                text: $draft.hosts,
                prompt: "api.example.com, *.internal.example.com:8443",
                note: "Separate hosts with commas. *.example.com matches its subdomains, and :port limits a host to one port."
            )

            AuthTextField(title: "Name", text: $draft.name, prompt: "The certificate's subject")

            if let error {
                Text(error)
                    .font(.callout)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("workspace-certificates-error")
            }

            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button(draft.isNew ? "Add" : "Save", action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(draft.pkcs12 == nil || CertificateMatcher.hosts(in: draft.hosts).isEmpty)
                    .accessibilityIdentifier("workspace-certificates-save")
            }
        }
        .padding(20)
        .frame(width: 460)
        .fileImporter(isPresented: $isImporting, allowedContentTypes: CertificateFileTypes.pkcs12, allowsMultipleSelection: false) { result in
            do {
                guard let url = try result.get().first else { return }
                draft.pkcs12 = try CertificateFileTypes.read(url)
                draft.fileName = url.lastPathComponent
                error = nil
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    /// Checks the file opens with the passphrase before keeping it.
    private func save() {
        guard let data = draft.pkcs12 else { return }
        let label = draft.name.isEmpty ? "The certificate" : "“\(draft.name)”"
        do {
            let summary = try ClientIdentityLoader.summary(ofPKCS12: data, passphrase: draft.passphrase, name: label)
            let name = draft.name.trimmingCharacters(in: .whitespaces).isEmpty
                ? (summary.subject.nonEmptyName ?? (draft.fileName as NSString).deletingPathExtension)
                : draft.name.trimmingCharacters(in: .whitespaces)
            onSave(ClientCertificate(
                id: draft.id,
                name: name,
                hosts: CertificateMatcher.hosts(in: draft.hosts),
                pkcs12: data,
                passphrase: draft.passphrase,
                isEnabled: draft.isEnabled,
                subject: summary.subject,
                expiresAt: summary.expiresAt
            ))
        } catch {
            self.error = error.localizedDescription
        }
    }
}

// MARK: - CA certificate sheet

private struct TrustedCertificateSheet: View {
    @State var certificate: TrustedCertificate
    let onSave: (TrustedCertificate) -> Void
    let onCancel: () -> Void

    @State private var hosts: String

    init(certificate: TrustedCertificate, onSave: @escaping (TrustedCertificate) -> Void, onCancel: @escaping () -> Void) {
        _certificate = State(initialValue: certificate)
        _hosts = State(initialValue: certificate.hosts.joined(separator: ", "))
        self.onSave = onSave
        self.onCancel = onCancel
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Edit CA Certificate")
                .font(.headline)
            AuthTextField(title: "Name", text: $certificate.name, prompt: "Name")
            AuthTextField(
                title: "Hosts",
                text: $hosts,
                prompt: "All hosts",
                note: "Trust this CA only for these hosts, separated by commas. Leave empty to trust it for every host."
            )
            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button("Save") {
                    var updated = certificate
                    updated.hosts = CertificateMatcher.hosts(in: hosts)
                    onSave(updated)
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 420)
    }
}

// MARK: - Files

private enum CertificateFileTypes {
    static let pkcs12: [UTType] = [.pkcs12] + ["p12", "pfx"].compactMap { UTType(filenameExtension: $0) }
    static let trusted: [UTType] = [.x509Certificate] + ["pem", "crt", "cer", "der"].compactMap { UTType(filenameExtension: $0) }

    /// A chosen file's contents, read inside its security scope.
    static func read(_ url: URL) throws -> Data {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: url)
        guard data.count <= 1_000_000 else { throw CertificateError("The file is too large to be a certificate.") }
        return data
    }
}

private extension String {
    var nonEmptyName: String? {
        let trimmed = trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? nil : trimmed
    }
}
