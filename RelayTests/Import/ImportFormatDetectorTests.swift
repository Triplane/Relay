import Foundation
import Testing
@testable import Relay

struct ImportFormatDetectorTests {
    private static let openAPIYAML = """
    openapi: 3.0.0
    info: { title: Ping, version: '1' }
    servers: [{ url: https://ping.example.com }]
    paths:
      /ping:
        get: { summary: Ping }
    """

    private static let postmanItem = #"[{ "name": "Ping", "request": { "method": "GET", "url": "https://ping.example.com/ping" } }]"#

    private func format(_ text: String) throws -> ImportFormat {
        try ImportFormatDetector.detect(DocumentValue.parse(text).value).format
    }

    private func error(_ text: String, expecting: ImportFormat? = nil) -> String? {
        do {
            _ = try ImportFormatDetector.importText(text, expecting: expecting)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    @Test func detectsOpenAPI() throws {
        #expect(try format(Self.openAPIYAML) == .openAPI)
        #expect(try format(#"{"openapi": "3.1.0", "info": {}, "paths": {}}"#) == .openAPI)

        let result = try ImportFormatDetector.importText(Self.openAPIYAML)
        #expect(result.format == .openAPI)
        #expect(result.requests.count == 1)
    }

    @Test func swaggerStillGetsItsOwnError() {
        #expect(error(#"{"swagger": "2.0", "paths": {}}"#)?.contains("Swagger 2.0") == true)
    }

    @Test func detectsPostmanCollections() throws {
        let v20 = #"{"info": {"name": "A", "schema": "https://schema.getpostman.com/json/collection/v2.0.0/collection.json"}, "item": \#(Self.postmanItem)}"#
        let v21 = #"{"info": {"name": "A", "schema": "https://schema.getpostman.com/json/collection/v2.1.0/collection.json"}, "item": \#(Self.postmanItem)}"#
        let noSchema = #"{"info": {"name": "A"}, "item": \#(Self.postmanItem)}"#

        #expect(try ImportFormatDetector.importText(v20).formatVersion == "2.0")
        #expect(try ImportFormatDetector.importText(v21).formatVersion == "2.1")
        #expect(try ImportFormatDetector.importText(noSchema).format == .postman)
    }

    @Test func unwrapsPostmanAPIResponses() throws {
        let wrapped = #"{"collection": {"info": {"name": "Wrapped", "_postman_id": "1"}, "item": \#(Self.postmanItem)}}"#

        let result = try ImportFormatDetector.importText(wrapped)

        #expect(result.format == .postman)
        #expect(result.title == "Wrapped")
    }

    @Test func rejectsPostmanFilesThatArentCollections() {
        #expect(error(#"{"info": {"name": "Old", "schema": "https://schema.getpostman.com/json/collection/v1.0.0/collection.json"}}"#)?
            .contains("Collection v1 isn't supported") == true)
        #expect(error(#"{"id": "1", "name": "Old", "order": [], "requests": []}"#)?.contains("Collection v1 isn't supported") == true)
        #expect(error(#"{"id": "1", "name": "Dev", "values": [], "_postman_variable_scope": "environment"}"#)?
            .contains("Postman environment") == true)
        #expect(error(#"{"id": "1", "name": "Dev", "values": []}"#)?.contains("Postman environment") == true)
        #expect(error(#"{"id": "1", "values": [], "_postman_variable_scope": "globals"}"#)?.contains("Postman globals") == true)
        #expect(error(#"{"version": 1, "collections": [], "environments": []}"#)?.contains("Postman data export") == true)
    }

    @Test func rejectsUnrecognisedDocuments() {
        #expect(error(#"{"name": "something else"}"#) == ImportFormatDetector.unrecognisedMessage)
        #expect(error("[1, 2, 3]") == ImportFormatDetector.unrecognisedMessage)
        #expect(error("just: yaml") == ImportFormatDetector.unrecognisedMessage)
    }

    @Test func unrecognisedMessageNamesOnlyTheExpectedFormat() throws {
        let openAPI = try #require(error(#"{"name": "something else"}"#, expecting: .openAPI))
        #expect(openAPI.contains("OpenAPI"))
        #expect(!openAPI.contains("Postman"))

        let postman = try #require(error("[1, 2, 3]", expecting: .postman))
        #expect(postman.contains("Postman"))
        #expect(!postman.contains("OpenAPI"))

        // Postman files Relay recognises but doesn't import keep their specific message.
        #expect(error(#"{"id": "1", "name": "Dev", "values": []}"#, expecting: .postman)?.contains("Postman environment") == true)
    }

