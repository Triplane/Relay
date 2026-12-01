import Foundation
import Testing
@testable import Relay

/// Watching workspace folders: changes made outside Relay reload the workspace, Relay's own saves
/// don't.
@MainActor
@Suite(.serialized)
struct WorkspaceFolderWatcherTests {
    @Test func relaysOwnSavesTriggerNoReload() async throws {
        let fixture = await AppStateFolderFixture(watches: true)
        let (_, ids) = await fixture.addCollection("API", requests: ["One"])
        fixture.appState.requests[ids[0]]?.url = "https://saved.example"
        await fixture.appState.saveNow()
        let root = try #require(fixture.appState.folderURL(of: fixture.workspaceId))

        #expect(await fixture.settleWatcher(in: root))
        #expect(fixture.appState.notice == nil)
        #expect(fixture.appState.requests[ids[0]]?.url == "https://saved.example")
    }

    @Test func anExternalWriteTriggersOneReload() async throws {
        let fixture = await AppStateFolderFixture(watches: true)
        let (_, ids) = await fixture.addCollection("API", requests: ["One"])
        let root = try #require(fixture.appState.folderURL(of: fixture.workspaceId))
        // Let the events for Relay's own writes pass.
        #expect(await fixture.settleWatcher(in: root))
        #expect(fixture.appState.notice == nil)

        var one = try fixture.readJSON("collections/api/one.json", in: root)
        one["url"] = "https://external.example"
        try fixture.writeJSON(one, to: "collections/api/one.json", in: root)

        #expect(await eventually(within: 5) { fixture.appState.requests[ids[0]]?.url == "https://external.example" })
        #expect(fixture.appState.notice != nil)

        // No second reload follows for the same change.
        fixture.appState.notice = nil
        #expect(await fixture.settleWatcher(in: root))
        #expect(fixture.appState.notice == nil)
    }

    @Test func changesToHiddenAndOtherFilesAreIgnored() async throws {
        let fixture = await AppStateFolderFixture(watches: true)
        await fixture.addCollection("API", requests: ["One"])
        let root = try #require(fixture.appState.folderURL(of: fixture.workspaceId))
        #expect(await fixture.settleWatcher(in: root))

        try fixture.write("ref: refs/heads/main\n", to: ".git/HEAD", in: root)
        try fixture.write("# Notes\n", to: "README.md", in: root)
        try fixture.write("{}", to: "notes.json", in: root)

        #expect(await fixture.settleWatcher(in: root))
        #expect(fixture.appState.notice == nil)
    }
}
