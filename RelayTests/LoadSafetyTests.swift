import Foundation
import Testing
@testable import Relay

/// A file that can't be decoded — damaged, or written by a newer Relay — must not fail the load,
/// and the save after it must not delete it.
struct LoadSafetyTests {
    private let baseURL = FileManager.default.temporaryDirectory
        .appendingPathComponent("RelayLoadSafetyTests-\(UUID().uuidString)", isDirectory: true)

    private func makeStorage() -> StorageService {
        StorageService(
            baseURL: baseURL,
            dataKeyStore: InMemorySecretStore()
        )
    }

    private func writeGarbage(in directory: String, id: UUID) throws {
        let url = baseURL.appendingPathComponent(directory, isDirectory: true)
            .appendingPathComponent("\(id.uuidString).json")
        try Data(#"{"auth":{"mode":"custom","auth":{"kerberos":{}}}}"#.utf8).write(to: url)
    }

    @Test func unreadableDraftsAreSkippedAndRecorded() async throws {
        let storage = makeStorage()
        let request = HTTPRequestModel(name: "Good", workspaceId: UUID())
        try await storage.saveDraft(request)
        let badDraft = UUID()
        try writeGarbage(in: "drafts", id: badDraft)

        #expect(try await storage.loadAllDrafts().map(\.id) == [request.id])
        #expect(await storage.unreadableFiles.draftIds == [badDraft])
    }

    @Test func aCleanReloadClearsTheUnreadableIds() async throws {
        let storage = makeStorage()
        let badId = UUID()
        try await storage.ensureDirectories()
        try writeGarbage(in: "drafts", id: badId)
        _ = try await storage.loadAllDrafts()
        try await storage.deleteDraft(id: badId)

        _ = try await storage.loadAllDrafts()

        #expect(await storage.unreadableFiles.isEmpty)
    }
}

struct SavePruningTests {
    private let kept = UUID()
    private let stale = UUID()
    private let unreadable = UUID()

    @Test func prunesStaleFilesButNotUnreadableOnes() {
        var pruning = SavePruning()
        pruning.unreadable.draftIds = [unreadable]

        #expect(pruning.draftIdsToDelete(onDisk: [kept, stale, unreadable], inMemory: [kept]) == [stale])
    }

    @Test func keepsCookieJarsOnlyForKnownWorkspaces() {
        let pruning = SavePruning()

        #expect(pruning.keepsCookieJar(forWorkspace: kept, inMemory: [kept]))
        #expect(!pruning.keepsCookieJar(forWorkspace: stale, inMemory: [kept]))
    }

    @Test func unreadableDraftsDirectoryPrunesNoDrafts() {
        let pruning = SavePruning(draftsLoaded: false)

        #expect(pruning.draftIdsToDelete(onDisk: [stale], inMemory: []).isEmpty)
        #expect(!pruning.savesAppState)
    }

    @Test func unreadableAppStateKeepsJarsAndWorkspaces() {
        let pruning = SavePruning(appStateLoaded: false)

        #expect(pruning.keepsCookieJar(forWorkspace: stale, inMemory: []))
        #expect(!pruning.deletesWorkspaces)
        #expect(!pruning.savesAppState)
        // Drafts don't depend on the app state.
        #expect(pruning.draftIdsToDelete(onDisk: [stale], inMemory: []) == [stale])
    }

    @Test func anUnreadableJarIsNeitherDeletedNorOverwritten() {
        var pruning = SavePruning()
        pruning.unreadable.cookieJarIds = [unreadable]

        #expect(pruning.keepsCookieJar(forWorkspace: unreadable, inMemory: []))
        #expect(!pruning.writesCookieJar(forWorkspace: unreadable))
        #expect(pruning.writesCookieJar(forWorkspace: kept))
        #expect(!pruning.keepsCookieJar(forWorkspace: stale, inMemory: [kept]))
    }

    @Test func aCleanLoadPrunesEveryStaleDraft() {
        let pruning = SavePruning()

        #expect(pruning.draftIdsToDelete(onDisk: [kept, stale], inMemory: [kept]) == [stale])
    }
}

/// One store that can't be read holds back only that store: the rest load and save as usual.
@MainActor
@Suite(.serialized)
struct StoreLoadSafetyTests {
    private func corrupt(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{ not json".utf8).write(to: url)
    }

    /// A workspace with a request, an approved script, an active environment and cookies, saved.
    private func populated() async throws -> (fixture: AppStateFolderFixture, requestId: UUID, environmentId: UUID) {
        let fixture = await AppStateFolderFixture()
        let (_, ids) = await fixture.addCollection("API", requests: ["One"])
        fixture.appState.scriptApprovals.approve("relay.test()", owner: .request(ids[0]), phase: .preRequest)
        let environmentId = try #require(fixture.appState.createEnvironment(in: fixture.workspaceId, name: "Staging"))
        fixture.appState.setActiveEnvironment(environmentId, in: fixture.workspaceId)
        fixture.appState.setCookies(fixture.workspaceId, to: [StoredCookie(domain: "api.example.com", path: "/", name: "session", value: "abc")])
        await fixture.appState.saveNow()
        return (fixture, ids[0], environmentId)
    }

    @Test func aCorruptCookieJarLeavesTheRestLoadedAndIsKept() async throws {
        let (fixture, requestId, environmentId) = try await populated()
        let other = fixture.appState.createWorkspace(name: "Other", selectingIn: nil)
        fixture.appState.setCookies(other.id, to: [StoredCookie(domain: "other.example.com", path: "/", name: "id", value: "1")])
        await fixture.appState.saveNow()
        let jar = fixture.base.appendingPathComponent("cookies/\(fixture.workspaceId.uuidString).json")
        try corrupt(jar)

        await fixture.relaunch()

        let appState = fixture.appState
        #expect(appState.scriptApprovals.isApproved("relay.test()", owner: .request(requestId), phase: .preRequest))
        #expect(appState.activeEnvironmentIds[fixture.workspaceId] == environmentId)
        #expect(appState.cookieJar(for: other.id).cookies.map(\.name) == ["id"])
        #expect(appState.notice?.message.contains("cookie jar") == true)

        // Neither a save nor a cookie captured for that workspace replaces or deletes the file.
        appState.setCookies(fixture.workspaceId, to: [StoredCookie(domain: "api.example.com", path: "/", name: "new", value: "x")])
        await appState.saveNow()
        #expect(try Data(contentsOf: jar) == Data("{ not json".utf8))
    }

    @Test func aCorruptGlobalsFileDoesntStopApprovals() async throws {
        let (fixture, requestId, _) = try await populated()
        let globals = fixture.base.appendingPathComponent("globals.json")
        try corrupt(globals)

        await fixture.relaunch()
        #expect(fixture.appState.scriptApprovals.isApproved("relay.test()", owner: .request(requestId), phase: .preRequest))
        #expect(fixture.appState.notice?.message.contains("global") == true)

        // Approvals still save; globals.json isn't replaced with defaults.
        fixture.appState.scriptApprovals.approve("relay.other()", owner: .request(requestId), phase: .postResponse)
        await fixture.appState.saveNow()
        #expect(try Data(contentsOf: globals) == Data("{ not json".utf8))

        await fixture.relaunch()
        #expect(fixture.appState.scriptApprovals.isApproved("relay.other()", owner: .request(requestId), phase: .postResponse))
    }
}
