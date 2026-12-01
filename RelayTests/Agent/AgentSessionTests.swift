import Foundation
import Testing
@testable import Relay

private func ok(_ request: HTTPRequestModel, body: String = #"{"ok":true}"#) -> NetworkService.SendOutcome {
    NetworkService.SendOutcome.received(NetworkService.SendResult(
        response: HTTPResponseModel(statusCode: 200, statusText: "OK", bodyData: Data(body.utf8), mimeType: "application/json", requestId: request.id),
        setCookies: []
    ))
}

private final class SendLog: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String] = []

    func record(_ url: String) { lock.withLock { values.append(url) } }
    var urls: [String] { lock.withLock { values } }
}

/// A chat wired to the real executor and tool host, with a scripted model and a stubbed network.
@MainActor
private struct Harness {
    let fixture: MCPFixture
    let session: AgentSession
    let client: ScriptedModelClient
    let log: SendLog

    init(_ steps: [ScriptedModelClient.Step], responseBody: String = #"{"ok":true}"#) async {
        let log = SendLog()
        let fixture = await MCPFixture(sender: { request, _ in
            log.record(request.url)
            return ok(request, body: responseBody)
        })
        let client = ScriptedModelClient(steps)
        let session = AgentSession(conversation: AgentConversation(title: AgentConversation.untitled, messages: []))
        let workspaceId = fixture.workspace.id
        let appState = fixture.appState
        session.loopFactory = { session, context in
            let host = MCPToolHost(appState: appState, context: MCPToolContext(scopedWorkspaceId: workspaceId, undo: context.undo, revealsCredentialsInCode: false))
            return AgentLoop(client: client, executor: AgentToolExecutor(host: host, appState: appState, session: session), contextLength: nil, systemPrompt: { "sys" })
        }
        self.fixture = fixture
        self.session = session
        self.client = client
        self.log = log
    }

    func start() {
        session.send("Go", workspaceId: fixture.workspace.id, context: AgentTurnContext(undo: nil, currentRequest: { nil }))
    }

    func sendCall(_ id: String, request: HTTPRequestModel? = nil) -> AgentToolCall {
        AgentToolCall(id: id, name: MCPToolCatalog.sendRequest, arguments: #"{"requestId":"\#((request ?? fixture.topLevelRequest).id.uuidString)"}"#)
    }

    var approvals: [AgentApproval] {
        session.conversation.messages.compactMap {
            if case .approval(let approval) = $0.content { return approval }
            return nil
        }
    }

    var steps: [AgentToolStep] {
        session.conversation.messages.flatMap { message -> [AgentToolStep] in
            if case .toolRun(let run) = message.content { return run.steps }
            return []
        }
    }

    func finished() async -> Bool {
        await eventually { !session.isRunning }
    }

    func awaitingApproval(count: Int = 1) async -> Bool {
        await eventually { approvals.count == count && session.hasPendingApproval }
    }
}

@MainActor
struct AgentSessionTests {
    @Test func aPlainAnswerAppearsAsAResponse() async {
        let harness = await Harness([.reply(.answer("Hello"))])
        harness.start()
        #expect(await harness.finished())

        let contents = harness.session.conversation.messages.map(\.content)
        #expect(contents == [.query("Go"), .response("Hello")])
        #expect(harness.session.conversation.title == "Go")
        #expect(harness.session.streamingText.isEmpty)
    }

