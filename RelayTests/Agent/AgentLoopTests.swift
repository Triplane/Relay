import CoreGraphics
import Foundation
import Testing
@testable import Relay

/// Answers with each scripted reply or error in turn, and records what it was asked.
final class ScriptedModelClient: AgentModelClient, @unchecked Sendable {
    enum Step {
        case reply(AgentModelReply)
        case failure(Error)
        /// Waits until it's cancelled, as a slow model would.
        case hang
    }

    private let lock = NSLock()
    private var steps: [Step]
    private(set) var requests: [AgentModelRequest] = []

    init(_ steps: [Step]) {
        self.steps = steps
    }

    func complete(_ request: AgentModelRequest, onDelta: @escaping @Sendable (AgentModelDelta) async -> Void) async throws -> AgentModelReply {
        let step: Step = lock.withLock {
            requests.append(request)
            return steps.isEmpty ? .reply(.answer("Done.")) : steps.removeFirst()
        }
        switch step {
        case .reply(let reply):
            if !reply.text.isEmpty { await onDelta(.text(reply.text)) }
            return reply
        case .failure(let error):
            throw error
        case .hang:
            try await Task.sleep(for: .seconds(60))
            throw CancellationError()
        }
    }
}

extension AgentModelReply {
    static func answer(_ text: String, finish: Finish = .stop) -> AgentModelReply {
        AgentModelReply(text: text, reasoning: "", toolCalls: [], finish: finish, usage: nil)
    }

    static func calling(_ calls: AgentToolCall...) -> AgentModelReply {
        AgentModelReply(text: "", reasoning: "", toolCalls: calls, finish: .toolCalls, usage: nil)
    }
}

@MainActor
private final class StubHost: AgentLoopHost {
    var transcript: [AgentWireMessage]
    var deltas: [AgentModelDelta] = []
    var finished = 0

    init(_ transcript: [AgentWireMessage] = [.user("Go")]) {
        self.transcript = transcript
    }

    func append(_ message: AgentWireMessage) { transcript.append(message) }
    func modelCallWillStart() {}
    func modelDidProduce(_ delta: AgentModelDelta) { deltas.append(delta) }
    func modelCallDidFinish(_ reply: AgentModelReply) { finished += 1 }

    var results: [String] {
        transcript.compactMap {
            if case .tool(_, let content) = $0 { return content }
            return nil
        }
    }
}

@MainActor
private final class StubExecutor: AgentToolExecuting {
    let tools = [
        AgentToolSpec(name: "echo", description: "", parameters: ["type": "object"]),
        AgentToolSpec(name: MCPToolCatalog.sendRequest, description: "", parameters: ["type": "object"]),
        AgentToolSpec(name: MCPToolCatalog.updateRequest, description: "", parameters: ["type": "object"]),
    ]
    var calls: [AgentToolCall] = []
    var onExecute: () -> Void = {}

    func execute(_ call: AgentToolCall, arguments: [String: JSONValue]) async -> AgentToolOutput {
        calls.append(call)
        onExecute()
        return AgentToolOutput(content: "ran \(call.name)", isError: false)
    }
}

private func call(_ id: String, _ name: String = "echo", _ arguments: String = "{}") -> AgentToolCall {
    AgentToolCall(id: id, name: name, arguments: arguments)
}

@MainActor
struct AgentLoopTests {
    private func loop(_ client: ScriptedModelClient, _ executor: StubExecutor, limits: AgentLimits = AgentLimits(), contextLength: Int? = nil) -> AgentLoop {
        AgentLoop(client: client, executor: executor, limits: limits, contextLength: contextLength, systemPrompt: { "sys" })
    }

    @Test func aPlainAnswerEndsTheTurn() async throws {
        let host = StubHost()
        let executor = StubExecutor()
        let end = try await loop(ScriptedModelClient([.reply(.answer("Hi"))]), executor).run(host: host)
        #expect(end == .answered(truncated: false))
        #expect(host.transcript == [.user("Go"), .assistant(text: "Hi", toolCalls: [])])
        #expect(executor.calls.isEmpty)
    }

