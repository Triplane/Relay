import Foundation
import Testing
@testable import Relay

/// Records what the stubbed sender was asked to send.
private final class SendLog: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [HTTPRequestModel] = []

    var requests: [HTTPRequestModel] { lock.withLock { stored } }

    func append(_ request: HTTPRequestModel) {
        lock.withLock { stored.append(request) }
    }
}

/// A workspace with a Staging environment and an "API" collection holding Users/Get.
@MainActor
private struct PipelineFixture {
    let appState: AppState
    let log = SendLog()
    let workspaceId: UUID
    let environmentId: UUID
    let collectionId: UUID
    let folderId: UUID
    let requestId: UUID
    let registrar: UndoRegistrar
    let undoManager: UndoManager

    init(body: String = #"{"token":"abc"}"#, status: Int = 200) {
        let workspaceId = UUID()
        let environment = WorkspaceEnvironment(name: "Staging", variables: [
            KeyValuePair(key: "baseUrl", value: "https://staging.example.com"),
            KeyValuePair(key: "token", value: "old")
        ])
        var request = HTTPRequestModel(name: "Get", url: "{{baseUrl}}/users", headers: [KeyValuePair(key: "Authorization", value: "Bearer {{token}}")], workspaceId: workspaceId)
        request.auth = .none
        let folderId = UUID()
        let collection = Collection(name: "API", items: [
            .folder(id: folderId, name: "Users", children: [.request(id: request.id)])
        ], variables: [KeyValuePair(key: "fromCollection", value: "c")])
        let workspace = Workspace(id: workspaceId, name: "Main", collections: [collection], environments: [environment])

        let log = log
        let appState = AppState(
            persistsChanges: false,
            environment: .test(sender: { request, _ in
            log.append(request)
            var response = HTTPResponseModel(statusCode: status, statusText: "OK", headers: [KeyValuePair(key: "Content-Type", value: "application/json")], bodyData: Data(body.utf8), mimeType: "application/json", requestId: request.id)
            response.timing.total = 0.05
            return NetworkService.SendOutcome.received(NetworkService.SendResult(response: response, setCookies: []))
        })
        )
        appState.workspaces = [workspace]
        appState.requests = [request.id: request]
        appState.setActiveEnvironment(environment.id, in: workspaceId)

        // Grouped by event, as in the app: script undo steps are registered from the send's task,
        // outside any explicit group.
        let undoManager = UndoManager()
        let registrar = UndoRegistrar()
        registrar.undoManager = undoManager

        self.appState = appState
        self.workspaceId = workspaceId
        self.environmentId = environment.id
        self.collectionId = collection.id
        self.folderId = folderId
        self.requestId = request.id
        self.registrar = registrar
        self.undoManager = undoManager
    }

    func setScripts(_ owner: ScriptOwner, pre: String = "", post: String = "") {
        appState.setScripts(of: owner, to: ScriptSet(preRequest: pre, postResponse: post))
        appState.approveScripts(of: owner)
    }

    func send() async -> HTTPResponseModel? {
        let before = appState.history.count
        appState.sendRequest(requestId, undoWith: registrar)
        _ = await eventually { appState.history.count > before && !appState.loadingRequests.contains(requestId) }
        return appState.responses[requestId]
    }

    var environmentVariables: [KeyValuePair] {
        appState.environment(environmentId, in: workspaceId)?.variables ?? []
    }
}

@MainActor
struct RequestScriptPipelineTests {
    @Test func noScriptsMeansNoReport() async {
        let fixture = PipelineFixture()
        let response = await fixture.send()

        #expect(response?.statusCode == 200)
        #expect(response?.scriptReport == nil)
    }

