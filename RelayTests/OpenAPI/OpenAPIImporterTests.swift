import Foundation
import Testing
@testable import Relay

struct OpenAPIImporterTests {
    static let petstoreYAML = """
    openapi: 3.0.3
    info:
      title: Swagger Petstore
      version: 1.0.7
    servers:
      - url: https://{env}.petstore.example.com/v1/
        variables:
          env:
            default: api
    tags:
      - name: store
      - name: pet
    security:
      - bearerAuth: []
    paths:
      /pets:
        parameters:
          - $ref: '#/components/parameters/Trace'
        get:
          tags: [pet]
          summary: List pets
          parameters:
            - name: limit
              in: query
              description: How many to return
              schema: { type: integer, default: 20 }
            - name: status
              in: query
              required: true
              explode: true
              schema:
                type: array
                items: { type: string, enum: [available, sold] }
              example: [available, sold]
            - name: Accept
              in: header
              schema: { type: string }
            - name: session
              in: cookie
              required: true
              example: abc
            - name: theme
              in: cookie
              example: dark
        post:
          tags: [pet]
          operationId: createPet
          requestBody:
            $ref: '#/components/requestBodies/PetBody'
      /pets/{petId}:
        get:
          tags: [pet]
          summary: |
            Find pet by ID
            Returns a single pet.
          parameters:
            - name: petId
              in: path
              required: true
              schema: { type: integer }
        delete:
          tags: [pet]
          parameters:
            - name: petId
              in: path
              required: true
              example: 42
          security: []
      /store/inventory:
        get:
          tags: [store]
          summary: Inventory
          security:
            - apiKeyAuth: []
      /health:
        get:
          summary: Health
    components:
      parameters:
        Trace:
          name: X-Trace
          in: header
          schema: { type: string, example: trace-1 }
      requestBodies:
        PetBody:
          required: true
          content:
            application/xml:
              schema: { $ref: '#/components/schemas/Pet' }
            application/json:
              schema: { $ref: '#/components/schemas/Pet' }
      schemas:
        Pet:
          type: object
          required: [name]
          properties:
            id: { type: integer, readOnly: true }
            name: { type: string, example: doggie }
            tag: { type: string }
            owner: { $ref: '#/components/schemas/Owner' }
        Owner:
          type: object
          properties:
            email: { type: string, format: email }
            pets:
              type: array
              items: { $ref: '#/components/schemas/Pet' }
      securitySchemes:
        bearerAuth: { type: http, scheme: bearer }
        apiKeyAuth: { type: apiKey, in: header, name: X-API-Key }
    """

    private func importPetstore() throws -> ImportResult {
        try OpenAPIImporter.importSpec(Self.petstoreYAML)
    }

    private func request(_ result: ImportResult, named name: String) -> HTTPRequestModel? {
        result.requests.first { $0.name == name }
    }

    private static func folders(_ items: [CollectionItem]) -> [(name: String, ids: [UUID])] {
        items.compactMap { item in
            guard let folder = item.folder else { return nil }
            return (folder.name, folder.children.map(\.id))
        }
    }

    // MARK: Structure

