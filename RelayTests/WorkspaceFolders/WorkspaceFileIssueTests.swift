import Foundation
import Testing
@testable import Relay

struct WorkspaceFileIssueTests {
    private typealias Fixtures = WorkspaceFolderFixtures

    /// The files of a small saved workspace, to break one at a time.
    private func baseFiles() throws -> (files: [String: Data], workspace: Workspace) {
        var (workspace, requests) = Fixtures.simpleWorkspace(requestNames: ["One", "Two"])
        let first = workspace.collections[0].items[0].id
        workspace.collections[0].items[0] = .folder(CollectionFolder(name: "Folder A", children: [.request(id: first)]))
        let projection = try WorkspaceDocuments.project(workspace: workspace, requests: requests)
        _ = requests
        return (projection.files, workspace)
    }

    @Test func conflictMarkersAreReported() throws {
        var (files, _) = try baseFiles()
        files["collections/main/two.json"] = Data("""
        {
        <<<<<<< HEAD
          "name": "Two",
        =======
          "name": "Deux",
        >>>>>>> other
        }
        """.utf8)
        let assembled = try Fixtures.assembled(files)
        #expect(assembled.issues == [WorkspaceFileIssue(path: "collections/main/two.json", message: "has unresolved merge conflicts")])
        // Everything else still loads.
        #expect(assembled.requests.map(\.name) == ["One"])
        #expect(assembled.documentPaths.contains("collections/main/two.json"))
    }

    @Test func badJSONIsReported() throws {
        var (files, _) = try baseFiles()
        files["collections/main/two.json"] = Data("{ not json".utf8)
        let assembled = try Fixtures.assembled(files)
        #expect(assembled.issues == [WorkspaceFileIssue(path: "collections/main/two.json", message: "isn't valid JSON")])
    }

    @Test func aDocumentWithoutAnIdIsReported() throws {
        var (files, _) = try baseFiles()
        files["collections/main/folder-a/folder.json"] = Data(#"{"name": "No Id"}"#.utf8)
        let assembled = try Fixtures.assembled(files)
        #expect(assembled.issues == [WorkspaceFileIssue(path: "collections/main/folder-a/folder.json", message: "is missing `id`")])
        // The folder and what's inside it are left out.
        #expect(assembled.requests.map(\.name) == ["Two"])
    }

    @Test func aDocumentThatDoesntDecodeIsReported() throws {
        var (files, _) = try baseFiles()
        files["collections/main/two.json"] = Data(#"{"id": "\#(UUID().uuidString)", "name": 5}"#.utf8)
        let assembled = try Fixtures.assembled(files)
        #expect(assembled.issues.count == 1)
        #expect(assembled.issues.first?.path == "collections/main/two.json")
    }

    @Test func duplicateIdsNameTheFirstPath() throws {
        var (files, _) = try baseFiles()
        files["collections/main/copy.json"] = files["collections/main/two.json"]
        let assembled = try Fixtures.assembled(files)
        // Paths are read in order, so `copy.json` comes first.
        #expect(assembled.issues == [WorkspaceFileIssue(path: "collections/main/two.json", message: "has the same id as collections/main/copy.json")])
        #expect(assembled.requests.count == 2)
    }

    @Test func directoriesWithoutTheirDocumentAreReported() throws {
        var (files, _) = try baseFiles()
        files["collections/main/folder-a/folder.json"] = nil
        files["collections/orphan/request.json"] = files["collections/main/two.json"]
        let assembled = try Fixtures.assembled(files)
        #expect(Set(assembled.issues) == [
            WorkspaceFileIssue(path: "collections/main/folder-a/", message: "has no folder.json"),
            WorkspaceFileIssue(path: "collections/orphan/", message: "has no collection.json"),
        ])
    }

