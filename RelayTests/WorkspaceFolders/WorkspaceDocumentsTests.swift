import Foundation
import Testing
@testable import Relay

struct WorkspaceDocumentsTests {
    private typealias Fixtures = WorkspaceFolderFixtures

    /// A request as an id-free JSON object, for comparing without row ids or timestamps.
    private func comparable(_ request: HTTPRequestModel) throws -> String {
        var request = request
        request.workspaceId = HTTPRequestModel.unassignedWorkspaceId
        request.createdAt = WorkspaceDocuments.undatedTimestamp
        request.updatedAt = WorkspaceDocuments.undatedTimestamp
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return String(decoding: try encoder.encode(request), as: UTF8.self)
    }

    private func rows(_ pairs: [KeyValuePair]) -> [String] {
        pairs.map { "\($0.key)=\($0.value)|\($0.enabled)|\($0.description)|\($0.secret)" }
    }

    // MARK: - Round Trip

    @Test func projectingThenAssemblingRoundTripsEveryField() throws {
        let (workspace, requests) = Fixtures.richWorkspace()
        let projection = try WorkspaceDocuments.project(workspace: workspace, requests: requests)
        let assembled = try Fixtures.assembled(projection.files, secrets: projection.secrets)
        let loaded = assembled.workspace

        #expect(assembled.issues.isEmpty)
        #expect(loaded.id == workspace.id)
        #expect(loaded.name == workspace.name)
        #expect(rows(loaded.variables) == rows(workspace.variables))
        #expect(loaded.auth == workspace.auth)
        #expect(loaded.settings == workspace.settings)
        #expect(loaded.certificates == workspace.certificates)

        #expect(loaded.environments.map(\.id) == workspace.environments.map(\.id))
        #expect(loaded.environments.map(\.name) == workspace.environments.map(\.name))
        #expect(loaded.environments.map { rows($0.variables) } == workspace.environments.map { rows($0.variables) })

        #expect(loaded.collections.count == workspace.collections.count)
        for (loadedCollection, collection) in zip(loaded.collections, workspace.collections) {
            #expect(loadedCollection.id == collection.id)
            #expect(loadedCollection.name == collection.name)
            #expect(loadedCollection.colorName == collection.colorName)
            #expect(loadedCollection.iconName == collection.iconName)
            #expect(rows(loadedCollection.variables) == rows(collection.variables))
            #expect(loadedCollection.auth == collection.auth)
            #expect(loadedCollection.scripts == collection.scripts)
            #expect(loadedCollection.settings == collection.settings)
            #expect(loadedCollection.items.map(\.id) == collection.items.map(\.id))
        }

        let folder = try #require(workspace.collections[0].items[1].folder)
        let loadedFolder = try #require(loaded.collections[0].items[1].folder)
        #expect(loadedFolder.name == folder.name)
        #expect(rows(loadedFolder.variables) == rows(folder.variables))
        #expect(loadedFolder.auth == folder.auth)
        #expect(loadedFolder.scripts == folder.scripts)
        #expect(loadedFolder.settings == folder.settings)
        #expect(loadedFolder.children.map(\.id) == folder.children.map(\.id))
        #expect(loadedFolder.children[1].folder?.children.map(\.id) == folder.children[1].folder?.children.map(\.id))

        #expect(Set(assembled.requests.map(\.id)) == Set(requests.keys))
        for request in assembled.requests {
            let original = try #require(requests[request.id])
            #expect(request.workspaceId == workspace.id)
            #expect(try comparable(request) == comparable(original))
        }

        // Projecting what was assembled gives the same files and secrets back.
        let again = try WorkspaceDocuments.project(workspace: loaded, requests: Dictionary(uniqueKeysWithValues: assembled.requests.map { ($0.id, $0) }), previous: assembled.records)
        #expect(again.files == projection.files)
        #expect(again.secrets == projection.secrets)
    }

