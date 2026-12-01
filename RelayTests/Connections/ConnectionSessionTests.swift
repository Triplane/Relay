import Foundation
import Testing
@testable import Relay

/// Stands in for a WebSocket: records what it's asked to do, and lets the test send its events.
nonisolated final class FakeConnectionDriver: ConnectionDriver, @unchecked Sendable {
    private let lock = NSLock()
    private var events: (@Sendable (DriverEvent) -> Void)?
    private(set) var request: URLRequest?
    private(set) var options: ConnectionOptions?
    private var sentMessages: [OutgoingMessage] = []
    private var closes: [(code: Int, reason: String)] = []
    private var pings = 0
    /// Close the connection as soon as it's asked to, as a server answering the close frame would.
    var answersClose = true

    var sent: [OutgoingMessage] { lock.withLock { sentMessages } }
    var closeRequests: [(code: Int, reason: String)] { lock.withLock { closes } }
    var pingCount: Int { lock.withLock { pings } }
    var isConnecting: Bool { lock.withLock { events != nil } }

    func connect(_ request: URLRequest, options: ConnectionOptions, events: @escaping @Sendable (DriverEvent) -> Void) {
        lock.withLock {
            self.request = request
            self.options = options
            self.events = events
        }
    }

    func send(_ message: OutgoingMessage) async throws {
        lock.withLock { sentMessages.append(message) }
    }

    func ping() {
        lock.withLock { pings += 1 }
    }

    func close(code: Int, reason: String) {
        lock.withLock { closes.append((code, reason)) }
        if answersClose {
            emit(.closed(code: code, reason: reason, handshake: nil))
        }
    }

    func emit(_ event: DriverEvent) {
        lock.withLock { events }?(event)
    }

    func open(subprotocol: String? = nil, at date: Date = Date()) {
        emit(.opened(ConnectionHandshake(statusCode: 101, headers: [KeyValuePair(key: "Upgrade", value: "websocket")], subprotocol: subprotocol), openedAt: date))
    }
}

@MainActor
@Suite(.serialized)
struct ConnectionSessionTests {
    private final class DriverBox: @unchecked Sendable {
        let lock = NSLock()
        var drivers: [FakeConnectionDriver] = []
        var last: FakeConnectionDriver? { lock.withLock { drivers.last } }
    }

    private func makeAppState() -> (AppState, UUID, DriverBox) {
        let box = DriverBox()
        let (appState, id, _) = TestAppState.withDraft(url: "wss://example.com/socket", kind: .webSocket, workspaceName: "Sessions", connectionDriver: { _ in
            let driver = FakeConnectionDriver()
            box.lock.withLock { box.drivers.append(driver) }
            return driver
        })
        return (appState, id, box)
    }

    private func driver(_ box: DriverBox) async throws -> FakeConnectionDriver {
        #expect(await eventually { box.last?.isConnecting == true })
        return try #require(box.last)
    }

    @Test func connectsReceivesAndRecordsTheClose() async throws {
        let (appState, id, box) = makeAppState()
        appState.connect(id)
        #expect(appState.connection(for: id)?.state == .connecting)
        let driver = try await driver(box)
        #expect(driver.request?.url?.scheme == "wss")
        #expect(driver.options?.maximumMessageSize == WebSocketConfig.defaultMaximumMessageSize)

        driver.open(subprotocol: "chat")
        #expect(await eventually { appState.isConnected(id) })
        #expect(appState.connection(for: id)?.handshake?.subprotocol == "chat")

        driver.emit(.messages([TranscriptMessage(offset: 0.5, direction: .received, kind: .text, text: "welcome")]))
        #expect(await eventually { appState.connection(for: id)?.receivedCount == 1 })

        driver.emit(.closed(code: 1000, reason: "bye", handshake: nil))
        #expect(await eventually { appState.connection(for: id) == nil })

        let response = try #require(appState.history.first?.response)
        #expect(response.statusCode == 101)
        #expect(response.transcript?.endReason == .serverClosed)
        #expect(response.transcript?.messages.map(\.kind) == [.open, .text, .close])
        #expect(response.transcript?.messages.last?.attribute("reason") == "bye")
        #expect(appState.responses[id]?.id == response.id)
    }

    @Test func sendingResolvesVariablesWhenEachMessageIsSent() async throws {
        let (appState, id, box) = makeAppState()
        appState.workspaces[0].variables = [KeyValuePair(key: "token", value: "one")]
        appState.connect(id)
        let driver = try await driver(box)
        driver.open()
        #expect(await eventually { appState.isConnected(id) })

        let message = SavedMessage(name: "Auth", body: "{{token}}")
        appState.sendMessage(message, on: id)
        appState.workspaces[0].variables = [KeyValuePair(key: "token", value: "two")]
        appState.sendMessage(message, on: id)

        #expect(await eventually { driver.sent.count == 2 })
        #expect(driver.sent == [.text("one"), .text("two")])
        let session = try #require(appState.connection(for: id))
        #expect(session.sentCount == 2)
        #expect(session.transcript.messages.filter { $0.direction == .sent }.compactMap(\.text) == ["one", "two"])
    }