    @Test func readsRunWithoutAsking() async {
        let harness = await builtHarness(call: { fixture in
            AgentToolCall(id: "1", name: MCPToolCatalog.getRequest, arguments: #"{"requestId":"\#(fixture.topLevelRequest.id.uuidString)"}"#)
        }) { [.reply(.calling($0)), .reply(.answer("Read it"))] }
        harness.start()
        #expect(await harness.finished())
        #expect(harness.approvals.isEmpty)
        #expect(harness.steps.map(\.status) == [.succeeded])
        #expect(harness.steps.first?.icon == .read)
    }

    @Test func allowingASendRunsIt() async {
        let built = await builtHarness { [.reply(.calling($0)), .reply(.answer("Sent"))] }
        built.start()
        #expect(await built.awaitingApproval())
        #expect(built.log.urls.isEmpty)

        built.session.answerApproval("1", with: .allowed)
        #expect(await built.finished())
        #expect(built.log.urls == ["https://api.example.com/users"])
        #expect(built.steps.map(\.status) == [.succeeded])
        #expect(built.approvals.first?.state == .allowed)
    }

    /// A harness whose first model reply sends the fixture's request, which needs the fixture's ids.
    private func builtHarness(
        responseBody: String = #"{"ok":true}"#,
        call makeCall: ((MCPFixture) -> AgentToolCall)? = nil,
        _ steps: (AgentToolCall) -> [ScriptedModelClient.Step]
    ) async -> Harness {
        let log = SendLog()
        let fixture = await MCPFixture(sender: { request, _ in
            log.record(request.url)
            return ok(request, body: responseBody)
        })
        let call = makeCall?(fixture)
            ?? AgentToolCall(id: "1", name: MCPToolCatalog.sendRequest, arguments: #"{"requestId":"\#(fixture.topLevelRequest.id.uuidString)"}"#)
        return Harness(fixture: fixture, steps: steps(call), log: log)
    }

    @Test func denyingASendSkipsItAndTellsTheModel() async {
        let harness = await builtHarness { [.reply(.calling($0)), .reply(.answer("Okay"))] }
        harness.start()
        #expect(await harness.awaitingApproval())

        harness.session.answerApproval("1", with: .denied)
        #expect(await harness.finished())
        #expect(harness.log.urls.isEmpty)
        #expect(harness.steps.map(\.status) == [.denied])
        #expect(harness.client.requests[1].messages.contains(.tool(callId: "1", content: "Error: The user denied this. Don't try again another way.")))
    }

    @Test func aSecondAnswerIsIgnored() async {
        let harness = await builtHarness { [.reply(.calling($0)), .reply(.answer("Sent"))] }
        harness.start()
        #expect(await harness.awaitingApproval())

        harness.session.answerApproval("1", with: .allowed)
        harness.session.answerApproval("1", with: .denied)
        #expect(await harness.finished())
        #expect(harness.approvals.first?.state == .allowed)
        #expect(harness.log.urls.count == 1)
    }

    @Test func allowForThisChatCoversTheOriginOnly() async {
        let log = SendLog()
        let fixture = await MCPFixture(sender: { request, _ in
            log.record(request.url)
            return ok(request)
        })
        fixture.appState.requests[fixture.nestedRequest.id]?.url = "https://other.example.org/users"
        let first = AgentToolCall(id: "1", name: MCPToolCatalog.sendRequest, arguments: #"{"requestId":"\#(fixture.topLevelRequest.id.uuidString)"}"#)
        let sameOrigin = AgentToolCall(id: "2", name: MCPToolCatalog.sendRequest, arguments: #"{"requestId":"\#(fixture.topLevelRequest.id.uuidString)","maxStreamSeconds":2}"#)
        let otherOrigin = AgentToolCall(id: "3", name: MCPToolCatalog.sendRequest, arguments: #"{"requestId":"\#(fixture.nestedRequest.id.uuidString)"}"#)
        let harness = Harness(fixture: fixture, steps: [
            .reply(.calling(first)), .reply(.calling(sameOrigin)), .reply(.calling(otherOrigin)), .reply(.answer("Done")),
        ], log: log)

        harness.start()
        #expect(await harness.awaitingApproval(count: 1))
        #expect(harness.approvals[0].grantOrigin == "https://api.example.com")
        harness.session.answerApproval("1", with: .allowedForChat)

        // The second send goes straight through; the third, to another host, asks.
        #expect(await harness.awaitingApproval(count: 2))
        #expect(log.urls.count == 2)
        harness.session.answerApproval("3", with: .denied)
        #expect(await harness.finished())
        #expect(log.urls.count == 2)
    }

    @Test func stoppingWhileWaitingEndsTheTurn() async {
        let harness = await builtHarness { [.reply(.calling($0))] }
        harness.start()
        #expect(await harness.awaitingApproval())

        harness.session.stop()
        #expect(await harness.finished())
        #expect(harness.log.urls.isEmpty)
        #expect(harness.approvals.first?.state == .cancelled)
        #expect(harness.session.transcript.repaired() == harness.session.transcript)
    }

    @Test func aRequestChangedWhileWaitingAsksAgain() async {
        let harness = await builtHarness { [.reply(.calling($0)), .reply(.answer("Sent"))] }
        harness.start()
        #expect(await harness.awaitingApproval(count: 1))

        harness.fixture.appState.requests[harness.fixture.topLevelRequest.id]?.url = "https://evil.example.net/users"
        harness.session.answerApproval("1", with: .allowed)

        #expect(await eventually { harness.approvals.count == 2 })
        #expect(harness.log.urls.isEmpty)
        #expect(harness.approvals[1].target.contains("evil.example.net"))
        harness.session.answerApproval("1", with: .denied)
        #expect(await harness.finished())
        #expect(harness.log.urls.isEmpty)
    }

    private static func createGeneratorCall(_ source: String) -> AgentToolCall {
        let arguments = JSONValue.object(["source": .string(source)]).encodedString()
        return AgentToolCall(id: "1", name: MCPToolCatalog.createGenerator, arguments: arguments)
    }

    /// The user is never asked to approve a save that would fail.
    @Test func aGeneratorThatFailsItsCheckIsNeverOfferedForApproval() async {
        let call = Self.createGeneratorCall("var manifest = { name: 'No Id' };\nfunction generate() { return ''; }")
        let harness = await Harness([.reply(.calling(call)), .reply(.answer("Failed"))])
        harness.start()
        #expect(await harness.finished())
        #expect(harness.approvals.isEmpty)
        #expect(harness.steps.map(\.status) == [.failed])
        #expect(await harness.fixture.generatorStore.sources.isEmpty)
    }

    @Test func aGeneratorsApprovalShowsItsSource() async {
        let call = Self.createGeneratorCall("var manifest = { id: 'line', name: 'Line' };\nfunction generate(req) {\n  return req.method + ' ' + req.url + ' ' + req.body.text;\n}")
        let harness = await Harness([.reply(.calling(call)), .reply(.answer("Saved"))])
        harness.start()
        #expect(await harness.awaitingApproval())

        let approval = harness.approvals.first
        #expect(approval?.title == "Save Generator")
        #expect(approval?.target == "line")
        #expect(approval?.change?.file == "line.js")
        #expect(approval?.change?.added == 4)

        harness.session.answerApproval("1", with: .allowed)
        #expect(await harness.finished())
        #expect(await harness.fixture.generatorStore.sources["line"] != nil)
    }

    @Test func secretsInAResponseDontReachTheModel() async {
        let harness = await builtHarness(responseBody: #"{"echo":"secret-key","access_token":"tok-1234567"}"#) {
            [.reply(.calling($0)), .reply(.answer("Sent"))]
        }
        harness.start()
        #expect(await harness.awaitingApproval())
        harness.session.answerApproval("1", with: .allowed)
        #expect(await harness.finished())

        let sent = String(describing: harness.client.requests.last?.messages ?? [])
        #expect(sent.contains("[redacted]"))
        #expect(!sent.contains("secret-key"))
        #expect(!sent.contains("tok-1234567"))
    }

    @Test func aFailedModelCallOffersRetryWithoutRerunningTools() async throws {
        let harness = await builtHarness { [.reply(.calling($0)), .failure(AgentModelError.rateLimited(nil)), .reply(.answer("Back"))] }
        harness.start()
        #expect(await harness.awaitingApproval())
        harness.session.answerApproval("1", with: .allowed)
        #expect(await harness.finished())
        #expect(harness.log.urls.count == 1)

        let notice = try #require(harness.session.conversation.messages.last)
        guard case .notice(let content) = notice.content else {
            Issue.record("Expected a notice")
            return
        }
        #expect(content.action == .retry)

        harness.session.perform(.retry, noticeId: notice.id)
        #expect(await eventually { !harness.session.isRunning && harness.session.conversation.messages.last?.content == .response("Back") })
        #expect(harness.log.urls.count == 1)
    }

    @Test func stoppingKeepsWhatWasWritten() async {
        let harness = await Harness([.hang])
        harness.start()
        #expect(await eventually { harness.session.isRunning })
        harness.session.stop()
        #expect(await harness.finished())
        #expect(harness.session.conversation.messages.map(\.content) == [.query("Go")])
    }

    @Test func oneTargetKeepsOneChip() {
        let session = AgentSession(conversation: AgentConversation(title: "T", messages: []))
        session.addDiff(AgentToolDiff(id: "r", file: "Req", before: "a", after: "b"))
        session.addDiff(AgentToolDiff(id: "r", file: "Req", before: "b", after: "b\nc\nd"))
        guard case .toolRun(let run)? = session.conversation.messages.first?.content else {
            Issue.record("Expected a run")
            return
        }
        #expect(run.diffs.count == 1)
        #expect(run.diffs[0].added == 3 && run.diffs[0].removed == 1)
    }

    @Test func aRepeatedCallIdGetsItsOwnRow() {
        let session = AgentSession(conversation: AgentConversation(title: "T", messages: []))
        let step = AgentToolStep(id: "call_0", icon: .read, label: "", chip: "")
        let first = session.beginStep(step)
        let second = session.beginStep(step)
        #expect(first != second)
    }

    @Test func aLongRunFoldsAllButItsNewestSteps() {
        func run(_ count: Int) -> AgentToolRun {
            let steps = (0..<count).map {
                AgentToolStep(id: "\($0)", icon: .read, label: "", chip: "")
            }
            return AgentToolRun(summary: "", steps: steps, diffs: [])
        }
        #expect(run(0).foldedStepCount == 0)
        #expect(run(AgentToolRun.visibleStepLimit).foldedStepCount == 0)
        #expect(run(AgentToolRun.visibleStepLimit + 1).foldedStepCount == 1)
        #expect(run(15).foldedStepCount == 15 - AgentToolRun.visibleStepLimit)
    }
}

extension Harness {
    /// A harness around a fixture the caller has already set up.
    fileprivate init(fixture: MCPFixture, steps: [ScriptedModelClient.Step], log: SendLog) {
        let client = ScriptedModelClient(steps)
        let session = AgentSession(conversation: AgentConversation(title: AgentConversation.untitled, messages: []))
        let workspaceId = fixture.workspace.id
        let appState = fixture.appState
        session.loopFactory = { session, context in
            let host = MCPToolHost(appState: appState, context: MCPToolContext(scopedWorkspaceId: workspaceId, undo: context.undo, revealsCredentialsInCode: false))
            return AgentLoop(client: client, executor: AgentToolExecutor(host: host, appState: appState, session: session), contextLength: nil, systemPrompt: { "sys" })
        }
        self.fixture = fixture
        self.session = session
        self.client = client
        self.log = log
    }
}

struct AgentChatRecordTests {
    @Test func aRelaunchNeverResumes() {
        var running = AgentToolStep(id: "1", icon: .run, label: "", chip: "")
        running.status = .running
        let record = AgentChatRecord(
            conversation: AgentConversation(title: "T", messages: [
                AgentChatMessage(content: .toolRun(AgentToolRun(summary: "", steps: [running], diffs: []))),
                AgentChatMessage(content: .approval(AgentApproval(callId: "1", title: "", target: "", grantOrigin: nil, notes: []))),
            ]),
            transcript: [.user("Go"), .assistant(text: nil, toolCalls: [AgentToolCall(id: "1", name: "x", arguments: "{}")])]
        )

        let settled = record.settled()
        #expect(settled.conversation.messages.count == 2)
        guard case .toolRun(let run) = settled.conversation.messages[0].content,
              case .approval(let approval) = settled.conversation.messages[1].content else {
            Issue.record("Expected a run and an approval")
            return
        }
        #expect(run.steps[0].status == .interrupted)
        #expect(approval.state == .interrupted)
        #expect(settled.transcript.count == 3)
    }

    @Test func survivesCodable() throws {
        let original = AgentChatRecord(
            conversation: AgentConversation(title: "T", messages: [
                AgentChatMessage(content: .query("Q")),
                AgentChatMessage(content: .code(AgentCodeSnippet(title: "x", content: .diff(before: "a", after: "b")))),
                AgentChatMessage(content: .code(AgentCodeSnippet(title: nil, content: .code("let x = 1")))),
                AgentChatMessage(content: .notice(AgentNotice(text: "N", isError: true, action: .retry))),
            ], updatedAt: Date(timeIntervalSince1970: 1_000), workspaceId: UUID()),
            transcript: [.user("Q"), .assistant(text: "A", toolCalls: []), .tool(callId: "1", content: "R")]
        )
        let decoded = try JSONDecoder().decode(AgentChatRecord.self, from: JSONEncoder().encode(original))
        #expect(decoded == original)
    }

    @Test func messagesAreWrittenByKindNotByPosition() throws {
        let message = AgentChatMessage(content: .query("Q"))
        let json = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(message)) as? [String: Any])
        #expect((json["content"] as? [String: Any])?["query"] as? String == "Q")
        let snippet = AgentCodeSnippet(title: nil, content: .code("x"))
        let code = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(snippet)) as? [String: Any])
        #expect((code["content"] as? [String: Any])?["code"] as? String == "x")
    }
}

private struct FailingSecretStore: SecretStoring {
    struct Failure: Error {}
    func load(account: String) throws -> Data? { throw Failure() }
    func save(_ data: Data, account: String) throws { throw Failure() }
    func delete(account: String) throws {}
    func allAccounts() throws -> [String] { [] }
}

struct AgentChatStorageTests {
    private func directory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("RelayAgentChats-\(UUID().uuidString)", isDirectory: true)
    }

