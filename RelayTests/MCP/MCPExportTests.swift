import Foundation
import Testing
@testable import Relay

@MainActor
struct MCPExportTests {
    private func adminFolderId(_ fixture: MCPFixture) throws -> UUID {
        try #require(fixture.workspace.collections.first?.items.compactMap(\.folder).first?.id)
    }

    // MARK: - AppState

    @Test func aFolderSourceCarriesItsCollectionWorkspaceAndEnvironment() async throws {
        let fixture = await MCPFixture()
        let environment = WorkspaceEnvironment(name: "Staging", variables: [KeyValuePair(key: "host", value: "staging")])
        fixture.appState.workspaces[0].environments = [environment]
        fixture.appState.activeEnvironmentIds[fixture.workspace.id] = environment.id
        let folderId = try adminFolderId(fixture)

        let source = try #require(fixture.appState.exportSource(for: .folder(folderId)))

        #expect(source.isFolder)
        #expect(source.root.name == "Admin")
        #expect(source.ancestors.map(\.name) == ["API"])
        #expect(Array(source.requests.keys) == [fixture.nestedRequest.id])
        #expect(Support.rows(source.workspaceVariables) == ["apiKey=secret-key"])
        #expect(source.activeEnvironmentId == environment.id)
        #expect(fixture.appState.exportName(for: .folder(folderId)) == "Admin")
        #expect(fixture.appState.exportSource(for: .folder(UUID())) == nil)
    }

    @Test func theFileMenuExportsTheSelectedRequestsCollection() async throws {
        let fixture = await MCPFixture()
        let collectionId = try #require(fixture.workspace.collections.first?.id)

        #expect(fixture.appState.exportTarget(containing: fixture.nestedRequest.id) == .collection(collectionId))
        #expect(fixture.appState.exportTarget(containing: fixture.draft.id) == nil)
        #expect(fixture.appState.exportTarget(containing: nil) == nil)
    }

    // MARK: - export_collection

    @Test func exportsACollectionAsPostman() async throws {
        let fixture = await MCPFixture()
        let collectionId = try #require(fixture.workspace.collections.first?.id)

        let result = await fixture.call("export_collection", ["collectionId": .string(collectionId.uuidString), "format": "postman"])

        #expect(!result.isError)
        #expect(result.structured["fileName"] == "api.postman_collection.json")
        #expect(result.structured["requestCount"] == 2)
        #expect(result.structured["folderCount"] == 1)
        let document = try #require(result.structured["document"]?.stringValue)
        let imported = try PostmanImporter.importCollection(document)
        #expect(imported.requests.map(\.name) == ["List Users", "Create User"])
        // The workspace variable the request uses comes along.
        #expect(Support.rows(imported.variables) == ["apiKey=secret-key"])
    }

    @Test func exportsAFolderAsAnOpenCollection() async throws {
        let fixture = await MCPFixture()
        let folderId = try adminFolderId(fixture)

        let result = await fixture.call("export_collection", ["folderId": .string(folderId.uuidString), "format": "opencollection"])

        #expect(!result.isError)
        #expect(result.structured["fileName"] == "admin.yml")
        let document = try #require(result.structured["document"]?.stringValue)
        let imported = try OpenCollectionImporter.importCollection(document)
        #expect(imported.title == "Admin")
        #expect(imported.requests.map(\.name) == ["Create User"])
    }

    @Test func neverIncludesSecretValues() async throws {
        let fixture = await MCPFixture()
        fixture.appState.workspaces[0].variables = [KeyValuePair(key: "apiKey", value: "top-secret", secret: true)]
        let collectionId = try #require(fixture.workspace.collections.first?.id)

        let result = await fixture.call("export_collection", [
            "collectionId": .string(collectionId.uuidString),
            "format": "opencollection",
            "includeSecrets": true,
        ])

        let document = try #require(result.structured["document"]?.stringValue)
        #expect(!document.contains("top-secret"))
        #expect(result.structured["warnings"]?.arrayValue?.contains("1 secret value was left empty.") == true)
    }

    @Test func worksOnAReadOnlyWorkspace() async throws {
        let fixture = await MCPFixture()
        fixture.appState.workspaceFileIssues[fixture.workspace.id] = [WorkspaceFileIssue(path: "x.json", message: "Broken")]
        let collectionId = try #require(fixture.workspace.collections.first?.id)

        let result = await fixture.call("export_collection", ["collectionId": .string(collectionId.uuidString), "format": "postman"])

        #expect(!result.isError)
    }

    @Test func refusesBadArguments() async throws {
        let fixture = await MCPFixture()
        let collectionId = try #require(fixture.workspace.collections.first?.id)
        let folderId = try adminFolderId(fixture)

        #expect(await fixture.call("export_collection", ["format": "postman"]).isError)
        #expect(await fixture.call("export_collection", [
            "collectionId": .string(collectionId.uuidString), "folderId": .string(folderId.uuidString), "format": "postman",
        ]).isError)
        #expect(await fixture.call("export_collection", ["collectionId": .string(collectionId.uuidString), "format": "openapi"]).isError)
        #expect(await fixture.call("export_collection", ["collectionId": .string(UUID().uuidString), "format": "postman"]).isError)
        #expect(await fixture.call("export_collection", [
            "collectionId": .string(collectionId.uuidString), "format": "postman", "environmentId": .string(UUID().uuidString),
        ]).isError)
    }

    private typealias Support = ExportTestSupport
}