    @Test func preRequestWritesAreUsedByTheSameSend() async throws {
        let fixture = PipelineFixture()
        fixture.setScripts(.request(fixture.requestId), pre: """
        pm.environment.set('token', 'fresh');
        pm.variables.set('trace', 't-1');
        pm.request.headers.add({ key: 'X-Trace', value: '{{trace}}' });
        """)

        _ = await fixture.send()

        let sent = try #require(fixture.log.requests.first)
        #expect(sent.url == "https://staging.example.com/users")
        #expect(sent.headers.first { $0.key == "Authorization" }?.value == "Bearer fresh")
        #expect(sent.headers.first { $0.key == "X-Trace" }?.value == "t-1")
        #expect(fixture.environmentVariables.first { $0.key == "token" }?.value == "fresh")
        // The local value isn't persisted, and the request as written isn't changed.
        #expect(!fixture.environmentVariables.contains { $0.key == "trace" })
        #expect(fixture.appState.requests[fixture.requestId]?.headers.count == 1)
        #expect(fixture.appState.history.first?.request.headers.count == 1)
    }

    @Test func scriptWritesArentUndoable() async {
        let fixture = PipelineFixture()
        fixture.setScripts(.request(fixture.requestId), post: "pm.environment.set('token', pm.response.json().token);")

        _ = await fixture.send()

        #expect(fixture.environmentVariables.first { $0.key == "token" }?.value == "abc")
        #expect(!fixture.undoManager.canUndo)
    }

    @Test func clearIsUndoable() async {
        let fixture = PipelineFixture()
        fixture.setScripts(.request(fixture.requestId), post: "pm.environment.clear();")

        _ = await fixture.send()
        #expect(fixture.environmentVariables.isEmpty)
        #expect(fixture.undoManager.canUndo)

        fixture.undoManager.undo()
        #expect(fixture.environmentVariables.map(\.key) == ["baseUrl", "token"])
    }

    @Test func undoingAnEarlierEditKeepsScriptValues() async {
        let fixture = PipelineFixture()
        var edited = fixture.environmentVariables
        edited[0].value = "https://edited.example.com"
        fixture.undoManager.beginUndoGrouping()
        fixture.appState.setEnvironmentVariables(fixture.environmentId, in: fixture.workspaceId, to: edited, undoWith: fixture.registrar)
        fixture.undoManager.endUndoGrouping()
        fixture.setScripts(.request(fixture.requestId), post: "pm.environment.set('token', 'from-script'); pm.environment.set('added', '1');")

        _ = await fixture.send()
        fixture.undoManager.undo()

        let variables = fixture.environmentVariables
        #expect(variables.first { $0.key == "baseUrl" }?.value == "https://staging.example.com")
        #expect(variables.first { $0.key == "token" }?.value == "from-script")
        #expect(variables.first { $0.key == "added" }?.value == "1")
    }

    @Test func testsAreStoredOnTheResponseAndInHistory() async {
        let fixture = PipelineFixture()
        fixture.setScripts(.request(fixture.requestId), post: "test('ok', () => expect(res.status).toBe(200)); console.log('hi');")

        let response = await fixture.send()

        #expect(response?.scriptReport?.tests.map(\.name) == ["ok"])
        #expect(response?.scriptReport?.tests.first?.status == .passed)
        #expect(response?.scriptReport?.logs.map(\.message) == ["hi"])
        #expect(fixture.appState.history.first?.response?.scriptReport?.tests.count == 1)
    }

    @Test func levelsRunCollectionFolderRequest() async {
        let fixture = PipelineFixture()
        fixture.setScripts(.collection(fixture.collectionId), pre: "console.log('collection')", post: "console.log('collection post')")
        fixture.setScripts(.folder(fixture.folderId), pre: "console.log('folder')")
        fixture.setScripts(.request(fixture.requestId), pre: "console.log('request', pm.collectionVariables.get('fromCollection'))")

        let response = await fixture.send()

        #expect(response?.scriptReport?.logs.map(\.message) == ["collection", "folder", "request c", "collection post"])
    }

    @Test func preRequestFailureStopsTheSend() async {
        let fixture = PipelineFixture()
        fixture.setScripts(.request(fixture.requestId), pre: "pm.environment.set('token', 'set-before-error');\nthrow new Error('bad');")

        let response = await fixture.send()

        #expect(fixture.log.requests.isEmpty)
        #expect(response?.statusCode == 0)
        #expect(response?.statusText.contains("Pre-request script failed: Error: bad") == true)
        #expect(response?.statusText.contains("line 2") == true)
        #expect(response?.scriptReport?.errors.count == 1)
        #expect(response?.failureTitle == "Script Error")
        #expect(fixture.appState.history.first?.response?.failureTitle == "Script Error")
        #expect(fixture.appState.history.count == 1)
        #expect(fixture.environmentVariables.first { $0.key == "token" }?.value == "set-before-error")
    }