    @Test func operationDocumentationIsKeptAsWritten() throws {
        let result = try OpenAPIImporter.importSpec("""
        openapi: 3.1.0
        info: { title: Docs, version: "1" }
        servers: [{ url: https://api.example.com }]
        paths:
          /pets:
            summary: Pets
            description: Everything about pets.
            get:
              tags: [pet, store]
              summary: |
                List pets
                in pages
              description: |
                Returns **all** pets.

                - Sorted by name
              operationId: listPets
              deprecated: true
              externalDocs:
                url: https://docs.example.com/pets
                description: Pet guide
            post:
              operationId: createPet
        """)

        let list = try #require(result.requests.first { $0.method == .get })
        #expect(list.name == "List pets")
        #expect(list.documentation == RequestDocumentation(
            summary: "List pets\nin pages\n",
            description: "Returns **all** pets.\n\n- Sorted by name\n",
            operationId: "listPets",
            tags: ["pet", "store"],
            isDeprecated: true,
            externalDocs: ExternalDocumentation(url: "https://docs.example.com/pets", description: "Pet guide")
        ))

        // The path item's summary and description apply to operations without their own.
        let create = try #require(result.requests.first { $0.method == .post })
        #expect(create.documentation == RequestDocumentation(
            summary: "Pets",
            description: "Everything about pets.",
            operationId: "createPet"
        ))
    }

    @Test func importsTitleVersionsAndServer() throws {
        let result = try importPetstore()

        #expect(result.title == "Swagger Petstore")
        #expect(result.collection.name == "Swagger Petstore")
        #expect(result.formatVersion == "3.0.3")
        #expect(result.apiVersion == "1.0.7")
        #expect(result.baseURL == "https://api.petstore.example.com/v1")
        #expect(result.variables.first?.key == "baseUrl")
        #expect(result.variables.first?.value == "https://api.petstore.example.com/v1")
    }

    @Test func foldersFollowTagOrderAndUntaggedRequestsSitAtRoot() throws {
        let result = try importPetstore()
        let folders = Self.folders(result.collection.items)

        #expect(folders.map(\.name) == ["store", "pet"])
        #expect(folders[1].ids.count == 4)
        #expect(result.folderCount == 2)
        guard case .request(let lastId) = result.collection.items.last else {
            Issue.record("Expected an untagged request at the root")
            return
        }
        #expect(result.requests.first { $0.id == lastId }?.name == "Health")
    }

    @Test func requestsAreInTreeOrderWithDocumentOrderInsideFolders() throws {
        let result = try importPetstore()

        #expect(result.requests.map(\.name) == [
            "Inventory", "List pets", "createPet", "Find pet by ID", "DELETE /pets/{petId}", "Health"
        ])
        #expect(result.requests.map(\.method) == [.get, .get, .post, .get, .delete, .get])
    }

    @Test func singleTagIsFlattened() throws {
        let result = try OpenAPIImporter.importSpec("""
        openapi: 3.1.0
        info: { title: One, version: '1' }
        paths:
          /a: { get: { tags: [only], summary: A } }
          /b: { get: { tags: [only], summary: B } }
        """)

        #expect(result.folderCount == 0)
        #expect(result.collection.items.count == 2)
        #expect(result.requests.map(\.name) == ["A", "B"])
    }

    @Test func jsonSpecImportsInDocumentOrder() throws {
        let result = try OpenAPIImporter.importSpec("""
        {"openapi": "3.0.0", "info": {"title": "J", "version": "1"},
         "paths": {"/z": {"get": {"summary": "Z"}}, "/a": {"post": {"summary": "A"}, "get": {"summary": "A get"}}}}
        """)

        #expect(result.requests.map(\.name) == ["Z", "A", "A get"])
    }

    // MARK: Parameters and URLs

    @Test func parametersMapToQueryHeadersAndCookies() throws {
        let list = try #require(request(try importPetstore(), named: "List pets"))

        #expect(list.url == "{{baseUrl}}/pets")
        #expect(list.queryParams.map(\.key) == ["limit", "status", "status"])
        #expect(list.queryParams.map(\.value) == ["20", "available", "sold"])
        #expect(list.queryParams.map(\.enabled) == [false, true, true])
        #expect(list.queryParams[0].description == "How many to return")

        let headerKeys = list.headers.map(\.key)
        #expect(!headerKeys.contains("Accept"))
        #expect(list.headers.first { $0.key == "X-Trace" }?.value == "trace-1")
        let cookie = try #require(list.headers.first { $0.key == "Cookie" })
        #expect(cookie.value == "session=abc")
        #expect(cookie.enabled)
        #expect(cookie.description == "Optional cookies: theme=dark")
        #expect(list.headers.filter { $0.key == "Cookie" }.count == 1)
    }

    @Test func pathParametersUseExamplesOrPlaceholders() throws {
        let result = try importPetstore()

        #expect(request(result, named: "Find pet by ID")?.url == "{{baseUrl}}/pets/{{petId}}")
        #expect(request(result, named: "DELETE /pets/{petId}")?.url == "{{baseUrl}}/pets/42")
        #expect(result.warnings.kinds.contains(.pathParametersWithoutExamples(count: 1)))
    }

    @Test func operationParametersOverridePathParameters() throws {
        let result = try OpenAPIImporter.importSpec("""
        openapi: 3.0.0
        info: { title: T, version: '1' }
        paths:
          /items:
            parameters:
              - { name: page, in: query, example: 1 }
              - { name: X-Id, in: header, example: path-level }
            get:
              parameters:
                - { name: x-id, in: header, required: true, example: operation-level }
        """)

        let get = try #require(result.requests.first)
        #expect(get.queryParams.map(\.value) == ["1"])
        #expect(get.headers.map(\.key) == ["x-id"])
        #expect(get.headers.first?.value == "operation-level")
        #expect(get.headers.first?.enabled == true)
    }

    @Test func queryStylesSerializeArraysAndObjects() throws {
        let result = try OpenAPIImporter.importSpec("""
        openapi: 3.0.0
        info: { title: T, version: '1' }
        paths:
          /search:
            get:
              parameters:
                - { name: ids, in: query, explode: false, example: [1, 2] }
                - { name: pipes, in: query, style: pipeDelimited, example: [a, b] }
                - { name: filter, in: query, style: deepObject, example: { color: red, size: 2 } }
        """)

        let get = try #require(result.requests.first)
        #expect(get.queryParams.map(\.key) == ["ids", "pipes", "filter[color]", "filter[size]"])
        #expect(get.queryParams.map(\.value) == ["1,2", "a|b", "red", "2"])
    }

    @Test func relativeServerResolvesAgainstSourceURL() throws {
        let spec = """
        openapi: 3.0.0
        info: { title: T, version: '1' }
        servers: [{ url: /api/v3 }]
        paths: { /pets: { get: {} } }
        """

        let fetched = try OpenAPIImporter.importSpec(spec, sourceURL: URL(string: "https://petstore3.swagger.io/api/v3/openapi.json"))
        #expect(fetched.baseURL == "https://petstore3.swagger.io/api/v3")

        let pasted = try OpenAPIImporter.importSpec(spec)
        #expect(pasted.baseURL == "/api/v3")
        #expect(pasted.warnings.kinds.contains(.relativeServerURL("/api/v3")))
    }

    @Test func missingServerWarnsAndLeavesBaseURLEmpty() throws {
        let result = try OpenAPIImporter.importSpec("""
        openapi: 3.0.0
        info: { title: T, version: '1' }
        paths: { /pets: { get: {} } }
        """)

        #expect(result.baseURL == nil)
        #expect(result.variables.first == KeyValuePair(id: result.variables[0].id, key: "baseUrl", value: ""))
        #expect(result.warnings.kinds.contains(.noServer))
    }

    @Test func operationServerOverrideIsWrittenLiterally() throws {
        let result = try OpenAPIImporter.importSpec("""
        openapi: 3.0.0
        info: { title: T, version: '1' }
        servers: [{ url: https://api.example.com }]
        paths:
          /upload:
            servers: [{ url: https://uploads.example.com/ }]
            post: {}
          /same:
            get:
              servers: [{ url: https://api.example.com }]
        """)

        #expect(result.requests[0].url == "https://uploads.example.com/upload")
        #expect(result.requests[1].url == "{{baseUrl}}/same")
    }

    // MARK: Bodies

    @Test func jsonBodyIsGeneratedFromSchemaPreferringJSONOverXML() throws {
        let create = try #require(request(try importPetstore(), named: "createPet"))

        #expect(create.method == .post)
        #expect(!create.headers.contains { $0.key == "Content-Type" })
        #expect(create.body == .json("""
        {
          "name": "doggie",
          "tag": "string",
          "owner": {
            "email": "user@example.com",
            "pets": []
          }
        }
        """))
    }

    @Test func mediaExamplesWinOverSchemas() throws {
        let result = try OpenAPIImporter.importSpec("""
        openapi: 3.0.0
        info: { title: T, version: '1' }
        paths:
          /a:
            post:
              requestBody:
                content:
                  application/json:
                    examples:
                      first: { value: { from: examples } }
                    schema: { type: object, properties: { other: { type: string } } }
          /b:
            put:
              requestBody:
                content:
                  application/vnd.api+json:
                    example: '{"raw": true}'
        """)

        #expect(result.requests[0].body == .json("{\n  \"from\": \"examples\"\n}"))
        #expect(result.requests[1].body == .json(#"{"raw": true}"#))
        #expect(result.requests[1].headers.first { $0.key == "Content-Type" }?.value == "application/vnd.api+json")
    }

    @Test func formAndMultipartBodiesUseSchemaProperties() throws {
        let result = try OpenAPIImporter.importSpec("""
        openapi: 3.0.0
        info: { title: T, version: '1' }
        paths:
          /login:
            post:
              requestBody:
                content:
                  application/x-www-form-urlencoded:
                    schema:
                      type: object
                      required: [username]
                      properties:
                        username: { type: string, example: ada }
                        remember: { type: boolean }
          /upload:
            post:
              requestBody:
                content:
                  multipart/form-data:
                    schema:
                      type: object
                      properties:
                        caption: { type: string, default: hello }
                        file: { type: string, format: binary }
          /note:
            post:
              requestBody:
                content:
                  text/plain:
                    example: hi there
        """)

        guard case .formURLEncoded(let pairs) = result.requests[0].body else {
            Issue.record("Expected a form body")
            return
        }
        #expect(pairs.map(\.key) == ["username", "remember"])
        #expect(pairs.map(\.value) == ["ada", ""])
        #expect(pairs.map(\.enabled) == [true, false])

        guard case .multipartFormData(let parts) = result.requests[1].body else {
            Issue.record("Expected a multipart body")
            return
        }
        #expect(parts.map(\.name) == ["caption", "file"])
        #expect(parts.map(\.isFile) == [false, true])
        #expect(parts[0].value == "hello")

        #expect(result.requests[2].body == .raw("hi there", contentType: "text/plain"))
    }

    @Test func getBodiesAreDroppedWithoutChangingTheMethod() throws {
        let result = try OpenAPIImporter.importSpec("""
        openapi: 3.0.0
        info: { title: T, version: '1' }
        paths:
          /search:
            get:
              requestBody:
                content:
                  application/json: { example: { q: 1 } }
        """)

        #expect(result.requests[0].method == .get)
        #expect(result.requests[0].body == .none)
        #expect(result.warnings.kinds.contains(.droppedOperationBodies(count: 1)))
    }

    @Test func traceAndQueryOperationsAreImported() throws {
        let result = try OpenAPIImporter.importSpec("""
        openapi: 3.2.0
        info: { title: T, version: '1' }
        paths:
          /debug:
            trace: {}
            get: {}
            query:
              requestBody:
                content:
                  application/json: { example: { q: 1 } }
        """)

        #expect(result.requests.map(\.method.rawValue) == ["TRACE", "GET", "QUERY"])
        #expect(result.requests[2].body != .none)
        #expect(result.skippedRequestCount == 0)
    }

    @Test func additionalOperationsAreImportedWithCustomMethods() throws {
        let result = try OpenAPIImporter.importSpec("""
        openapi: 3.2.0
        info: { title: T, version: '1' }
        paths:
          /cache:
            get: {}
            additionalOperations:
              PURGE: { summary: Purge cache }
              BAD METHOD: {}
        """)

        #expect(result.requests.map(\.method.rawValue) == ["GET", "PURGE"])
        #expect(result.requests[1].name == "Purge cache")
        #expect(result.skippedRequestCount == 1)
        #expect(result.warnings.kinds.contains(.skippedOperationMethod("BAD METHOD")))
    }

    // MARK: Schemas

    @Test func openAPI31SchemasAreSupported() throws {
        let result = try OpenAPIImporter.importSpec("""
        openapi: 3.1.0
        info: { title: T, version: '1' }
        paths:
          /things:
            post:
              requestBody:
                content:
                  application/json:
                    schema:
                      type: object
                      properties:
                        name: { type: [string, 'null'] }
                        kind: { const: widget }
                        tags: { type: array, examples: [[a, b]] }
                        parent:
                          allOf:
                            - type: object
                              properties: { id: { type: integer } }
                            - type: object
                              properties: { label: { type: string, format: uuid } }
                        choice:
                          oneOf:
                            - { type: boolean }
                            - { type: string }
        """)

        #expect(result.requests[0].body == .json("""
        {
          "name": "string",
          "kind": "widget",
          "tags": [
            "a",
            "b"
          ],
          "parent": {
            "id": 0,
            "label": "3fa85f64-5717-4562-b3fc-2c963f66afa6"
          },
          "choice": true
        }
        """))
    }

    @Test func externalAndBrokenReferencesWarnOnce() throws {
        let result = try OpenAPIImporter.importSpec("""
        openapi: 3.0.0
        info: { title: T, version: '1' }
        paths:
          /a:
            post:
              requestBody:
                content:
                  application/json:
                    schema: { $ref: 'other.yaml#/Pet' }
          /b:
            post:
              requestBody:
                content:
                  application/json:
                    schema:
                      type: object
                      properties:
                        pet: { $ref: 'other.yaml#/Pet' }
                        missing: { $ref: '#/components/schemas/Nope' }
        """)

        #expect(result.warnings.kinds.filter { $0 == .externalReference("other.yaml#/Pet") }.count == 1)
        #expect(result.warnings.kinds.contains(.missingReference("#/components/schemas/Nope")))
        #expect(result.requests[0].body == .json("{}"))
    }

    // MARK: Security

    @Test func rootSecurityBecomesInheritedAuthAndOverridesAreExplicit() throws {
        let result = try importPetstore()

        #expect(result.rootAuth == .bearer(token: "{{bearerToken}}"))
        #expect(request(result, named: "List pets")?.auth == .inherit)
        #expect(request(result, named: "DELETE /pets/{petId}")?.auth == AuthPolicy.none)

        let inventory = try #require(request(result, named: "Inventory"))
        #expect(inventory.auth == .custom(.apiKey(APIKeyAuth(key: "X-API-Key", value: "{{apiKey}}"))))
        #expect(!inventory.headers.contains { $0.key == "X-API-Key" })

        #expect(result.variables.map(\.key) == ["baseUrl", "bearerToken", "apiKey"])
        #expect(result.variables.dropFirst().allSatisfy { $0.value.isEmpty })
        // Credential placeholders start secret; the base URL doesn't.
        #expect(result.variables.map(\.secret) == [false, true, true])
    }

    @Test func securitySchemesMapToRelayAuth() throws {
        let result = try OpenAPIImporter.importSpec("""
        openapi: 3.0.0
        info: { title: T, version: '1' }
        paths:
          /basic: { get: { security: [{ basic: [] }] } }
          /query: { get: { security: [{ queryKey: [] }] } }
          /cookie: { get: { security: [{ cookieKey: [] }] } }
          /oauth: { get: { security: [{ oauth: [read] }] } }
          /both: { get: { security: [{ basic: [], queryKey: [] }] } }
          /choice: { get: { security: [{}, { digest: [] }, { queryKey: [] }] } }
        components:
          securitySchemes:
            basic: { type: http, scheme: basic }
            queryKey: { type: apiKey, in: query, name: key }
            cookieKey: { type: apiKey, in: cookie, name: sid }
            oauth: { type: oauth2, flows: {} }
            digest: { type: http, scheme: digest }
        """)
        let byPath = Dictionary(uniqueKeysWithValues: result.requests.map { ($0.url, $0) })

        #expect(byPath["{{baseUrl}}/basic"]?.auth == .basic(username: "{{username}}", password: "{{password}}"))
        #expect(byPath["{{baseUrl}}/query"]?.auth == .custom(.apiKey(APIKeyAuth(key: "key", value: "{{apiKey}}", placement: .query))))
        #expect(byPath["{{baseUrl}}/query"]?.queryParams.isEmpty == true)
        #expect(byPath["{{baseUrl}}/cookie"]?.headers.first { $0.key == "Cookie" }?.value == "sid={{apiKey_cookieKey}}")
        #expect(byPath["{{baseUrl}}/oauth"]?.auth == .bearer(token: "{{accessToken}}"))
        #expect(byPath["{{baseUrl}}/both"]?.auth == .basic(username: "{{username}}", password: "{{password}}"))
        #expect(byPath["{{baseUrl}}/both"]?.queryParams.map(\.key) == ["key"])
        // Digest is the first alternative Relay supports. Its names clash with basic's, so they're suffixed.
        #expect(byPath["{{baseUrl}}/choice"]?.auth == .custom(.digest(DigestAuth(username: "{{username_digest}}", password: "{{password_digest}}"))))
        #expect(result.rootAuth == .inherit)
        #expect(result.warnings.kinds.contains(.implicitOrPasswordFlowAsBearer(variable: "accessToken")))
        #expect(result.warnings.kinds.contains(.alternativeSecuritySchemes))
    }

    @Test func oauth2FlowsBecomeOAuth2Auth() throws {
        let result = try OpenAPIImporter.importSpec("""
        openapi: 3.0.0
        info: { title: T, version: '1' }
        paths:
          /code: { get: { security: [{ code: [read, write] }] } }
          /machine: { get: { security: [{ machine: [] }] } }
          /oidc: { get: { security: [{ oidc: [email] }] } }
        components:
          securitySchemes:
            code:
              type: oauth2
              flows:
                implicit: { authorizationUrl: 'https://auth.example.com/implicit', scopes: {} }
                authorizationCode:
                  authorizationUrl: 'https://auth.example.com/authorize'
                  tokenUrl: 'https://auth.example.com/token'
                  refreshUrl: 'https://auth.example.com/refresh'
                  scopes: { read: Read, write: Write }
            machine:
              type: oauth2
              flows: { clientCredentials: { tokenUrl: 'https://auth.example.com/token', scopes: {} } }
            oidc: { type: openIdConnect, openIdConnectUrl: 'https://auth.example.com/.well-known/openid-configuration' }
        """)
        let byPath = Dictionary(uniqueKeysWithValues: result.requests.map { ($0.url, $0) })

        guard case .oauth2(let code) = byPath["{{baseUrl}}/code"]?.auth.customAuth,
              case .oauth2(let machine) = byPath["{{baseUrl}}/machine"]?.auth.customAuth,
              case .oauth2(let oidc) = byPath["{{baseUrl}}/oidc"]?.auth.customAuth else {
            Issue.record("Expected OAuth 2.0 auth on every request")
            return
        }
        #expect(code.grantType == .authorizationCode)
        #expect(code.usesPKCE)
        #expect(code.authorizationURL == "https://auth.example.com/authorize")
        #expect(code.tokenURL == "https://auth.example.com/token")
        #expect(code.refreshURL == "https://auth.example.com/refresh")
        #expect(code.scope == "read write")
        #expect(code.clientId == "{{clientId}}")
        #expect(code.clientSecret == "{{clientSecret}}")

        #expect(machine.grantType == .clientCredentials)
        #expect(machine.tokenURL == "https://auth.example.com/token")
        #expect(machine.clientId == "{{clientId_machine}}")

        #expect(oidc.scope == "openid email")
        #expect(result.warnings.kinds.contains(.openIDConnectWithoutEndpoints(discovery: "https://auth.example.com/.well-known/openid-configuration")))
    }

    // MARK: Validation

    @Test func rejectsSwagger2() {
        #expect(throws: ImportError.invalid("Swagger 2.0 isn't supported. Convert the spec to OpenAPI 3 first.")) {
            try OpenAPIImporter.importSpec(#"{"swagger": "2.0", "info": {}, "paths": {}}"#)
        }
    }

    @Test func rejectsDocumentsThatArentOpenAPI3() {
        #expect(throws: ImportError.self) {
            try OpenAPIImporter.importSpec("title: hello")
        }
        #expect(throws: ImportError.self) {
            try OpenAPIImporter.importSpec("openapi: 4.0.0\npaths: { /a: { get: {} } }")
        }
        #expect(throws: ImportError.invalid("The spec has no paths to import.")) {
            try OpenAPIImporter.importSpec("openapi: 3.1.0\ninfo: { title: T }\nwebhooks: {}")
        }
        #expect(throws: ImportError.self) {
            try OpenAPIImporter.importSpec("- just\n- a list")
        }
    }

    @Test func newerMinorVersionsImportWithWarning() throws {
        let result = try OpenAPIImporter.importSpec("openapi: 3.2.0\ninfo: { title: T, version: '1' }\npaths: { /a: { get: {} } }")

        #expect(result.requests.count == 1)
        #expect(result.warnings.kinds.contains(.newerOpenAPIVersion("3.2.0")))
    }
}