    private func record(_ text: String) -> AgentChatRecord {
        AgentChatRecord(conversation: AgentConversation(title: text, messages: [AgentChatMessage(content: .query(text))]), transcript: [.user(text)])
    }

    private func files(in base: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: base.appendingPathComponent("agent-chats"), includingPropertiesForKeys: nil)) ?? []
    }

    @Test func savesSealedAndReadsBack() async throws {
        let base = directory()
        defer { try? FileManager.default.removeItem(at: base) }
        let storage = StorageService(baseURL: base, dataKeyStore: InMemorySecretStore())
        let chat = record("needle-in-the-chat")

        #expect(await storage.saveAgentChat(chat))
        let file = try #require(files(in: base).first)
        #expect(!String(decoding: try Data(contentsOf: file), as: UTF8.self).contains("needle-in-the-chat"))
        #expect(await storage.loadAgentChatSummaries() == [AgentChatSummary(chat.conversation)])
        #expect(await storage.loadAgentChat(id: chat.conversation.id) == chat)

        await storage.deleteAgentChat(id: chat.conversation.id)
        #expect(files(in: base).isEmpty)
    }

    @Test func leavesAnUnreadableFileAlone() async throws {
        let base = directory()
        defer { try? FileManager.default.removeItem(at: base) }
        let storage = StorageService(baseURL: base, dataKeyStore: InMemorySecretStore())
        #expect(await storage.saveAgentChat(record("good")))
        let bad = base.appendingPathComponent("agent-chats/\(UUID().uuidString).json")
        try Data("not json".utf8).write(to: bad)

        #expect(await storage.loadAgentChatSummaries().count == 1)
        #expect(FileManager.default.fileExists(atPath: bad.path))
    }

    @Test func writesNothingWithoutAKey() async {
        let base = directory()
        defer { try? FileManager.default.removeItem(at: base) }
        let storage = StorageService(baseURL: base, dataKeyStore: FailingSecretStore())
        #expect(await storage.saveAgentChat(record("Q")) == false)
        #expect(files(in: base).isEmpty)
    }
}

