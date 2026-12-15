import Foundation
import Security
import Testing
@testable import Relay

/// A `StorageService` over a temporary directory and an in-memory key store.
private struct StorageFixture {
    let baseURL: URL
    let dataKeys: InMemorySecretStore
    let storage: StorageService

    init(dataKeys: InMemorySecretStore = InMemorySecretStore()) {
        let baseURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("RelayStorageTests-\(UUID().uuidString)", isDirectory: true)
        self.init(baseURL: baseURL, dataKeys: dataKeys)
    }

    init(baseURL: URL, dataKeys: InMemorySecretStore) {
        self.baseURL = baseURL
        self.dataKeys = dataKeys
        self.storage = StorageService(baseURL: baseURL, dataKeyStore: dataKeys)
    }

    /// A second service over the same files and key, as after a relaunch.
    func relaunched(dataKeys: InMemorySecretStore? = nil) -> StorageFixture {
        StorageFixture(baseURL: baseURL, dataKeys: dataKeys ?? self.dataKeys)
    }

    func text(of relativePath: String) throws -> String {
        try String(contentsOf: baseURL.appendingPathComponent(relativePath), encoding: .utf8)
    }

    func fileText(_ directory: String, _ id: UUID) throws -> String {
        try String(contentsOf: baseURL.appendingPathComponent(directory).appendingPathComponent("\(id.uuidString).json"), encoding: .utf8)
    }
}

private func historyEntry(
    at timestamp: Date = Date(),
    requestAuth: AuthPolicy = .inherit,
    sentAuthorization: String? = nil
) -> HistoryEntry {
    let request = HTTPRequestModel(url: "https://example.com", auth: requestAuth, workspaceId: UUID())
    var response = HTTPResponseModel(
        statusCode: 200,
        headers: [
            KeyValuePair(key: "Content-Type", value: "application/json"),
            KeyValuePair(key: "Set-Cookie", value: "session=cookie-secret")
        ],
        requestId: request.id
    )
    if let sentAuthorization {
        response.requestSnapshot = RequestSnapshot(
            method: "GET",
            url: request.url,
            headers: [KeyValuePair(key: "Authorization", value: sentAuthorization)],
            queryParams: []
        )
    }
    return HistoryEntry(request: request, response: response, timestamp: timestamp)
}

struct HistoryStorageTests {
    @Test func pruningKeepsTheNewestEntries() async throws {
        let fixture = StorageFixture()
        let now = Date()
        let entries = (0..<5).map { historyEntry(at: now.addingTimeInterval(Double($0))) }
        for entry in entries.shuffled() {
            try await fixture.storage.appendHistory(entry)
        }

        try await fixture.storage.pruneHistory(keepingNewest: 3)
        let loaded = try await fixture.storage.loadHistory(limit: 10)

        #expect(loaded.map(\.id) == entries.suffix(3).reversed().map(\.id))
    }

    @Test func appendingWithALimitPrunes() async throws {
        let fixture = StorageFixture()
        let now = Date()
        for offset in 0..<4 {
            try await fixture.storage.appendHistory(historyEntry(at: now.addingTimeInterval(Double(offset))), keepingNewest: 2)
        }
        let files = try FileManager.default.contentsOfDirectory(at: fixture.baseURL.appendingPathComponent("history"), includingPropertiesForKeys: nil)
        #expect(files.count == 2)
    }

    @Test func loadingReturnsOnlyTheLimit() async throws {
        let fixture = StorageFixture()
        let now = Date()
        for offset in 0..<6 {
            try await fixture.storage.appendHistory(historyEntry(at: now.addingTimeInterval(Double(offset))))
        }
        #expect(try await fixture.storage.loadHistory(limit: 4).count == 4)
    }

    @Test func aCorruptFileIsSkipped() async throws {
        let fixture = StorageFixture()
        let good = historyEntry()
        try await fixture.storage.appendHistory(good)
        let corrupt = fixture.baseURL.appendingPathComponent("history").appendingPathComponent("\(UUID().uuidString).json")
        try Data("{ not json".utf8).write(to: corrupt)

        let loaded = try await fixture.storage.loadHistory(limit: 10)

        #expect(loaded.map(\.id) == [good.id])
    }
}

struct HistoryEncryptionTests {
    @Test func sensitiveValuesAreEncryptedOnDiskAndRestoredOnLoad() async throws {
        let fixture = StorageFixture()
        let entry = historyEntry(requestAuth: .bearer(token: "request-secret"), sentAuthorization: "Bearer sent-secret")
        try await fixture.storage.appendHistory(entry)

        let text = try fixture.fileText("history", entry.id)
        #expect(!text.contains("request-secret"))
        #expect(!text.contains("sent-secret"))
        #expect(!text.contains("cookie-secret"))
        #expect(text.contains(FieldCipher.prefix))
        #expect(text.contains("Content-Type"))

        let loaded = try #require(try await fixture.relaunched().storage.loadHistory(limit: 10).first)
        #expect(loaded.request.auth == .bearer(token: "request-secret"))
        #expect(loaded.response?.requestSnapshot?.headers.first?.value == "Bearer sent-secret")
        #expect(loaded.response?.headers.first { $0.key == "Set-Cookie" }?.value == "session=cookie-secret")
    }

