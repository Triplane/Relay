import Foundation
import Testing
@testable import Relay

/// File → Import → Relay Workspace… and Relay Collection…: one-time copies of a workspace folder,
/// or of one collection's directory in one, under fresh ids. The folder is never linked.
@MainActor
@Suite(.serialized)
struct RelayImportTests {
    /// A workspace with an environment, a folder holding a request, and a collection script.
    private static func richWorkspace(name: String = "Shared") -> (Workspace, [HTTPRequestModel]) {
        let id = UUID()
        let ping = HTTPRequestModel(name: "Ping", url: "https://example.com/ping", workspaceId: id)
        let nested = HTTPRequestModel(name: "Nested", url: "https://example.com/nested", workspaceId: id)
        let collection = Collection(
            name: "API",
            items: [.request(id: ping.id), .folder(name: "Users", children: [.request(id: nested.id)])],
            variables: [KeyValuePair(key: "baseUrl", value: "https://example.com")],
            scripts: ScriptSet(preRequest: "pm.variables.set('x', 1);")
        )
        let workspace = Workspace(
            id: id,
            name: name,
            collections: [collection],
            environments: [WorkspaceEnvironment(name: "Staging", variables: [KeyValuePair(key: "host", value: "staging")])]
        )
        return (workspace, [ping, nested])
    }

    private func entityIds(of workspace: Workspace) -> Set<UUID> {
        var ids: Set<UUID> = [workspace.id]
        ids.formUnion(workspace.environments.map(\.id))
        for collection in workspace.collections {
            ids.insert(collection.id)
            ids.formUnion(collection.items.requestIds())
            ids.formUnion(collection.items.folderIds())
        }
        return ids
    }

    private func expectRefused(_ outcome: RelayImportOutcome, containing text: String) {
        guard case .refused(let message) = outcome else {
            Issue.record("Expected a refusal, got \(outcome)")
            return
        }
        #expect(message.contains(text), "\(message)")
    }

    // MARK: Workspaces

    @Test func aWorkspaceIsCopiedIntoRelayUnderFreshIds() async throws {
        let fixture = await AppStateFolderFixture()
        let originalId = fixture.workspaceId
        let (source, requests) = Self.richWorkspace()
        let folder = fixture.userFolder("clone")
        try fixture.writeWorkspaceFolder(source, requests: requests, to: folder)
        let before = try fixture.allText(in: folder)

        let window = WindowState(appState: fixture.appState, workspaceId: originalId)
        let undoManager = makeTestUndoManager(for: window)
        let outcome = await grouped(undoManager) {
            await fixture.appState.importRelayWorkspace(at: folder, selectingIn: window, undoWith: window.undoRegistrar)
        }

        guard case .imported(let id) = outcome else { Issue.record("Expected an import, got \(outcome)"); return }
        let copy = try #require(fixture.appState.workspace(withId: id))
        #expect(window.workspaceId == id)
        #expect(copy.name == "Shared")
        #expect(fixture.appState.location(of: id) == .relay)
        #expect(fixture.appState.workspaceFolders.isEmpty)
        #expect(entityIds(of: copy).isDisjoint(with: entityIds(of: source)))
        #expect(copy.environments.map(\.name) == ["Staging"])
        #expect(copy.collections.first?.variables.first?.value == "https://example.com")
        let copiedRequests = copy.collections.flatMap { $0.items.requestIds() }.compactMap { fixture.appState.requests[$0] }
        #expect(copiedRequests.map(\.name).sorted() == ["Nested", "Ping"])
        #expect(copiedRequests.allSatisfy { $0.workspaceId == id })
        #expect(undoManager.undoActionName == "Import Workspace")

        // The copy is saved in Relay's storage; the folder isn't touched.
        await fixture.appState.saveNow()
        #expect(fixture.exists("relay-workspace.json", in: fixture.relayRoot(of: id)))
        #expect(try fixture.allText(in: folder) == before)

        undoManager.undo()
        #expect(!fixture.appState.hasWorkspace(id))
        #expect(window.workspaceId == originalId)
        #expect(copiedRequests.allSatisfy { fixture.appState.requests[$0.id] == nil })
    }