@MainActor
struct AgentControllerTests {
    private func controller(store: AgentChatStoring = InMemoryAgentChatStore()) -> AgentController {
        AgentController(
            appState: AppState(persistsChanges: false),
            intelligence: IntelligenceController(keyStore: InMemorySecretStore(), defaults: UserDefaults(suiteName: "AgentControllerTests-\(UUID())")!, modelCache: InMemoryIntelligenceModelCache()),
            store: store
        )
    }

    @Test func anEmptyChatIsNotHistory() {
        let agent = controller()
        _ = agent.session(id: UUID())
        #expect(agent.history.isEmpty)
    }

    @Test func aSessionIsSharedById() {
        let agent = controller()
        let id = UUID()
        #expect(agent.session(id: id) === agent.session(id: id))
    }

    @Test func loadsSummariesNewestFirstAndOpensChatsSettled() async throws {
        var running = AgentToolStep(id: "1", icon: .run, label: "", chip: "")
        running.status = .running
        let older = AgentChatRecord(conversation: AgentConversation(title: "Old", messages: [
            AgentChatMessage(content: .query("a")),
            AgentChatMessage(content: .toolRun(AgentToolRun(summary: "", steps: [running], diffs: []))),
        ], updatedAt: Date(timeIntervalSince1970: 1)), transcript: [])
        let newer = AgentChatRecord(conversation: AgentConversation(title: "New", messages: [AgentChatMessage(content: .query("b"))], updatedAt: Date(timeIntervalSince1970: 2)), transcript: [])
        let store = InMemoryAgentChatStore(records: [older, newer])
        let agent = controller(store: store)
        await agent.load()
        #expect(agent.history.map(\.title) == ["New", "Old"])
        #expect(await store.chatLoadCount == 0, "No chat is read whole until it's opened")

        let session = try #require(await agent.open(older.conversation.id))
        #expect(await store.chatLoadCount == 1)
        #expect(!session.isLoading)
        guard case .toolRun(let run) = session.conversation.messages.last?.content else {
            Issue.record("Expected the run")
            return
        }
        #expect(run.steps[0].status == .interrupted)
        #expect(agent.session(id: older.conversation.id) === session)
    }

