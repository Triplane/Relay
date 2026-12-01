import Foundation
import Testing
@testable import Relay

private func events(_ texts: [String]) -> [TranscriptMessage] {
    texts.map { TranscriptMessage(offset: 0, kind: .event, text: $0, attributes: [TranscriptAttribute(name: "event", value: "message")]) }
}

private let streamHead = StreamHead(statusCode: 200, headers: [KeyValuePair(key: "Content-Type", value: "text/event-stream")], mimeType: "text/event-stream")

/// A sender that streams `messages`, then holds the stream open until `gate` opens or the user
/// stops it, as `NetworkService` does.
private func streamingSender(_ messages: [TranscriptMessage], gate: Gate, headGate: Gate? = nil) -> AppState.RequestSender {
    { request, context in
        await headGate?.wait()
        context.streamControl?.onStop { Task { await gate.open() } }
        context.streamObserver?(.head(streamHead))
        context.streamObserver?(.messages(messages))
        context.streamObserver?(.bytes(42))
        await gate.wait()
        var transcript = MessageTranscript(messages: messages)
        transcript.endReason = context.streamControl?.isStopRequested == true ? .stoppedByUser : .serverClosed
        return NetworkService.SendOutcome.received(NetworkService.SendResult(
            response: HTTPResponseModel(statusCode: 200, mimeType: "text/event-stream", requestId: request.id, transcript: transcript),
            setCookies: []
        ))
    }
}

@MainActor
struct StreamingAppStateTests {
    private func makeAppState(sender: @escaping AppState.RequestSender) -> (AppState, UUID) {
        let (appState, draftId, _) = TestAppState.withDraft(url: "https://example.com/stream", workspaceName: "Streaming Tests", sender: sender)
        return (appState, draftId)
    }

    @Test func aLiveStreamShowsUntilTheResponseIsRecorded() async throws {
        let gate = Gate()
        let (appState, draftId) = makeAppState(sender: streamingSender(events(["a", "b"]), gate: gate))
        let window = WindowState(appState: appState)
        window.selectRequest(draftId)

        appState.sendRequest(draftId)

        #expect(await eventually { appState.liveStreams[draftId]?.byteCount == 42 })
        let live = try #require(appState.liveStreams[draftId])
        #expect(live.transcript.messages.map(\.text) == ["a", "b"])
        #expect(appState.isStreaming(draftId))
        #expect(window.currentLiveStream === live)
        #expect(window.currentResponse?.id == live.responseId)
        #expect(window.currentResponse?.statusCode == 200)
        #expect(window.currentResponse?.transcript?.messages.count == 2)
        #expect(appState.history.isEmpty)

        await gate.open()

        #expect(await eventually { appState.responses[draftId] != nil })
        #expect(appState.liveStreams[draftId] == nil)
        #expect(appState.responses[draftId]?.id == live.responseId)
        #expect(appState.responses[draftId]?.transcript?.endReason == .serverClosed)
        #expect(appState.history.count == 1)
        #expect(!appState.loadingRequests.contains(draftId))
    }

    @Test func stoppingAStreamKeepsItsEventsAndRecordsIt() async throws {
        let gate = Gate()
        let (appState, draftId) = makeAppState(sender: streamingSender(events(["a"]), gate: gate))

        appState.sendRequest(draftId)
        #expect(await eventually { appState.liveStreams[draftId] != nil })

        appState.stopStream(draftId)

        #expect(await eventually { appState.responses[draftId] != nil })
        #expect(appState.responses[draftId]?.transcript?.endReason == .stoppedByUser)
        #expect(appState.responses[draftId]?.transcript?.messages.map(\.text) == ["a"])
        #expect(appState.history.count == 1)
        #expect(appState.liveStreams[draftId] == nil)
    }

    @Test func stoppingBeforeTheStreamOpensCancels() async throws {
        let gate = Gate()
        let headGate = Gate()
        let (appState, draftId) = makeAppState(sender: streamingSender(events(["a"]), gate: gate, headGate: headGate))

        appState.sendRequest(draftId)
        appState.stopStream(draftId)
        #expect(!appState.loadingRequests.contains(draftId))

        await headGate.open()
        await gate.open()
        try await Task.sleep(for: .milliseconds(100))

        #expect(appState.liveStreams[draftId] == nil)
        #expect(appState.responses[draftId] == nil)
        #expect(appState.history.isEmpty)
    }

    @Test func cancellingAStreamLeavesNothing() async throws {
        let gate = Gate()
        let (appState, draftId) = makeAppState(sender: streamingSender(events(["a"]), gate: gate))

        appState.sendRequest(draftId)
        #expect(await eventually { appState.liveStreams[draftId] != nil })
        appState.cancelRequest(draftId)
        #expect(appState.liveStreams[draftId] == nil)

        await gate.open()
        try await Task.sleep(for: .milliseconds(100))

        #expect(appState.responses[draftId] == nil)
        #expect(appState.history.isEmpty)
    }

    @Test func aNewerSendIgnoresTheOldStreamsUpdates() async throws {
        let headGate = Gate()
        let gate = Gate()
        let calls = Counter()
        let stream = streamingSender(events(["old"]), gate: gate, headGate: headGate)
        let (appState, draftId) = makeAppState { request, context in
            if calls.next() == 1 {
                return await stream(request, context)
            }
            return NetworkService.SendOutcome.received(NetworkService.SendResult(response: HTTPResponseModel(statusCode: 201, requestId: request.id), setCookies: []))
        }

        appState.sendRequest(draftId)
        appState.sendRequest(draftId)
        #expect(await eventually { appState.responses[draftId] != nil })

        await headGate.open()
        await gate.open()
        try await Task.sleep(for: .milliseconds(100))

        #expect(appState.liveStreams[draftId] == nil)
        #expect(appState.responses[draftId]?.statusCode == 201)
        #expect(appState.history.count == 1)
    }