    @Test func expectingAFormatRejectsTheOther() {
        let postman = #"{"info": {"name": "A"}, "item": \#(Self.postmanItem)}"#

        #expect(throws: ImportError.formatMismatch(found: .postman, expected: .openAPI)) {
            try ImportFormatDetector.importText(postman, expecting: .openAPI)
        }
        #expect(throws: ImportError.formatMismatch(found: .openAPI, expected: .postman)) {
            try ImportFormatDetector.importText(Self.openAPIYAML, expecting: .postman)
        }
        #expect(error(postman, expecting: .openAPI) == "This is a Postman collection, not an OpenAPI spec.")
        #expect((try? ImportFormatDetector.importText(postman, expecting: .postman)) != nil)
    }

    @Test func looksImportableSpotsSpecsAndCollections() {
        #expect(ImportFormatDetector.looksImportable(Self.openAPIYAML))
        #expect(ImportFormatDetector.looksImportable(PostmanImporterTests.sampleCollection))
        #expect(ImportFormatDetector.looksImportable(#"{"info": {"name": "A"}, "item": []}"#))
        #expect(!ImportFormatDetector.looksImportable("curl https://example.com"))
        // Postman environments are importable too.
        #expect(ImportFormatDetector.looksImportable(#"{"name": "x", "values": []}"#))
        #expect(!ImportFormatDetector.looksImportable("info and item, but not JSON"))
    }

    @Test func looksImportableAsOneFormat() {
        #expect(ImportFormatDetector.looksImportable(Self.openAPIYAML, as: .openAPI))
        #expect(!ImportFormatDetector.looksImportable(Self.openAPIYAML, as: .postman))
        #expect(ImportFormatDetector.looksImportable(PostmanImporterTests.sampleCollection, as: .postman))
        #expect(!ImportFormatDetector.looksImportable(PostmanImporterTests.sampleCollection, as: .openAPI))
    }

    @Test func supportedFilesDependOnTheFormat() {
        let json = URL(fileURLWithPath: "/tmp/api.json")
        let yaml = URL(fileURLWithPath: "/tmp/api.yaml")
        #expect(ImportLoader.isSupportedFile(json, for: .openAPI))
        #expect(ImportLoader.isSupportedFile(yaml, for: .openAPI))
        #expect(ImportLoader.isSupportedFile(json, for: .postman))
        #expect(!ImportLoader.isSupportedFile(yaml, for: .postman))
        #expect(ImportLoader.isSupportedFile(yaml))
        #expect(ImportLoader.isSupportedFile(yaml, for: .openCollection))
        #expect(ImportLoader.isSupportedFile(URL(fileURLWithPath: "/tmp/collection.yml"), for: .openCollection))
    }

    // MARK: OpenCollection

    @Test func detectsOpenCollections() throws {
        #expect(try format(OpenCollectionImporterTests.sampleCollection) == .openCollection)

        let result = try ImportFormatDetector.importText(OpenCollectionImporterTests.sampleCollection)
        #expect(result.format == .openCollection)
        #expect(result.environments.count == 2)

        #expect(throws: ImportError.formatMismatch(found: .openCollection, expected: .openAPI)) {
            try ImportFormatDetector.importText(OpenCollectionImporterTests.sampleCollection, expecting: .openAPI)
        }
        #expect(throws: ImportError.formatMismatch(found: .postman, expected: .openCollection)) {
            try ImportFormatDetector.importText(PostmanImporterTests.sampleCollection, expecting: .openCollection)
        }
        #expect(ImportFormatDetector.looksImportable(OpenCollectionImporterTests.sampleCollection))
        #expect(ImportFormatDetector.looksImportable(OpenCollectionImporterTests.sampleCollection, as: .openCollection))
        #expect(!ImportFormatDetector.looksImportable(Self.openAPIYAML, as: .openCollection))
    }

    @Test func oneFileFromABrunoCollectionAsksForTheFolder() {
        let request = "info:\n  name: Get User\n  type: http\nhttp:\n  method: GET\n  url: https://x\n"
        let folder = "info:\n  name: Users\n  type: folder\nrequest:\n  auth: inherit\n"
        let environment = "name: Local\nvariables:\n  - name: baseUrl\n    value: http://localhost\n"
        for text in [request, folder, environment] {
            #expect(error(text) == ImportFormatDetector.collectionPartMessage)
        }
        #expect(error("opencollection: 1.0.0\ninfo: { name: Shop }\n") == OpenCollectionImporter.folderPartMessage)
    }

    @Test func unrecognisedMessageForOpenCollectionNamesBruno() throws {
        let message = try #require(error("just: yaml", expecting: .openCollection))
        #expect(message.contains("Bruno collection folder"))
        #expect(!message.contains("Postman"))
    }
}