    @Test func toolResultsGoBackToTheModel() async throws {
        let host = StubHost()
        let executor = StubExecutor()
        let client = ScriptedModelClient([.reply(.calling(call("1"), call("2", MCPToolCatalog.sendRequest))), .reply(.answer("Done"))])
        _ = try await loop(client, executor).run(host: host)

        #expect(executor.calls.map(\.id) == ["1", "2"])
        #expect(client.requests[1].messages == [
            .user("Go"),
            .assistant(text: nil, toolCalls: [call("1"), call("2", MCPToolCatalog.sendRequest)]),
            .tool(callId: "1", content: "ran echo"),
            .tool(callId: "2", content: "ran send_request"),
        ])
    }

    @Test func badArgumentsComeBackAsAnErrorWithoutRunning() async throws {
        let host = StubHost()
        let executor = StubExecutor()
        _ = try await loop(ScriptedModelClient([.reply(.calling(call("1", "echo", "{not json"))), .reply(.answer("Sorry"))]), executor).run(host: host)

        #expect(executor.calls.isEmpty)
        #expect(host.results.first?.hasPrefix("Error:") == true)
        // Some routes reject a conversation holding arguments that don't parse.
        #expect(host.transcript[1] == .assistant(text: nil, toolCalls: [call("1", "echo", "{}")]))
    }

    @Test func argumentsThatAreNotAnObjectAreRefused() async throws {
        let host = StubHost()
        let executor = StubExecutor()
        _ = try await loop(ScriptedModelClient([.reply(.calling(call("1", "echo", "[1]"))), .reply(.answer("Sorry"))]), executor).run(host: host)
        #expect(executor.calls.isEmpty)
    }

    @Test func anUnknownToolIsRefused() async throws {
        let host = StubHost()
        let executor = StubExecutor()
        _ = try await loop(ScriptedModelClient([.reply(.calling(call("1", "rm_rf"))), .reply(.answer("Sorry"))]), executor).run(host: host)
        #expect(executor.calls.isEmpty)
        #expect(host.results.first?.contains("rm_rf") == true)
    }

    @Test func stopsAtTheStepLimit() async throws {
        let host = StubHost()
        let client = ScriptedModelClient((0..<5).map { .reply(.calling(call("\($0)", "echo", "{\"n\":\($0)}"))) })
        var limits = AgentLimits()
        limits.maximumModelCalls = 3
        let end = try await loop(client, StubExecutor(), limits: limits).run(host: host)
        #expect(end == .reachedStepLimit)
        #expect(client.requests.count == 3)
    }

    @Test func tooManyCallsInOneResponseGetErrorsButStillGetResults() async throws {
        let host = StubHost()
        let executor = StubExecutor()
        var limits = AgentLimits()
        limits.maximumToolCallsPerResponse = 2
        let calls = (0..<3).map { call("\($0)", "echo", "{\"n\":\($0)}") }
        let reply = AgentModelReply(text: "", reasoning: "", toolCalls: calls, finish: .toolCalls, usage: nil)
        _ = try await loop(ScriptedModelClient([.reply(reply), .reply(.answer("Ok"))]), executor, limits: limits).run(host: host)

        #expect(executor.calls.count == 2)
        #expect(host.results.count == 3)
        #expect(host.results[2].hasPrefix("Error:"))
    }

    @Test func refusesTheSameCallAThirdTime() async throws {
        let host = StubHost()
        let executor = StubExecutor()
        let client = ScriptedModelClient([
            .reply(.calling(call("1"))), .reply(.calling(call("2"))), .reply(.calling(call("3"))), .reply(.answer("Ok")),
        ])
        _ = try await loop(client, executor).run(host: host)
        #expect(executor.calls.count == 2)
        #expect(host.results[2].hasPrefix("Error:"))
    }

    @Test func reorderedOrRespacedArgumentsAreStillARepeat() async throws {
        let host = StubHost()
        let executor = StubExecutor()
        let client = ScriptedModelClient([
            .reply(.calling(call("1", "echo", #"{"a":1,"b":"x"}"#))),
            .reply(.calling(call("2", "echo", #"{ "b": "x", "a": 1 }"#))),
            .reply(.calling(call("3", "echo", "{\n  \"a\" : 1 ,\"b\":\"x\"}"))),
            .reply(.answer("Ok")),
        ])
        _ = try await loop(client, executor).run(host: host)
        #expect(executor.calls.map(\.id) == ["1", "2"])
        #expect(host.results[2].hasPrefix("Error:"))
    }

    @Test func anEditStartsTheRepeatCountAgain() async throws {
        let host = StubHost()
        let executor = StubExecutor()
        let send = { (id: String) in call(id, MCPToolCatalog.sendRequest, "{\"requestId\":\"r\"}") }
        let edit = { (id: String) in call(id, MCPToolCatalog.updateRequest, "{\"requestId\":\"r\",\"name\":\"n\"}") }
        let client = ScriptedModelClient([
            .reply(.calling(send("1"))), .reply(.calling(send("2"))), .reply(.calling(edit("3"))),
            .reply(.calling(send("4"))), .reply(.calling(edit("5"))), .reply(.calling(send("6"))),
            .reply(.answer("Ok")),
        ])
        _ = try await loop(client, executor).run(host: host)
        #expect(executor.calls.map(\.id) == ["1", "2", "3", "4", "5", "6"])
    }

    @Test func capsSendsPerTurn() async throws {
        let host = StubHost()
        let executor = StubExecutor()
        var limits = AgentLimits()
        limits.maximumSendsPerTurn = 1
        let client = ScriptedModelClient([
            .reply(.calling(call("1", MCPToolCatalog.sendRequest, "{\"a\":1}"))),
            .reply(.calling(call("2", MCPToolCatalog.sendRequest, "{\"a\":2}"))),
            .reply(.answer("Ok")),
        ])
        _ = try await loop(client, executor, limits: limits).run(host: host)
        #expect(executor.calls.count == 1)
    }

    @Test func aCutOffAnswerIsReported() async throws {
        let end = try await loop(ScriptedModelClient([.reply(.answer("Par", finish: .length))]), StubExecutor()).run(host: StubHost())
        #expect(end == .answered(truncated: true))
    }

    @Test func aModelFailureIsThrown() async {
        await #expect(throws: AgentModelError.unauthorized) {
            try await loop(ScriptedModelClient([.failure(AgentModelError.unauthorized)]), StubExecutor()).run(host: StubHost())
        }
    }

    @Test func aContextErrorRetriesOnceWithLess() async throws {
        let big = String(repeating: "x", count: 40_000)
        let host = StubHost([.user(big), .assistant(text: "ok", toolCalls: []), .user("Now this")])
        let client = ScriptedModelClient([.failure(AgentModelError.contextExceeded), .reply(.answer("Ok"))])
        _ = try await loop(client, StubExecutor(), contextLength: 16_000).run(host: host)

        #expect(client.requests.count == 2)
        #expect(client.requests[1].messages == [.user("Now this")])
    }

    @Test func aSecondContextErrorIsThrown() async {
        let client = ScriptedModelClient([.failure(AgentModelError.contextExceeded), .failure(AgentModelError.contextExceeded)])
        await #expect(throws: AgentModelError.contextExceeded) {
            try await loop(client, StubExecutor()).run(host: StubHost())
        }
    }

    @Test func cancellingStopsAfterTheCurrentTool() async {
        let host = StubHost()
        let executor = StubExecutor()
        let client = ScriptedModelClient([.reply(.calling(call("1"), call("2", "echo", "{\"b\":1}")))])
        let loop = loop(client, executor)
        let task = Task { try await loop.run(host: host) }
        executor.onExecute = { task.cancel() }

        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(executor.calls.count == 1)
        #expect(host.transcript.repaired().count == 4)
    }
}

/// Providers cache a prompt by its prefix, so every model call in a turn should start with the
/// bytes the previous one sent.
@MainActor
struct AgentPromptCachingTests {
    /// Returns a large result for every call, so a long turn has to be trimmed.
    private final class LargeResultExecutor: AgentToolExecuting {
        let tools = [AgentToolSpec(name: "echo", description: "", parameters: ["type": "object"])]
        var onExecute: () -> Void = {}

        func execute(_ call: AgentToolCall, arguments: [String: JSONValue]) async -> AgentToolOutput {
            onExecute()
            return AgentToolOutput(content: String(repeating: "r\(call.id) ", count: 500), isError: false)
        }
    }

    private func steps(_ count: Int) -> [ScriptedModelClient.Step] {
        (0..<count).map { .reply(.calling(call("\($0)", "echo", "{\"n\":\($0)}"))) } + [.reply(.answer("Done"))]
    }

    /// Each message as Chat Completions sends it.
    private func encoded(_ request: AgentModelRequest) -> [String] {
        let body = ChatCompletions.body(model: "m", request: request, extras: [:])
        return (body["messages"]?.arrayValue ?? []).map { $0.encodedString() }
    }

    private func isPrefix<T: Equatable>(_ shorter: [T], of longer: [T]) -> Bool {
        shorter.count <= longer.count && Array(longer.prefix(shorter.count)) == shorter
    }

    @Test func consecutiveCallsShareTheirPrefixUntilAChunkIsStubbed() async throws {
        let count = 30
        let client = ScriptedModelClient(steps(count))
        var limits = AgentLimits()
        limits.maximumModelCalls = count + 1
        limits.maximumRepeats = count
        let loop = AgentLoop(client: client, executor: LargeResultExecutor(), limits: limits, contextLength: 16_000, systemPrompt: { "sys" }, context: { "<relay_context>now</relay_context>" })
        let host = StubHost()
        _ = try await loop.run(host: host)

        let requests = client.requests
        #expect(requests.count == count + 1)
        var breaks = 0
        for (earlier, later) in zip(requests, requests.dropFirst()) {
            #expect(earlier.system == later.system)
            if isPrefix(earlier.messages, of: later.messages) {
                #expect(isPrefix(encoded(earlier), of: encoded(later)))
            } else {
                breaks += 1
            }
        }
        // Results were stubbed, a chunk at a time rather than on every call.
        #expect(requests.last?.messages.contains(.tool(callId: "0", content: AgentContextBudget.stubbedResult)) == true)
        #expect(breaks >= 1)
        #expect(breaks <= count / AgentContextBudget.stubbedStepChunk + 1)
    }

    @Test func aContextNoteIsAddedAtTheStartOfATurnAndWhenItChanges() async throws {
        var note = "a"
        let executor = LargeResultExecutor()
        let client = ScriptedModelClient(steps(3))
        let loop = AgentLoop(client: client, executor: executor, contextLength: nil, systemPrompt: { "sys" }, context: { note })
        executor.onExecute = { note = "b" }
        let host = StubHost()
        _ = try await loop.run(host: host)

        let notes = host.transcript.compactMap { if case .context(let text) = $0 { text } else { nil } }
        #expect(notes == ["a", "b"])
        #expect(host.transcript[1] == .context("a"))
        #expect(Set(client.requests.map(\.system)) == ["sys"])

        // Asking again (Retry) adds nothing while nothing has changed.
        let again = AgentLoop(client: ScriptedModelClient([.reply(.answer("Hi"))]), executor: executor, contextLength: nil, systemPrompt: { "sys" }, context: { note })
        let before = host.transcript.count
        _ = try await again.run(host: host)
        #expect(host.transcript.count == before + 1)

        // A new turn gets its own.
        host.transcript.append(.user("Next"))
        _ = try await again.run(host: host)
        #expect(host.transcript.suffix(3).first == .user("Next"))
        #expect(host.transcript.suffix(2).first == .context("b"))
    }

    @Test func aNoteAfterTheQueryJoinsItForChatCompletions() {
        let request = AgentModelRequest(system: "s", messages: [.user("Go"), .context("now"), .assistant(text: nil, toolCalls: [call("1")]), .tool(callId: "1", content: "ok"), .context("later")], tools: [])
        let messages = ChatCompletions.body(model: "m", request: request, extras: [:])["messages"]?.arrayValue ?? []
        #expect(messages.count == 5)
        #expect(messages[1].objectValue?["content"]?.stringValue == "Go\n\nnow")
        #expect(messages[4].objectValue?["role"]?.stringValue == "user")
    }
}

struct AgentTranscriptRepairTests {
    @Test func addsAResultForAnUnansweredCall() {
        let transcript: [AgentWireMessage] = [.user("Go"), .assistant(text: nil, toolCalls: [call("1"), call("2")]), .tool(callId: "1", content: "ok")]
        #expect(transcript.repaired(reason: "gone") == [
            .user("Go"), .assistant(text: nil, toolCalls: [call("1"), call("2")]),
            .tool(callId: "1", content: "ok"), .tool(callId: "2", content: "gone"),
        ])
    }

    @Test func dropsResultsWithoutACall() {
        let transcript: [AgentWireMessage] = [.user("Go"), .tool(callId: "x", content: "stray")]
        #expect(transcript.repaired() == [.user("Go")])
    }

    @Test func leavesAWholeTranscriptAlone() {
        let transcript: [AgentWireMessage] = [.user("Go"), .assistant(text: nil, toolCalls: [call("1")]), .tool(callId: "1", content: "ok"), .assistant(text: "Done", toolCalls: [])]
        #expect(transcript.repaired() == transcript)
    }
}

struct AgentContextBudgetTests {
    private func turn(_ id: String, result: String) -> [AgentWireMessage] {
        [.user("q\(id)"), .assistant(text: nil, toolCalls: [call(id)]), .tool(callId: id, content: result), .assistant(text: "a\(id)", toolCalls: [])]
    }

    @Test func leavesWhatFitsAlone() {
        let messages = turn("1", result: "small")
        #expect(AgentContextBudget.fit(messages, budget: 10_000) == messages)
    }

    @Test func stubsOlderResultsFirst() {
        let large = String(repeating: "x", count: 8_000)
        let messages = turn("1", result: large) + turn("2", result: "s") + turn("3", result: "s")
        let fitted = AgentContextBudget.fit(messages, budget: 500)
        #expect(fitted.count == messages.count)
        #expect(fitted[2] == .tool(callId: "1", content: AgentContextBudget.stubbedResult))
    }

    @Test func aStubbedResultStaysStubbedAsTheTranscriptGrows() {
        let large = String(repeating: "x", count: 2_000)
        var transcript: [AgentWireMessage] = [.user("Go")]
        var stubbed = Set<String>()
        for step in 0..<40 {
            transcript += [.assistant(text: nil, toolCalls: [call("\(step)")]), .tool(callId: "\(step)", content: large)]
            let now = Set(AgentContextBudget.fit(transcript, budget: 5_000).compactMap { message -> String? in
                if case .tool(let id, AgentContextBudget.stubbedResult) = message { return id }
                return nil
            })
            #expect(now.isSuperset(of: stubbed))
            stubbed = now
        }
        #expect(!stubbed.isEmpty)
    }

    @Test func stubsWholeChunksOfSteps() {
        let large = String(repeating: "x", count: 2_000)
        var transcript: [AgentWireMessage] = [.user("Go")]
        for step in 0..<20 {
            transcript += [.assistant(text: nil, toolCalls: [call("\(step)")]), .tool(callId: "\(step)", content: large)]
        }
        // Stubbing the first chunk is enough here, so the steps after it keep their results.
        let fitted = AgentContextBudget.fit(transcript, budget: 6_500)
        let stubbed = fitted.filter { if case .tool(_, AgentContextBudget.stubbedResult) = $0 { true } else { false } }
        #expect(stubbed.count == AgentContextBudget.stubbedStepChunk)
    }

    @Test func droppingTurnsKeepsTheLatestContextNote() {
        let messages = [.context("first")] + (0..<4).flatMap { turn("\($0)", result: String(repeating: "x", count: 100)) }
        let fitted = AgentContextBudget.fit(messages + [.user(String(repeating: "y", count: 600))], budget: 200)
        #expect(fitted.contains(.context("first")))
    }

    @Test func dropsWholeTurnsAndKeepsCallsWithResults() {
        let messages = (0..<4).flatMap { turn("\($0)", result: String(repeating: "x", count: 100)) }
        let fitted = AgentContextBudget.fit(messages + [.user(String(repeating: "y", count: 600))], budget: 200)

        #expect(fitted.first.map { if case .user = $0 { true } else { false } } == true)
        #expect(fitted.repaired() == fitted)
    }

    @Test func alwaysKeepsTheLatestTurnAndShrinksIt() {
        let huge = String(repeating: "x", count: 100_000)
        let fitted = AgentContextBudget.fit(turn("1", result: huge), budget: 1_000)
        guard case .tool(_, let content) = fitted[2] else {
            Issue.record("Expected a result")
            return
        }
        #expect(fitted.count == 4)
        #expect(content.count < 3_000)
    }

    @Test func budgetAllowsForTheSystemPromptAndTools() {
        let bare = AgentContextBudget.budget(contextLength: 10_000, system: "", tools: [])
        let loaded = AgentContextBudget.budget(contextLength: 10_000, system: String(repeating: "s", count: 4_000), tools: [])
        #expect(bare == 7_499)
        #expect(loaded < bare)
    }
}

struct AgentToolResultRendererTests {
    @Test func sendsOneCopy() {
        let result = MCPToolResult.success(["a": 1], text: "something else entirely")
        #expect(AgentToolResultRenderer.content(of: result) == #"{"a":1}"#)
    }

    @Test func marksFailures() {
        #expect(AgentToolResultRenderer.content(of: .failure("Nope")) == "Error: Nope")
    }

    @Test func truncatesWithANote() {
        let text = String(repeating: "a", count: 50_000)
        let content = AgentToolResultRenderer.content(of: MCPToolResult(text: text, structuredContent: nil, isError: false))
        #expect(content.count < 33_000)
        #expect(content.contains("characters removed"))
    }
}

struct AgentToolPolicyTests {
    @Test func gatesWhatCantBeTakenBack() {
        #expect(AgentToolPolicy.gate(tool: MCPToolCatalog.sendRequest, arguments: [:], movesCredentials: false) == .send)
        #expect(AgentToolPolicy.gate(tool: MCPToolCatalog.createGenerator, arguments: [:], movesCredentials: false) == .createGenerator)
        #expect(AgentToolPolicy.gate(tool: MCPToolCatalog.importCollection, arguments: ["url": "https://x"], movesCredentials: false) == .importFromURL)
    }

    @Test func letsReadsAndEditsThrough() {
        #expect(AgentToolPolicy.gate(tool: MCPToolCatalog.getRequest, arguments: [:], movesCredentials: false) == nil)
        #expect(AgentToolPolicy.gate(tool: MCPToolCatalog.updateRequest, arguments: [:], movesCredentials: false) == nil)
        #expect(AgentToolPolicy.gate(tool: MCPToolCatalog.setScripts, arguments: [:], movesCredentials: false) == nil)
        #expect(AgentToolPolicy.gate(tool: MCPToolCatalog.importCollection, arguments: ["content": "{}"], movesCredentials: false) == nil)
    }

    @Test func gatesAnEditThatMovesCredentials() {
        #expect(AgentToolPolicy.gate(tool: MCPToolCatalog.updateRequest, arguments: [:], movesCredentials: true) == .moveCredentials)
    }

    @Test func grantsCoverOneOrigin() {
        #expect(AgentToolPolicy.grantKey(for: .send, origin: "https://a.com") != AgentToolPolicy.grantKey(for: .send, origin: "https://b.com"))
        #expect(AgentToolPolicy.grantKey(for: .send, origin: nil) == nil)
        #expect(AgentToolPolicy.grantKey(for: .createGenerator, origin: "https://a.com") == nil)
        #expect(AgentToolPolicy.grantKey(for: .moveCredentials, origin: "https://a.com") == nil)
        #expect(AgentToolPolicy.grantKey(for: .changeCredentials, origin: "https://a.com") == nil)
    }

    @Test func aSendGrantCoversOneSetOfCredentials() {
        let before = AgentToolPolicy.grantKey(for: .send, origin: "https://a.com", credentials: "auth=none")
        let after = AgentToolPolicy.grantKey(for: .send, origin: "https://a.com", credentials: "auth=Bearer Token;authVariables=prodToken")
        #expect(before != after)
        #expect(before == AgentToolPolicy.grantKey(for: .send, origin: "https://a.com", credentials: "auth=none"))
    }

    @Test func gatesEditsThatAddCredentials() {
        #expect(AgentToolPolicy.gate(tool: MCPToolCatalog.setAuth, arguments: [:], movesCredentials: false, changesCredentials: true) == .changeCredentials)
        #expect(AgentToolPolicy.gate(tool: MCPToolCatalog.setAuth, arguments: [:], movesCredentials: false) == nil)
        #expect(AgentToolPolicy.gate(tool: MCPToolCatalog.updateRequest, arguments: [:], movesCredentials: false, changesCredentials: true) == .changeCredentials)
        // Moving to another host is the stronger warning.
        #expect(AgentToolPolicy.gate(tool: MCPToolCatalog.updateRequest, arguments: [:], movesCredentials: true, changesCredentials: true) == .moveCredentials)
    }

    @Test func readsOrigins() {
        #expect(AgentToolPolicy.origin(of: "HTTPS://Api.Example.com:8443/v1?x=1") == "https://api.example.com:8443")
        #expect(AgentToolPolicy.origin(of: "{{baseUrl}}/users") == nil)
    }
}

struct AgentPresentationTests {
    @Test func diffsLines() {
        let rows = AgentToolPresentation.lineDiff(old: ["a", "b", "c"], new: ["a", "x", "c"])
        #expect(rows.map(\.tone) == [.context, .removed, .added, .context])
        #expect(rows[1].oldLine == 2 && rows[2].newLine == 2)
    }

    @Test func noChangeMeansNoChip() {
        #expect(AgentToolPresentation.diff(id: "1", file: "f", before: "a", after: "a") == nil)
    }

    @Test func aChipCountsAndExcerpts() throws {
        let before = (0..<50).map(String.init).joined(separator: "\n")
        let after = before.replacingOccurrences(of: "25", with: "twenty-five")
        let diff = try #require(AgentToolPresentation.diff(id: "1", file: "f", before: before, after: after))
        #expect(diff.added == 1 && diff.removed == 1)
        #expect(diff.lines.map(\.text) == ["24", "25", "twenty-five", "26"])
    }

    @Test func aChipKeepsEveryRowForItsWindow() throws {
        let before = (0..<50).map(String.init).joined(separator: "\n")
        let after = before.replacingOccurrences(of: "25", with: "twenty-five")
        let diff = try #require(AgentToolPresentation.diff(id: "1", file: "f", before: before, after: after))
        #expect(diff.rows.count == 51)
        #expect(diff.rows.first?.gutterNumber == 1)
    }

    @Test func twoEditsToATargetAreOneChange() throws {
        let first = try #require(AgentToolPresentation.diff(id: "1", file: "f", before: "a\nb\nc", after: "A\nb\nc"))
        let second = try #require(AgentToolPresentation.diff(id: "1", file: "f", before: "A\nb\nc", after: "A\nb\nC"))
        let merged = AgentToolPresentation.merged(first, with: second)
        #expect(merged.added == 2 && merged.removed == 2)
        #expect(merged.rows.map(\.text) == ["a", "A", "b", "c", "C"])
        #expect(merged.lines.count == 5)
    }

    @Test func anEditThatUndoesAnotherCountsNothing() throws {
        let first = try #require(AgentToolPresentation.diff(id: "1", file: "f", before: "a", after: "b"))
        let second = try #require(AgentToolPresentation.diff(id: "1", file: "f", before: "b", after: "a"))
        let merged = AgentToolPresentation.merged(first, with: second)
        #expect(merged.added == 0 && merged.removed == 0)
        #expect(merged.rows.map(\.tone) == [.context])
    }

    @Test func aDiffIsSavedAsItsTextAndDrawnFromIt() throws {
        let diff = try #require(AgentToolPresentation.diff(id: "1", file: "f", before: "a", after: "b"))
        let json = try #require(String(data: JSONEncoder().encode(diff), encoding: .utf8))
        #expect(json.contains(#""before":"a""#) && !json.contains("rows") && !json.contains("added"))
        let decoded = try JSONDecoder().decode(AgentToolDiff.self, from: Data(json.utf8))
        #expect(decoded.rows.map(\.tone) == [.removed, .added])
    }

    @Test func fontsFollowFromTheStep() {
        let get = AgentToolPresentation.step(id: "1", tool: MCPToolCatalog.getRequest, arguments: [:], target: "Thing")
        #expect(AgentToolPresentation.isDetailMonospaced(get))
        let failed = AgentToolPresentation.finished(get, tool: MCPToolCatalog.getRequest, result: .failure("No"))
        #expect(!AgentToolPresentation.isDetailMonospaced(failed))
        let unknown = AgentToolPresentation.step(id: "2", tool: "mystery", arguments: [:], target: nil)
        #expect(AgentToolPresentation.isChipMonospaced(unknown))
        let thinking = AgentToolPresentation.reasoningStep("Hmm")
        #expect(!AgentToolPresentation.isChipMonospaced(thinking) && !AgentToolPresentation.isDetailMonospaced(thinking))
        let search = AgentToolPresentation.webSearchStep(citations: ["https://a.example"])
        #expect(!AgentToolPresentation.isChipMonospaced(search) && AgentToolPresentation.isDetailMonospaced(search))
    }

    @Test func theDiffWindowFitsShortDiffsAndItsScreen() {
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let parent = CGRect(x: 200, y: 100, width: 1000, height: 700)

        let short = AgentDiffPanelLayout.frame(rowCount: 1, centeredOver: parent, within: screen)
        #expect(short.height == AgentDiffPanelLayout.minimumSize.height)
        #expect(short.midX == parent.midX && short.midY == parent.midY)

        let long = AgentDiffPanelLayout.frame(rowCount: 5_000, centeredOver: parent, within: screen)
        #expect(long.height == AgentDiffPanelLayout.maximumHeight)

        let offscreen = CGRect(x: -900, y: 0, width: 1000, height: 700)
        let clamped = AgentDiffPanelLayout.frame(rowCount: 5_000, centeredOver: offscreen, within: screen)
        #expect(clamped.minX == AgentDiffPanelLayout.screenMargin)
    }

    @Test func aNewFileIsAllAdded() throws {
        let diff = try #require(AgentToolPresentation.diff(id: "1", file: "f", before: nil, after: "a\nb"))
        #expect(diff.added == 2 && diff.removed == 0)
    }

    @Test func summarizesSteps() {
        let think = AgentToolStep(icon: .think, label: "", chip: "")
        let read = AgentToolStep(icon: .read, tool: MCPToolCatalog.getRequest, label: "", chip: "")
        #expect(AgentToolPresentation.summary([think]) == "Thinking")
        #expect(AgentToolPresentation.summary([think, read]) == "1 tool call")
        #expect(AgentToolPresentation.summary([read, read]) == "2 tool calls")
    }

    @Test func aFailureShowsItsFirstLine() {
        let step = AgentToolPresentation.step(id: "1", tool: MCPToolCatalog.getRequest, arguments: [:], target: "Thing")
        let done = AgentToolPresentation.finished(step, tool: MCPToolCatalog.getRequest, result: .failure("No request\nMore"))
        #expect(done.status == .failed)
        #expect(done.detail.map(\.text) == ["No request"])
    }

    @Test func aSendShowsItsOutcome() {
        let step = AgentToolPresentation.step(id: "1", tool: MCPToolCatalog.sendRequest, arguments: [:], target: "GET /x")
        let result = MCPToolResult.success(["status": 200, "statusText": "OK", "timeMs": 12, "scripts": ["passed": 2, "failed": 1]])
        #expect(AgentToolPresentation.finished(step, tool: MCPToolCatalog.sendRequest, result: result).detail.map(\.text) == [
            "200 OK in 12 ms", "✓ 2 tests passed", "✗ 1 test failed",
        ])
    }
}