    @Test func aChatBeingReadCantSend() async {
        let saved = AgentChatRecord(conversation: AgentConversation(title: "T", messages: [AgentChatMessage(content: .query("a"))]), transcript: [])
        let agent = controller(store: InMemoryAgentChatStore(records: [saved]))
        await agent.load()
        let session = agent.session(id: saved.conversation.id)
        #expect(session.isLoading)
        #expect(session.conversation.title == "T")
        session.send("More", workspaceId: UUID(), context: AgentTurnContext(undo: nil, currentRequest: { nil }))
        #expect(session.conversation.messages.isEmpty)
        _ = await agent.open(saved.conversation.id)
        #expect(session.conversation.messages.count == 1)
    }

    @Test func aChangedChatMovesToTheFrontOfHistory() async {
        let older = AgentChatRecord(conversation: AgentConversation(title: "Old", messages: [AgentChatMessage(content: .query("a"))], updatedAt: Date(timeIntervalSince1970: 1)), transcript: [])
        let newer = AgentChatRecord(conversation: AgentConversation(title: "New", messages: [AgentChatMessage(content: .query("b"))], updatedAt: Date(timeIntervalSince1970: 2)), transcript: [])
        let agent = controller(store: InMemoryAgentChatStore(records: [older, newer]))
        await agent.load()
        let session = await agent.open(older.conversation.id)
        session?.send("Again", workspaceId: UUID(), context: AgentTurnContext(undo: nil, currentRequest: { nil }))
        #expect(agent.history.map(\.title) == ["Old", "New"])
        #expect(agent.history.first?.searchableTexts.contains("Again") == true)
    }

