import Foundation
import Testing
@testable import Relay

struct PostmanExporterTests {
    typealias Support = ExportTestSupport

    private func exportAndImport(_ source: ExportSource, options: ExportOptions = ExportOptions()) throws -> (ExportResult, ImportResult) {
        let result = PostmanExporter.export(source, options: options)
        return (result, try PostmanImporter.importCollection(result.text))
    }

    // MARK: - Round trips

    @Test func requestsRoundTripThroughTheImporter() throws {
        let requests = [
            Support.request(
                "Search",
                url: "https://api.example.com/items/:sku",
                headers: [
                    KeyValuePair(key: "Accept", value: "application/json", description: "What we want"),
                    KeyValuePair(key: "X-Debug", value: "1", enabled: false),
                ],
                queryParams: [
                    KeyValuePair(key: "q", value: "a+b & c#d 50%"),
                    KeyValuePair(key: "k=1", value: "{{token}}"),
                    KeyValuePair(key: "off", value: "x", enabled: false, description: "Not sent"),
                ],
                documentation: RequestDocumentation(description: "Finds **items**.")
            ),
            Support.request("Purge", method: HTTPMethod(rawValue: "PURGE")!, url: "{{baseUrl}}/cache"),
            Support.request("Create JSON", method: .post, body: .json("{\n  \"name\": \"{{name}}\"\n}")),
            Support.request("Create XML", method: .post, body: .raw("<item/>", contentType: "application/xml")),
            Support.request("Create HTML", method: .put, body: .raw("<p>Hi</p>", contentType: "text/html")),
            Support.request("Create Text", method: .post, body: .raw("hello", contentType: "text/plain")),
            Support.request("Form", method: .post, body: .formURLEncoded([
                KeyValuePair(key: "a", value: "1"),
                KeyValuePair(key: "b", value: "2", enabled: false, description: "Second"),
            ])),
            Support.request("Upload", method: .post, body: .multipartFormData([
                MultipartPart(name: "meta", value: "{}", contentType: "application/json"),
                MultipartPart(name: "note", value: "hi", enabled: false),
            ])),
            Support.request("Query", method: .post, url: "{{baseUrl}}/graphql", body: .graphQL(GraphQLBody(
                query: "query Items { items { id } }",
                variables: "{\n  \"first\": {{count}}\n}",
                operationName: "Items"
            ))),
            Support.request(
                "Scripted",
                scripts: ScriptSet(preRequest: "pm.variables.set('a', 1);\n\nconsole.log('a');", postResponse: "pm.test('ok', () => {\n  pm.response.to.have.status(200);\n});"),
                settings: RequestSettings(followsRedirects: false, maximumRedirects: 7, followsOriginalMethod: true, keepsAuthorizationAcrossOrigins: true, verifiesCertificates: false)
            ),
            Support.request("No Auth", auth: .none),
        ]

        let (_, imported) = try exportAndImport(Support.source(requests: requests))

        try Support.expectSameRequests(imported.requests, requests)
    }

    @Test func everyAuthTypeRoundTrips() throws {
        let requests = Self.authSamples.enumerated().map { index, auth in
            Support.request("Auth \(index)", auth: .custom(auth))
        }

        let (result, imported) = try exportAndImport(Support.source(requests: requests), options: ExportOptions(includesSecrets: true))

        try Support.expectSameRequests(imported.requests, requests)
        #expect(!Support.kinds(result).contains { if case .emptiedSecretValues = $0 { true } else if case .unavailableSecretValues = $0 { true } else { false } })
    }