    @Test func streamedEventsAreEncryptedOnDiskAndRestoredOnLoad() async throws {
        let fixture = StorageFixture()
        var entry = historyEntry(sentAuthorization: "Bearer sent-secret")
        var transcript = MessageTranscript(messages: [
            TranscriptMessage(offset: 0.5, kind: .event, text: #"{"token":"event-secret"}"#, attributes: [
                TranscriptAttribute(name: "event", value: "message"),
                TranscriptAttribute(name: "id", value: "id-secret"),
            ]),
        ])
        transcript.endReason = .stoppedByUser
        entry.response?.transcript = transcript
        try await fixture.storage.appendHistory(entry)

        let text = try fixture.fileText("history", entry.id)
        #expect(!text.contains("event-secret"))
        #expect(!text.contains("id-secret"))
        #expect(text.contains("stoppedByUser"))

        let loaded = try #require(try await fixture.relaunched().storage.loadHistory(limit: 10).first)
        #expect(loaded.response?.transcript == transcript)
    }

    @Test func aMissingKeyShowsThePlaceholder() async throws {
        let fixture = StorageFixture()
        let entry = historyEntry(sentAuthorization: "Bearer sent-secret")
        try await fixture.storage.appendHistory(entry)

        let loaded = try #require(try await fixture.relaunched(dataKeys: InMemorySecretStore()).storage.loadHistory(limit: 10).first)

        #expect(loaded.response?.requestSnapshot?.headers.first?.value == FieldCipher.unreadableHistoryPlaceholder)
        #expect(loaded.request.url == entry.request.url)
    }
}

struct HistorySnapshotEncryptionTests {
    @Test func resolvedSnapshotValuesAreSealed() async throws {
        let fixture = StorageFixture()
        var entry = historyEntry()
        entry.response?.requestSnapshot = RequestSnapshot(
            method: "GET",
            url: "https://api.example.com/items?key=url-secret",
            headers: [KeyValuePair(key: "X-API-Key", value: "header-secret")],
            queryParams: [KeyValuePair(key: "key", value: "query-secret")],
            body: .json(#"{"token": "body-secret"}"#)
        )
        try await fixture.storage.appendHistory(entry)

        let text = try fixture.text(of: "history/\(entry.id.uuidString).json")
        for secret in ["url-secret", "header-secret", "query-secret", "body-secret"] {
            #expect(!text.contains(secret))
        }
        #expect(text.contains("X-API-Key"))

        let loaded = try #require(try await fixture.relaunched().storage.loadHistory(limit: 10).first)
        #expect(loaded.response?.requestSnapshot?.url == "https://api.example.com/items?key=url-secret")
        #expect(loaded.response?.requestSnapshot?.headers.first?.value == "header-secret")
        #expect(loaded.response?.requestSnapshot?.queryParams.first?.value == "query-secret")
        #expect(loaded.response?.requestSnapshot?.body == .json(#"{"token": "body-secret"}"#))
    }

    @Test func sentAuthorizationIsSealed() async throws {
        let fixture = StorageFixture()
        let entry = historyEntry(sentAuthorization: "Bearer sent-secret")
        try await fixture.storage.appendHistory(entry)
        #expect(!(try fixture.text(of: "history/\(entry.id.uuidString).json")).contains("sent-secret"))
    }
}


/// Drafts stay in Application Support with their credentials sealed in place.
struct DraftCredentialTests {
    @Test func credentialsAreSealedInTheDraftFile() async throws {
        let fixture = StorageFixture()
        let draft = HTTPRequestModel(url: "https://example.com", auth: .basic(username: "ada", password: "pw-123"), workspaceId: UUID())
        try await fixture.storage.saveDraft(draft)

        let text = try fixture.fileText("drafts", draft.id)
        #expect(!text.contains("pw-123"))
        #expect(text.contains("ada"))
        #expect(try await fixture.relaunched().storage.loadAllDrafts().first?.auth == draft.auth)
    }

