import Foundation
import Testing
@testable import Relay

struct OpenCollectionImporterTests {
    /// A bundled collection, written the way Bruno writes YAML.
    static let sampleCollection = """
    opencollection: 1.0.0

    info:
      name: Shop API
      version: "2"

    config:
      environments:
        - name: Local
          variables:
            - name: baseUrl
              value: http://localhost:3000
            - name: apiKey
              secret: true
        - name: Production
          variables:
            - name: baseUrl
              value: https://shop.example.com

    request:
      auth:
        type: bearer
        token: "{{apiKey}}"
      headers:
        - name: X-Client
          value: relay
      variables:
        - name: version
          value: v1

    extensions:
      bruno:
        presets:
          defaultEnvironment: Production

    items:
      - info:
          name: Orders
          type: folder
          seq: 2
        request:
          auth: inherit
        items:
          - info:
              name: Create Order
              type: http
              seq: 1
            http:
              method: POST
              url: "{{baseUrl}}/{{version}}/orders"
              headers:
                - name: Content-Type
                  value: application/json
              body:
                type: json
                data: |-
                  {"item": 1}
              auth: inherit
            runtime:
              assertions:
                - expression: res.status
                  operator: eq
                  value: "201"
            settings:
              encodeUrl: true
              timeout: 0
              followRedirects: true
              maxRedirects: 5
              forwardAuthorizationHeader: true
      - info:
          name: Get Product
          type: http
          seq: 1
        http:
          method: GET
          url: "{{baseUrl}}/products/:id?expand=1"
          params:
            - name: expand
              value: "1"
              type: query
            - name: debug
              value: "true"
              type: query
              disabled: true
            - name: id
              value: "7"
              type: path
          auth: inherit
        docs: Returns one product.
    """

    private static func collection(items: String, request: String = "", extra: String = "") -> String {
        """
        opencollection: 1.0.0
        info:
          name: Test
        \(request.isEmpty ? "" : "request:\n" + request.indented(2))
        \(extra)
        items:
        \(items.indented(2))
        """
    }

    private static func httpItem(_ http: String, name: String = "Request", extra: String = "") -> String {
        """
        - info:
            name: \(name)
            type: http
          http:
        \(http.indented(4))
        \(extra.indented(2))
        """
    }

    private func importItems(_ items: String, request: String = "", extra: String = "") throws -> ImportResult {
        try OpenCollectionImporter.importCollection(Self.collection(items: items, request: request, extra: extra))
    }

    private func onlyRequest(_ http: String, extra: String = "") throws -> HTTPRequestModel {
        let result = try importItems(Self.httpItem(http, extra: extra))
        return try #require(result.requests.first)
    }

    private func kinds(_ result: ImportResult) -> [ConversionWarning] {
        result.warnings.kinds
    }

    // MARK: Structure

    @Test func importsTheSampleCollection() throws {
        let result = try OpenCollectionImporter.importCollection(Self.sampleCollection)

        #expect(result.format == .openCollection)
        #expect(result.formatDescription == "OpenCollection 1.0.0")
        #expect(result.actionName == "Import OpenCollection")
        #expect(result.title == "Shop API")
        #expect(result.apiVersion == "2")
        #expect(result.folderCount == 1)
        #expect(result.rootAuth == .bearer(token: "{{apiKey}}"))
        #expect(result.variables.map(\.key) == ["version"])

        // Sorted by seq: the request with seq 1 comes before the folder with seq 2.
        let items = result.collection.items
        #expect(items.count == 2)
        guard case .request(let firstId) = items[0], case .folder(let orders) = items[1] else {
            Issue.record("Unexpected tree \(items)")
            return
        }
        let product = try #require(result.requests.first { $0.id == firstId })
        #expect(product.name == "Get Product")
        #expect(product.url == "{{baseUrl}}/products/7")
        #expect(product.queryParams.map(\.key) == ["expand", "debug"])
        #expect(product.queryParams.map(\.enabled) == [true, false])
        #expect(product.documentation.description == "Returns one product.")
        #expect(product.auth == .inherit)
        #expect(product.headers.map(\.key) == ["X-Client"])

        #expect(orders.name == "Orders")
        #expect(orders.auth == .inherit)
        guard case .request(let orderId) = orders.children.first else {
            Issue.record("Expected a request in Orders")
            return
        }
        let order = try #require(result.requests.first { $0.id == orderId })
        #expect(order.method == .post)
        #expect(order.body == .json(#"{"item": 1}"#))
        #expect(order.headers.map(\.key) == ["X-Client", "Content-Type"])
        // Bruno's defaults aren't copied onto every request.
        #expect(order.settings.isEmpty)
        #expect(order.scripts.postResponse.contains(#"test("res.status eq 201""#))
    }