    @Test func foldersKeepTheirVariablesAuthScriptsAndSettings() throws {
        let inner = Support.request("Inner")
        let outer = Support.request("Outer")
        let items: [CollectionItem] = [
            .folder(
                name: "Admin",
                children: [
                    .request(id: outer.id),
                    .folder(name: "Users", children: [.request(id: inner.id)], auth: .custom(.bearer(token: "{{adminToken}}"))),
                ],
                variables: [KeyValuePair(key: "role", value: "admin"), KeyValuePair(key: "old", value: "x", enabled: false)],
                auth: .none,
                scripts: ScriptSet(preRequest: "console.log('admin');"),
                settings: RequestSettings(verifiesCertificates: false)
            ),
        ]
        let root = ExportLevel(
            name: "Shop",
            variables: [KeyValuePair(key: "baseUrl", value: "https://shop.example.com")],
            auth: .custom(.apiKey(APIKeyAuth(key: "X-Key", value: "{{apiKey}}", placement: .header))),
            scripts: ScriptSet(postResponse: "console.log('done');"),
            settings: RequestSettings(maximumRedirects: 3)
        )

        let (_, imported) = try exportAndImport(Support.source(requests: [outer, inner], items: items, root: root))

        #expect(imported.title == "Shop")
        #expect(Support.rows(imported.variables) == ["baseUrl=https://shop.example.com"])
        #expect(imported.rootAuth == root.auth)
        #expect(imported.collection.scripts == root.scripts)
        #expect(imported.collection.settings == root.settings)
        let admin = try #require(imported.collection.items.first?.folder)
        #expect(admin.name == "Admin")
        #expect(Support.rows(admin.variables) == ["role=admin", "old=x (off)"])
        #expect(admin.auth == .none)
        #expect(admin.scripts.preRequest == "console.log('admin');")
        #expect(admin.settings == RequestSettings(verifiesCertificates: false))
        let users = try #require(admin.children.last?.folder)
        #expect(users.auth == .custom(.bearer(token: "{{adminToken}}")))
        try Support.expectSameRequests(imported.requests, [outer, inner])
    }

    // MARK: - Flattening

    @Test func workspaceVariablesAuthAndTheChosenEnvironmentAreFoldedIn() throws {
        let staging = WorkspaceEnvironment(name: "Staging", variables: [KeyValuePair(key: "host", value: "staging.example.com")])
        let production = WorkspaceEnvironment(name: "Production", variables: [KeyValuePair(key: "host", value: "example.com")])
        let request = Support.request("Ping", url: "https://{{host}}/{{version}}/ping?trace={{traceId}}")
        let source = Support.source(
            requests: [request],
            root: ExportLevel(name: "Shop", variables: [KeyValuePair(key: "version", value: "v2")]),
            workspaceVariables: [KeyValuePair(key: "version", value: "v1"), KeyValuePair(key: "host", value: "localhost")],
            workspaceAuth: .custom(.bearer(token: "{{token}}")),
            environments: [staging, production],
            activeEnvironmentId: staging.id,
            globalVariables: [
                KeyValuePair(key: "traceId", value: "{{traceRoot}}-1"),
                KeyValuePair(key: "traceRoot", value: "abc"),
                KeyValuePair(key: "unused", value: "x"),
            ],
            globalAuth: .custom(.basic(username: "global", password: "pw"))
        )

        let (result, imported) = try exportAndImport(source, options: ExportOptions(environmentId: production.id))

        #expect(Support.rows(imported.variables) == ["version=v2", "host=example.com", "traceId={{traceRoot}}-1", "traceRoot=abc"])
        #expect(imported.rootAuth == .custom(.bearer(token: "{{token}}")))
        // Every variable it uses is defined except the token.
        #expect(Support.kinds(result).contains(.undefinedVariables(["token"], context: .export)))
    }

    @Test func aFolderExportTakesWhatItInheritsFromItsCollectionAndFolders() throws {
        let request = Support.request("Ping")
        let collection = ExportLevel(
            name: "Shop",
            variables: [KeyValuePair(key: "a", value: "collection"), KeyValuePair(key: "b", value: "collection")],
            auth: .custom(.bearer(token: "{{token}}")),
            scripts: ScriptSet(preRequest: "const x = 1;\nreturn;"),
            settings: RequestSettings(timeout: 10, maximumRedirects: 4)
        )
        let parent = ExportLevel(
            name: "Admin",
            variables: [KeyValuePair(key: "a", value: "parent")],
            scripts: ScriptSet(preRequest: "console.log('off');", isEnabled: false),
            settings: RequestSettings(maximumRedirects: 6)
        )
        let root = ExportLevel(
            name: "Users",
            variables: [KeyValuePair(key: "b", value: "own", enabled: false)],
            scripts: ScriptSet(preRequest: "const x = 2;", postResponse: "console.log(x);"),
            settings: RequestSettings(followsRedirects: false)
        )

        let (_, imported) = try exportAndImport(Support.source(requests: [request], root: root, isFolder: true, ancestors: [collection, parent]))

        #expect(imported.title == "Users")
        #expect(Support.rows(imported.variables) == ["a=parent", "b=collection"])
        #expect(imported.rootAuth == .custom(.bearer(token: "{{token}}")))
        #expect(imported.collection.settings == RequestSettings(timeout: nil, followsRedirects: false, maximumRedirects: 6))
        #expect(imported.collection.scripts.preRequest == "// From \"Shop\"\n(async function () {\nconst x = 1;\nreturn;\n})();\n\nconst x = 2;")
        #expect(imported.collection.scripts.postResponse == "console.log(x);")
    }