    @Test func requestFieldsSurviveSpecifically() throws {
        let (workspace, requests) = Fixtures.richWorkspace()
        let projection = try WorkspaceDocuments.project(workspace: workspace, requests: requests)
        let assembled = try Fixtures.assembled(projection.files, secrets: projection.secrets)
        let byName = Dictionary(uniqueKeysWithValues: assembled.requests.map { ($0.name, $0) })

        let graphQL = try #require(byName["Query Users"])
        #expect(graphQL.body == .graphQL(GraphQLBody(query: "query Users { users { id } }", variables: #"{"first": {{count}}}"#, operationName: "Users")))

        let charge = try #require(byName["Create Charge"])
        #expect(charge.inactiveBodies == [.raw("plain text", contentType: "text/plain")])
        #expect(charge.documentation.operationId == "createCharge")
        #expect(charge.documentation.isDeprecated)
        #expect(charge.scripts.isEnabled == false)
        #expect(charge.settings.maximumRedirects == 3)
        #expect(charge.auth == .custom(.basic(username: "user", password: "basic-password-value")))

        let feed = try #require(byName["Live Feed"])
        let webSocket = try #require(feed.webSocket)
        #expect(webSocket.subprotocols == ["graphql-ws"])
        #expect(webSocket.pingInterval == 15)
        #expect(webSocket.maximumMessageSize == 1024)
        #expect(webSocket.selectedMessageId == webSocket.messages.first?.id)
        #expect(webSocket.messages.first?.body == #"{"hello":"world"}"#)

        let refunds = try #require(byName["List Refunds"])
        #expect(refunds.method.rawValue == "PROPFIND")
    }

    // MARK: - Bytes

    @Test func theSameModelProjectsToIdenticalBytes() throws {
        let (workspace, requests) = Fixtures.richWorkspace()
        let first = try WorkspaceDocuments.project(workspace: workspace, requests: requests)
        let second = try WorkspaceDocuments.project(workspace: workspace, requests: requests)
        #expect(first.files == second.files)
        #expect(first.secrets == second.secrets)
        for data in first.files.values {
            #expect(data.last == 0x0A)
        }
    }

    @Test func urlsAreNotEscaped() throws {
        let (workspace, requests) = Fixtures.richWorkspace()
        let projection = try WorkspaceDocuments.project(workspace: workspace, requests: requests)
        let charge = Fixtures.text(projection.files["collections/payments/create-charge.json"])
        #expect(charge.contains("https://api.example.com/v1/charges"))
        #expect(!charge.contains("\\/"))
    }