struct AgentStreamingMarkdownTests {
    @Test func holdsBackTheGrowingBlock() {
        let parts = AgentStreamingMarkdown.split("First.\n\nSecond is grow")
        #expect(parts.settled == "First.\n\n")
        #expect(parts.tail == "Second is grow")
    }

    @Test func aSingleBlockIsAllTail() {
        #expect(AgentStreamingMarkdown.split("Only one").settled.isEmpty)
    }

    @Test func aBlankLineInAFenceIsNotABoundary() {
        let text = "Intro\n\n```js\nlet a;\n\nlet b;"
        #expect(AgentStreamingMarkdown.split(text).settled == "Intro\n\n")
    }

    @Test func aClosedFenceEndsAtTheNextBlankLine() {
        let text = "```\na\n\nb\n```\n\nAfter"
        #expect(AgentStreamingMarkdown.split(text).tail == "After")
    }

    @Test func nothingIsLost() {
        let text = "a\n\n```\nb\n\nc\n```\n\nd\n\ne"
        let parts = AgentStreamingMarkdown.split(text)
        #expect(parts.settled + parts.tail == text)
    }
}

struct MCPRedactionTests {
    private let redaction = MCPRedaction(secrets: ["super-secret", "abc", "a b+c/d=e!"])

    @Test func replacesKnownValues() {
        #expect(redaction.scrub("x super-secret y") == "x [redacted] y")
    }

