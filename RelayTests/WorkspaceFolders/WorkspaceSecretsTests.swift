import Foundation
import Testing
@testable import Relay

struct WorkspaceSecretsTests {
    private typealias Fixtures = WorkspaceFolderFixtures

    private static let secretValues = [
        "workspace-secret-value", "collection-secret-value", "env-secret-value",
        "basic-password-value", "folder-token-value", "client-secret-value", "aws-secret-value",
        "cert-passphrase-value", Data("pkcs12-bytes".utf8).base64EncodedString(),
    ]

    private func allText(_ projection: WorkspaceDocuments.Projection) -> String {
        projection.files.values.map { String(decoding: $0, as: UTF8.self) }.joined(separator: "\n")
    }

    @Test func secretsNeverAppearInProjectedBytes() throws {
        let (workspace, requests) = Fixtures.richWorkspace()
        let projection = try WorkspaceDocuments.project(workspace: workspace, requests: requests)
        let text = allText(projection)
        for secret in Self.secretValues {
            #expect(!text.contains(secret), "\(secret) leaked into a folder file")
        }
        let stored = Set(projection.secrets.values)
        for secret in Self.secretValues.prefix(7) {
            #expect(stored.contains(secret), "\(secret) wasn't kept in the store")
        }
        // Non-secret fields stay in the file.
        #expect(text.contains("client-id"))
        #expect(text.contains("AKIDEXAMPLE"))
        #expect(text.contains("\"user\""))
    }

    @Test func secretStoreKeys() throws {
        let (workspace, requests) = Fixtures.richWorkspace()
        let projection = try WorkspaceDocuments.project(workspace: workspace, requests: requests)
        let keys = Set(projection.secrets.keys)
        let collection = workspace.collections[0]
        let charge = collection.items[0].id
        let refunds = try #require(collection.items[1].folder)
        let environment = workspace.environments[1]
        #expect(keys.contains("variable/workspace/apiToken"))
        #expect(keys.contains("variable/collection/\(collection.id.uuidString)/apiKey"))
        #expect(keys.contains("variable/environment/\(environment.id.uuidString)/password"))
        #expect(keys.contains("auth/request:\(charge.uuidString)/password"))
        #expect(keys.contains("auth/folder:\(refunds.id.uuidString)/token"))
        let certificate = try #require(workspace.certificates.clientCertificates.first)
        #expect(keys.contains("certificate/\(certificate.id.uuidString)"))
        // References aren't secrets.
        #expect(!keys.contains("auth/collection:\(collection.id.uuidString)/token"))
        #expect(!keys.contains("auth/workspace:\(workspace.id.uuidString)/password"))
    }

    @Test func referencesAreWrittenToTheFile() throws {
        let (workspace, requests) = Fixtures.richWorkspace()
        let projection = try WorkspaceDocuments.project(workspace: workspace, requests: requests)
        #expect(Fixtures.text(projection.files["collections/payments/collection.json"]).contains("{{apiToken}}"))
        #expect(Fixtures.text(projection.files["relay-workspace.json"]).contains("{{user}}:{{pass}}"))
    }

    @Test func referenceRule() {
        #expect(WorkspaceSecrets.isReference("{{apiToken}}"))
        #expect(WorkspaceSecrets.isReference("{{user}}:{{pass}}"))
        #expect(WorkspaceSecrets.isReference(" {{ token }} "))
        #expect(!WorkspaceSecrets.isReference("Bearer {{x}}"))
        #expect(!WorkspaceSecrets.isReference("abc"))
        #expect(!WorkspaceSecrets.isReference(""))
        #expect(!WorkspaceSecrets.isReference(":"))
        #expect(!WorkspaceSecrets.isReference("{{a}}1"))
    }

    @Test func literalTextKeepsTheWholeValueLocal() throws {
        var (workspace, requests) = Fixtures.simpleWorkspace(requestNames: ["One"])
        workspace.auth = .custom(.bearer(token: "Bearer {{x}}"))
        let projection = try WorkspaceDocuments.project(workspace: workspace, requests: requests)
        #expect(!Fixtures.text(projection.files["relay-workspace.json"]).contains("{{x}}"))
        #expect(projection.secrets["auth/workspace:\(workspace.id.uuidString)/token"] == "Bearer {{x}}")
        _ = requests
    }