    // MARK: - Secrets

    @Test func secretsAreLeftEmptyUnlessIncluded() throws {
        let request = Support.request("Login", auth: .custom(.basic(username: "ada", password: "hunter2")))
        let referenced = Support.request("Token", auth: .custom(.bearer(token: "{{token}}")))
        let source = Support.source(
            requests: [request, referenced],
            root: ExportLevel(name: "Shop", variables: [
                KeyValuePair(key: "token", value: "abc", secret: true),
                KeyValuePair(key: "lost", value: "", secret: true, isValueMissing: true),
                KeyValuePair(key: "plain", value: "visible"),
            ])
        )

        let (omitted, imported) = try exportAndImport(source)
        #expect(Support.rows(imported.variables) == ["token=", "lost=", "plain=visible"])
        #expect(imported.requests[0].auth == .custom(.basic(username: "ada", password: "")))
        #expect(imported.requests[1].auth == .custom(.bearer(token: "{{token}}")))
        #expect(!omitted.text.contains("hunter2"))
        #expect(!omitted.text.contains("\"abc\""))
        #expect(Support.kinds(omitted).contains(.emptiedSecretValues(count: 2)))
        #expect(Support.kinds(omitted).contains(.unavailableSecretValues(count: 1)))

        let (included, reimported) = try exportAndImport(source, options: ExportOptions(includesSecrets: true))
        #expect(Support.rows(reimported.variables) == ["token=abc", "lost=", "plain=visible"])
        #expect(reimported.requests[0].auth == .custom(.basic(username: "ada", password: "hunter2")))
        #expect(!Support.kinds(included).contains { if case .emptiedSecretValues = $0 { true } else { false } })
    }

    // MARK: - What Postman can't hold

    @Test func reportsWhatPostmanCantHold() throws {
        let webSocket = Support.request("Socket", url: "wss://example.com", connection: .webSocket(.starter()))
        let other = Support.request(
            "Other",
            method: .post,
            headers: [],
            body: .raw("a,b", contentType: "text/csv"),
            inactiveBodies: [.json("{}")],
            documentation: RequestDocumentation(summary: "Sum", description: "Desc", operationId: "op"),
            scripts: ScriptSet(preRequest: "bru.setVar('a', 1);"),
            settings: RequestSettings(timeout: 5)
        )
        let file = Support.request("File", method: .post, body: .multipartFormData([MultipartPart(name: "doc", value: "/tmp/report.pdf", isFile: true)]))

        let (result, imported) = try exportAndImport(Support.source(requests: [webSocket, other, file]))

        #expect(result.requestCount == 2)
        #expect(result.skippedCount == 1)
        let kinds = Support.kinds(result)
        #expect(kinds.contains(.droppedWebSocketRequests(count: 1)))
        #expect(kinds.contains(.droppedInactiveBodies))
        #expect(kinds.contains(.exportedFileFieldsWithoutFiles(.postman)))
        #expect(kinds.contains(.droppedDocumentationFields(includingTags: true)))
        #expect(kinds.contains(.foreignScriptAPIs(.postman)))
        #expect(kinds.contains(.droppedSettings(["timeouts"], .postman)))
        // The CSV type becomes a header, and the summary joins the description.
        #expect(imported.requests[0].body == .raw("a,b", contentType: "text/csv"))
        #expect(Support.rows(imported.requests[0].headers) == ["Content-Type=text/csv"])
        #expect(imported.requests[0].documentation.description == "Sum\n\nDesc")
        #expect(result.text.contains("\"src\": \"report.pdf\""))
        #expect(!result.text.contains("/tmp/report.pdf"))
    }

    // MARK: - Output