    @Test func aCopyOfAnOpenWorkspaceSitsBesideIt() async throws {
        let fixture = await AppStateFolderFixture()
        let (source, requests) = Self.richWorkspace()
        let folder = fixture.userFolder("clone")
        try fixture.writeWorkspaceFolder(source, requests: requests, to: folder)
        #expect(await fixture.appState.openWorkspace(at: folder, selectingIn: nil) == .opened(source.id))

        let outcome = await fixture.appState.importRelayWorkspace(at: folder, selectingIn: nil)

        guard case .imported(let id) = outcome else { Issue.record("Expected an import, got \(outcome)"); return }
        #expect(id != source.id)
        #expect(fixture.appState.workspace(withId: id)?.name == "Shared (Copy)")
        #expect(fixture.appState.workspace(withId: source.id)?.name == "Shared")
        #expect(fixture.appState.requests[requests[0].id]?.workspaceId == source.id)
    }

    @Test func importedScriptsWaitForAllow() async throws {
        let fixture = await AppStateFolderFixture()
        let (source, requests) = Self.richWorkspace()
        let folder = fixture.userFolder("clone")
        try fixture.writeWorkspaceFolder(source, requests: requests, to: folder)

        guard case .imported(let id) = await fixture.appState.importRelayWorkspace(at: folder, selectingIn: nil) else {
            Issue.record("Expected an import")
            return
        }
        let collection = try #require(fixture.appState.workspace(withId: id)?.collections.first)
        #expect(!fixture.appState.isScriptApproved(collection.scripts, owner: .collection(collection.id), phase: .preRequest))
    }

    @Test func workspaceRefusalsAddNothing() async throws {
        let fixture = await AppStateFolderFixture()

        let empty = fixture.userFolder("empty")
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        expectRefused(await fixture.appState.importRelayWorkspace(at: empty, selectingIn: nil), containing: "isn't a Relay workspace")

        let (source, requests) = Self.richWorkspace()
        let folder = fixture.userFolder("clone")
        try fixture.writeWorkspaceFolder(source, requests: requests, to: folder)
        let collectionFolder = try #require(try FileManager.default.contentsOfDirectory(at: folder.appendingPathComponent("collections"), includingPropertiesForKeys: nil).first)
        expectRefused(await fixture.appState.importRelayWorkspace(at: collectionFolder, selectingIn: nil), containing: "Relay Collection…")

        try fixture.write("<<<<<<< HEAD\n{}\n=======\n{}\n>>>>>>> main\n", to: "collections/api/merge.json", in: folder)
        expectRefused(await fixture.appState.importRelayWorkspace(at: folder, selectingIn: nil), containing: "collections/api/merge.json has unresolved merge conflicts")

        #expect(fixture.appState.workspaces.count == 1)
    }

    // MARK: Collections

    @Test func aCollectionIsCopiedIntoTheWorkspace() async throws {
        let fixture = await AppStateFolderFixture()
        let targetId = fixture.workspaceId
        let (source, requests) = Self.richWorkspace()
        let folder = fixture.userFolder("clone")
        try fixture.writeWorkspaceFolder(source, requests: requests, to: folder)
        let collectionFolder = folder.appendingPathComponent("collections/api", isDirectory: true)

        let window = WindowState(appState: fixture.appState, workspaceId: targetId)
        let undoManager = makeTestUndoManager(for: window)
        let outcome = await grouped(undoManager) {
            await fixture.appState.importRelayCollection(at: collectionFolder, into: targetId, undoWith: window.undoRegistrar)
        }

        guard case .imported(let id) = outcome else { Issue.record("Expected an import, got \(outcome)"); return }
        let collection = try #require(fixture.appState.collection(withId: id))
        let original = source.collections[0]
        #expect(id != original.id)
        #expect(collection.name == "API")
        #expect(collection.variables.map(\.key) == ["baseUrl"])
        #expect(Set(collection.items.requestIds()).isDisjoint(with: requests.map(\.id)))
        #expect(Set(collection.items.folderIds()).isDisjoint(with: original.items.folderIds()))
        #expect(collection.items.requestIds().compactMap { fixture.appState.requests[$0] }.map(\.name).sorted() == ["Nested", "Ping"])
        #expect(collection.items.requestIds().allSatisfy { fixture.appState.requests[$0]?.workspaceId == targetId })
        #expect(fixture.appState.workspaces.count == 1)
        #expect(undoManager.undoActionName == "Import Collection")

        undoManager.undo()
        #expect(fixture.appState.collection(withId: id) == nil)

        // A second copy into the same workspace is told apart by name.
        guard case .imported(let second) = await fixture.appState.importRelayCollection(at: collectionFolder, into: targetId),
              case .imported(let third) = await fixture.appState.importRelayCollection(at: collectionFolder, into: targetId) else {
            Issue.record("Expected imports")
            return
        }
        #expect(fixture.appState.collection(withId: second)?.name == "API")
        #expect(fixture.appState.collection(withId: third)?.name == "API (Copy)")
    }

