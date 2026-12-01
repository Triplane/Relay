import Foundation
import Testing
@testable import Relay

struct PostmanImporterTests {
    /// A v2.1 export, tab-indented as Postman writes it.
    static let sampleCollection = #"""
    {
    	"info": {
    		"_postman_id": "8c1f3f50-0000-4000-8000-000000000000",
    		"name": "Shop API",
    		"description": "The shop.",
    		"schema": "https://schema.getpostman.com/json/collection/v2.1.0/collection.json"
    	},
    	"auth": {
    		"type": "bearer",
    		"bearer": [{ "key": "token", "value": "{{token}}", "type": "string" }]
    	},
    	"item": [
    		{
    			"name": "Products",
    			"item": [
    				{
    					"name": "List products",
    					"request": {
    						"method": "GET",
    						"header": [
    							{ "key": "Accept", "value": "application/json" },
    							{ "key": "X-Debug", "value": "1", "disabled": true, "description": "Verbose logs" }
    						],
    						"url": {
    							"raw": "{{baseUrl}}/products?page=1&q=red%20shoes",
    							"host": ["{{baseUrl}}"],
    							"path": ["products"],
    							"query": [
    								{ "key": "page", "value": "1" },
    								{ "key": "q", "value": "red%20shoes" },
    								{ "key": "sort", "value": "price", "disabled": true }
    							]
    						}
    					},
    					"response": [{ "name": "OK" }]
    				},
    				{
    					"name": "Admin",
    					"auth": {
    						"type": "basic",
    						"basic": [
    							{ "key": "username", "value": "admin" },
    							{ "key": "password", "value": "{{adminPassword}}" }
    						]
    					},
    					"item": [
    						{
    							"name": "Delete product",
    							"request": {
    								"method": "DELETE",
    								"url": {
    									"raw": "{{baseUrl}}/products/:id",
    									"host": ["{{baseUrl}}"],
    									"path": ["products", ":id"],
    									"variable": [{ "key": "id", "value": "42" }]
    								}
    							}
    						},
    						{
    							"name": "Public stats",
    							"request": {
    								"auth": { "type": "noauth" },
    								"method": "GET",
    								"url": "{{baseUrl}}/stats"
    							}
    						}
    					]
    				}
    			]
    		},
    		{ "name": "Empty", "item": [] },
    		{
    			"name": "Create order",
    			"event": [{ "listen": "test", "script": { "exec": ["pm.test('ok', () => {});"], "type": "text/javascript" } }],
    			"request": {
    				"method": "POST",
    				"header": [{ "key": "Content-Type", "value": "application/json" }],
    				"body": {
    					"mode": "raw",
    					"raw": "{\n\t\"sku\": \"{{sku}}\"\n}",
    					"options": { "raw": { "language": "json" } }
    				},
    				"url": "{{baseUrl}}/orders"
    			}
    		}
    	],
    	"variable": [
    		{ "key": "baseUrl", "value": "https://shop.example.com" },
    		{ "key": "token", "value": "", "type": "secret" },
    		{ "key": "legacy", "value": "x", "disabled": true }
    	]
    }
    """#

    private static func collection(items: String, extra: String = "") -> String {
        """
        {
          "info": { "name": "Test", "schema": "https://schema.getpostman.com/json/collection/v2.1.0/collection.json" },
          \(extra)
          "item": [\(items)]
        }
        """
    }

    private static func request(_ request: String, name: String = "Request") -> String {
        #"{ "name": "\#(name)", "request": \#(request) }"#
    }

    private func importItems(_ items: String, extra: String = "") throws -> ImportResult {
        try PostmanImporter.importCollection(Self.collection(items: items, extra: extra))
    }

    private func onlyRequest(_ request: String) throws -> HTTPRequestModel {
        let result = try importItems(Self.request(request))
        return try #require(result.requests.first)
    }

    private func kinds(_ result: ImportResult) -> [ConversionWarning] {
        result.warnings.kinds
    }

    // MARK: Structure

    @Test func importsTheSampleCollection() throws {
        let result = try PostmanImporter.importCollection(Self.sampleCollection)

        #expect(result.format == .postman)
        #expect(result.formatVersion == "2.1")
        #expect(result.formatDescription == "Postman Collection v2.1")
        #expect(result.title == "Shop API")
        #expect(result.collection.name == "Shop API")
        #expect(result.baseURL == nil)
        #expect(result.requests.map(\.name) == ["List products", "Delete product", "Public stats", "Create order"])
        #expect(result.folderCount == 3)
        #expect(result.skippedRequestCount == 0)
        #expect(result.rootAuth == .bearer(token: "{{token}}"))

        let items = result.collection.items
        #expect(items.count == 3)
        guard let productsFolder = items[0].folder, productsFolder.name == "Products",
              let adminFolder = productsFolder.children[1].folder, adminFolder.name == "Admin",
              let emptyFolder = items[1].folder, emptyFolder.name == "Empty" else {
            Issue.record("Unexpected tree \(items)")
            return
        }
        let products = productsFolder.children
        let admin = adminFolder.children
        let empty = emptyFolder.children
        #expect(products.count == 2)
        #expect(admin.map(\.id) == [result.requests[1].id, result.requests[2].id])
        #expect(empty.isEmpty)
        #expect(items[2] == .request(id: result.requests[3].id))

        #expect(result.variables.map(\.key) == ["baseUrl", "token", "legacy"])
        #expect(result.variables.map(\.enabled) == [true, true, false])
        #expect(result.variables[0].value == "https://shop.example.com")
    }

    @Test func tabIndentedJSONDoesNotWarnAboutKeyOrder() throws {
        let result = try PostmanImporter.importCollection(Self.sampleCollection)

        #expect(!kinds(result).contains(.unorderedJSONKeys))
    }

    @Test func sampleCollectionMapsRequestDetails() throws {
        let result = try PostmanImporter.importCollection(Self.sampleCollection)
        let list = result.requests[0]

        #expect(list.method == .get)
        #expect(list.url == "{{baseUrl}}/products")
        #expect(list.queryParams.map(\.key) == ["page", "q", "sort"])
        #expect(list.queryParams[1].value == "red shoes")
        #expect(list.queryParams[2].enabled == false)
        #expect(list.headers.map(\.key) == ["Accept", "X-Debug"])
        #expect(list.headers[1].enabled == false)
        #expect(list.headers[1].description == "Verbose logs")
        #expect(list.auth == .inherit)

        // The Admin folder's auth stays on the folder, and its requests inherit it.
        let delete = result.requests[1]
        #expect(delete.url == "{{baseUrl}}/products/42")
        #expect(delete.auth == .inherit)
        let admin = result.collection.items[0].children[1].folder
        #expect(admin?.auth == .basic(username: "admin", password: "{{adminPassword}}"))
        #expect(result.collection.items[0].folder?.auth == .inherit)

        #expect(result.requests[2].auth == AuthPolicy.none)
        #expect(result.requests[2].url == "{{baseUrl}}/stats")

        let order = result.requests[3]
        #expect(order.method == .post)
        #expect(order.body == .json("{\n\t\"sku\": \"{{sku}}\"\n}"))
    }

    @Test func sampleCollectionWarnsAboutWhatItLeftOut() throws {
        let kinds = kinds(try PostmanImporter.importCollection(Self.sampleCollection))

        #expect(kinds.contains(.scriptsNeedApproval(itemCount: 1)))
        #expect(kinds.contains(.droppedExamples(count: 1)))
        #expect(kinds.contains(.droppedDescriptions))
        #expect(kinds.contains(.undefinedVariables(["adminPassword", "sku"], context: .postmanCollection)))
    }

    @Test func scriptsAreImportedEnabledButUnapproved() throws {
        let json = #"""
        {
          "info": { "name": "Scripted", "schema": "https://schema.getpostman.com/json/collection/v2.1.0/collection.json" },
          "event": [
            { "listen": "prerequest", "script": { "exec": ["console.log('collection');"] } },
            { "listen": "test", "script": { "exec": "pm.test('c', () => {});" } }
          ],
          "item": [
            {
              "name": "Folder",
              "event": [{ "listen": "prerequest", "script": { "exec": ["const a = 1;", "console.log(a);"] } }],
              "item": [
                {
                  "name": "Scripted request",
                  "event": [
                    { "listen": "test", "script": { "exec": ["pm.test('one', () => {});"] } },
                    { "listen": "test", "script": { "exec": ["pm.test('two', () => {});"] } },
                    { "listen": "prerequest", "disabled": true, "script": { "exec": ["throw new Error('disabled');"] } }
                  ],
                  "request": { "method": "GET", "url": "https://example.com" }
                },
                { "name": "Plain request", "request": { "method": "GET", "url": "https://example.com/plain" } }
              ]
            }
          ]
        }
        """#
        let result = try PostmanImporter.importCollection(json)

        #expect(result.collection.scripts == ScriptSet(preRequest: "console.log('collection');", postResponse: "pm.test('c', () => {});"))
        #expect(result.collection.items[0].folder?.scripts.preRequest == "const a = 1;\nconsole.log(a);")
        let scripted = result.requests[0]
        #expect(scripted.scripts.postResponse == "pm.test('one', () => {});\n\npm.test('two', () => {});")
        #expect(scripted.scripts.preRequest.isEmpty)
        // Whether they run is decided on this Mac (`ScriptApprovals`), not by the Enabled switch.
        #expect(scripted.scripts.isEnabled)
        #expect(result.collection.items[0].folder?.scripts.isEnabled == true)
        #expect(result.requests[1].scripts.isEmpty)
        #expect(result.hasScripts)
        #expect(kinds(result).contains(.scriptsNeedApproval(itemCount: 3)))
    }

    @Test func importsWithoutScriptsHaveNone() throws {
        let json = #"{ "info": { "name": "Plain", "schema": "https://schema.getpostman.com/json/collection/v2.1.0/collection.json" }, "item": [{ "name": "a", "request": { "method": "GET", "url": "https://example.com" } }] }"#
        let result = try PostmanImporter.importCollection(json)

        #expect(result.collection.scripts.isEmpty)
        #expect(!result.hasScripts)
    }

    @Test func requestDescriptionsBecomeDocumentation() throws {
        let result = try importItems(#"""
            { "name": "Markdown", "request": { "method": "GET", "url": "https://example.com/a",
              "description": "# Lists\n\n- one\n- two" } },
            { "name": "Typed", "request": { "method": "GET", "url": "https://example.com/b",
              "description": { "content": "Plain text.", "type": "text/plain" } } },
            { "name": "On item", "description": "Older exports put it here.",
              "request": { "method": "GET", "url": "https://example.com/c" } },
            { "name": "Both", "description": "From the item.",
              "request": { "method": "GET", "url": "https://example.com/d", "description": "From the request." } },
            { "name": "None", "request": { "method": "GET", "url": "https://example.com/e" } }
            """#)

        #expect(result.requests.map(\.documentation.description) == [
            "# Lists\n\n- one\n- two",
            "Plain text.",
            "Older exports put it here.",
            "From the request.\n\nFrom the item.",
            "",
        ])
        #expect(result.requests[4].documentation.isEmpty)
        // Request descriptions are imported, so they aren't reported as left out.
        #expect(!kinds(result).contains(.droppedDescriptions))
    }

    @Test func requestShorthandIsAGet() throws {
        let request = try onlyRequest(#""https://example.com/ping?x=1""#)

        #expect(request.method == .get)
        #expect(request.url == "https://example.com/ping")
        #expect(request.queryParams.map(\.key) == ["x"])
    }

    @Test func emptyCollectionIsAnError() {
        #expect(throws: ImportError.invalid("The collection has no requests to import.")) {
            try importItems(#"{ "name": "Folder", "item": [] }"#)
        }
    }

    @Test func missingNamesFallBack() throws {
        let result = try PostmanImporter.importCollection(#"""
        { "info": {}, "item": [{ "item": [{ "request": { "method": "post", "url": "https://example.com/a/b?c=d" } }] }] }
        """#)

        #expect(result.title == PostmanImporter.defaultTitle)
        #expect(result.requests[0].name == "POST /a/b")
        #expect(result.requests[0].method == .post)
        guard result.collection.items.first?.folder?.name == "Folder" else {
            Issue.record("Expected a fallback folder name")
            return
        }
    }

    // MARK: URLs

    @Test func buildsURLFromPartsWithoutRaw() throws {
        let request = try onlyRequest(#"""
        { "method": "GET", "url": {
            "protocol": "https", "host": ["api", "example", "com"], "port": "8443",
            "path": ["v1", "users"], "query": [{ "key": "a b", "value": "c+d" }]
        } }
        """#)

        #expect(request.url == "https://api.example.com:8443/v1/users")
        #expect(request.queryParams.first?.key == "a b")
        #expect(request.queryParams.first?.value == "c d")
    }

    @Test func rawQueryIsUsedWhenThereIsNoQueryArray() throws {
        let request = try onlyRequest(#"{ "method": "GET", "url": { "raw": "https://example.com/x?a=1&b=two%20words" } }"#)

        #expect(request.url == "https://example.com/x")
        #expect(request.queryParams.map(\.value) == ["1", "two words"])
    }

    @Test func pathVariablesWithoutValuesBecomePlaceholders() throws {
        let result = try importItems(Self.request(#"""
        { "method": "GET", "url": {
            "raw": "https://example.com:8080/users/:userId/posts/:postId",
            "variable": [{ "key": "userId", "value": "7" }, { "key": "postId" }]
        } }
        """#))

        #expect(result.requests[0].url == "https://example.com:8080/users/7/posts/{{postId}}")
        #expect(kinds(result) == [.pathVariablesWithoutValues(count: 1)])
    }

    // MARK: Headers

    @Test func readsV2HeaderStrings() throws {
        let request = try onlyRequest(#"{ "method": "GET", "url": "https://example.com", "header": "Accept: text/plain\n// X-Off: 1\nbroken line" }"#)

        #expect(request.headers.map(\.key) == ["Accept", "X-Off"])
        #expect(request.headers.map(\.enabled) == [true, false])
        #expect(request.headers[0].value == "text/plain")
    }

    // MARK: Bodies

    @Test func rawBodiesUseTheHeaderThenTheLanguage() throws {
        func body(_ header: String?, language: String?) throws -> RequestBody {
            let headerJSON = header.map { #"[{ "key": "content-type", "value": "\#($0)" }]"# } ?? "[]"
            let options = language.map { #", "options": { "raw": { "language": "\#($0)" } }"# } ?? ""
            return try onlyRequest(#"""
            { "method": "POST", "url": "https://example.com", "header": \#(headerJSON),
              "body": { "mode": "raw", "raw": "<a/>"\#(options) } }
            """#).body
        }

        #expect(try body(nil, language: "json") == .json("<a/>"))
        #expect(try body(nil, language: "xml") == .raw("<a/>", contentType: "application/xml"))
        #expect(try body(nil, language: "html") == .raw("<a/>", contentType: "text/html"))
        #expect(try body(nil, language: nil) == .raw("<a/>", contentType: "text/plain"))
        #expect(try body("application/vnd.api+json", language: "text") == .json("<a/>"))
        #expect(try body("text/csv", language: "json") == .raw("<a/>", contentType: "text/csv"))
        // A type that only mentions JSON isn't one JSON document.
        #expect(try body("application/x-ndjson", language: "json") == .raw("<a/>", contentType: "application/x-ndjson"))
        #expect(try body("application/json; charset=utf-8", language: nil) == .json("<a/>"))
    }

    @Test func emptyAndDisabledBodiesAreNone() throws {
        let empty = try onlyRequest(#"{ "method": "POST", "url": "https://e.com", "body": { "mode": "raw", "raw": "" } }"#)
        let disabled = try onlyRequest(#"{ "method": "POST", "url": "https://e.com", "body": { "mode": "raw", "raw": "x", "disabled": true } }"#)

        #expect(empty.body == .none)
        #expect(disabled.body == .none)
    }

    @Test func urlencodedKeepsDisabledRows() throws {
        let request = try onlyRequest(#"""
        { "method": "POST", "url": "https://e.com", "body": { "mode": "urlencoded", "urlencoded": [
            { "key": "a", "value": "1" }, { "key": "b", "value": "2", "disabled": true }
        ] } }
        """#)

        guard case .formURLEncoded(let pairs) = request.body else {
            Issue.record("Expected a form body, got \(request.body)")
            return
        }
        #expect(pairs.map(\.key) == ["a", "b"])
        #expect(pairs.map(\.enabled) == [true, false])
    }

    @Test func formDataDropsFilesAndKeepsDisabledFields() throws {
        let result = try importItems(Self.request(#"""
        { "method": "POST", "url": "https://e.com", "body": { "mode": "formdata", "formdata": [
            { "key": "name", "value": "Ada", "type": "text", "contentType": "text/plain" },
            { "key": "avatar", "src": "/Users/me/a.png", "type": "file" },
            { "key": "debug", "value": "1", "type": "text", "disabled": true }
        ] } }
        """#))

        guard case .multipartFormData(let parts) = result.requests[0].body else {
            Issue.record("Expected multipart, got \(result.requests[0].body)")
            return
        }
        #expect(parts.map(\.name) == ["name", "debug"])
        #expect(parts.map(\.enabled) == [true, false])
        #expect(parts[0].contentType == "text/plain")
        #expect(parts[0].isFile == false)
        #expect(kinds(result) == [.droppedFileFields])
    }

    @Test func formDataWithOnlyFilesIsNone() throws {
        let request = try onlyRequest(#"""
        { "method": "POST", "url": "https://e.com", "body": { "mode": "formdata", "formdata": [{ "key": "f", "type": "file", "src": "a" }] } }
        """#)

        #expect(request.body == .none)
    }

    @Test func graphQLKeepsItsQueryAndVerbatimVariables() throws {
        let result = try importItems(Self.request(#"""
        { "method": "POST", "url": "https://e.com/graphql", "body": { "mode": "graphql", "graphql": {
            "query": "query { user(id: \"1\") { name } }",
            "variables": "{ \"token\": {{token}} }"
        } } }
        """#))

        #expect(result.requests[0].body == .graphQL(GraphQLBody(query: #"query { user(id: "1") { name } }"#, variables: #"{ "token": {{token}} }"#)))
        #expect(kinds(result) == [.undefinedVariables(["token"], context: .postmanCollection)])
    }

    @Test func graphQLVariablesGivenAsAnObjectBecomeJSONText() throws {
        let request = try onlyRequest(#"""
        { "method": "POST", "url": "https://e.com/graphql", "body": { "mode": "graphql", "graphql": {
            "query": "query Q($id: ID!) { user(id: $id) { name } }",
            "variables": { "id": "1", "limit": 5 }
        } } }
        """#)

        guard case .graphQL(let graphQL) = request.body else {
            Issue.record("Expected a GraphQL body, got \(request.body)")
            return
        }
        #expect(graphQL.query == "query Q($id: ID!) { user(id: $id) { name } }")
        let variables = try JSONSerialization.jsonObject(with: Data(graphQL.variables.utf8)) as? [String: Any]
        #expect(variables?["id"] as? String == "1")
        #expect(variables?["limit"] as? Int == 5)
    }

    @Test func fileBodiesAreLeftOut() throws {
        let result = try importItems(Self.request(#"{ "method": "PUT", "url": "https://e.com", "body": { "mode": "file", "file": { "src": "a.bin" } } }"#))

        #expect(result.requests[0].body == .none)
        #expect(kinds(result).contains(.droppedBinaryBodies))
    }

    @Test func getWithABodyStaysAGet() throws {
        let result = try importItems(Self.request(#"{ "method": "GET", "url": "https://e.com", "body": { "mode": "raw", "raw": "x" } }"#))

        #expect(result.requests[0].method == .get)
        #expect(result.requests[0].body == .none)
        #expect(kinds(result).contains(.droppedBodies(count: 1)))
    }

    // MARK: Methods

    @Test func customMethodsAreImported() throws {
        let result = try importItems([
            Self.request(#"{ "method": "PROPFIND", "url": "https://e.com", "body": { "mode": "raw", "raw": "<propfind/>" } }"#, name: "A"),
            Self.request(#"{ "method": "purge", "url": "https://e.com" }"#, name: "B"),
            Self.request(#"{ "method": "patch", "url": "https://e.com" }"#, name: "C")
        ].joined(separator: ","))

        #expect(result.requests.map(\.method.rawValue) == ["PROPFIND", "PURGE", "PATCH"])
        #expect(result.requests[0].body != .none)
        #expect(result.skippedRequestCount == 0)
    }

    @Test func invalidMethodsAreSkipped() throws {
        let result = try importItems([
            Self.request(#"{ "method": "BAD METHOD", "url": "https://e.com" }"#, name: "A"),
            Self.request(#"{ "method": "CONNECT", "url": "https://e.com" }"#, name: "B"),
            Self.request(#"{ "method": "patch", "url": "https://e.com" }"#, name: "C")
        ].joined(separator: ","))

        #expect(result.requests.map(\.method) == [.patch])
        #expect(result.skippedRequestCount == 2)
        #expect(kinds(result).contains(.skippedMethods(["BAD METHOD", "CONNECT"])))
    }

    @Test func onlyInvalidMethodsIsAnError() {
        #expect(throws: ImportError.invalid("The collection has no requests Relay can import.")) {
            try importItems(Self.request(#"{ "method": "CONNECT", "url": "https://e.com" }"#))
        }
    }

    // MARK: Auth

    @Test func readsV20ObjectFormAuth() throws {
        let result = try PostmanImporter.importCollection(#"""
        {
          "info": { "name": "Old", "schema": "https://schema.getpostman.com/json/collection/v2.0.0/collection.json" },
          "auth": { "type": "basic", "basic": { "username": "me", "password": "pw" } },
          "item": [{ "name": "R", "request": { "url": "https://e.com", "method": "GET", "auth": { "type": "bearer", "bearer": { "token": "t" } } } },
                   { "name": "S", "request": { "url": "https://e.com", "method": "GET" } }]
        }
        """#)

        #expect(result.formatVersion == "2.0")
        #expect(result.rootAuth == .basic(username: "me", password: "pw"))
        #expect(result.requests[0].auth == .bearer(token: "t"))
        #expect(result.requests[1].auth == .inherit)
    }

    @Test func collectionNoAuthLeavesWorkspaceAuthAlone() throws {
        let result = try importItems(Self.request(#"{ "method": "GET", "url": "https://e.com" }"#), extra: #""auth": { "type": "noauth" },"#)

        #expect(result.rootAuth == .inherit)
        #expect(result.requests[0].auth == .inherit)
    }

    @Test func apiKeyAuthBecomesAPIKeyAuth() throws {
        let result = try importItems([
            Self.request(#"""
            { "method": "GET", "url": "https://e.com", "auth": { "type": "apikey", "apikey": [
                { "key": "key", "value": "X-API-Key" }, { "key": "value", "value": "{{apiKey}}" }
            ] } }
            """#, name: "Header"),
            Self.request(#"""
            { "method": "GET", "url": "https://e.com", "auth": { "type": "apikey", "apikey": [
                { "key": "key", "value": "api_key" }, { "key": "value", "value": "v" }, { "key": "in", "value": "query" }
            ] } }
            """#, name: "Query")
        ].joined(separator: ","))

        #expect(result.requests[0].auth == .custom(.apiKey(APIKeyAuth(key: "X-API-Key", value: "{{apiKey}}"))))
        #expect(result.requests[0].headers.isEmpty)
        #expect(result.requests[1].auth == .custom(.apiKey(APIKeyAuth(key: "api_key", value: "v", placement: .query))))
        #expect(result.requests[1].queryParams.isEmpty)
    }

    @Test func collectionAPIKeyBecomesRootAuth() throws {
        let result = try importItems([
            Self.request(#"{ "method": "GET", "url": "https://e.com" }"#, name: "Inherits"),
            Self.request(#"{ "method": "GET", "url": "https://e.com", "auth": { "type": "noauth" } }"#, name: "Opts out")
        ].joined(separator: ","), extra: #""auth": { "type": "apikey", "apikey": [{ "key": "key", "value": "X-Key" }, { "key": "value", "value": "k" }] },"#)

        #expect(result.rootAuth == .custom(.apiKey(APIKeyAuth(key: "X-Key", value: "k"))))
        #expect(result.requests[0].auth == .inherit)
        #expect(result.requests[1].auth == AuthPolicy.none)
    }

    private func importedAuth(_ block: String) throws -> AuthConfig {
        try importItems(Self.request(#"{ "method": "GET", "url": "https://e.com", "auth": \#(block) }"#)).requests[0].auth.customAuth
    }

    @Test func mapsChallengeAndSignedAuth() throws {
        #expect(try importedAuth(#"{ "type": "digest", "digest": [{ "key": "username", "value": "u" }, { "key": "password", "value": "p" }, { "key": "realm", "value": "r" }] }"#)
            == .digest(DigestAuth(username: "u", password: "p")))
        #expect(try importedAuth(#"{ "type": "ntlm", "ntlm": [{ "key": "username", "value": "u" }, { "key": "password", "value": "p" }, { "key": "domain", "value": "CORP" }] }"#)
            == .ntlm(NTLMAuth(username: "u", password: "p", domain: "CORP")))

        guard case .awsSigV4(let aws) = try importedAuth(#"{ "type": "awsv4", "awsv4": [{ "key": "accessKey", "value": "AK" }, { "key": "secretKey", "value": "SK" }, { "key": "region", "value": "eu-west-1" }, { "key": "service", "value": "s3" }, { "key": "sessionToken", "value": "ST" }, { "key": "addAuthDataToQuery", "value": true }] }"#) else {
            Issue.record("Expected AWS Signature")
            return
        }
        #expect([aws.accessKeyId, aws.secretAccessKey, aws.region, aws.service, aws.sessionToken] == ["AK", "SK", "eu-west-1", "s3", "ST"])
        #expect(aws.placement == .query)

        guard case .hawk(let hawk) = try importedAuth(#"{ "type": "hawk", "hawk": [{ "key": "authId", "value": "id" }, { "key": "authKey", "value": "key" }, { "key": "algorithm", "value": "sha1" }, { "key": "extraData", "value": "x" }, { "key": "includePayloadHash", "value": true }] }"#) else {
            Issue.record("Expected Hawk")
            return
        }
        #expect([hawk.id, hawk.key, hawk.ext] == ["id", "key", "x"])
        #expect(hawk.algorithm == .sha1)
        #expect(hawk.includesPayloadHash)

        guard case .oauth1(let oauth1) = try importedAuth(#"{ "type": "oauth1", "oauth1": [{ "key": "consumerKey", "value": "ck" }, { "key": "consumerSecret", "value": "cs" }, { "key": "token", "value": "t" }, { "key": "tokenSecret", "value": "ts" }, { "key": "signatureMethod", "value": "HMAC-SHA256" }, { "key": "addParamsToHeader", "value": false }, { "key": "realm", "value": "R" }] }"#) else {
            Issue.record("Expected OAuth 1.0")
            return
        }
        #expect([oauth1.consumerKey, oauth1.consumerSecret, oauth1.token, oauth1.tokenSecret, oauth1.realm] == ["ck", "cs", "t", "ts", "R"])
        #expect(oauth1.signatureMethod == .hmacSHA256)
        #expect(oauth1.placement == .query)

        guard case .jwt(let jwt) = try importedAuth(#"{ "type": "jwt", "jwt": [{ "key": "algorithm", "value": "RS256" }, { "key": "privateKey", "value": "PEM" }, { "key": "payload", "value": "{\"sub\":\"1\"}" }, { "key": "addTokenTo", "value": "queryParam" }, { "key": "queryParamKey", "value": "jwt" }] }"#) else {
            Issue.record("Expected JWT")
            return
        }
        #expect(jwt.algorithm == .rs256)
        #expect(jwt.privateKey == "PEM")
        #expect(jwt.payload == #"{"sub":"1"}"#)
        #expect(jwt.placement == .query)
        #expect(jwt.queryParamName == "jwt")
    }

    @Test func mapsOAuth2GrantsAndDropsStoredTokens() throws {
        let result = try importItems(Self.request(#"""
        { "method": "GET", "url": "https://e.com", "auth": { "type": "oauth2", "oauth2": [
            { "key": "grant_type", "value": "authorization_code_with_pkce" },
            { "key": "authUrl", "value": "https://auth.example.com/authorize" },
            { "key": "accessTokenUrl", "value": "https://auth.example.com/token" },
            { "key": "clientId", "value": "{{clientId}}" },
            { "key": "clientSecret", "value": "" },
            { "key": "scope", "value": "read write" },
            { "key": "redirect_uri", "value": "https://localhost/cb" },
            { "key": "client_authentication", "value": "body" },
            { "key": "accessToken", "value": "eyJ.saved.token" },
            { "key": "tokenRequestParams", "value": [{ "key": "audience", "value": "https://api", "enabled": true }, { "key": "tenant", "value": "t1", "enabled": false }] }
        ] } }
        """#))

        guard case .oauth2(let oauth2) = result.requests[0].auth.customAuth else {
            Issue.record("Expected OAuth 2.0")
            return
        }
        #expect(oauth2.grantType == .authorizationCode)
        #expect(oauth2.usesPKCE)
        #expect(oauth2.authorizationURL == "https://auth.example.com/authorize")
        #expect(oauth2.tokenURL == "https://auth.example.com/token")
        #expect(oauth2.clientId == "{{clientId}}")
        #expect(oauth2.scope == "read write")
        #expect(oauth2.redirectURI == "https://localhost/cb")
        #expect(oauth2.clientAuthentication == .body)
        #expect(oauth2.audience == "https://api")
        #expect(oauth2.tokenParams.map(\.key) == ["tenant"])
        #expect(oauth2.tokenParams.first?.enabled == false)
        #expect(kinds(result).contains(.droppedOAuth2Tokens))
    }

    @Test func folderAuthStaysOnTheFolder() throws {
        let result = try importItems(#"""
        { "name": "Outer", "auth": { "type": "bearer", "bearer": [{ "key": "token", "value": "{{outer}}" }] }, "item": [
            { "name": "Inner", "item": [
                { "name": "A", "request": { "method": "GET", "url": "https://e.com" } }
            ] },
            { "name": "Keyed", "auth": { "type": "apikey", "apikey": [{ "key": "key", "value": "X-Key" }, { "key": "value", "value": "k" }] }, "item": [
                { "name": "B", "request": { "method": "GET", "url": "https://e.com" } }
            ] }
        ] }
        """#)

        let outer = try #require(result.collection.items.first?.folder)
        #expect(outer.auth == .bearer(token: "{{outer}}"))
        #expect(outer.children[0].folder?.auth == .inherit)
        #expect(result.requests[0].auth == .inherit)
        #expect(outer.children[1].folder?.auth == .custom(.apiKey(APIKeyAuth(key: "X-Key", value: "k"))))
        #expect(result.requests[1].auth == .inherit)
        #expect(kinds(result).contains(.undefinedVariables(["outer"], context: .postmanCollection)))
    }

    @Test func unsupportedAuthIsReportedOnce() throws {
        let collectionLevel = try importItems(
            Self.request(#"{ "method": "GET", "url": "https://e.com" }"#),
            extra: #""auth": { "type": "edgegrid", "edgegrid": [] },"#
        )
        // Auth turns off at the collection, so imported into a workspace its requests don't send
        // the workspace's credentials, and each one that inherited it is counted.
        #expect(collectionLevel.rootAuth == AuthPolicy.none)
        #expect(collectionLevel.requests[0].auth == AuthPolicy.none)
        #expect(kinds(collectionLevel).filter { if case .unsupportedAuth = $0 { true } else { false } } == [
            .unsupportedAuth(name: "Akamai EdgeGrid", count: 1)
        ])

        let folderLevel = try importItems(#"""
        { "name": "ASAP", "auth": { "type": "asap", "asap": [] }, "item": [
            { "name": "A", "request": { "method": "GET", "url": "https://e.com" } },
            { "name": "B", "request": { "method": "GET", "url": "https://e.com" } }
        ] }
        """#, extra: #""auth": { "type": "bearer", "bearer": [{ "key": "token", "value": "t" }] },"#)
        #expect(folderLevel.requests.map(\.auth) == [.none, .none])
        #expect(kinds(folderLevel).filter { if case .unsupportedAuth = $0 { true } else { false } } == [
            .unsupportedAuth(name: "ASAP", count: 2)
        ])
        #expect(try importItems(Self.request(#"{ "method": "GET", "url": "https://e.com", "auth": { "type": "oauth2", "oauth2": [{ "key": "grant_type", "value": "implicit" }] } }"#))
            .requests[0].auth == AuthPolicy.none)
    }

    // MARK: Variables

    @Test func variablesAreSanitisedAndReferencesRewritten() throws {
        let result = try importItems(
            Self.request(#"{ "method": "GET", "url": "https://e.com/{{my host}}", "auth": { "type": "bearer", "bearer": [{ "key": "token", "value": "{{my token}}" }] } }"#),
            extra: #"""
            "variable": [
                { "key": "my host", "value": "x" },
                { "id": "my token", "value": 42 },
                { "key": "my host", "value": "dup" },
                { "key": "obj", "value": { "a": 1 } }
            ],
            """#
        )

        #expect(result.variables.map(\.key) == ["my_host", "my_token", "obj"])
        #expect(result.variables.map(\.value) == ["x", "42", #"{"a":1}"#])
        #expect(result.requests[0].url == "https://e.com/{{my_host}}")
        #expect(result.requests[0].auth == .bearer(token: "{{my_token}}"))
        #expect(kinds(result) == [
            .renamedVariables([ImportPlan.VariableRename(from: "my host", to: "my_host"), ImportPlan.VariableRename(from: "my token", to: "my_token")]),
            .duplicateVariables(["my_host"]),
        ])
    }

    @Test func dynamicVariablesAreKeptWithoutWarnings() throws {
        let result = try importItems(
            Self.request(#"{ "method": "POST", "url": "https://e.com?id={{$guid}}", "body": { "mode": "raw", "raw": "{{$timestamp}} {{$guid}}" } }"#)
        )

        #expect(result.requests[0].queryParams.first?.value == "{{$guid}}")
        #expect(result.requests[0].body == .raw("{{$timestamp}} {{$guid}}", contentType: "text/plain"))
        #expect(kinds(result).isEmpty)
    }

    @Test func unknownDollarVariablesAreReportedAsUndefined() throws {
        let result = try importItems(
            Self.request(#"{ "method": "GET", "url": "https://e.com?id={{$guid}}&x={{$notAVariable}}" }"#)
        )

        #expect(kinds(result).contains(.undefinedVariables(["$notAVariable"], context: .postmanCollection)))
    }

    @Test func folderVariablesAreImportedAndRenamedWithinTheirFolder() throws {
        let result = try importItems(#"""
        { "name": "Outer", "variable": [{ "key": "api key", "value": "1" }, { "key": "host", "value": "outer.example" }], "item": [
            { "name": "Inner", "variable": [{ "key": "host", "value": "{{api key}}.example" }], "item": [
                { "name": "Deep", "request": { "method": "GET", "url": "https://{{host}}/{{api key}}/{{nowhere}}" } }
            ] },
            { "name": "Shallow", "request": { "method": "GET", "url": "https://{{host}}" } }
        ] }
        """#)

        guard let outer = result.collection.items.first?.folder, outer.name == "Outer",
              let inner = outer.children.first?.folder, inner.name == "Inner" else {
            Issue.record("Expected nested folders")
            return
        }
        let outerVariables = outer.variables
        let innerVariables = inner.variables
        #expect(outerVariables.map(\.key) == ["api_key", "host"])
        #expect(innerVariables.map(\.value) == ["{{api_key}}.example"])
        #expect(result.requests.first { $0.name == "Deep" }?.url == "https://{{host}}/{{api_key}}/{{nowhere}}")
        #expect(kinds(result).contains(.renamedVariables([ImportPlan.VariableRename(from: "api key", to: "api_key")])))
        // Folder variables count as defined; only the truly missing name is reported.
        #expect(kinds(result).contains(.undefinedVariables(["nowhere"], context: .postmanCollection)))
    }

    @Test func otherExtrasAreWarnedAbout() throws {
        let result = try importItems(#"""
        { "name": "F", "variable": [{ "key": "v", "value": "1" }], "item": [
            { "name": "A", "protocolProfileBehavior": { "followRedirects": false },
              "event": [{ "listen": "prerequest", "script": { "exec": [""] } }],
              "request": { "method": "GET", "url": "https://e.com", "proxy": { "host": "p" } } }
        ] }
        """#)

        #expect(kinds(result) == [.droppedProxyAndCertificateSettings])
    }

    @Test func protocolProfileBehaviorBecomesRequestSettingsAtEachLevel() throws {
        let result = try PostmanImporter.importCollection(#"""
        { "info": { "name": "C", "schema": "https://schema.getpostman.com/json/collection/v2.1.0/collection.json" },
          "protocolProfileBehavior": { "strictSSL": false },
          "item": [
            { "name": "F", "protocolProfileBehavior": { "maxRedirects": 3, "disableBodyPruning": true }, "item": [
                { "name": "A", "protocolProfileBehavior": { "followRedirects": false, "followOriginalHttpMethod": true, "followAuthorizationHeader": true, "disableUrlEncoding": true },
                  "request": { "method": "GET", "url": "https://e.com" } }
            ] }
          ] }
        """#, workspaceId: UUID())

        #expect(result.collection.settings == RequestSettings(verifiesCertificates: false))
        let folder = try #require(result.collection.items.first?.folder)
        #expect(folder.settings == RequestSettings(maximumRedirects: 3))
        #expect(result.requests.first?.settings == RequestSettings(followsRedirects: false, followsOriginalMethod: true, keepsAuthorizationAcrossOrigins: true))
        #expect(kinds(result).contains(.unmappedSettings(["disableBodyPruning", "disableUrlEncoding"])))
    }

    @Test func largeCollectionsAreWarnedAbout() throws {
        let items = (0...ImportResult.largeImportThreshold)
            .map { Self.request(#"{ "method": "GET", "url": "https://e.com/\#($0)" }"#, name: "R\($0)") }
            .joined(separator: ",")
        let result = try importItems(items)

        #expect(result.requests.count == ImportResult.largeImportThreshold + 1)
        #expect(kinds(result).contains(.largeCollection(requestCount: ImportResult.largeImportThreshold + 1)))
    }
}