    // MARK: - Loading

    @Test func secretsComeBackFromTheStore() throws {
        let (workspace, requests) = Fixtures.richWorkspace()
        let projection = try WorkspaceDocuments.project(workspace: workspace, requests: requests)
        let assembled = try Fixtures.assembled(projection.files, secrets: projection.secrets)
        let token = try #require(assembled.workspace.variables.first { $0.key == "apiToken" })
        #expect(token.secret)
        #expect(token.value == "workspace-secret-value")
        #expect(!token.isValueMissing)
        let charge = try #require(assembled.requests.first { $0.name == "Create Charge" })
        #expect(charge.auth == .custom(.basic(username: "user", password: "basic-password-value")))
        #expect(assembled.workspace.certificates.clientCertificates.first?.passphrase == "cert-passphrase-value")
    }

    @Test func aSecretWithoutAStoredValueIsMissingButShadows() throws {
        let (workspace, requests) = Fixtures.richWorkspace()
        let projection = try WorkspaceDocuments.project(workspace: workspace, requests: requests)
        // Another Mac: the folder, but no store.
        let assembled = try Fixtures.assembled(projection.files, secrets: [:])
        let token = try #require(assembled.workspace.variables.first { $0.key == "apiToken" })
        #expect(token.secret)
        #expect(token.isValueMissing)
        #expect(token.value.isEmpty)

        let resolver = VariableResolver(layers: [
            VariableResolver.Layer(scope: .workspace("W"), variables: assembled.workspace.variables),
            VariableResolver.Layer(scope: .global, variables: [KeyValuePair(key: "apiToken", value: "global-value")], location: .global),
        ])
        let result = resolver.resolve("{{apiToken}}")
        #expect(result.output == "{{apiToken}}")
        #expect(result.missing == ["apiToken"])
        #expect(resolver.variables().first { $0.name == "apiToken" }?.isLocked == true)

        // An empty credential stays empty; the reference still loads from the file.
        let charge = try #require(assembled.requests.first { $0.name == "Create Charge" })
        #expect(charge.auth == .custom(.basic(username: "user", password: "")))
        #expect(assembled.workspace.collections[0].auth == .custom(.bearer(token: "{{apiToken}}")))
        // Client certificates are local entirely.
        #expect(assembled.workspace.certificates.clientCertificates.isEmpty)
        #expect(assembled.workspace.certificates.trustedCertificates.count == 1)
    }

    @Test func aMissingSecretStaysMissingWhenProjectedAgain() throws {
        let (workspace, requests) = Fixtures.richWorkspace()
        let projection = try WorkspaceDocuments.project(workspace: workspace, requests: requests)
        let assembled = try Fixtures.assembled(projection.files, secrets: [:])
        let again = try WorkspaceDocuments.project(workspace: assembled.workspace, requests: Dictionary(uniqueKeysWithValues: assembled.requests.map { ($0.id, $0) }), previous: assembled.records)
        #expect(again.secrets["variable/workspace/apiToken"] == nil)
        #expect(again.files == projection.files)
    }

    @Test func aReferenceInTheFileWinsAndTheStaleValueIsDropped() throws {
        var (workspace, requests) = Fixtures.simpleWorkspace(requestNames: ["One"])
        workspace.auth = .custom(.bearer(token: "{{token}}"))
        let projection = try WorkspaceDocuments.project(workspace: workspace, requests: requests)
        let key = "auth/workspace:\(workspace.id.uuidString)/token"
        var stale = projection.secrets
        stale[key] = "old-literal-token"
        let assembled = try Fixtures.assembled(projection.files, secrets: stale)
        #expect(assembled.workspace.auth == .custom(.bearer(token: "{{token}}")))
        let again = try WorkspaceDocuments.project(workspace: assembled.workspace, requests: requests, previous: assembled.records)
        #expect(again.secrets[key] == nil)
    }