    @Test func postResponseFailureKeepsTheResponse() async {
        let fixture = PipelineFixture()
        fixture.setScripts(.request(fixture.requestId), post: "test('a', () => {}); null.x;")

        let response = await fixture.send()

        #expect(response?.statusCode == 200)
        #expect(response?.failureTitle == nil)
        #expect(response?.scriptReport?.errors.first?.name == "TypeError")
        #expect(response?.scriptReport?.tests.count == 1)
    }

    @Test func skipRequestDoesntSend() async {
        let fixture = PipelineFixture()
        fixture.setScripts(.request(fixture.requestId), pre: "pm.execution.skipRequest();")

        let response = await fixture.send()

        #expect(fixture.log.requests.isEmpty)
        #expect(response?.statusText == "Skipped by a pre-request script")
        #expect(response?.scriptReport?.skippedRequest == true)
        #expect(response?.failureTitle == "Request Skipped")
    }

    @Test func switchedOffScriptsDontRun() async {
        let fixture = PipelineFixture()
        fixture.appState.setScripts(of: .collection(fixture.collectionId), to: ScriptSet(preRequest: "console.log('collection')", isEnabled: false))
        fixture.appState.approveScripts(of: .collection(fixture.collectionId))
        fixture.setScripts(.request(fixture.requestId), pre: "console.log('request')")

        let response = await fixture.send()
        #expect(response?.scriptReport?.logs.map(\.message) == ["request"])

        fixture.appState.setScriptsEnabled(of: .collection(fixture.collectionId), true)
        let enabled = await fixture.send()
        #expect(enabled?.scriptReport?.logs.map(\.message) == ["collection", "request"])
    }

    @Test func previewsAndExportDontRunScripts() async {
        let fixture = PipelineFixture()
        fixture.setScripts(.request(fixture.requestId), pre: "pm.environment.set('token', 'should-not-happen');")
        let request = fixture.appState.requests[fixture.requestId]!

        _ = fixture.appState.preparedRequest(for: request)
        _ = fixture.appState.exportRequest(for: request)
        // Neither starts anything asynchronous, so there's nothing to wait for.

        #expect(fixture.environmentVariables.first { $0.key == "token" }?.value == "old")
    }

    @Test func cancellingDuringPreRequestLeavesNothingBehind() async {
        let fixture = PipelineFixture()
        // The wait is long, though under the 30 s phase limit, so the cancel still lands while the
        // script waits when the main actor is seconds late on a busy machine. Cancelling returns at
        // once, so the test doesn't take this long.
        fixture.setScripts(.request(fixture.requestId), pre: "await new Promise(r => setTimeout(r, 20000)); pm.environment.set('token', 'late');")

        let send = fixture.appState.sendRequest(fixture.requestId)
        // Give the script time to start, so the cancel lands while it's waiting.
        try? await Task.sleep(for: .milliseconds(100))
        fixture.appState.cancelRequest(fixture.requestId)
        await send?.value

        #expect(fixture.log.requests.isEmpty)
        #expect(fixture.appState.history.isEmpty)
        #expect(fixture.environmentVariables.first { $0.key == "token" }?.value == "old")
    }

    @Test func draftsRunOnlyTheirOwnScripts() async {
        let fixture = PipelineFixture()
        fixture.setScripts(.collection(fixture.collectionId), pre: "console.log('collection')")
        let draftId = fixture.appState.createDraft(in: fixture.workspaceId)
        fixture.appState.requests[draftId]?.url = "https://example.com"
        fixture.setScripts(.request(draftId), pre: "console.log('draft'); pm.collectionVariables.set('a', 'b');")

        fixture.appState.sendRequest(draftId)
        _ = await eventually { fixture.appState.responses[draftId] != nil }

        let report = fixture.appState.responses[draftId]?.scriptReport
        #expect(report?.logs.filter { $0.level == .log }.map(\.message) == ["draft"])
        #expect(report?.logs.contains { $0.level == .warn } == true)
    }
}
