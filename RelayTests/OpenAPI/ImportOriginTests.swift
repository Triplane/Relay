import Foundation
import Testing
@testable import Relay

/// `ImportOrigin` and `SpecSource`: written at import, stable across saving and loading, dropped by
/// copies and left out of exports.
struct ImportOriginTests {
    @Test func everyImportedOperationHasAnOrigin() throws {
        let result = try OpenAPIImporter.importSpec(OpenAPIImporterTests.petstoreYAML)

        #expect(!result.requests.isEmpty)
        for request in result.requests {
            let origin = try #require(request.origin)
            #expect(origin.digest == ImportOrigin.digest(of: request))
            #expect(origin.digest.hasPrefix("v1:"))
            #expect(origin.digest.count == 3 + 32)
            #expect(request.isUnchangedSinceImport)
        }
        #expect(result.requests.map { $0.origin!.operation }.contains("GET /pets/{}"))
        #expect(result.specDigest == SpecSource.digest(ofSpecText: OpenAPIImporterTests.petstoreYAML))
    }

    @Test func otherImportersWriteNoOrigin() throws {
        let result = try PostmanImporter.importCollection(#"{"info":{"name":"A","schema":"https://schema.getpostman.com/json/collection/v2.1.0/collection.json"},"item":[{"name":"r","request":{"method":"GET","url":"https://example.com"}}]}"#)
        #expect(result.requests.allSatisfy { $0.origin == nil })
        #expect(result.specDigest == nil)
    }

    @Test(arguments: [
        ("get", "/pets", "GET /pets"),
        ("get", "/pets/{petId}", "GET /pets/{}"),
        ("delete", "/owners/{ownerId}/pets/{petId}.json", "DELETE /owners/{}/pets/{}.json"),
    ])
    func operationKeysDropParameterNames(_ method: String, _ path: String, _ key: String) throws {
        #expect(ImportOrigin.operationKey(method: try #require(HTTPMethod(rawValue: method)), path: path) == key)
    }

    @Test func theDigestSurvivesSavingAndLoading() throws {
        let result = try OpenAPIImporter.importSpec(OpenAPIImporterTests.petstoreYAML)
        let encoder = WorkspaceDocuments.makeEncoder()
        let decoder = WorkspaceDocuments.makeDecoder()
        for request in result.requests {
            let data = try encoder.encode(RequestDocument(order: 0, request: request))
            let loaded = try decoder.decode(RequestDocument.self, from: data).request
            #expect(loaded.origin == request.origin)
            #expect(loaded.isUnchangedSinceImport)
            // Row ids are fresh on every load and don't count.
            #expect(ImportOrigin.digest(of: loaded) == ImportOrigin.digest(of: request))
        }
    }

    @Test func anEditChangesTheDigestAndUserFieldsDont() throws {
        let request = try #require(try OpenAPIImporter.importSpec(OpenAPIImporterTests.petstoreYAML).requests.first)

        var userEdited = request
        userEdited.scripts = ScriptSet(preRequest: "1")
        userEdited.settings.timeout = 3
        #expect(userEdited.isUnchangedSinceImport)

        var specEdited = request
        specEdited.headers.append(KeyValuePair(key: "X", value: "1"))
        #expect(!specEdited.isUnchangedSinceImport)
    }

    @Test func aRequestWithoutAnOriginWritesNone() throws {
        let request = HTTPRequestModel(name: "A", workspaceId: UUID())
        let text = String(decoding: try WorkspaceDocuments.makeEncoder().encode(request), as: UTF8.self)
        #expect(!text.contains("origin"))
        #expect(!request.isUnchangedSinceImport)
    }

    @Test func aCollectionsSourceIsWrittenOnlyWhenSet() throws {
        let encoder = WorkspaceDocuments.makeEncoder()
        func document(_ source: SpecSource?) throws -> String {
            let document = CollectionDocument(id: UUID(), order: 0, name: "A", colorName: nil, iconName: nil, variables: [],
                                              auth: .inherit, scripts: ScriptSet(), settings: RequestSettings(), source: source)
            return String(decoding: try encoder.encode(document), as: UTF8.self)
        }
        #expect(!(try document(nil)).contains("source"))
        let linked = try document(SpecSource(url: "https://example.com/openapi.json", digest: "abc"))
        let decoded = try WorkspaceDocuments.makeDecoder().decode(CollectionDocument.self, from: Data(linked.utf8))
        #expect(decoded.source == SpecSource(url: "https://example.com/openapi.json", digest: "abc"))
    }

    /// Pins the digest's encoding: `Fixture API`'s List Users is written as imported, so a change
    /// to how spec-owned fields encode fails here (and would make every request look edited).
    @Test func theFixtureRequestIsUnchangedSinceImport() throws {
        let repository = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let directory = repository.appendingPathComponent("Fixtures/Collections/Fixture API", isDirectory: true)
        let data = try Data(contentsOf: directory.appendingPathComponent("users/list-users.json"))
        let request = try WorkspaceDocuments.makeDecoder().decode(RequestDocument.self, from: data).request

        let origin = try #require(request.origin)
        #expect(origin.operation == "GET /users")
        #expect(origin.digest == ImportOrigin.digest(of: request))

        let collectionData = try Data(contentsOf: directory.appendingPathComponent("collection.json"))
        let collection = try WorkspaceDocuments.makeDecoder().decode(CollectionDocument.self, from: collectionData)
        #expect(collection.source?.url == "https://api.example.com/openapi.json")
    }

    @Test func nameBasedIdsAreStable() {
        let namespace = UUID(uuidString: "6BA7B810-9DAD-11D1-80B4-00C04FD430C8")!
        // RFC 9562's example: the DNS namespace and "www.example.com".
        #expect(UUID(namespace: namespace, name: "www.example.com") == UUID(uuidString: "2ED6657D-E927-568B-95E1-2665A8AEA6A2"))
        #expect(UUID(namespace: namespace, name: "a") != UUID(namespace: namespace, name: "b"))
    }
}

/// Copies made in Relay drop `origin`; moves keep it.
@MainActor
struct ImportOriginCopyTests {
    private static func origin() -> ImportOrigin { ImportOrigin(operation: "GET /x", digest: "v1:00") }