    @Test func historyKeepsATrimmedTranscriptAndTheResponseKeepsItAll() async throws {
        let count = TranscriptLimits.history.maximumMessages + 5
        let messages = events((1...count).map(String.init))
        let (appState, draftId) = makeAppState { request, _ in
            NetworkService.SendOutcome.received(NetworkService.SendResult(
                response: HTTPResponseModel(statusCode: 200, requestId: request.id, transcript: MessageTranscript(messages: messages)),
                setCookies: []
            ))
        }

        appState.sendRequest(draftId)

        #expect(await eventually { appState.responses[draftId] != nil })
        #expect(appState.responses[draftId]?.transcript?.messages.count == count)
        let recorded = try #require(appState.history.first?.response?.transcript)
        #expect(recorded.messages.count == TranscriptLimits.history.maximumMessages)
        #expect(recorded.droppedCount == 5)
        #expect(recorded.messages.first?.text == "6")
    }
}

struct TranscriptFilterTests {
    private let messages: [TranscriptMessage] = [
        TranscriptMessage(offset: 0, kind: .comment, text: "keep-alive"),
        TranscriptMessage(offset: 1, kind: .event, text: #"{"delta":"Hello"}"#, attributes: [TranscriptAttribute(name: "event", value: "message"), TranscriptAttribute(name: "id", value: "1")]),
        TranscriptMessage(offset: 2, kind: .event, text: "done", attributes: [TranscriptAttribute(name: "event", value: "end")]),
        TranscriptMessage(offset: 3, direction: .system, kind: .notice, text: "Incomplete final event"),
    ]

    @Test func commentsAreHiddenUnlessShown() {
        #expect(TranscriptFilter().apply(to: messages).count == 3)
        #expect(TranscriptFilter(showsComments: true).apply(to: messages).count == 4)
    }

    @Test func filtersByEventName() {
        let filter = TranscriptFilter(eventName: "end")
        #expect(filter.apply(to: messages).map(\.text) == ["done"])
    }

    @Test func filtersByTextInDataNameOrId() {
        #expect(TranscriptFilter(text: "hello").apply(to: messages).count == 1)
        #expect(TranscriptFilter(text: "END").apply(to: messages).map(\.text) == ["done"])
        #expect(TranscriptFilter(text: "1").apply(to: messages).count == 1)
        #expect(TranscriptFilter(text: "nothing").apply(to: messages).isEmpty)
    }

    @Test func listsEventNamesInOrderOfAppearance() {
        #expect(TranscriptFilter.eventNames(in: messages + messages) == ["message", "end"])
    }

    @Test func exportsNDJSONLines() throws {
        let line = messages[1].ndjsonLine
        let object = try #require(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
        #expect(object["event"] as? String == "message")
        #expect(object["id"] as? String == "1")
        #expect(object["data"] as? String == #"{"delta":"Hello"}"#)
        #expect(object["time"] as? Double == 1)
        #expect(object["direction"] == nil)
        #expect(MessageTranscript(messages: messages).ndjson().split(separator: "\n").count == 4)
    }

    @Test func prettyPrintsJSONData() {
        #expect(messages[1].prettyPrintedJSON?.contains("\n") == true)
        #expect(messages[2].prettyPrintedJSON == nil)
    }
}

struct StreamingScriptTests {
    private func streamedResponse() -> HTTPResponseModel {
        var transcript = MessageTranscript(messages: [
            TranscriptMessage(offset: 0, kind: .comment, text: "ping"),
            TranscriptMessage(offset: 0.25, kind: .event, text: #"{"delta":"Hel"}"#, attributes: [
                TranscriptAttribute(name: "event", value: "message"),
                TranscriptAttribute(name: "id", value: "1"),
            ]),
            TranscriptMessage(offset: 0.5, kind: .event, text: "[DONE]", attributes: [
                TranscriptAttribute(name: "event", value: "end"),
                TranscriptAttribute(name: "retry", value: "3000"),
            ]),
        ])
        transcript.endReason = .serverClosed
        var response = ScriptTestSupport.response(body: "data: x\n\n")
        response.mimeType = "text/event-stream"
        response.transcript = transcript
        return response
    }

    @Test func postResponseScriptsSeeTheEvents() async {
        let outcome = await ScriptTestSupport.runPost("""
        const events = pm.response.events();
        test("events", () => {
          expect(events.length).toBe(2);
          expect(events[0]).toEqual({ event: "message", data: '{"delta":"Hel"}', id: "1", retry: null, time: 250 });
          expect(events[1].event).toBe("end");
          expect(events[1].retry).toBe(3000);
          expect(relay.response.events()[1].data).toBe("[DONE]");
        });
        """, response: streamedResponse())

        #expect(outcome.failure == nil)
        #expect(outcome.test(named: "events")?.status == .passed)
    }

    @Test func aResponseThatDidNotStreamHasNoEvents() async {
        let outcome = await ScriptTestSupport.runPost("""
        test("none", () => { expect(relay.response.events()).toEqual([]); });
        """)

        #expect(outcome.test(named: "none")?.status == .passed)
    }

    @Test func theStreamSnippetsRun() async {
        for title in ["Test: stream completed with [DONE]", "Collect all event data", "Parse JSON events"] {
            let snippet = ScriptSnippet.catalog.first { $0.title == title }
            #expect(snippet != nil, "missing \(title)")
            guard let snippet else { continue }
            let outcome = await ScriptTestSupport.runPost(snippet.code, response: streamedResponse())
            #expect(outcome.failure == nil, "\(title)")
            #expect(outcome.report.tests.allSatisfy { $0.status == .passed }, "\(title)")
        }
    }
}
