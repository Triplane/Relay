import Foundation
import Testing
@testable import Relay

/// Records what the stubbed sender was asked to send.
private final class SentRequests: @unchecked Sendable {
    private let lock = NSLock()
    private var urls: [String] = []

    func append(_ url: String) {
        lock.lock(); defer { lock.unlock() }
        urls.append(url)
    }

    var all: [String] {
        lock.lock(); defer { lock.unlock() }
        return urls
    }
}

/// A draft that names no workspace uses the workspace of the window showing it, and joins that
/// workspace once it's edited or sent.
@MainActor
struct UnassignedDraftTests {
    @MainActor
    private struct Fixture {
        let sent = SentRequests()
        let appState: AppState
        let workspace = Workspace(name: "Window's", variables: [KeyValuePair(key: "host", value: "window.example")])
        let window: WindowState
        let draftId: UUID

        init() {
            let sent = sent
            appState = AppState(
                persistsChanges: false,
                environment: .test(sender: { request, _ in
                sent.append(request.url)
                return NetworkService.SendOutcome.received(NetworkService.SendResult(response: HTTPResponseModel(statusCode: 200, requestId: request.id), setCookies: []))
            })
            )
            appState.workspaces = [workspace]
            appState.globals = GlobalSettings(variables: [KeyValuePair(key: "path", value: "items")])
            window = WindowState(appState: appState, workspaceId: workspace.id)
            draftId = appState.createDraft(in: HTTPRequestModel.unassignedWorkspaceId)
            appState.requests[draftId]?.url = "https://{{host}}/{{path}}"
        }

        var stored: HTTPRequestModel? { appState.requests[draftId] }
    }

    @Test func aWindowResolvesItInItsOwnWorkspaceWithoutStoringThat() throws {
        let fixture = Fixture()
        let stored = try #require(fixture.stored)

        let shown = fixture.window.contextualized(stored)

        #expect(shown.workspaceId == fixture.workspace.id)
        #expect(fixture.appState.variableResolver(for: shown).resolve(shown.url).output == "https://window.example/items")
        // Outside a window it has globals only.
        #expect(fixture.appState.variableResolver(for: stored).resolve(stored.url).output == "https://{{host}}/items")
        #expect(fixture.stored?.workspaceId == HTTPRequestModel.unassignedWorkspaceId)
    }

    @Test func sendingFromAWindowJoinsItsWorkspace() async {
        let fixture = Fixture()
        fixture.window.selectRequest(fixture.draftId)

        fixture.window.sendCurrentRequest()

        #expect(fixture.stored?.workspaceId == fixture.workspace.id)
        for _ in 0..<100 where fixture.sent.all.isEmpty {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(fixture.sent.all == ["https://window.example/items"])
    }

    @Test func assigningLeavesDraftsWithAWorkspaceAlone() {
        let fixture = Fixture()
        let other = Workspace(name: "Other")
        fixture.appState.workspaces.append(other)
        let ownDraft = fixture.appState.createDraft(in: other.id)

        fixture.window.assignWorkspaceIfNeeded(ownDraft)

        #expect(fixture.appState.requests[ownDraft]?.workspaceId == other.id)
    }

    @Test func insertingAcceptsUnassignedDraftsButNotUnknownWorkspaces() {
        let fixture = Fixture()

        let unassigned = HTTPRequestModel(url: "https://a", workspaceId: HTTPRequestModel.unassignedWorkspaceId)
        #expect(fixture.appState.insertDraft(unassigned, actionName: "Add Draft") == unassigned.id)

        let unknown = HTTPRequestModel(url: "https://b", workspaceId: UUID())
        #expect(fixture.appState.insertDraft(unknown, actionName: "Add Draft") == nil)
    }

    @Test func resendingAHistoryEntryFromADeletedWorkspaceUsesTheWindowsWorkspace() async {
        let fixture = Fixture()
        let entry = HistoryEntry(
            request: HTTPRequestModel(url: "https://{{host}}/again", workspaceId: UUID()),
            response: nil
        )
        fixture.appState.history = [entry]

        fixture.appState.resendHistoryEntry(entry.id, resolvingIn: fixture.workspace.id)

        for _ in 0..<100 where fixture.sent.all.isEmpty {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(fixture.sent.all == ["https://window.example/again"])
    }
}
