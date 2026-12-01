import Foundation
import Testing
@testable import Relay

/// A server that answers with a scripted response, delivering the body in timed chunks.
private final class StreamingServerProtocol: URLProtocol, @unchecked Sendable {
    struct Script {
        var status = 200
        var contentType = "text/event-stream"
        /// Seconds before the response head is sent.
        var headDelay: TimeInterval = 0
        /// Each chunk with the delay before it.
        var chunks: [(delay: TimeInterval, data: Data)] = []
        /// Whether the body ends after the last chunk, or the connection stays open.
        var finishes = true
        /// Answer requests without an Authorization header with a Digest challenge.
        var requiresDigest = false
    }

    nonisolated(unsafe) static var script = Script()
    nonisolated(unsafe) static var requests: [URLRequest] = []

    private let lock = NSLock()
    private var stopped = false
    private let queue = DispatchQueue(label: "StreamingServerProtocol")

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    private func ifRunning(_ body: () -> Void) {
        lock.lock()
        defer { lock.unlock() }
        if !stopped { body() }
    }

    override func startLoading() {
        Self.requests.append(request)
        let script = Self.script
        if script.requiresDigest, request.value(forHTTPHeaderField: "Authorization") == nil {
            let response = HTTPURLResponse(url: request.url!, statusCode: 401, httpVersion: "HTTP/1.1", headerFields: [
                "WWW-Authenticate": #"Digest realm="test", nonce="abc", qop="auth", algorithm=SHA-256"#,
            ])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data("denied".utf8))
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: script.status, httpVersion: "HTTP/1.1", headerFields: [
            "Content-Type": script.contentType,
        ])!
        var time = script.headDelay
        queue.asyncAfter(deadline: .now() + time) {
            self.ifRunning { self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed) }
        }
        for chunk in script.chunks {
            time += chunk.delay
            queue.asyncAfter(deadline: .now() + time) {
                self.ifRunning { self.client?.urlProtocol(self, didLoad: chunk.data) }
            }
        }
        if script.finishes {
            queue.asyncAfter(deadline: .now() + time + 0.01) {
                self.ifRunning { self.client?.urlProtocolDidFinishLoading(self) }
            }
        }
    }

    override func stopLoading() {
        lock.withLock { stopped = true }
    }
}

/// Collects a send's stream updates.
private final class UpdateLog: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [(update: StreamUpdate, afterReturn: Bool)] = []
    private var returned = false
    var onMessages: (@Sendable () -> Void)?

    func record(_ update: StreamUpdate) {
        let handler: (@Sendable () -> Void)? = lock.withLock {
            entries.append((update, returned))
            if case .messages = update { return onMessages }
            return nil
        }
        handler?()
    }

    func markReturned() {
        lock.withLock { returned = true }
    }

    var updates: [StreamUpdate] { lock.withLock { entries.map(\.update) } }

    var messagesBeforeReturn: [TranscriptMessage] {
        lock.withLock {
            entries.filter { !$0.afterReturn }.flatMap { entry -> [TranscriptMessage] in
                if case .messages(let messages) = entry.update { return messages }
                return []
            }
        }
    }
}

@Suite(.serialized)
struct StreamingNetworkTests {
    private let network = NetworkService(protocolClasses: [StreamingServerProtocol.self])
    private let quick = NetworkService.IdleTimeouts(request: 5, streaming: 5)

    private func events(_ count: Int, delay: TimeInterval = 0.02) -> [(delay: TimeInterval, data: Data)] {
        (1...count).map { (delay, Data("data: \($0)\n\n".utf8)) }
    }

    private func send(
        _ request: HTTPRequestModel = HTTPRequestModel(method: .post, url: "https://example.com/stream", body: .json("{}"), workspaceId: UUID()),
        log: UpdateLog? = nil,
        control: StreamControl? = nil,
        timeouts: NetworkService.IdleTimeouts? = nil
    ) async -> NetworkService.SendOutcome {
        let result = await network.send(
            request,
            context: NetworkService.SendContext(
                streamObserver: log.map { log in { @Sendable update in log.record(update) } },
                streamControl: control,
                idleTimeouts: timeouts ?? quick
            )
        )
        log?.markReturned()
        return result
    }

    private func eventTexts(_ result: NetworkService.SendOutcome) -> [String?] {
        result.response.transcript?.messages.filter { $0.kind == .event }.map(\.text) ?? []
    }

