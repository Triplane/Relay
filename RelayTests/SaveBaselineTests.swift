import Foundation
import Testing
@testable import Relay

/// Saves write only what changed since the last one, run one at a time, and never lose an edit
/// made while one is writing.
@MainActor
@Suite(.serialized)
struct SaveBaselineTests {
    private func draftURL(_ fixture: AppStateFolderFixture, _ id: UUID) -> URL {
        fixture.base.appendingPathComponent("drafts/\(id.uuidString).json")
    }

    private func edit(_ appState: AppState, _ id: UUID, url: String) throws {
        var draft = try #require(appState.requests[id])
        draft.url = url
        appState.updateRequest(draft)
    }

    @Test func anUnchangedDraftIsNotRewritten() async throws {
        let fixture = await AppStateFolderFixture()
        let untouched = fixture.appState.createDraft(in: fixture.workspaceId)
        let edited = fixture.appState.createDraft(in: fixture.workspaceId)
        // Sealed credentials get a fresh nonce on every write, so rewriting changes the bytes.
        fixture.appState.requests[untouched]?.auth = .custom(.bearer(token: "secret"))
        fixture.appState.requests[edited]?.auth = .custom(.bearer(token: "secret"))
        await fixture.appState.saveNow()
        let untouchedBytes = try Data(contentsOf: draftURL(fixture, untouched))
        let editedBytes = try Data(contentsOf: draftURL(fixture, edited))

        try edit(fixture.appState, edited, url: "https://example.com/changed")
        await fixture.appState.saveNow()

        #expect(try Data(contentsOf: draftURL(fixture, untouched)) == untouchedBytes)
        #expect(try Data(contentsOf: draftURL(fixture, edited)) != editedBytes)
    }

    @Test func aDraftDeletedAndRestoredIsWrittenAgain() async throws {
        let fixture = await AppStateFolderFixture()
        let id = fixture.appState.createDraft(in: fixture.workspaceId)
        await fixture.appState.saveNow()
        let draft = try #require(fixture.appState.requests[id])

        fixture.appState.deleteDraft(id)
        await fixture.appState.saveNow()
        #expect(!FileManager.default.fileExists(atPath: draftURL(fixture, id).path))

        fixture.appState.requests[id] = draft
        fixture.appState.draftIds.append(id)
        await fixture.appState.saveNow()
        #expect(FileManager.default.fileExists(atPath: draftURL(fixture, id).path))
    }

    @Test func editsMadeWhileSavingAreSavedByTheLaterCall() async throws {
        let fixture = await AppStateFolderFixture()
        let id = fixture.appState.createDraft(in: fixture.workspaceId)
        let appState = fixture.appState

        let first = Task { await appState.saveNow() }
        await Task.yield()
        try edit(appState, id, url: "https://example.com/second")
        let second = Task { await appState.saveNow() }
        await first.value
        await second.value

        await fixture.relaunch()
        #expect(fixture.appState.requests[id]?.url == "https://example.com/second")
    }

    @Test func anUnchangedWorkspaceIsNotProjectedAgain() async throws {
        let fixture = await AppStateFolderFixture()
        let (_, ids) = await fixture.addCollection("API", requests: ["Users"])
        await fixture.appState.saveNow()
        let file = try #require(FileManager.default.enumerator(at: fixture.relayRoot(of: fixture.workspaceId), includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL }
            .first { $0.lastPathComponent == "users.json" })
        // Changed behind Relay's back without the watcher: a save that looked at the workspace
        // would find it changed on disk and reload it.
        try Data("{}".utf8).write(to: file)

        let draft = fixture.appState.createDraft(in: fixture.workspaceId)
        try edit(fixture.appState, draft, url: "https://example.com/draft")
        await fixture.appState.saveNow()

        #expect(fixture.appState.requests[ids[0]]?.name == "Users")
        #expect(fixture.appState.notice == nil)
    }

    @Test func savingTheAppStateAloneWaitsForASaveInProgress() async throws {
        let fixture = await AppStateFolderFixture()
        let appState = fixture.appState
        let environment = try #require(appState.createEnvironment(in: fixture.workspaceId, name: "Staging"))
        let save = Task { await appState.saveNow() }
        appState.setActiveEnvironment(environment, in: fixture.workspaceId)
        await save.value
        await appState.saveNow()

        await fixture.relaunch()
        #expect(fixture.appState.activeEnvironmentIds[fixture.workspaceId] == environment)
    }
}