    @Test func entriesForDeletedOwnersArePruned() throws {
        var (workspace, requests) = Fixtures.richWorkspace()
        let before = try WorkspaceDocuments.project(workspace: workspace, requests: requests)
        let environment = workspace.environments[1]
        workspace.environments.remove(at: 1)
        let charge = workspace.collections[0].items[0].id
        requests[charge] = nil
        let after = try WorkspaceDocuments.project(workspace: workspace, requests: requests)
        #expect(before.secrets["variable/environment/\(environment.id.uuidString)/password"] != nil)
        #expect(after.secrets["variable/environment/\(environment.id.uuidString)/password"] == nil)
        #expect(after.secrets["auth/request:\(charge.uuidString)/password"] == nil)
        #expect(after.secrets["variable/workspace/apiToken"] != nil)
    }

    @Test func aHandWrittenSecretValueIsMovedToTheStore() throws {
        let id = UUID()
        let files: [String: Data] = [
            "relay-workspace.json": Data(#"{"formatVersion": 1, "id": "\#(id.uuidString)", "name": "W", "variables": [{"key": "token", "secret": true, "value": "typed-by-hand"}]}"#.utf8),
        ]
        let assembled = try Fixtures.assembled(files)
        #expect(assembled.workspace.variables.first?.value == "typed-by-hand")
        let projection = try WorkspaceDocuments.project(workspace: assembled.workspace, requests: [:])
        #expect(!Fixtures.text(projection.files["relay-workspace.json"]).contains("typed-by-hand"))
        #expect(projection.secrets["variable/workspace/token"] == "typed-by-hand")
    }

    // MARK: - Local Secret Store

    @Test func theStoreRoundTripsSealed() throws {
        let directory = Fixtures.temporaryDirectory()
        let store = LocalSecretStore(directory: directory, cipher: FieldCipher(keyStore: InMemorySecretStore()))
        try store.write(["variable/workspace/a": "secret-a"], to: "w")
        let text = Fixtures.text(try Data(contentsOf: store.url(for: "w")))
        #expect(FieldCipher.isSealed(text))
        #expect(!text.contains("secret-a"))
        #expect(store.read("w") == .entries(["variable/workspace/a": "secret-a"]))
        #expect(store.read("absent") == .entries([:]))

        try store.write([:], to: "w")
        #expect(!FileManager.default.fileExists(atPath: store.url(for: "w").path))
    }

    @Test func theStoreFallsBackToPlainTextWithoutAKey() throws {
        let directory = Fixtures.temporaryDirectory()
        let store = LocalSecretStore(directory: directory, cipher: FieldCipher(keyStore: FailingKeyStore()))
        try store.write(["k": "v"], to: "w")
        let text = Fixtures.text(try Data(contentsOf: store.url(for: "w")))
        #expect(!FieldCipher.isSealed(text))
        #expect(store.read("w") == .entries(["k": "v"]))
    }

    @Test func aFileSealedWithAnotherKeyIsUnreadableAndNeverOverwritten() async throws {
        let (store, base) = Fixtures.makeStore()
        let (workspace, requests) = Fixtures.richWorkspace()
        let secretsURL = base.appendingPathComponent("secrets", isDirectory: true)
        let otherMac = LocalSecretStore(directory: secretsURL, cipher: FieldCipher(keyStore: InMemorySecretStore()))
        try otherMac.write(["variable/workspace/apiToken": "from-another-key"], to: LocalSecretStore.name(for: workspace.id))
        let sealed = try Data(contentsOf: otherMac.url(for: LocalSecretStore.name(for: workspace.id)))
        #expect(store.secretStore.read(LocalSecretStore.name(for: workspace.id)) == .unreadable)

        let root = store.relayStoredRoot(for: workspace.id)
        let result = try await store.save(workspace, requests: requests, newRoot: root, isRelayStored: true, generation: 0)
        #expect(result == .saved)
        #expect(try Data(contentsOf: otherMac.url(for: LocalSecretStore.name(for: workspace.id))) == sealed)
    }
}

/// A key store that can't save or load, as when the Keychain refuses access.
private struct FailingKeyStore: SecretStoring {
    struct Refused: Error {}
    func load(account: String) throws -> Data? { throw Refused() }
    func save(_ data: Data, account: String) throws { throw Refused() }
    func delete(account: String) throws { throw Refused() }
    func allAccounts() throws -> [String] { [] }
}