    @Test func disconnectingRecordsItAsTheUsers() async throws {
        let (appState, id, box) = makeAppState()
        appState.connect(id)
        let driver = try await driver(box)
        driver.open()
        #expect(await eventually { appState.isConnected(id) })

        appState.disconnect(id)
        #expect(driver.closeRequests.first?.code == 1000)
        #expect(await eventually { appState.history.count == 1 })
        #expect(appState.history.first?.response?.transcript?.endReason == .disconnected)
    }

    @Test func aHandshakeFailureIsRecordedWithItsStatus() async throws {
        let (appState, id, box) = makeAppState()
        appState.connect(id)
        let driver = try await driver(box)
        driver.emit(.failed("The server refused the WebSocket handshake with status 401", handshake: ConnectionHandshake(statusCode: 401), connection: nil))

        #expect(await eventually { appState.connection(for: id) == nil && appState.history.count == 1 })
        let response = try #require(appState.history.first?.response)
        #expect(response.statusCode == 401)
        #expect(response.transcript?.endReason == .error("The server refused the WebSocket handshake with status 401"))
    }

    @Test func removingTheRequestThroughUndoClosesIt() async throws {
        let box = DriverBox()
        let appState = AppState(
            persistsChanges: false,
            environment: .test(connectionDriver: { _ in
            let driver = FakeConnectionDriver()
            box.lock.withLock { box.drivers.append(driver) }
            return driver
        })
        )
        let workspace = Workspace(name: "Undo")
        appState.workspaces = [workspace]
        let undoManager = UndoManager()
        undoManager.groupsByEvent = false
        let registrar = UndoRegistrar()
        registrar.undoManager = undoManager
        undoManager.beginUndoGrouping()
        let id = appState.createDraft(in: workspace.id, kind: .webSocket, undoWith: registrar)
        undoManager.endUndoGrouping()
        appState.requests[id]?.url = "wss://example.com"

        appState.connect(id)
        let driver = try await driver(box)
        driver.open()
        #expect(await eventually { appState.isConnected(id) })

        undoManager.undo()
        #expect(appState.requests[id] == nil)
        #expect(driver.closeRequests.first?.code == 1001)
        #expect(await eventually { appState.connection(for: id) == nil })
    }

    @Test func pingsRunOnTheirIntervalAndNoteMissingPongs() async throws {
        let (appState, id, box) = makeAppState()
        appState.requests[id]?.webSocket?.pingInterval = 0.05
        appState.connect(id)
        let driver = try await driver(box)
        driver.open()
        #expect(await eventually { appState.isConnected(id) })

        #expect(await eventually { driver.pingCount >= 3 })
        #expect(await eventually {
            appState.connection(for: id)?.transcript.messages.contains { $0.kind == .notice && $0.text?.hasPrefix("No pong") == true } == true
        })

        driver.emit(.pong(roundTrip: 0.012))
        #expect(await eventually { appState.connection(for: id)?.lastPingRoundTrip == 0.012 })
        appState.disconnect(id)
    }

    @Test func theLiveTranscriptIsCapped() async throws {
        let (appState, id, box) = makeAppState()
        appState.connect(id)
        let driver = try await driver(box)
        driver.open()
        #expect(await eventually { appState.isConnected(id) })

        let batch = (0..<(TranscriptLimits.live.maximumMessages + 5)).map {
            TranscriptMessage(offset: Double($0), direction: .received, kind: .text, text: "\($0)")
        }
        driver.emit(.messages(batch))
        #expect(await eventually { appState.connection(for: id)?.receivedCount == batch.count })
        let transcript = try #require(appState.connection(for: id)?.transcript)
        #expect(transcript.messages.count == TranscriptLimits.live.maximumMessages)
        #expect(transcript.droppedCount == 6)
        appState.disconnect(id)
    }

    @Test func quittingClosesAndRecordsEveryConnection() async throws {
        let (appState, id, box) = makeAppState()
        appState.connect(id)
        let driver = try await driver(box)
        driver.answersClose = false
        driver.open()
        #expect(await eventually { appState.isConnected(id) })

        await appState.closeAllConnectionsForTermination(gracePeriod: .milliseconds(50))
        #expect(appState.connections.isEmpty)
        #expect(driver.closeRequests.first?.code == 1001)
        #expect(appState.history.count == 1)
        #expect(appState.history.first?.response?.transcript?.endReason == .disconnected)

        // A close the server answers late records nothing more.
        driver.emit(.closed(code: 1001, reason: "", handshake: nil))
        try await Task.sleep(for: .milliseconds(50))
        #expect(appState.history.count == 1)
    }

    @Test func digestAuthIsRefusedBeforeConnecting() async throws {
        let (appState, id, box) = makeAppState()
        appState.requests[id]?.auth = .custom(.digest(DigestAuth(username: "u", password: "p")))
        appState.connect(id)
        #expect(await eventually { appState.connection(for: id) == nil && appState.history.count == 1 })
        #expect(box.last == nil)
        #expect(appState.history.first?.response?.statusText.contains("Digest") == true)
    }

    @Test func httpRequestsDoNotConnect() {
        let (appState, id, box) = makeAppState()
        appState.requests[id]?.switchKind(to: .http)
        appState.connect(id)
        #expect(appState.connection(for: id) == nil)
        #expect(box.last == nil)
    }
}