    @Test func aNewerFormatMakesTheWorkspaceUnavailable() throws {
        var (files, workspace) = try baseFiles()
        files["relay-workspace.json"] = Data(#"{"formatVersion": 2, "id": "\#(workspace.id.uuidString)", "name": "W"}"#.utf8)
        guard case .unavailable(let reason) = WorkspaceDocuments.assemble(files: files) else {
            Issue.record("should be unavailable")
            return
        }
        #expect(reason == .newerFormat)
    }

    @Test func aMissingOrBrokenWorkspaceDocumentMakesItUnavailable() throws {
        var (files, _) = try baseFiles()
        files["relay-workspace.json"] = Data("<<<<<<< HEAD\n{}\n=======\n{}\n>>>>>>> b\n".utf8)
        guard case .unavailable(.notAWorkspace(let message)) = WorkspaceDocuments.assemble(files: files) else {
            Issue.record("should be unavailable")
            return
        }
        #expect(message.contains("merge conflicts"))

        files["relay-workspace.json"] = nil
        guard case .unavailable(.notAWorkspace(let missing)) = WorkspaceDocuments.assemble(files: files) else {
            Issue.record("should be unavailable")
            return
        }
        #expect(missing == "This folder isn't a Relay workspace.")
    }

    // MARK: - Read-only

    @Test func aWorkspaceWithIssuesIsNeverWritten() async throws {
        var (workspace, requests) = Fixtures.simpleWorkspace(requestNames: ["One", "Two"])
        let (store, _) = Fixtures.makeStore()
        let root = store.relayStoredRoot(for: workspace.id)
        #expect(try await store.save(workspace, requests: requests, newRoot: root, isRelayStored: true, generation: 0) == .saved)
        try Fixtures.write("{ broken", to: "collections/main/two.json", in: root)

        let load = await store.load(id: workspace.id, root: root, isRelayStored: true)
        guard case .loaded(let assembled) = load.outcome else { Issue.record("didn't load"); return }
        #expect(assembled.issues.count == 1)

        let before = Fixtures.files(in: root)
        workspace.name = "Edited"
        let removed = workspace.collections[0].items.removeLast().id
        requests[removed] = nil
        #expect(try await store.save(workspace, requests: requests, newRoot: root, isRelayStored: true, generation: load.generation) == .skipped)
        #expect(Fixtures.files(in: root) == before)

        // Once fixed outside Relay, a reload makes it writable again.
        let fixed = #"{"id": "\#(removed.uuidString)", "name": "Two", "method": "GET", "url": "", "headers": [], "queryParams": [], "body": {"none": {}}}"#
        try Fixtures.write(fixed, to: "collections/main/two.json", in: root)
        #expect(await store.hasChangesOnDisk(workspace.id))
        let reload = await store.load(id: workspace.id, root: root, isRelayStored: true)
        guard case .loaded(let reassembled) = reload.outcome else { Issue.record("didn't reload"); return }
        #expect(reassembled.issues.isEmpty)
        #expect(try await store.save(workspace, requests: requests, newRoot: root, isRelayStored: true, generation: reload.generation) == .saved)
    }

    @Test func markingReadOnlyStopsSaves() async throws {
        var (workspace, requests) = Fixtures.simpleWorkspace(requestNames: ["One"])
        let (store, _) = Fixtures.makeStore()
        let root = store.relayStoredRoot(for: workspace.id)
        #expect(try await store.save(workspace, requests: requests, newRoot: root, isRelayStored: true, generation: 0) == .saved)
        await store.markReadOnly(workspace.id)
        workspace.name = "Edited"
        #expect(try await store.save(workspace, requests: requests, newRoot: root, isRelayStored: true, generation: 0) == .skipped)
        _ = requests
    }

    @Test func removingConflictingIdsReportsThem() throws {
        let (files, workspace) = try baseFiles()
        let assembled = try Fixtures.assembled(files)
        let folder = try #require(workspace.collections[0].items[0].folder)
        let trimmed = assembled.removing([folder.id], reason: "has the same id as an item in another workspace or a draft")
        #expect(trimmed.requests.map(\.name) == ["Two"])
        #expect(trimmed.issues == [WorkspaceFileIssue(path: "collections/main/folder-a/folder.json", message: "has the same id as an item in another workspace or a draft")])
        #expect(assembled.removing([UUID()], reason: "x").issues.isEmpty)
    }
}
