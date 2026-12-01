import Foundation
import Testing
@testable import Relay

/// Failed writes reach the main windows' notice instead of being dropped.
@MainActor
@Suite(.serialized)
struct PersistenceFailureTests {
    private func setWritable(_ url: URL, _ writable: Bool) throws {
        try FileManager.default.setAttributes([.posixPermissions: writable ? 0o755 : 0o555], ofItemAtPath: url.path)
    }

    @Test func aFailedSaveStaysShownUntilASaveSucceeds() async throws {
        let fixture = await AppStateFolderFixture()
        let draftId = fixture.appState.createDraft(in: fixture.workspaceId)
        await fixture.appState.saveNow()
        #expect(fixture.appState.notice == nil)

        let drafts = fixture.base.appendingPathComponent("drafts", isDirectory: true)
        try setWritable(drafts, false)
        defer { try? setWritable(drafts, true) }
        var draft = try #require(fixture.appState.requests[draftId])
        draft.url = "https://example.com/unsaved"
        fixture.appState.updateRequest(draft)
        await fixture.appState.saveNow()

        let notice = try #require(fixture.appState.notice)
        #expect(notice.kind == .failure)
        #expect(notice.isPersistent)
        #expect(notice.message.hasPrefix("Couldn't save"))

        // A second failure with the same message keeps the same notice rather than replacing it.
        await fixture.appState.saveNow()
        #expect(fixture.appState.notice?.id == notice.id)

        try setWritable(drafts, true)
        await fixture.appState.saveNow()
        #expect(fixture.appState.notice == nil)
    }

    @Test func aSuccessfulSaveLeavesOtherNoticesAlone() async throws {
        let fixture = await AppStateFolderFixture()
        fixture.appState.notice = AppNotice(message: "Reloaded Main after changes on disk.")
        await fixture.appState.saveNow()
        #expect(fixture.appState.notice?.message == "Reloaded Main after changes on disk.")
    }

    @Test func aFailedHistoryWriteIsReported() async throws {
        let fixture = await AppStateFolderFixture()
        let history = fixture.base.appendingPathComponent("history", isDirectory: true)
        try FileManager.default.createDirectory(at: history, withIntermediateDirectories: true)
        try setWritable(history, false)
        defer { try? setWritable(history, true) }

        let request = HTTPRequestModel(url: "https://example.com/sent", workspaceId: fixture.workspaceId)
        fixture.appState.finishSend(request, response: HTTPResponseModel(statusCode: 200, requestId: request.id), trackedAs: request.id) { _, _ in }
        await fixture.appState.waitForHistoryWrites()

        #expect(fixture.appState.notice?.kind == .failure)
        #expect(fixture.appState.notice?.message.hasPrefix("Couldn't save history") == true)
    }

    @Test func unreadableDraftsAreReportedAtLoad() async throws {
        let fixture = await AppStateFolderFixture()
        let drafts = fixture.base.appendingPathComponent("drafts", isDirectory: true)
        try FileManager.default.createDirectory(at: drafts, withIntermediateDirectories: true)
        try Data("{ not json".utf8).write(to: drafts.appendingPathComponent("\(UUID().uuidString).json"))

        await fixture.relaunch()

        #expect(fixture.appState.notice?.kind == .failure)
        #expect(fixture.appState.notice?.message.contains("couldn't be read") == true)
    }
}