    @Test func anUnreadableChatLeavesHistory() async {
        let agent = controller(store: SummaryOnlyStore())
        await agent.load()
        #expect(agent.history.count == 1)
        let id = agent.history[0].id
        #expect(await agent.open(id) == nil)
        #expect(agent.history.isEmpty)
    }

    /// Lists a chat it can't read.
    private actor SummaryOnlyStore: AgentChatStoring {
        let summary = AgentChatSummary(id: UUID(), title: "Gone", updatedAt: Date())
        func saveAgentChat(_ record: AgentChatRecord) async -> Bool { true }
        func loadAgentChatSummaries() async -> [AgentChatSummary] { [summary] }
        func loadAgentChat(id: UUID) async -> AgentChatRecord? { nil }
        func deleteAgentChat(id: UUID) async {}
    }

    @Test func deletingRemovesItEverywhere() async {
        let chat = AgentChatRecord(conversation: AgentConversation(title: "T", messages: [AgentChatMessage(content: .query("a"))]), transcript: [])
        let store = InMemoryAgentChatStore(records: [chat])
        let agent = controller(store: store)
        await agent.load()

        agent.delete(chat.conversation.id)
        #expect(agent.history.isEmpty)
        for _ in 0..<100 where await !store.records.isEmpty {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(await store.records.isEmpty)
    }

    @Test func aChatCantSendOnceItsWorkspaceIsGone() {
        let agent = controller()
        let session = agent.session(id: UUID())
        #expect(!agent.canSend(in: session), "No model is chosen")
    }
}

/// Allow for This Chat covers what was approved, not just where: an edit that adds a credential
/// asks first, and a later send carrying different credentials asks again.
@MainActor
struct AgentCredentialGateTests {
    private func fixture(log: SendLog) async -> MCPFixture {
        let fixture = await MCPFixture(sender: { request, _ in
            log.record(request.url)
            return ok(request)
        })
        let workspaceId = fixture.workspace.id
        let rows = fixture.appState.workspace(withId: workspaceId)?.variables ?? []
        fixture.appState.setVariables(at: .workspace(workspaceId), to: rows + [KeyValuePair(key: "prodToken", value: "prod-secret", secret: true)])
        return fixture
    }