    @Test func duplicatingDropsTheOrigin() throws {
        let fixture = CollectionFixture()
        fixture.appState.requests[fixture.topLevelId]?.origin = Self.origin()

        let copyId = try #require(fixture.appState.duplicateRequest(fixture.topLevelId))

        #expect(fixture.appState.requests[copyId]?.origin == nil)
        #expect(fixture.appState.requests[fixture.topLevelId]?.origin == Self.origin())
    }

    @Test func copyingAFolderDropsItsRequestsOrigins() throws {
        let fixture = CollectionFixture()
        fixture.appState.requests[fixture.deepId]?.origin = Self.origin()

        let copyId = try #require(fixture.appState.copyItem(fixture.folderId, to: .collection(fixture.otherCollectionId, index: 0)))

        let copied = try #require(fixture.appState.collectionItem(withId: copyId))
        #expect([copied].requestIds().allSatisfy { fixture.appState.requests[$0]?.origin == nil })
    }

    @Test func movingKeepsTheOrigin() {
        let fixture = CollectionFixture()
        fixture.appState.requests[fixture.deepId]?.origin = Self.origin()

        #expect(fixture.appState.moveItem(fixture.deepId, to: .collection(fixture.otherCollectionId, index: 0)))
        #expect(fixture.appState.requests[fixture.deepId]?.origin == Self.origin())
    }

    @Test func aDraftFromARequestDropsTheOrigin() throws {
        let fixture = CollectionFixture()
        var request = try #require(fixture.appState.requests[fixture.deepId])
        request.origin = Self.origin()

        let draftId = fixture.appState.createDraft(from: request)

        #expect(fixture.appState.requests[draftId]?.origin == nil)
    }

    @Test func exportsWarnOnceAboutSpecLinks() throws {
        let fixture = CollectionFixture()
        fixture.appState.requests[fixture.deepId]?.origin = Self.origin()
        fixture.appState.requests[fixture.topLevelId]?.origin = Self.origin()
        let source = try #require(fixture.appState.exportSource(for: .collection(fixture.collectionId)))

        let postman = PostmanExporter.export(source, options: ExportOptions())
        #expect(postman.warnings.map(\.kind).filter { $0 == .droppedSpecLinks }.count == 1)
        #expect(!postman.text.contains("origin"))

        fixture.appState.requests[fixture.deepId]?.origin = nil
        fixture.appState.requests[fixture.topLevelId]?.origin = nil
        let plain = try #require(fixture.appState.exportSource(for: .collection(fixture.collectionId)))
        #expect(!PostmanExporter.export(plain, options: ExportOptions()).warnings.map(\.kind).contains(.droppedSpecLinks))
    }
}