    @Test func ignoresValuesTooShortToBeSafe() {
        #expect(redaction.scrub("abc") == "abc")
    }

    @Test func catchesPercentEncodedValues() {
        #expect(redaction.scrub("q=a%20b%2Bc%2Fd%3De%21") == "q=[redacted]")
    }

    @Test func masksHeadersByName() {
        #expect(redaction.value(of: "Authorization", "Bearer abc123") == MCPRedaction.placeholder)
        #expect(redaction.value(of: "X-Api-Key", "abc123") == MCPRedaction.placeholder)
        #expect(redaction.value(of: "Accept", "application/json") == "application/json")
    }

    @Test func leavesPureReferencesVisible() {
        #expect(redaction.value(of: "Authorization", "Bearer {{token}}") == "Bearer {{token}}")
        #expect(redaction.value(of: "X-Api-Key", "{{apiKey}}") == "{{apiKey}}")
        #expect(redaction.value(of: "Authorization", "Bearer abc{{token}}") == MCPRedaction.placeholder)
    }

    @Test func masksSensitiveJSONKeysAtAnyDepth() {
        let scrubbed = redaction.scrub(["data": ["access_token": "zzz", "name": "Ada"]] as JSONValue)
        #expect(scrubbed == ["data": ["access_token": "[redacted]", "name": "Ada"]])
    }

