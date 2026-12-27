import Foundation
import Testing
@testable import Relay

/// Collections kept updated from a spec file next to their workspace folder: paths, access,
/// watching, and the digest and parse-failure checks.
@MainActor
struct SpecFileTests {
    @Test(arguments: [
        ("/repo/relay", "/repo/openapi.yaml", "../openapi.yaml"),
        ("/repo/relay", "/repo/relay/specs/api.yaml", "specs/api.yaml"),
        ("/repo/relay", "/other/api.json", "../../other/api.json")
    ])
    func pathsAreRelativeToTheWorkspaceFolder(_ folder: String, _ file: String, _ expected: String) {
        let relative = AppState.relativePath(of: URL(fileURLWithPath: file), from: URL(fileURLWithPath: folder, isDirectory: true))
        #expect(relative == expected)
    }

    /// A folder workspace at `repo/relay` and the pets collection imported from `repo/openapi.yaml`,
    /// kept updated from it.
    private func linkedFixture(watches: Bool) async throws -> (AppStateFolderFixture, collectionId: UUID, spec: URL) {
        let fixture = await AppStateFolderFixture(watches: watches)
        let repo = fixture.userFolder("repo")
        let folder = repo.appendingPathComponent("relay", isDirectory: true)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        try await fixture.appState.moveWorkspaceToFolder(fixture.workspaceId, url: folder)
        let specURL = repo.appendingPathComponent("openapi.yaml")
        try fixture.write(SpecFixtures.v1, to: "openapi.yaml", in: repo)

        let workspace = try #require(fixture.appState.workspace(withId: fixture.workspaceId))
        var plan = ImportPlan.existingWorkspace(try SpecFixtures.spec(SpecFixtures.v1, url: specURL), workspace: workspace)
        plan.collection.source?.path = fixture.appState.specFilePath(for: specURL, in: workspace.id)
        #expect(plan.collection.source?.path == "../openapi.yaml")
        let collectionId = try #require(fixture.appState.importCollection(plan.collection, requests: plan.requests, into: workspace.id, actionName: "Import"))
        fixture.appState.didImportLinkedSpecFile(specURL, to: collectionId, in: workspace.id)
        await fixture.appState.saveNow()
        return (fixture, collectionId, specURL)
    }

    private func digest(_ fixture: AppStateFolderFixture, _ collectionId: UUID) -> String? {
        fixture.appState.collectionPlacement(collectionId)?.collection.source?.digest
    }

    @Test func aChangedFileUpdatesTheCollection() async throws {
        let (fixture, collectionId, specURL) = try await linkedFixture(watches: true)
        #expect(fixture.appState.specFileRecords[collectionId] != nil)
        #expect(fixture.appState.specFileWatcher?.watchedIds.contains(collectionId) == true)

        try Data(SpecFixtures.v2.utf8).write(to: specURL)
        let expected = SpecSource.digest(ofSpecText: SpecFixtures.v2)
        #expect(await eventually { digest(fixture, collectionId) == expected })
        let operations = (fixture.appState.collectionPlacement(collectionId)?.collection.items.requestIds() ?? [])
            .compactMap { fixture.appState.requests[$0]?.origin?.operation }
        #expect(operations.contains("POST /pets"))
        #expect(!operations.contains("DELETE /pets/{}"))
        let name = try #require(fixture.appState.collectionPlacement(collectionId)?.collection.name)
        #expect(fixture.appState.notice?.message == "\(name) updated")
    }

    @Test func anUnchangedFileChangesNothing() async throws {
        let (fixture, collectionId, _) = try await linkedFixture(watches: false)
        let before = fixture.appState.requests
        fixture.appState.notice = nil
        await fixture.appState.specFileDidChange(collectionId)
        #expect(fixture.appState.requests == before)
        #expect(fixture.appState.notice == nil)
    }

    @Test func aSpecThatDoesntParseIsReportedOnce() async throws {
        let (fixture, collectionId, specURL) = try await linkedFixture(watches: false)
        try Data("openapi: 3.0.0\npaths: [".utf8).write(to: specURL)

        await fixture.appState.specFileDidChange(collectionId)
        #expect(fixture.appState.notice != nil)
        fixture.appState.notice = nil
        await fixture.appState.specFileDidChange(collectionId)
        #expect(fixture.appState.notice == nil)
        #expect(digest(fixture, collectionId) == SpecSource.digest(ofSpecText: SpecFixtures.v1))
    }

    @Test func withoutABookmarkTheFileNeedsAccess() async throws {
        let (fixture, collectionId, _) = try await linkedFixture(watches: false)
        fixture.appState.forgetSpecFile(of: collectionId)
        #expect(fixture.appState.specFileNeedsAccess(collectionId))
        #expect(fixture.appState.specFileURL(of: collectionId) == nil)

        // Nothing to read, so nothing happens.
        let before = fixture.appState.requests
        await fixture.appState.specFileDidChange(collectionId)
        #expect(fixture.appState.requests == before)
    }

    @Test func aFileInsideTheFolderNeedsNoBookmark() async throws {
        let fixture = await AppStateFolderFixture(watches: false)
        let folder = fixture.userFolder("inside")
        try await fixture.appState.moveWorkspaceToFolder(fixture.workspaceId, url: folder)
        let specURL = folder.appendingPathComponent("specs/openapi.yaml")
        try fixture.write(SpecFixtures.v1, to: "specs/openapi.yaml", in: folder)
        let collectionId = await fixture.addCollection("Pets", requests: []).collectionId

        let link = try #require(fixture.appState.specFileLink(for: specURL, in: fixture.workspaceId, collectionId: collectionId))
        #expect(link == .path("specs/openapi.yaml"))
        #expect(fixture.appState.specFileRecords[collectionId] == nil)
    }

    @Test func relayStoredWorkspacesCantLinkFiles() async throws {
        let fixture = await AppStateFolderFixture(watches: false)
        #expect(!fixture.appState.canLinkSpecFile(in: fixture.workspaceId))
        #expect(fixture.appState.specFilePath(for: URL(fileURLWithPath: "/tmp/a.yaml"), in: fixture.workspaceId) == nil)
    }

    @Test func theWatcherCanFollowOneFile() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("SpecWatch-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.trashItem(at: folder, resultingItemURL: nil) }
        let id = UUID()
        var changes = 0
        let watcher = WorkspaceFolderWatcher(latency: 0.05, debounce: 0.05) { _ in changes += 1 }
        watcher.watch(id, root: folder, file: "spec.yaml")
        defer { watcher.unwatchAll() }

        try Data("other".utf8).write(to: folder.appendingPathComponent("other.json"))
        try Data("a: 1".utf8).write(to: folder.appendingPathComponent("spec.yaml"))
        #expect(await eventually { changes > 0 })
    }
}