    @Test func aCredentialSealedElsewhereIsKeptAndNeverSent() async throws {
        let fixture = StorageFixture()
        let draft = HTTPRequestModel(url: "https://example.com", auth: .bearer(token: "tok-123"), workspaceId: UUID())
        try await fixture.storage.saveDraft(draft)
        let sealedText = try fixture.fileText("drafts", draft.id)

        let elsewhere = fixture.relaunched(dataKeys: InMemorySecretStore())
        let loaded = try #require(try await elsewhere.storage.loadAllDrafts().first)
        #expect(loaded.auth.customAuth.isLocked)
        try await elsewhere.storage.saveDraft(loaded)
        #expect(try fixture.fileText("drafts", draft.id) == sealedText)

        let prepared = await MainActor.run {
            let appState = AppState(persistsChanges: false)
            appState.requests[loaded.id] = loaded
            return appState.preparedRequest(for: loaded).request
        }
        #expect(prepared.auth == .none)
    }
}

/// Globals keep their secrets in `secrets/globals.json`, sealed, as a workspace folder would.
struct GlobalSecretsTests {
    @Test func secretsGoToTheSealedStoreAndComeBack() async throws {
        let fixture = StorageFixture()
        let client = CertificateFixtures.clientCertificate()
        let globals = GlobalSettings(
            variables: [
                KeyValuePair(key: "host", value: "plain-host"),
                KeyValuePair(key: "apiKey", value: "secret-key", secret: true)
            ],
            auth: .bearer(token: "global-token"),
            certificates: CertificateSettings(clientCertificates: [client])
        )
        try await fixture.storage.saveGlobals(globals)

        let globalsText = try fixture.text(of: "globals.json")
        #expect(globalsText.contains("plain-host"))
        #expect(globalsText.contains("apiKey"))
        for secret in ["secret-key", "global-token", "relay-test", String(client.pkcs12.prefix(40))] {
            #expect(!globalsText.contains(secret))
        }
        let secretsText = try fixture.text(of: "secrets/globals.json")
        #expect(secretsText.hasPrefix(FieldCipher.prefix))
        #expect(!secretsText.contains("secret-key"))

        let loaded = try await fixture.relaunched().storage.loadGlobals()
        #expect(loaded.variables.map(\.value) == ["plain-host", "secret-key"])
        #expect(loaded.variables[1].secret)
        #expect(loaded.auth == .bearer(token: "global-token"))
        #expect(loaded.certificates.clientCertificates == [client])
    }

    @Test func aReferenceCredentialStaysInTheFile() async throws {
        let fixture = StorageFixture()
        try await fixture.storage.saveGlobals(GlobalSettings(auth: .bearer(token: "{{token}}")))
        #expect(try fixture.text(of: "globals.json").contains("{{token}}"))
        #expect(try await fixture.relaunched().storage.loadGlobals().auth == .bearer(token: "{{token}}"))
    }

    @Test func secretsSealedElsewhereAreMissingAndNotOverwritten() async throws {
        let fixture = StorageFixture()
        try await fixture.storage.saveGlobals(GlobalSettings(variables: [KeyValuePair(key: "apiKey", value: "secret-key", secret: true)]))
        let sealed = try fixture.text(of: "secrets/globals.json")

        let elsewhere = fixture.relaunched(dataKeys: InMemorySecretStore()).storage
        let loaded = try await elsewhere.loadGlobals()
        #expect(loaded.variables.first?.isValueMissing == true)
        try await elsewhere.saveGlobals(loaded)
        #expect(try fixture.text(of: "secrets/globals.json") == sealed)
    }
}

/// Client certificates of a workspace stay on this Mac; trusted CA certificates go in its folder.
struct WorkspaceCertificateStorageTests {
    @Test func clientCertificatesStayLocalAndCATrustIsWritten() async throws {
        let fixture = StorageFixture()
        let client = CertificateFixtures.clientCertificate()
        let trusted = TrustedCertificate(name: "CA", der: Data([1, 2, 3]))
        let workspace = Workspace(certificates: CertificateSettings(clientCertificates: [client], trustedCertificates: [trusted]))
        let folders = fixture.storage.workspaceFolders
        let root = folders.relayStoredRoot(for: workspace.id)
        #expect(try await folders.save(workspace, requests: [:], newRoot: root, isRelayStored: true, generation: 0) == .saved)

        let workspaceText = try String(contentsOf: root.appendingPathComponent(WorkspaceFileLayout.workspaceFile), encoding: .utf8)
        #expect(!workspaceText.contains("relay-test"))
        #expect(!workspaceText.contains(String(client.pkcs12.prefix(40))))
        #expect(workspaceText.contains(trusted.der))
        #expect(!(try fixture.text(of: "secrets/\(workspace.id.uuidString).json")).contains("relay-test"))

        let reloaded = await fixture.relaunched().storage.workspaceFolders.load(id: workspace.id, root: root, isRelayStored: true)
        guard case .loaded(let assembled) = reloaded.outcome else {
            Issue.record("The workspace didn't load")
            return
        }
        #expect(assembled.workspace.certificates.clientCertificates == [client])
        #expect(assembled.workspace.certificates.trustedCertificates == [trusted])
    }
}