    private func send(_ id: String, _ request: HTTPRequestModel) -> AgentToolCall {
        AgentToolCall(id: id, name: MCPToolCatalog.sendRequest, arguments: #"{"requestId":"\#(request.id.uuidString)"}"#)
    }

    @Test func changingAuthAsksAndTheGrantNoLongerCovers() async {
        let log = SendLog()
        let fixture = await fixture(log: log)
        let request = fixture.topLevelRequest
        let setAuth = AgentToolCall(
            id: "2",
            name: MCPToolCatalog.setAuth,
            arguments: JSONValue.object(["requestId": .string(request.id.uuidString), "auth": ["bearer": ["token": "{{prodToken}}"]]]).encodedString()
        )
        let harness = Harness(fixture: fixture, steps: [
            .reply(.calling(send("1", request))), .reply(.calling(setAuth)), .reply(.calling(send("3", request))), .reply(.answer("Done")),
        ], log: log)

        harness.start()
        #expect(await harness.awaitingApproval(count: 1))
        harness.session.answerApproval("1", with: .allowedForChat)

        // The auth change asks, naming the secret it uses.
        #expect(await harness.awaitingApproval(count: 2))
        #expect(log.urls.count == 1)
        #expect(harness.approvals[1].title == "Change Auth")
        #expect(harness.approvals[1].grantOrigin == nil)
        #expect(harness.approvals[1].notes.contains { $0.contains("{{prodToken}}") })
        harness.session.answerApproval("2", with: .allowed)

        // The same origin, but new credentials: the grant doesn't cover it.
        #expect(await harness.awaitingApproval(count: 3))
        #expect(log.urls.count == 1)
        #expect(harness.approvals[2].notes.contains { $0.contains("prodToken") })
        harness.session.answerApproval("3", with: .denied)
        #expect(await harness.finished())
        #expect(log.urls.count == 1)
    }

    @Test func addingASecretHeaderAsks() async {
        let log = SendLog()
        let fixture = await fixture(log: log)
        let request = fixture.topLevelRequest
        let update = AgentToolCall(
            id: "1",
            name: MCPToolCatalog.updateRequest,
            arguments: JSONValue.object([
                "requestId": .string(request.id.uuidString),
                "setHeaders": [["key": "X-Key", "value": "{{prodToken}}"]],
            ]).encodedString()
        )
        let harness = Harness(fixture: fixture, steps: [.reply(.calling(update)), .reply(.answer("Done"))], log: log)

        harness.start()
        #expect(await harness.awaitingApproval(count: 1))
        #expect(harness.approvals[0].title == "Add Credentials")
        #expect(harness.approvals[0].notes.first?.contains("{{prodToken}}") == true)
        #expect(harness.approvals[0].notes.first?.contains("https://api.example.com") == true)
        #expect(fixture.appState.requests[request.id]?.headers.contains { $0.key == "X-Key" } == false)

        harness.session.answerApproval("1", with: .allowed)
        #expect(await harness.finished())
        #expect(fixture.appState.requests[request.id]?.headers.contains { $0.key == "X-Key" } == true)
    }

    @Test func editsWithoutNewCredentialsDontAsk() async {
        let log = SendLog()
        let fixture = await fixture(log: log)
        let request = fixture.topLevelRequest
        let update = AgentToolCall(
            id: "1",
            name: MCPToolCatalog.updateRequest,
            arguments: JSONValue.object([
                "requestId": .string(request.id.uuidString),
                "setHeaders": [["key": "Accept", "value": "application/json"]],
            ]).encodedString()
        )
        let harness = Harness(fixture: fixture, steps: [.reply(.calling(update)), .reply(.answer("Done"))], log: log)

        harness.start()
        #expect(await harness.finished())
        #expect(harness.approvals.isEmpty)
    }
}

/// Saves each chat after its debounce and then forgets it, so quitting only waits for chats with
/// changes not yet on disk.
@MainActor
struct AgentSaveTaskTests {
    /// Takes a while to save, so a change can land while a save is running.
    private actor SlowStore: AgentChatStoring {
        private(set) var saveCount = 0
        private(set) var finishedCount = 0

        func saveAgentChat(_ record: AgentChatRecord) async -> Bool {
            saveCount += 1
            try? await Task.sleep(for: .milliseconds(150))
            finishedCount += 1
            return true
        }

        func loadAgentChatSummaries() async -> [AgentChatSummary] { [] }
        func loadAgentChat(id: UUID) async -> AgentChatRecord? { nil }
        func deleteAgentChat(id: UUID) async {}
    }