    @Test func writesAVersion21CollectionThatTheDetectorRecognises() throws {
        let request = Support.request("Ping", url: "http://localhost:8080/v1/ping?x=1#top", queryParams: [KeyValuePair(key: "y", value: "2")])
        var source = Support.source(name: "Local", requests: [request])
        source.id = UUID(uuidString: "6F9619FF-8B86-D011-B42D-00C04FC964FF")!

        let result = PostmanExporter.export(source)

        #expect(result.fileName == "local.postman_collection.json")
        #expect(result.text == """
        {
          "info": {
            "_postman_id": "6f9619ff-8b86-d011-b42d-00c04fc964ff",
            "name": "Local",
            "schema": "https://schema.getpostman.com/json/collection/v2.1.0/collection.json"
          },
          "item": [
            {
              "name": "Ping",
              "request": {
                "method": "GET",
                "header": [],
                "url": {
                  "raw": "http://localhost:8080/v1/ping?x=1&y=2#top",
                  "protocol": "http",
                  "host": [
                    "localhost"
                  ],
                  "port": "8080",
                  "path": [
                    "v1",
                    "ping"
                  ],
                  "query": [
                    {
                      "key": "x",
                      "value": "1"
                    },
                    {
                      "key": "y",
                      "value": "2"
                    }
                  ],
                  "hash": "top"
                }
              },
              "response": []
            }
          ],
          "auth": {
            "type": "noauth"
          }
        }

        """)
        guard case .collection(let imported) = try ImportFormatDetector.importDocument(result.text) else {
            Issue.record("Expected a collection")
            return
        }
        #expect(imported.format == .postman)
        #expect(imported.formatVersion == "2.1")
    }

    // MARK: - Samples

    static let authSamples: [AuthConfig] = {
        var aws = AWSSigV4Auth()
        aws.accessKeyId = "AKIA"
        aws.secretAccessKey = "secret"
        aws.sessionToken = "session"
        aws.region = "eu-west-1"
        aws.service = "execute-api"
        aws.placement = .query

        var hawk = HawkAuth()
        hawk.id = "id"
        hawk.key = "key"
        hawk.algorithm = .sha1
        hawk.ext = "ext"
        hawk.app = "app"
        hawk.dlg = "dlg"
        hawk.includesPayloadHash = true

        var oauth1 = OAuth1Auth()
        oauth1.consumerKey = "ck"
        oauth1.consumerSecret = "cs"
        oauth1.token = "t"
        oauth1.tokenSecret = "ts"
        oauth1.signatureMethod = .hmacSHA256
        oauth1.callback = "https://cb"
        oauth1.realm = "r"
        oauth1.includesVersion = false
        oauth1.placement = .query
        oauth1.includesBodyHash = true
        oauth1.includesEmptyParameters = true

        var jwt = JWTAuth()
        jwt.algorithm = .hs384
        jwt.secret = "s"
        jwt.secretIsBase64 = true
        jwt.payload = "{\"sub\":\"1\"}"
        jwt.extraHeader = "{\"kid\":\"k\"}"
        jwt.placement = .query
        jwt.queryParamName = "jwt"

        var code = OAuth2Auth()
        code.authorizationURL = "https://auth.example.com/authorize"
        code.tokenURL = "https://auth.example.com/token"
        code.refreshURL = "https://auth.example.com/refresh"
        code.redirectURI = "https://app.example.com/callback"
        code.clientId = "client"
        code.clientSecret = "secret"
        code.scope = "read write"
        code.audience = "api"
        code.resource = "https://api.example.com"
        code.state = "xyz"
        code.pkceMethod = .plain
        code.clientAuthentication = .body
        code.authorizationParams = [KeyValuePair(key: "prompt", value: "consent")]
        code.tokenParams = [KeyValuePair(key: "extra", value: "1", enabled: false)]
        code.headerPrefix = "Token"

        var noPKCE = OAuth2Auth()
        noPKCE.usesPKCE = false
        noPKCE.tokenURL = "https://auth.example.com/token"
        noPKCE.placement = .query

        var credentials = OAuth2Auth()
        credentials.grantType = .clientCredentials
        credentials.tokenURL = "https://auth.example.com/token"
        credentials.clientId = "machine"
        credentials.clientSecret = "{{clientSecret}}"

        return [
            .bearer(token: "token"),
            .basic(username: "user", password: "pass"),
            .apiKey(APIKeyAuth(key: "X-Key", value: "v", placement: .header)),
            .apiKey(APIKeyAuth(key: "key", value: "v", placement: .query)),
            .digest(DigestAuth(username: "u", password: "p")),
            .ntlm(NTLMAuth(username: "u", password: "p", domain: "CORP")),
            .awsSigV4(aws),
            .hawk(hawk),
            .oauth1(oauth1),
            .jwt(jwt),
            .oauth2(code),
            .oauth2(noPKCE),
            .oauth2(credentials),
        ]
    }()
}