    @Test func layoutMatchesThePlan() throws {
        let (workspace, requests) = Fixtures.richWorkspace()
        let paths = Set(try WorkspaceDocuments.project(workspace: workspace, requests: requests).files.keys)
        #expect(paths == [
            "relay-workspace.json",
            "environments/staging.json",
            "environments/production.json",
            "collections/payments/collection.json",
            "collections/payments/create-charge.json",
            "collections/payments/query-users.json",
            "collections/payments/refunds/folder.json",
            "collections/payments/refunds/list-refunds.json",
            "collections/payments/refunds/nested/folder.json",
            "collections/payments/refunds/nested/upload.json",
            "collections/streams/collection.json",
            "collections/streams/live-feed.json",
        ])
    }

    @Test func requestFilesHaveNoWorkspaceIdOrTimestamps() throws {
        let (workspace, requests) = Fixtures.richWorkspace()
        let projection = try WorkspaceDocuments.project(workspace: workspace, requests: requests)
        let data = try #require(projection.files["collections/payments/create-charge.json"])
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["workspaceId"] == nil)
        #expect(object["createdAt"] == nil)
        #expect(object["updatedAt"] == nil)
        #expect(object["id"] as? String == workspace.collections[0].items[0].id.uuidString)
        #expect(object["order"] as? Int == 0)
    }

    @Test func variableRowsHaveNoIdsAndOmitDefaults() throws {
        let (workspace, requests) = Fixtures.richWorkspace()
        let projection = try WorkspaceDocuments.project(workspace: workspace, requests: requests)
        let data = try #require(projection.files["relay-workspace.json"])
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let variables = try #require(object["variables"] as? [[String: Any]])
        #expect(variables.count == 3)
        #expect(variables.allSatisfy { $0["id"] == nil })
        #expect(Set(variables[0].keys) == ["key", "value"])
        #expect(variables[1]["secret"] as? Bool == true)
        #expect(variables[1]["value"] == nil)
        #expect(variables[2]["enabled"] as? Bool == false)
        #expect(variables[2]["description"] as? String == "Disabled row")
        #expect(object["formatVersion"] as? Int == 1)
        #expect(object["collections"] == nil)
        #expect(object["environments"] == nil)
        #expect(object["createdAt"] == nil)

        let charge = try #require(try JSONSerialization.jsonObject(with: projection.files["collections/payments/create-charge.json"]!) as? [String: Any])
        let headers = try #require(charge["headers"] as? [[String: Any]])
        #expect(headers.allSatisfy { $0["id"] == nil })
    }

    @Test func emptyValuesAreLeftOut() throws {
        let workspace = Workspace(name: "Bare", collections: [Collection(name: "C")], environments: [WorkspaceEnvironment(name: "E")])
        let projection = try WorkspaceDocuments.project(workspace: workspace, requests: [:])
        let root = try #require(try JSONSerialization.jsonObject(with: projection.files["relay-workspace.json"]!) as? [String: Any])
        #expect(Set(root.keys) == ["formatVersion", "id", "name"])
        let collection = try #require(try JSONSerialization.jsonObject(with: projection.files["collections/c/collection.json"]!) as? [String: Any])
        #expect(Set(collection.keys) == ["id", "name", "order"])
        let environment = try #require(try JSONSerialization.jsonObject(with: projection.files["environments/e.json"]!) as? [String: Any])
        #expect(Set(environment.keys) == ["id", "name", "order"])
    }

    // MARK: - Order

    private func requestFile(id: UUID, name: String, order: Int?) -> Data {
        let orderText = order.map { #", "order": \#($0)"# } ?? ""
        return Data(#"{"id": "\#(id.uuidString)", "name": "\#(name)", "method": "GET", "url": "", "headers": [], "queryParams": [], "body": {"none": {}}\#(orderText)}"#.utf8)
    }

    private func workspaceFiles(_ requests: [(path: String, data: Data)]) -> [String: Data] {
        var files: [String: Data] = [
            "relay-workspace.json": Data(#"{"formatVersion": 1, "id": "\#(UUID().uuidString)", "name": "W"}"#.utf8),
            "collections/c/collection.json": Data(#"{"id": "\#(UUID().uuidString)", "name": "C"}"#.utf8),
        ]
        for request in requests { files["collections/c/\(request.path)"] = request.data }
        return files
    }

    @Test func siblingsSortByOrderThenNameThenId() throws {
        let low = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        let high = UUID(uuidString: "FFFFFFFF-0000-0000-0000-000000000001")!
        let files = workspaceFiles([
            ("z.json", requestFile(id: UUID(), name: "Zed", order: 0)),
            ("b.json", requestFile(id: high, name: "Tie", order: 5)),
            ("a.json", requestFile(id: low, name: "Tie", order: 5)),
            ("m.json", requestFile(id: UUID(), name: "Alpha", order: 5)),
            ("n.json", requestFile(id: UUID(), name: "No Order B", order: nil)),
            ("o.json", requestFile(id: UUID(), name: "No Order A", order: nil)),
        ])
        let assembled = try Fixtures.assembled(files)
        let items = assembled.workspace.collections[0].items
        let names = items.map { id in assembled.requests.first { $0.id == id.id }!.name }
        #expect(names == ["Zed", "Alpha", "Tie", "Tie", "No Order A", "No Order B"])
        #expect(items[2].id == low)
        #expect(items[3].id == high)
    }

    @Test func foldersAndRequestsShareOneOrder() throws {
        var files = workspaceFiles([("r.json", requestFile(id: UUID(), name: "Request", order: 1))])
        files["collections/c/f/folder.json"] = Data(#"{"id": "\#(UUID().uuidString)", "name": "Folder", "order": 0}"#.utf8)
        let assembled = try Fixtures.assembled(files)
        #expect(assembled.workspace.collections[0].items.map(\.isFolder) == [true, false])
    }

    @Test func reorderingRewritesOnlyMovedSiblings() throws {
        var (workspace, requests) = Fixtures.simpleWorkspace(requestNames: ["A", "B", "C", "D"])
        let first = try WorkspaceDocuments.project(workspace: workspace, requests: requests)
        var items = workspace.collections[0].items
        items.insert(items.removeLast(), at: 0)
        workspace.collections[0].items = items
        let second = try WorkspaceDocuments.project(workspace: workspace, requests: requests, previous: first.records)
        let changed = second.files.filter { first.files[$0.key] != $0.value }.map(\.key)
        #expect(changed == ["collections/main/d.json"])
    }

    // MARK: - Format Version

    @Test func formatVersions() {
        let id = UUID()
        let current = Data(#"{"formatVersion": 1, "id": "\#(id.uuidString)", "name": "W"}"#.utf8)
        guard case .success(let header) = WorkspaceDocuments.readWorkspaceDocument(current) else {
            Issue.record("version 1 should read")
            return
        }
        #expect(header.id == id)

        let newer = Data(#"{"formatVersion": 2, "id": "\#(id.uuidString)", "name": "W"}"#.utf8)
        guard case .failure(let reason) = WorkspaceDocuments.readWorkspaceDocument(newer) else {
            Issue.record("version 2 should be refused")
            return
        }
        #expect(reason == .newerFormat)
        #expect(reason.message == "This workspace was saved by a newer version of Relay.")

        guard case .failure(let missing) = WorkspaceDocuments.readWorkspaceDocument(nil) else {
            Issue.record("a missing document should be refused")
            return
        }
        #expect(missing.message == "This folder isn't a Relay workspace.")
    }
}