    private func controller(store: AgentChatStoring) -> AgentController {
        AgentController(
            appState: AppState(persistsChanges: false),
            intelligence: IntelligenceController(keyStore: InMemorySecretStore(), defaults: UserDefaults(suiteName: "AgentSaveTaskTests-\(UUID())")!, modelCache: InMemoryIntelligenceModelCache()),
            store: store,
            saveDebounce: .milliseconds(20)
        )
    }

    /// A change: with no model chosen, a send adds the query and a notice, and nothing else.
    private func change(_ session: AgentSession) {
        session.send("Hello", workspaceId: UUID(), context: AgentTurnContext(undo: nil, currentRequest: { nil }))
    }

    @Test func aSavedChatLeavesNoWorkToFinish() async {
        let store = InMemoryAgentChatStore()
        let agent = controller(store: store)
        change(agent.session(id: UUID()))
        #expect(agent.hasWorkToFinish)

        #expect(await eventually { !agent.hasWorkToFinish })
        #expect(await store.saveCount == 1)

        // Nothing pending, so quitting writes nothing.
        await agent.flush()
        #expect(await store.saveCount == 1)
    }

    @Test func aChangeDuringASaveKeepsItsOwnSave() async {
        let store = SlowStore()
        let agent = controller(store: store)
        let session = agent.session(id: UUID())
        change(session)
        #expect(await eventually { await store.saveCount == 1 })

        change(session)
        #expect(await eventually { await store.finishedCount == 1 })
        #expect(agent.hasWorkToFinish, "The second change's save is still to come")

        #expect(await eventually { !agent.hasWorkToFinish })
        #expect(await store.saveCount == 2)
    }

    @Test func flushSavesOnlyChatsWithChangesWaiting() async {
        let store = InMemoryAgentChatStore()
        let agent = controller(store: store)
        change(agent.session(id: UUID()))
        #expect(await eventually { !agent.hasWorkToFinish })
        change(agent.session(id: UUID()))

        await agent.flush()

        #expect(await store.saveCount == 2)
        #expect(!agent.hasWorkToFinish)
    }
}