    @Test func aCollectionBringsItsWorkspacesSecretsOnThisMac() async throws {
        let fixture = await AppStateFolderFixture()
        let (source, requests) = Self.richWorkspace()
        let folder = fixture.userFolder("clone")
        try fixture.writeWorkspaceFolder(source, requests: requests, to: folder)
        #expect(await fixture.appState.openWorkspace(at: folder, selectingIn: nil) == .opened(source.id))
        let collectionId = source.collections[0].id
        fixture.appState.setVariables(at: .collection(collectionId), to: [KeyValuePair(key: "token", value: "s3cret", secret: true)])
        await fixture.appState.saveNow()
        #expect(try !fixture.allText(in: folder).contains("s3cret"))

        let outcome = await fixture.appState.importRelayCollection(
            at: folder.appendingPathComponent("collections/api", isDirectory: true),
            into: fixture.workspaceId
        )

        guard case .imported(let id) = outcome else { Issue.record("Expected an import, got \(outcome)"); return }
        let token = try #require(fixture.appState.collection(withId: id)?.variables.first { $0.key == "token" })
        #expect(token.value == "s3cret")
        #expect(token.secret)
        #expect(!token.isValueMissing)
    }

    @Test func collectionRefusalsAddNothing() async throws {
        let fixture = await AppStateFolderFixture()
        let targetId = fixture.workspaceId
        let (source, requests) = Self.richWorkspace()
        let folder = fixture.userFolder("clone")
        try fixture.writeWorkspaceFolder(source, requests: requests, to: folder)

        let empty = fixture.userFolder("empty")
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        expectRefused(await fixture.appState.importRelayCollection(at: empty, into: targetId), containing: "isn't a Relay collection")
        expectRefused(await fixture.appState.importRelayCollection(at: folder, into: targetId), containing: "Relay Workspace…")

        let collectionFolder = folder.appendingPathComponent("collections/api", isDirectory: true)
        try fixture.write("{ not json", to: "users/broken.json", in: collectionFolder)
        expectRefused(await fixture.appState.importRelayCollection(at: collectionFolder, into: targetId), containing: "users/broken.json")

        #expect(fixture.appState.workspace(withId: targetId)?.collections.isEmpty == true)
    }

    // MARK: Samples

    private static let repository = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    /// The collections in `Fixtures/Collections/` are what Import → Relay Collection… reads.
    @Test(arguments: ["Fixture API"])
    func theFixturesImportCleanly(_ name: String) async throws {
        try await Self.expectCleanImport(of: Self.repository.appendingPathComponent("Fixtures/Collections/\(name)", isDirectory: true))
    }

    /// So are the demo collections in `Samples/`, where the checkout has them.
    @Test(.enabled(if: SampleCollectionsTests.hasSamples, "Samples/ isn't in this checkout"), arguments: ["Waypoint API", "Open-Meteo"])
    func theSamplesImportCleanly(_ name: String) async throws {
        try await Self.expectCleanImport(of: Self.repository.appendingPathComponent("Samples/\(name)", isDirectory: true))
    }

    private static func expectCleanImport(of directory: URL) async throws {
        let fixture = await AppStateFolderFixture()

        let outcome = await fixture.appState.importRelayCollection(at: directory, into: fixture.workspaceId)

        guard case .imported(let id) = outcome else { Issue.record("Expected an import, got \(outcome)"); return }
        let collection = try #require(fixture.appState.collection(withId: id))
        #expect(collection.name == directory.lastPathComponent)
        #expect(!collection.items.requestIds().isEmpty)
    }
}