    @Test func importsEnvironmentsAndPicksBrunosDefault() throws {
        let result = try OpenCollectionImporter.importCollection(Self.sampleCollection)

        #expect(result.environments.map(\.name) == ["Local", "Production"])
        let local = result.environments[0]
        #expect(local.variables.map(\.key) == ["baseUrl", "apiKey"])
        #expect(local.variables[1].secret)
        #expect(local.variables[1].value.isEmpty)
        #expect(result.activeEnvironmentId == result.environments[1].id)
        #expect(kinds(result).contains(.emptySecretValues(count: 1)))
        // Variables the environments define aren't reported as undefined.
        #expect(kinds(result).undefinedVariableNames.isEmpty)
    }

    @Test func aFolderFileAloneAsksForTheFolder() {
        #expect(throws: ImportError.invalid(OpenCollectionImporter.folderPartMessage)) {
            try OpenCollectionImporter.importCollection("opencollection: 1.0.0\ninfo:\n  name: Shop\n")
        }
    }

    @Test func aCollectionWithoutRequestsIsRefused() {
        #expect(throws: ImportError.invalid("The collection has no requests to import.")) {
            try OpenCollectionImporter.importCollection("opencollection: 1.0.0\ninfo: { name: Empty }\nitems: []\n")
        }
    }

    @Test func itemsWithoutSeqKeepTheirOrderAfterTheOthers() throws {
        let result = try importItems("""
        - info: { name: B, type: http }
          http: { method: GET, url: https://b }
        - info: { name: A, type: http }
          http: { method: GET, url: https://a }
        - info: { name: C, type: http, seq: 1 }
          http: { method: GET, url: https://c }
        """)
        #expect(result.requests.map(\.name) == ["C", "B", "A"])
    }

    @Test func unsupportedItemsAreSkippedWithWarnings() throws {
        let result = try importItems("""
        - info: { name: Ping, type: grpc }
          grpc: { url: grpc://x, method: Ping }
        - type: script
          script: "const x = 1;"
        - info: { name: Ok, type: http }
          http: { method: GET, url: https://ok }
        """)
        #expect(result.requests.map(\.name) == ["Ok"])
        #expect(result.skippedRequestCount == 1)
        #expect(kinds(result).contains(.skippedGRPCRequests(count: 1)))
        #expect(kinds(result).contains(.droppedScriptFiles(count: 1)))
    }

    // MARK: Requests

    @Test func pathParametersWithoutValuesBecomePlaceholders() throws {
        let result = try importItems(Self.httpItem("method: GET\nurl: https://x/users/:userId/posts"))
        #expect(result.requests[0].url == "https://x/users/{{userId}}/posts")
        #expect(kinds(result).contains(.pathVariablesWithoutValues(count: 1)))
        #expect(kinds(result).undefinedVariableNames.isEmpty)
    }

    @Test func queryStaysInTheURLWhenThereAreNoQueryParams() throws {
        let request = try onlyRequest("method: GET\nurl: https://x/search?q=a%20b&page=2")
        #expect(request.url == "https://x/search")
        #expect(request.queryParams.map(\.key) == ["q", "page"])
        #expect(request.queryParams.first?.value == "a b")
    }

    @Test func customMethodsImportAndInvalidOnesAreSkipped() throws {
        let result = try importItems("""
        - info: { name: Find, type: http }
          http: { method: propfind, url: https://x }
        - info: { name: Bad, type: http }
          http: { method: "NOT VALID", url: https://x }
        """)
        #expect(result.requests.map(\.method.rawValue) == ["PROPFIND"])
        #expect(result.skippedRequestCount == 1)
    }

    @Test func headersInheritedFromFoldersAreCopiedAndOverridden() throws {
        let result = try importItems("""
        - info: { name: F, type: folder }
          request:
            headers:
              - { name: X-Folder, value: f }
              - { name: X-Shared, value: folder }
              - { name: X-Off, value: o, disabled: true }
          items:
            - info: { name: R, type: http }
              http:
                method: GET
                url: https://x
                headers:
                  - { name: x-shared, value: request }
        """, request: "headers:\n  - { name: X-Shared, value: collection }\n  - { name: X-Root, value: r }")

        let request = try #require(result.requests.first)
        #expect(request.headers.map(\.key) == ["X-Root", "X-Folder", "x-shared"])
        #expect(request.headers.map(\.value) == ["r", "f", "request"])
        #expect(kinds(result).contains(.copiedInheritedHeaders))
    }

    @Test func bodyTypesMapToRelayBodies() throws {
        func body(_ yaml: String, headers: String = "") throws -> RequestBody {
            try onlyRequest("method: POST\nurl: https://x\n\(headers)body:\n\(yaml.indented(2))").body
        }
        #expect(try body("type: text\ndata: hello") == .raw("hello", contentType: "text/plain"))
        #expect(try body("type: xml\ndata: <a/>") == .raw("<a/>", contentType: "application/xml"))
        #expect(try body("type: sparql\ndata: SELECT 1") == .raw("SELECT 1", contentType: "application/sparql-query"))
        #expect(try body("type: text\ndata: \"{}\"", headers: "headers:\n  - { name: Content-Type, value: application/vnd.api+json }\n") == .json("{}"))
        #expect(try body("type: json\ndata: \"\"") == .none)

        guard case .formURLEncoded(let pairs) = try body("type: form-urlencoded\ndata:\n  - { name: a, value: \"1\" }\n  - { name: b, value: \"2\", disabled: true }") else {
            Issue.record("Expected a form body")
            return
        }
        #expect(pairs.map(\.key) == ["a", "b"])
        #expect(pairs.map(\.enabled) == [true, false])
    }

    @Test func multipartFilePartsAreDropped() throws {
        let result = try importItems(Self.httpItem("""
        method: POST
        url: https://x
        body:
          type: multipart-form
          data:
            - { name: note, type: text, value: hi, contentType: text/plain }
            - { name: upload, type: file, value: [./a.png] }
        """))
        guard case .multipartFormData(let parts) = result.requests[0].body else {
            Issue.record("Expected a multipart body")
            return
        }
        #expect(parts.map(\.name) == ["note"])
        #expect(parts.first?.contentType == "text/plain")
        #expect(kinds(result).contains(.droppedFileFields))
    }

    @Test func bodyVariantsKeepTheSelectedOneAndTheOthersAsInactiveBodies() throws {
        let result = try importItems(Self.httpItem("""
        method: POST
        url: https://x
        body:
          - title: Text
            body: { type: text, data: plain }
          - title: Chosen
            selected: true
            body: { type: json, data: "{}" }
          - title: Another JSON
            body: { type: json, data: "[]" }
        """))
        let request = result.requests[0]
        #expect(request.body == .json("{}"))
        #expect(request.inactiveBodies == [.raw("plain", contentType: "text/plain")])
        #expect(kinds(result).contains(.droppedBodyVariants))
    }

    @Test func getRequestsLoseTheirBody() throws {
        let result = try importItems(Self.httpItem("method: GET\nurl: https://x\nbody: { type: json, data: \"{}\" }"))
        #expect(result.requests[0].method == .get)
        #expect(result.requests[0].body == .none)
        #expect(kinds(result).contains(.droppedBodies(count: 1)))
    }

    @Test func graphQLRequestsBecomeGraphQLBodies() throws {
        let result = try importItems("""
        - info: { name: Me, type: graphql }
          graphql:
            url: https://x/graphql
            body:
              query: "query { me { id } }"
              variables: '{"a": {{token}}}'
        """)
        let request = try #require(result.requests.first)
        #expect(request.method == .post)
        #expect(request.body == .graphQL(GraphQLBody(query: "query { me { id } }", variables: #"{"a": {{token}}}"#, operationName: "")))
    }

    @Test func webSocketRequestsKeepMessagesAndSubprotocols() throws {
        let result = try importItems("""
        - info: { name: Feed, type: websocket }
          websocket:
            url: https://x/feed
            headers:
              - { name: Sec-WebSocket-Protocol, value: "graphql-ws, json" }
              - { name: X-Token, value: t }
            message:
              - title: Hello
                message: { type: json, data: '{"hi": 1}' }
              - title: Raw
                selected: true
                message: { type: binary, data: AAEC }
              - title: Broken
                message: { type: binary, data: "not base64!" }
          settings:
            timeout: 5000
            keepAliveInterval: 30000
          runtime:
            scripts:
              - { type: before-request, code: a() }
              - { type: after-response, code: b() }
        """)
        let request = try #require(result.requests.first)
        let config = try #require(request.connection?.webSocket)
        #expect(request.url == "wss://x/feed")
        #expect(request.headers.map(\.key) == ["X-Token"])
        #expect(config.subprotocols == ["graphql-ws", "json"])
        #expect(config.messages.map(\.name) == ["Hello", "Raw", "Broken"])
        #expect(config.messages.map(\.format) == [.json, .binary, .text])
        #expect(config.selectedMessage?.name == "Raw")
        #expect(config.pingInterval == 30)
        #expect(request.settings.timeout == 5)
        #expect(request.scripts.preRequest == "a()")
        #expect(request.scripts.postResponse.isEmpty)
        #expect(kinds(result).contains(.binaryMessagesAsText(count: 1)))
        #expect(kinds(result).contains(.droppedWebSocketPostResponseScripts))
    }

    @Test func settingsKeepOnlyWhatDiffersFromBrunosDefaults() throws {
        let result = try importItems(Self.httpItem("method: GET\nurl: https://x", extra: """
        settings:
          encodeUrl: false
          timeout: 2500
          followRedirects: false
          maxRedirects: 10
          forwardAuthorizationHeader: false
          omitHeaders: [User-Agent]
        """))
        let settings = result.requests[0].settings
        #expect(settings.timeout == 2.5)
        #expect(settings.followsRedirects == false)
        #expect(settings.maximumRedirects == 10)
        #expect(settings.keepsAuthorizationAcrossOrigins == false)
        #expect(kinds(result).contains(.unmappedSettings(["encodeUrl", "omitHeaders"])))
    }

    @Test func docsAndTagsBecomeDocumentation() throws {
        let request = try onlyRequest("method: GET\nurl: https://x", extra: "docs: \"# Notes\"")
        #expect(request.documentation.description == "# Notes")

        let result = try importItems("""
        - info:
            name: R
            type: http
            description: Lists things.
            tags: [smoke, v2]
          http: { method: GET, url: https://x }
        """)
        #expect(result.requests[0].documentation.summary == "Lists things.")
        #expect(result.requests[0].documentation.tags == ["smoke", "v2"])
    }

    // MARK: Auth

    @Test func authFollowsBrunosInheritanceRules() throws {
        let result = try importItems("""
        - info: { name: Inherits, type: folder }
          request: { auth: inherit }
          items:
            - info: { name: A, type: http }
              http: { method: GET, url: https://a, auth: inherit }
        - info: { name: Silent, type: folder }
          items:
            - info: { name: B, type: http }
              http: { method: GET, url: https://b, auth: inherit }
        - info: { name: C, type: http }
          http: { method: GET, url: https://c }
        """, request: "auth: { type: basic, username: u, password: p }")

        #expect(result.rootAuth == .basic(username: "u", password: "p"))
        let folders = result.collection.items.compactMap(\.folder)
        // A folder written without auth turns it off, as Bruno reads it.
        #expect(folders.map(\.auth) == [.inherit, AuthPolicy.none])
        #expect(result.requests.map(\.auth) == [.inherit, .inherit, AuthPolicy.none])
    }

    @Test func mapsEachAuthType() throws {
        func auth(_ yaml: String) throws -> AuthPolicy {
            try onlyRequest("method: GET\nurl: https://x\nauth:\n\(yaml.indented(2))").auth
        }
        #expect(try auth("type: bearer\ntoken: t") == .bearer(token: "t"))
        #expect(try auth("type: apikey\nkey: X-Key\nvalue: v\nplacement: query") == .custom(.apiKey(APIKeyAuth(key: "X-Key", value: "v", placement: .query))))
        #expect(try auth("type: digest\nusername: u\npassword: p") == .custom(.digest(DigestAuth(username: "u", password: "p"))))
        #expect(try auth("type: ntlm\nusername: u\npassword: p\ndomain: d") == .custom(.ntlm(NTLMAuth(username: "u", password: "p", domain: "d"))))

        guard case .custom(.awsSigV4(let aws)) = try auth("type: awsv4\naccessKeyId: a\nsecretAccessKey: s\nservice: execute-api\nregion: eu-west-1") else {
            Issue.record("Expected AWS SigV4")
            return
        }
        #expect(aws.accessKeyId == "a")
        #expect(aws.region == "eu-west-1")

        guard case .custom(.oauth1(let oauth1)) = try auth("type: oauth1\nconsumerKey: ck\naccessToken: at\nsignatureMethod: HMAC-SHA256\nplacement: query") else {
            Issue.record("Expected OAuth 1")
            return
        }
        #expect(oauth1.consumerKey == "ck")
        #expect(oauth1.token == "at")
        #expect(oauth1.signatureMethod == .hmacSHA256)
        #expect(oauth1.placement == .query)
    }

    @Test func mapsOAuth2FlowsAsBrunoReadsThem() throws {
        let request = try onlyRequest("""
        method: GET
        url: https://x
        auth:
          type: oauth2
          flow: authorization_code
          authorizationUrl: https://id/authorize
          accessTokenUrl: https://id/token
          callbackUrl: https://app/callback
          credentials: { clientId: c, clientSecret: s, placement: body }
          scope: read write
          pkce: { method: plain }
          tokenConfig:
            placement: { header: Token }
            source: id_token
          settings: { autoFetchToken: false, autoRefreshToken: true }
          additionalParameters:
            authorizationRequest:
              - { name: prompt, value: consent, placement: query }
            accessTokenRequest:
              - { name: audience, value: api, placement: body }
              - { name: X-Extra, value: h, placement: header }
        """)
        guard case .custom(.oauth2(let oauth2)) = request.auth else {
            Issue.record("Expected OAuth 2")
            return
        }
        #expect(oauth2.grantType == .authorizationCode)
        #expect(oauth2.usesPKCE)
        #expect(oauth2.pkceMethod == .plain)
        #expect(oauth2.clientAuthentication == .body)
        #expect(oauth2.redirectURI == "https://app/callback")
        #expect(oauth2.headerPrefix == "Token")
        #expect(oauth2.sendsIDToken)
        #expect(!oauth2.fetchesAutomatically)
        #expect(oauth2.authorizationParams.map(\.key) == ["prompt"])
        #expect(oauth2.audience == "api")
        #expect(oauth2.tokenParams.isEmpty)

        // Without a pkce block, Bruno doesn't use PKCE.
        let plain = try onlyRequest("method: GET\nurl: https://x\nauth: { type: oauth2, flow: authorization_code }")
        guard case .custom(.oauth2(let noPKCE)) = plain.auth else {
            Issue.record("Expected OAuth 2")
            return
        }
        #expect(!noPKCE.usesPKCE)
    }

    @Test func unsupportedAuthIsCountedAndTurnedOff() throws {
        let result = try importItems("""
        - info: { name: W, type: http }
          http: { method: GET, url: https://x, auth: { type: wsse, username: u, password: p } }
        - info: { name: P, type: http }
          http: { method: GET, url: https://x, auth: { type: oauth2, flow: resource_owner_password_credentials } }
        """)
        #expect(result.requests.map(\.auth) == [AuthPolicy.none, AuthPolicy.none])
        #expect(kinds(result).contains(.unsupportedAuth(name: "WSSE", count: 1)))
        #expect(kinds(result).contains(.unsupportedAuth(name: "OAuth 2.0 (password grant)", count: 1)))
    }

    @Test func unsupportedCollectionAuthTurnsAuthOff() throws {
        let result = try importItems("""
        - info: { name: A, type: http }
          http: { method: GET, url: https://a, auth: inherit }
        - info: { name: B, type: http }
          http: { method: GET, url: https://b, auth: { type: basic, username: u, password: p } }
        """, request: "auth: { type: wsse, username: u, password: p }")

        #expect(result.rootAuth == AuthPolicy.none)
        #expect(result.requests.map(\.auth) == [AuthPolicy.none, .basic(username: "u", password: "p")])
        #expect(kinds(result).filter { if case .unsupportedAuth = $0 { true } else { false } } == [
            .unsupportedAuth(name: "WSSE", count: 1)
        ])
    }

    // MARK: Variables And Scripts

    @Test func variablesTakeTypedAndSelectedValues() throws {
        let result = try importItems(Self.httpItem("method: GET\nurl: \"{{host}}\""), request: """
        variables:
          - name: host
            value:
              - { title: Prod, value: https://prod }
              - { title: Dev, selected: true, value: https://dev }
          - name: count
            value: { type: number, data: "3" }
          - name: "my var"
            value: x
        """)
        #expect(result.variables.map(\.key) == ["host", "count", "my_var"])
        #expect(result.variables.map(\.value) == ["https://dev", "3", "x"])
        #expect(kinds(result).contains(.renamedVariables([ImportPlan.VariableRename(from: "my var", to: "my_var")])))
    }

    @Test func requestFeaturesBecomeUnapprovedScripts() throws {
        let result = try importItems(Self.httpItem("method: GET\nurl: https://x", extra: """
        runtime:
          variables:
            - { name: page, value: "2" }
          actions:
            - type: set-variable
              selector: { expression: res.body.token, method: jsonq }
              variable: { name: token, scope: runtime }
          scripts:
            - { type: before-request, code: "console.log(1);" }
        """))
        let scripts = result.requests[0].scripts
        #expect(scripts.preRequest.contains(#"bru.setVar("page", "2");"#))
        #expect(scripts.preRequest.hasSuffix("console.log(1);"))
        #expect(scripts.postResponse.contains(#"bru.setEnvVar("token", (res.body.token));"#))
        #expect(scripts.isEnabled)
        #expect(result.hasScripts)
        #expect(kinds(result).contains(.convertedBrunoFeatures))
        #expect(kinds(result).contains(.scriptsNeedApproval(itemCount: 1)))
    }

    @Test func variablesTheScriptsSetArentReportedAsUndefined() throws {
        let result = try importItems("""
        - info: { name: Login, type: http, seq: 1 }
          http: { method: POST, url: https://x/login }
          runtime:
            actions:
              - type: set-variable
                selector: { expression: res.body.token, method: jsonq }
                variable: { name: token, scope: runtime }
        - info: { name: Me, type: http, seq: 2 }
          http: { method: GET, url: "https://x/users/{{userId}}?t={{token}}" }
          runtime:
            variables:
              - { name: userId, value: "7" }
        """)
        #expect(kinds(result).undefinedVariableNames.isEmpty)
    }

    @Test func undefinedAndProcessEnvironmentVariablesAreReportedSeparately() throws {
        let result = try importItems(Self.httpItem("method: GET\nurl: \"{{host}}/{{process.env.TOKEN}}\""))
        #expect(kinds(result).contains(.processEnvironmentVariables(["process.env.TOKEN"])))
        #expect(kinds(result).contains(.undefinedVariables(["host"], context: .collection)))
    }

    @Test func environmentFeaturesRelayLacksAreReported() throws {
        let result = try importItems(Self.httpItem("method: GET\nurl: https://x"), extra: """
        config:
          proxy: { inherit: false, config: { hostname: proxy } }
          environments:
            - name: Child
              extends: Base
              dotEnvFilePath: .env
              variables: []
        """)
        #expect(kinds(result).contains(.extendedEnvironments(count: 1)))
        #expect(kinds(result).contains(.droppedDotEnvFiles))
        #expect(kinds(result).contains(.droppedProxyAndCertificateSettings))
    }
}

private extension String {
    func indented(_ spaces: Int) -> String {
        let prefix = String(repeating: " ", count: spaces)
        return split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.isEmpty ? "" : prefix + $0 }
            .joined(separator: "\n")
    }
}