    @Test func keepsJSONLayoutWhenNothingIsMasked() {
        let text = "{\n  \"a\":   1\n}"
        #expect(redaction.scrubJSONText(text) == text)
    }

    @Test func masksJSONTextWithSecrets() {
        #expect(redaction.scrubJSONText(#"{"password":"hunter22"}"#).contains("hunter22") == false)
    }

    @Test func scrubsJSONThatDoesntParse() {
        #expect(redaction.scrubJSONText(#"{"a": {{b}}, "c": "super-secret"}"#) == #"{"a": {{b}}, "c": "[redacted]"}"#)
    }

    @Test func replacesEveryValueInOnePass() {
        let redaction = MCPRedaction(secrets: ["first-secret", "second-secret", "first-secret-longer"])
        #expect(redaction.scrub("a first-secret b second-secret c first-secret-longer d")
            == "a [redacted] b [redacted] c [redacted] d")
        #expect(redaction.scrub("first-secretsecond-secret") == "[redacted][redacted]")
        #expect(redaction.scrub("nothing to hide here") == "nothing to hide here")
        #expect(redaction.scrub("") == "")
        #expect(redaction.scrub("ünïcødé first-secret 🎉") == "ünïcødé [redacted] 🎉")
    }

    @Test func overlappingValuesAreHiddenWhole() {
        // The search would resume after "xxabcd" and leave the tail of "abcdef12" showing.
        let redaction = MCPRedaction(secrets: ["xxabcd", "abcdef12"])
        #expect(redaction.scrub("1 xxabcdef12 2") == "1 [redacted] 2")
    }

    @Test func shortDeclaredSecretsAreHiddenOnlyAsWholeValues() {
        let redaction = MCPRedaction(secrets: [], declaredSecrets: ["1234"])
        #expect(redaction.scrub("order 12345") == "order 12345")
        #expect(redaction.value(of: "X-Pin", "1234") == MCPRedaction.placeholder)
        #expect(redaction.value(of: "X-Pin", "12345") == "12345")
        #expect(redaction.scrub(["pin": "1234", "count": 1234, "id": "41234"] as JSONValue) == ["pin": "[redacted]", "count": 1234, "id": "41234"])
        #expect(!redaction.scrubJSONText(#"{"pin": "1234"}"#).contains("1234"))
        // A secret that isn't declared keeps the length threshold.
        #expect(MCPRedaction(secrets: ["1234"]).value(of: "X-Pin", "1234") == "1234")
    }

    @Test func findsSecretsSpelledWithJSONEscapes() {
        let text = #"{"note": "key super-secret here"}"#
        #expect(!redaction.scrubJSONText(text).contains("super-secret"))
        #expect(redaction.scrubJSONText(text).contains("[redacted]"))
    }

    @Test func addingKeepsWholeValues() {
        let added = MCPRedaction(secrets: [], declaredSecrets: ["pin"]).adding(["cookie-value"])
        #expect(added.scrub("a cookie-value") == "a [redacted]")
        #expect(added.value(of: "X", "pin") == MCPRedaction.placeholder)
    }

    @Test func describesAuthWithoutCredentials() {
        let fields = MCPRedaction.describing(.custom(.basic(username: "ada", password: "hunter22")))
        #expect(fields == ["username": "ada", "password": "[secret]"])
        #expect(MCPRedaction.describing(.custom(.bearer(token: "{{token}}"))) == ["token": "{{token}}"])
    }
}
