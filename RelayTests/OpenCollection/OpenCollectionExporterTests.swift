import Foundation
import Testing
@testable import Relay

struct OpenCollectionExporterTests {
    typealias Support = ExportTestSupport

    private func exportAndImport(_ source: ExportSource, options: ExportOptions = ExportOptions()) throws -> (ExportResult, ImportResult) {
        let result = try OpenCollectionExporter.export(source, options: options)
        return (result, try OpenCollectionImporter.importCollection(result.text))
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
                    KeyValuePair(key: "token", value: "{{token}}"),
                    KeyValuePair(key: "off", value: "x", enabled: false, description: "Not sent"),
                ],
                documentation: RequestDocumentation(summary: "Search items", description: "Finds **items**.\n\nFast.", tags: ["items", "search"])
            ),
            Support.request("Purge", method: HTTPMethod(rawValue: "PURGE")!, url: "{{baseUrl}}/cache"),
            Support.request("Create JSON", method: .post, body: .json("{\n  \"name\": \"{{name}}\"\n}")),
            Support.request("Create XML", method: .post, body: .raw("<item/>", contentType: "application/xml")),
            Support.request("Create SPARQL", method: .post, body: .raw("SELECT * WHERE { ?s ?p ?o }", contentType: "application/sparql-query")),
            Support.request("Create Text", method: .post, body: .raw("true", contentType: "text/plain")),
            Support.request("Form", method: .post, body: .formURLEncoded([
                KeyValuePair(key: "a", value: "1"),
                KeyValuePair(key: "b", value: "2", enabled: false, description: "Second"),
            ])),
            Support.request("Upload", method: .post, body: .multipartFormData([
                MultipartPart(name: "meta", value: "{}", contentType: "application/json"),
                MultipartPart(name: "note", value: "hi", enabled: false),
            ])),
            Support.request(
                "Variants",
                method: .post,
                body: .json("{\"a\": 1}"),
                inactiveBodies: [.raw("plain", contentType: "text/plain"), .formURLEncoded([KeyValuePair(key: "x", value: "y")])]
            ),
            Support.request("Query", method: .post, url: "{{baseUrl}}/graphql", body: .graphQL(GraphQLBody(
                query: "query Items { items { id } }",
                variables: "{\n  \"first\": {{count}}\n}"
            ))),
            Support.request(
                "Scripted",
                scripts: ScriptSet(preRequest: "bru.setVar('a', 1);\n\n  console.log('a');  ", postResponse: "test('ok', () => {\n  expect(res.status).to.equal(200);\n});\n"),
                settings: RequestSettings(timeout: 12.5, followsRedirects: false, maximumRedirects: 9, keepsAuthorizationAcrossOrigins: false)
            ),
            Support.request("No Auth", auth: .none),
        ]

        let (_, imported) = try exportAndImport(Support.source(requests: requests))

        try Support.expectSameRequests(imported.requests, requests)
    }

    @Test func webSocketRequestsRoundTrip() throws {
        let first = SavedMessage(name: "Hello", format: .json, body: "{\"type\": \"hello\"}")
        let second = SavedMessage(name: "Ping", format: .text, body: "ping")
        let third = SavedMessage(name: "Bytes", format: .binary, body: "AAEC")
        var config = WebSocketConfig(subprotocols: ["graphql-ws", "{{protocol}}"], messages: [first, second, third], selectedMessageId: second.id)
        config.pingInterval = 15
        let request = Support.request(
            "Socket",
            url: "wss://ws.example.com/feed",
            headers: [KeyValuePair(key: "Origin", value: "https://example.com")],
            queryParams: [KeyValuePair(key: "room", value: "1")],
            auth: .custom(.bearer(token: "{{token}}")),
            scripts: ScriptSet(preRequest: "console.log('connecting');"),
            settings: RequestSettings(timeout: 20),
            connection: .webSocket(config)
        )

        let (result, imported) = try exportAndImport(Support.source(requests: [request]))

        try Support.expectSameRequests(imported.requests, [request])
        #expect(result.text.contains("type: websocket"))
    }

    @Test func everyAuthTypeItHasRoundTrips() throws {
        // OpenCollection has no JWT or Hawk, no empty-parameter OAuth 1 signing, no AWS query
        // signing and no switched-off OAuth 2 parameters.
        let samples = PostmanExporterTests.authSamples.compactMap { auth -> AuthConfig? in
            switch auth {
            case .jwt, .hawk:
                return nil
            case .oauth1(let oauth1) where oauth1.includesEmptyParameters:
                return nil
            case .awsSigV4(var aws):
                aws.placement = .header
                return .awsSigV4(aws)
            case .oauth2(var oauth2):
                oauth2.tokenParams = oauth2.tokenParams.filter(\.enabled)
                return .oauth2(oauth2)
            default:
                return auth
            }
        } + [Self.oauth2WithEverything, Self.oauth1InBody]
        let requests = samples.enumerated().map { index, auth in
            Support.request("Auth \(index)", auth: .custom(auth))
        }

        let (_, imported) = try exportAndImport(Support.source(requests: requests), options: ExportOptions(includesSecrets: true))

        try Support.expectSameRequests(imported.requests, requests)
    }

    @Test func jwtAndHawkAreLeftOutWithAWarning() throws {
        let requests = [
            Support.request("JWT", auth: .custom(.jwt(JWTAuth()))),
            Support.request("Hawk", auth: .custom(.hawk(HawkAuth()))),
            Support.request("Hawk Too", auth: .custom(.hawk(HawkAuth()))),
        ]

        let (result, imported) = try exportAndImport(Support.source(requests: requests))

        #expect(imported.requests.map(\.auth) == [.none, .none, .none])
        #expect(Support.kinds(result).contains(.droppedAuth(name: "JWT Bearer", itemCount: 1)))
        #expect(Support.kinds(result).contains(.droppedAuth(name: "Hawk", itemCount: 2)))
    }

    @Test func foldersKeepTheirOrderVariablesAuthScriptsAndSettings() throws {
        let first = Support.request("Zeta")
        let second = Support.request("Alpha")
        let third = Support.request("Inner")
        let items: [CollectionItem] = [
            .request(id: first.id),
            .folder(
                name: "Admin",
                children: [.folder(name: "Users", children: [.request(id: third.id)], auth: .custom(.bearer(token: "{{adminToken}}")))],
                variables: [KeyValuePair(key: "role", value: "admin"), KeyValuePair(key: "old", value: "x", enabled: false, description: "Old")],
                auth: .none,
                scripts: ScriptSet(preRequest: "console.log('admin');"),
                settings: RequestSettings(timeout: 3)
            ),
            .request(id: second.id),
            .folder(name: "Inherits", children: []),
        ]
        let root = ExportLevel(
            name: "Shop",
            variables: [KeyValuePair(key: "baseUrl", value: "https://shop.example.com")],
            auth: .custom(.basic(username: "{{user}}", password: "{{password}}")),
            scripts: ScriptSet(postResponse: "console.log('done');"),
            settings: RequestSettings(maximumRedirects: 3)
        )

        let (_, imported) = try exportAndImport(Support.source(requests: [first, second, third], items: items, root: root))

        #expect(imported.title == "Shop")
        #expect(Support.rows(imported.variables) == ["baseUrl=https://shop.example.com"])
        #expect(imported.rootAuth == root.auth)
        #expect(imported.collection.scripts == root.scripts)
        #expect(imported.collection.settings == root.settings)
        #expect(imported.collection.items.map { $0.folder?.name ?? "request" } == ["request", "Admin", "request", "Inherits"])
        let admin = try #require(imported.collection.items[1].folder)
        #expect(Support.rows(admin.variables) == ["role=admin", "old=x (off) — Old"])
        #expect(admin.auth == .none)
        #expect(admin.scripts == ScriptSet(preRequest: "console.log('admin');"))
        #expect(admin.settings == RequestSettings(timeout: 3))
        #expect(admin.children.first?.folder?.auth == .custom(.bearer(token: "{{adminToken}}")))
        #expect(imported.collection.items[3].folder?.auth == .inherit)
        try Support.expectSameRequests(imported.requests, [first, third, second])
    }

    // MARK: - Environments

    @Test func carriesEveryEnvironmentWithTheActiveOneAsDefault() throws {
        let local = WorkspaceEnvironment(name: "Local", variables: [
            KeyValuePair(key: "baseUrl", value: "http://localhost:3000"),
            KeyValuePair(key: "apiKey", value: "local-key", secret: true),
        ])
        let production = WorkspaceEnvironment(name: "Production", variables: [
            KeyValuePair(key: "baseUrl", value: "https://shop.example.com", description: "Live"),
            KeyValuePair(key: "debug", value: "true", enabled: false),
        ])
        let request = Support.request("Ping", url: "{{baseUrl}}/ping", headers: [KeyValuePair(key: "X-Key", value: "{{apiKey}}")])
        let source = Support.source(requests: [request], environments: [local, production], activeEnvironmentId: production.id)

        let (omitted, imported) = try exportAndImport(source)
        #expect(imported.environments.map(\.name) == ["Local", "Production"])
        #expect(Support.rows(imported.environments[0].variables) == ["baseUrl=http://localhost:3000", "apiKey= (secret)"])
        #expect(Support.rows(imported.environments[1].variables) == ["baseUrl=https://shop.example.com — Live", "debug=true (off)"])
        #expect(imported.activeEnvironmentId == imported.environments[1].id)
        #expect(!omitted.text.contains("local-key"))
        #expect(Support.kinds(omitted).contains(.emptiedSecretValues(count: 1)))
        #expect(Support.kinds(omitted).undefinedVariableNames.isEmpty)

        let (_, withSecrets) = try exportAndImport(source, options: ExportOptions(includesSecrets: true))
        #expect(Support.rows(withSecrets.environments[0].variables) == ["baseUrl=http://localhost:3000", "apiKey=local-key (secret)"])
    }

    @Test func warnsWhenAnEnvironmentOutranksAFoldersVariables() throws {
        let request = Support.request("Ping", url: "{{baseUrl}}/ping")
        let environment = WorkspaceEnvironment(name: "Local", variables: [KeyValuePair(key: "baseUrl", value: "http://localhost")])
        let source = Support.source(
            requests: [request],
            root: ExportLevel(name: "Users", variables: [KeyValuePair(key: "baseUrl", value: "https://users.example.com")]),
            isFolder: true,
            ancestors: [ExportLevel(name: "Shop")],
            environments: [environment]
        )

        let result = try OpenCollectionExporter.export(source)

        #expect(Support.kinds(result).contains(.environmentsOverrideVariables(["baseUrl"])))
    }

    // MARK: - What the format can't hold

    @Test func reportsWhatTheFormatCantHold() throws {
        let request = Support.request(
            "Other",
            method: .post,
            url: "{{baseUrl}}/graphql",
            body: .graphQL(GraphQLBody(query: "query A { a } query B { b }", variables: "", operationName: "B")),
            inactiveBodies: [.json("{}")],
            documentation: RequestDocumentation(operationId: "op", isDeprecated: true),
            scripts: ScriptSet(preRequest: "pm.environment.set('a', 1);"),
            settings: RequestSettings(followsOriginalMethod: true, verifiesCertificates: false, usesProxy: false)
        )
        let off = Support.request("Off", scripts: ScriptSet(preRequest: "console.log(1);", isEnabled: false))
        var config = WebSocketConfig.starter()
        config.maximumMessageSize = 1024
        let socket = Support.request("Socket", url: "ws://localhost/ws", connection: .webSocket(config))
        let file = Support.request("File", method: .post, body: .multipartFormData([MultipartPart(name: "doc", value: "/tmp/report.pdf", isFile: true)]))

        let result = try OpenCollectionExporter.export(Support.source(requests: [request, off, socket, file]))

        let kinds = Support.kinds(result)
        #expect(kinds.contains(.droppedAlternativeBodies))
        #expect(kinds.contains(.droppedGraphQLOperationNames))
        #expect(kinds.contains(.droppedDocumentationFields(includingTags: false)))
        #expect(kinds.contains(.foreignScriptAPIs(.bruno)))
        #expect(kinds.contains(.droppedDisabledScripts(count: 1)))
        #expect(kinds.contains(.droppedMaximumMessageSizes))
        #expect(kinds.contains(.exportedFileFieldsWithoutFiles(.bruno)))
        #expect(kinds.contains(.droppedSettings(["original-method redirects", "certificate verification", "proxy settings"], .bruno)))
        #expect(result.text.contains("- report.pdf"))
        #expect(!result.text.contains("/tmp/report.pdf"))
    }

    // MARK: - Output

    @Test func writesABundledCollectionThatTheDetectorRecognises() throws {
        let request = Support.request(
            "Ping",
            url: "{{baseUrl}}/ping",
            queryParams: [KeyValuePair(key: "x", value: "1")],
            scripts: ScriptSet(preRequest: "const a = 1;\nconsole.log(a);")
        )
        let environment = WorkspaceEnvironment(name: "Local", variables: [KeyValuePair(key: "baseUrl", value: "http://localhost:3000")])
        let source = Support.source(
            name: "Local API",
            requests: [request],
            root: ExportLevel(name: "Local API", variables: [KeyValuePair(key: "version", value: "1.0")]),
            environments: [environment],
            activeEnvironmentId: environment.id
        )

        let result = try OpenCollectionExporter.export(source)

        #expect(result.fileName == "local-api.yml")
        #expect(result.text == """
        opencollection: "1.0.0"
        info:
          name: Local API
        config:
          environments:
          - name: Local
            variables:
            - name: baseUrl
              value: http://localhost:3000
        request:
          variables:
          - name: version
            value: "1.0"
        items:
        - info:
            name: Ping
            type: http
            seq: 1
          http:
            method: GET
            url: '{{baseUrl}}/ping?x=1'
            params:
            - name: x
              value: "1"
              type: query
            auth: inherit
          runtime:
            scripts:
            - type: before-request
              code: |-
                const a = 1;
                console.log(a);
          settings:
            encodeUrl: true
        bundled: true
        extensions:
          bruno:
            presets:
              defaultEnvironment: Local

        """)
        guard case .collection(let imported) = try ImportFormatDetector.importDocument(result.text) else {
            Issue.record("Expected a collection")
            return
        }
        #expect(imported.format == .openCollection)
    }

    // MARK: - Samples

    static let oauth2WithEverything: AuthConfig = {
        var auth = OAuth2Auth()
        auth.authorizationURL = "https://auth.example.com/authorize"
        auth.tokenURL = "https://auth.example.com/token"
        auth.redirectURI = "https://app.example.com/callback"
        auth.clientId = "client"
        auth.clientSecret = "secret"
        auth.scope = "openid"
        auth.audience = "api"
        auth.authorizationParams = [KeyValuePair(key: "prompt", value: "login")]
        auth.tokenParams = [KeyValuePair(key: "extra", value: "1")]
        auth.placement = .query
        auth.queryParamName = "token"
        auth.sendsIDToken = true
        auth.refreshesAutomatically = false
        auth.fetchesAutomatically = false
        return .oauth2(auth)
    }()

    static let oauth1InBody: AuthConfig = {
        var auth = OAuth1Auth()
        auth.consumerKey = "ck"
        auth.signatureMethod = .plaintext
        auth.placement = .body
        auth.verifier = "v"
        auth.timestamp = "1"
        auth.nonce = "n"
        return .oauth1(auth)
    }()
}
