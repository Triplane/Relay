import Foundation
@testable import Relay

/// Shared builders for the workspace folder tests.
enum WorkspaceFolderFixtures {
    /// A workspace using every kind of entity and most fields, with its requests.
    static func richWorkspace() -> (workspace: Workspace, requests: [UUID: HTTPRequestModel]) {
        let workspaceId = UUID()

        var oauth2 = OAuth2Auth()
        oauth2.grantType = .clientCredentials
        oauth2.tokenURL = "https://auth.example.com/token"
        oauth2.clientId = "client-id"
        oauth2.clientSecret = "client-secret-value"
        oauth2.scope = "read write"
        oauth2.tokenParams = [KeyValuePair(key: "audience", value: "api")]

        var aws = AWSSigV4Auth()
        aws.accessKeyId = "AKIDEXAMPLE"
        aws.secretAccessKey = "aws-secret-value"
        aws.region = "us-east-1"
        aws.service = "execute-api"

        let message = SavedMessage(name: "Hello", format: .json, body: #"{"hello":"world"}"#)
        let webSocket = HTTPRequestModel(
            name: "Live Feed",
            url: "wss://example.com/feed",
            headers: [KeyValuePair(key: "X-Client", value: "relay")],
            connection: .webSocket(WebSocketConfig(
                subprotocols: ["graphql-ws"],
                messages: [message],
                selectedMessageId: message.id,
                pingInterval: 15,
                maximumMessageSize: 1024
            )),
            workspaceId: workspaceId
        )

        let createCharge = HTTPRequestModel(
            name: "Create Charge",
            method: .post,
            url: "https://api.example.com/v1/charges?expand=customer",
            headers: [
                KeyValuePair(key: "Content-Type", value: "application/json"),
                KeyValuePair(key: "X-Disabled", value: "1", enabled: false, description: "Off for now")
            ],
            queryParams: [KeyValuePair(key: "expand", value: "customer")],
            body: .json(#"{"amount": {{amount}}}"#),
            inactiveBodies: [.raw("plain text", contentType: "text/plain")],
            auth: .custom(.basic(username: "user", password: "basic-password-value")),
            documentation: RequestDocumentation(
                summary: "Creates a charge",
                description: "Some *Markdown*.",
                operationId: "createCharge",
                tags: ["charges"],
                isDeprecated: true,
                externalDocs: ExternalDocumentation(url: "https://docs.example.com/charges", description: "Docs")
            ),
            scripts: ScriptSet(preRequest: "pm.variables.set('a', 1)", postResponse: "test('ok', () => {})", isEnabled: false),
            settings: RequestSettings(timeout: 12, followsRedirects: false, maximumRedirects: 3, verifiesCertificates: false),
            workspaceId: workspaceId
        )

        let graphQL = HTTPRequestModel(
            name: "Query Users",
            method: .post,
            url: "https://api.example.com/graphql",
            body: .graphQL(GraphQLBody(query: "query Users { users { id } }", variables: #"{"first": {{count}}}"#, operationName: "Users")),
            auth: .custom(.oauth2(oauth2)),
            workspaceId: workspaceId
        )

        let listRefunds = HTTPRequestModel(
            name: "List Refunds",
            method: HTTPMethod(rawValue: "PROPFIND")!,
            url: "https://api.example.com/v1/refunds",
            body: .formURLEncoded([KeyValuePair(key: "limit", value: "10")]),
            auth: .custom(.awsSigV4(aws)),
            workspaceId: workspaceId
        )

        let upload = HTTPRequestModel(
            name: "Upload",
            method: .put,
            url: "https://api.example.com/upload",
            body: .multipartFormData([MultipartPart(name: "file", value: "/tmp/a.txt", isFile: true, fileName: "a.txt", contentType: "text/plain")]),
            auth: .none,
            workspaceId: workspaceId
        )

        let refunds = CollectionFolder(
            name: "Refunds",
            children: [
                .request(id: listRefunds.id),
                .folder(CollectionFolder(name: "Nested", children: [.request(id: upload.id)]))
            ],
            variables: [KeyValuePair(key: "refundLimit", value: "10")],
            auth: .custom(.bearer(token: "folder-token-value")),
            scripts: ScriptSet(preRequest: "console.log('folder')"),
            settings: RequestSettings(usesProxy: false)
        )

        let payments = Collection(
            name: "Payments",
            items: [.request(id: createCharge.id), .folder(refunds), .request(id: graphQL.id)],
            colorName: "blue",
            iconName: "creditcard",
            variables: [KeyValuePair(key: "amount", value: "100"), KeyValuePair(key: "apiKey", value: "collection-secret-value", secret: true)],
            auth: .custom(.bearer(token: "{{apiToken}}")),
            scripts: ScriptSet(postResponse: "console.log('collection')"),
            settings: RequestSettings(keepsAuthorizationAcrossOrigins: true)
        )
        let streams = Collection(name: "Streams", items: [.request(id: webSocket.id)])

        let workspace = Workspace(
            id: workspaceId,
            name: "Payments API",
            collections: [payments, streams],
            variables: [
                KeyValuePair(key: "baseUrl", value: "https://api.example.com"),
                KeyValuePair(key: "apiToken", value: "workspace-secret-value", secret: true),
                KeyValuePair(key: "off", value: "x", enabled: false, description: "Disabled row")
            ],
            environments: [
                WorkspaceEnvironment(name: "Staging", variables: [KeyValuePair(key: "host", value: "staging.example.com")]),
                WorkspaceEnvironment(name: "Production", variables: [KeyValuePair(key: "password", value: "env-secret-value", secret: true)])
            ],
            auth: .custom(.basic(username: "ws-user", password: "{{user}}:{{pass}}")),
            settings: RequestSettings(timeout: 45),
            certificates: CertificateSettings(
                clientCertificates: [ClientCertificate(name: "Client", hosts: ["api.example.com"], pkcs12: Data("pkcs12-bytes".utf8), passphrase: "cert-passphrase-value")],
                trustedCertificates: [TrustedCertificate(name: "Local CA", der: Data("der-bytes".utf8))]
            )
        )

        let requests = Dictionary(uniqueKeysWithValues: [createCharge, graphQL, listRefunds, upload, webSocket].map { ($0.id, $0) })
        return (workspace, requests)
    }

    /// A small workspace with one collection and the given requests.
    static func simpleWorkspace(requestNames: [String]) -> (workspace: Workspace, requests: [UUID: HTTPRequestModel]) {
        let workspaceId = UUID()
        let requests = requestNames.map { HTTPRequestModel(name: $0, url: "https://example.com/\($0)", workspaceId: workspaceId) }
        let collection = Collection(name: "Main", items: requests.map { .request(id: $0.id) })
        let workspace = Workspace(id: workspaceId, name: "Simple", collections: [collection])
        return (workspace, Dictionary(uniqueKeysWithValues: requests.map { ($0.id, $0) }))
    }

    static func temporaryDirectory() -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("WorkspaceFolderTests-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// A store in a fresh temporary directory, with an in-memory key.
    static func makeStore(keys: InMemorySecretStore = InMemorySecretStore()) -> (store: WorkspaceFolderStore, base: URL) {
        let base = temporaryDirectory()
        let store = WorkspaceFolderStore(
            relayStorageURL: base.appendingPathComponent("workspaces", isDirectory: true),
            secretsURL: base.appendingPathComponent("secrets", isDirectory: true),
            cipher: FieldCipher(keyStore: keys)
        )
        return (store, base)
    }

    /// Every file under `root` by relative path, hidden ones excluded.
    static func files(in root: URL) -> [String: Data] {
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) else { return [:] }
        let rootPath = root.standardizedFileURL.resolvingSymlinksInPath().path
        var result: [String: Data] = [:]
        for case let url as URL in enumerator {
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
            let path = url.standardizedFileURL.resolvingSymlinksInPath().path
            result[String(path.dropFirst(rootPath.count + 1))] = try? Data(contentsOf: url)
        }
        return result
    }

    static func modificationDates(in root: URL) -> [String: Date] {
        var result: [String: Date] = [:]
        for path in files(in: root).keys {
            let url = root.appendingPathComponent(path)
            result[path] = (try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate]) as? Date
        }
        return result
    }

    static func write(_ text: String, to path: String, in root: URL) throws {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    /// The assembled workspace, failing loudly when it's unavailable.
    static func assembled(_ files: [String: Data], secrets: [String: String] = [:]) throws -> WorkspaceDocuments.AssembledWorkspace {
        switch WorkspaceDocuments.assemble(files: files, secrets: secrets) {
        case .workspace(let assembled): return assembled
        case .unavailable(let reason): throw AssemblyFailure(reason: reason)
        }
    }

    struct AssemblyFailure: Error {
        var reason: WorkspaceUnavailability
    }

    static func text(_ data: Data?) -> String {
        data.map { String(decoding: $0, as: UTF8.self) } ?? ""
    }
}