    @Test func eventsArriveBeforeTheStreamEnds() async throws {
        StreamingServerProtocol.script = StreamingServerProtocol.Script(chunks: events(3, delay: 0.05) + [(0.4, Data("data: last\n\n".utf8))])
        let log = UpdateLog()

        let result = await send(log: log)

        #expect(result.response.statusCode == 200)
        #expect(eventTexts(result) == ["1", "2", "3", "last"])
        #expect(result.response.transcript?.endReason == .serverClosed)
        #expect(result.response.bodyData == Data("data: 1\n\ndata: 2\n\ndata: 3\n\ndata: last\n\n".utf8))
        #expect(log.messagesBeforeReturn.map(\.text).prefix(3) == ["1", "2", "3"])
        guard case .head(let head) = try #require(log.updates.first) else {
            Issue.record("The head should come first")
            return
        }
        #expect(head.statusCode == 200)
        #expect(head.mimeType == "text/event-stream")
    }

    @Test func eventStreamDetectionIgnoresCaseAndParameters() async {
        StreamingServerProtocol.script = StreamingServerProtocol.Script(contentType: "Text/Event-Stream; charset=utf-8", chunks: events(1))
        let result = await send()
        #expect(eventTexts(result) == ["1"])
    }

    @Test func otherResponsesAreBufferedByteForByte() async {
        let bytes = (0..<5).map { index in Data((0..<4096).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ index) }) }
        StreamingServerProtocol.script = StreamingServerProtocol.Script(contentType: "application/octet-stream", chunks: bytes.map { (0.01, $0) })
        let log = UpdateLog()

        let result = await send(log: log)

        #expect(result.response.statusCode == 200)
        #expect(result.response.bodyData == bytes.reduce(Data(), +))
        #expect(result.response.size == 5 * 4096)
        #expect(result.response.transcript == nil)
        #expect(log.updates.isEmpty)
    }

    @Test func aDigestChallengeCanBeFollowedByAStream() async {
        StreamingServerProtocol.requests = []
        StreamingServerProtocol.script = StreamingServerProtocol.Script(chunks: events(2), requiresDigest: true)
        let request = HTTPRequestModel(url: "https://example.com/secure", auth: .custom(.digest(DigestAuth(username: "u", password: "p"))), workspaceId: UUID())

        let result = await send(request)

        #expect(StreamingServerProtocol.requests.count == 2)
        #expect(result.response.statusCode == 200)
        #expect(eventTexts(result) == ["1", "2"])
    }

    @Test func aQuietStreamEndsWithAnIdleTimeoutAndKeepsItsEvents() async {
        StreamingServerProtocol.script = StreamingServerProtocol.Script(chunks: events(2), finishes: false)

        let result = await send(timeouts: NetworkService.IdleTimeouts(request: 5, streaming: 0.3))

        #expect(result.response.statusCode == 200)
        #expect(eventTexts(result) == ["1", "2"])
        #expect(result.response.transcript?.endReason == .idleTimeout)
    }

    @Test func theRequestTimeoutAppliesUntilTheHeadArrives() async {
        StreamingServerProtocol.script = StreamingServerProtocol.Script(headDelay: 2, chunks: events(1))

        let result = await send(timeouts: NetworkService.IdleTimeouts(request: 0.3, streaming: 60))

        #expect(result.response.statusCode == 0)
        #expect(result.response.statusText == "The request timed out.")
    }

    @Test func aRequestsOwnTimeoutReplacesTheDefault() async {
        StreamingServerProtocol.script = StreamingServerProtocol.Script(headDelay: 2, chunks: events(1))

        let result = await network.send(
            HTTPRequestModel(url: "https://example.com/stream", workspaceId: UUID()),
            context: NetworkService.SendContext(
                transport: TransportOptions(timeout: 0.3)
            )
        )

        #expect(result.response.statusCode == 0)
        #expect(result.response.statusText == "The request timed out.")
        #expect(result.response.connection?.errorCode == URLError.timedOut.rawValue)
    }

    @Test func aStreamOutlivesTheRequestTimeout() async {
        StreamingServerProtocol.script = StreamingServerProtocol.Script(chunks: [(0.5, Data("data: late\n\n".utf8))])

        let result = await send(timeouts: NetworkService.IdleTimeouts(request: 0.3, streaming: 5))

        #expect(eventTexts(result) == ["late"])
        #expect(result.response.transcript?.endReason == .serverClosed)
    }

    @Test func aBufferedResponseStillTimesOutWhenQuiet() async {
        StreamingServerProtocol.script = StreamingServerProtocol.Script(contentType: "application/json", chunks: [(0, Data("{".utf8))], finishes: false)

        let result = await send(timeouts: NetworkService.IdleTimeouts(request: 0.3, streaming: 60))

        #expect(result.response.statusCode == 0)
        #expect(result.response.statusText == "The request timed out.")
    }

    @Test func stoppingAStreamKeepsWhatArrived() async {
        StreamingServerProtocol.script = StreamingServerProtocol.Script(chunks: events(2), finishes: false)
        let control = StreamControl()
        let log = UpdateLog()
        log.onMessages = { control.stop() }

        let result = await send(log: log, control: control)

        #expect(result.response.statusCode == 200)
        #expect(!eventTexts(result).isEmpty)
        #expect(result.response.transcript?.endReason == .stoppedByUser)
        #expect(result.response.timing.contentTransfer > 0)
    }

    @Test func cancellingTheSendAbandonsIt() async {
        StreamingServerProtocol.script = StreamingServerProtocol.Script(chunks: events(1), finishes: false)
        let log = UpdateLog()
        let task = Task { await send(log: log) }
        try? await Task.sleep(for: .milliseconds(200))
        task.cancel()

        let result = await task.value

        #expect(result.response.statusCode == 0)
        #expect(result.response.statusText == "Request Cancelled")
        #expect(result.response.transcript == nil)
    }

    @Test func theLiveTranscriptDropsTheOldestEventsPastItsCap() async {
        let count = TranscriptLimits.live.maximumMessages + 25
        let body = (1...count).map { "data: \($0)\n\n" }.joined()
        StreamingServerProtocol.script = StreamingServerProtocol.Script(chunks: [(0, Data(body.utf8))])

        let result = await send()

        let transcript = result.response.transcript
        #expect(transcript?.messages.count == TranscriptLimits.live.maximumMessages)
        #expect(transcript?.droppedCount == 25)
        #expect(transcript?.messages.first?.text == "26")
        #expect(result.response.bodyData.count == body.utf8.count)
    }
}
