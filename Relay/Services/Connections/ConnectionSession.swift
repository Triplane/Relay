import Foundation
import Observation

/// One open (or opening) connection: its state, handshake, live transcript and counters. It's
/// owned by `AppState.connections`, keyed by request id, shared by every window, never persisted
/// and never undoable. It goes away when the connection ends, and the connection is then recorded
/// in history like a finished send (`AppState+Connections.swift`).
@Observable
final class ConnectionSession {
    enum State: Equatable {
        /// Pre-connect scripts, the OAuth 2 token or the handshake are under way.
        case connecting
        case open
        /// A close was asked for; waiting for the connection to end.
        case closing
    }

    /// The request as the user wrote it when connecting, which history records.
    let request: HTTPRequestModel
    /// The id the recorded response takes, so views keyed by it carry their state across.
    let responseId = UUID()
    let startedAt: Date
    private(set) var state = State.connecting
    private(set) var handshake: ConnectionHandshake?
    /// When the handshake completed; transcript offsets count from it.
    private(set) var openedAt: Date?
    private(set) var transcript = MessageTranscript()
    private(set) var sentCount = 0
    private(set) var receivedCount = 0
    private(set) var sentBytes: Int64 = 0
    private(set) var receivedBytes: Int64 = 0
    private(set) var lastPingRoundTrip: TimeInterval?
    /// The request's URL, headers, auth or handshake settings have changed since it connected.
    var needsReconnect = false

    /// The transport, once the handshake has been sent.
    @ObservationIgnored var driver: ConnectionDriver?
    /// Pre-connect scripts, the token and the handshake build.
    @ObservationIgnored var preparation: Task<Void, Never>?
    @ObservationIgnored var pinger: Task<Void, Never>?
    /// The values pre-connect scripts set with `pm.variables.set`, used to resolve every message.
    @ObservationIgnored var localVariables: [KeyValuePair] = []
    @ObservationIgnored var scriptReport = ScriptReport()
    /// The handshake as it went out.
    @ObservationIgnored var sentRequest: RequestSnapshot?
    /// What the handshake was built from, to notice edits that need a reconnect.
    @ObservationIgnored let handshakeFingerprint: HandshakeFingerprint
    /// Set when the user disconnected, so the end is recorded as theirs.
    @ObservationIgnored var endedByUser = false
    /// Set when the connection was dropped before it opened: nothing is recorded.
    @ObservationIgnored var isAbandoned = false
    /// Pings sent since the last pong.
    @ObservationIgnored var unansweredPings = 0
    /// Set once the connection has been recorded, so a late driver event can't record it twice.
    @ObservationIgnored var isFinished = false

    init(request: HTTPRequestModel, startedAt: Date = Date()) {
        self.request = request
        self.startedAt = startedAt
        self.handshakeFingerprint = HandshakeFingerprint(request)
    }

    var isOpen: Bool { state == .open }

    /// Seconds since the handshake completed, or since connecting started.
    func elapsed(at date: Date = Date()) -> TimeInterval {
        date.timeIntervalSince(openedAt ?? startedAt)
    }

    // MARK: - Changes

    func didOpen(_ handshake: ConnectionHandshake, at openedAt: Date) {
        self.handshake = handshake
        self.openedAt = openedAt
        state = .open
        var attributes: [TranscriptAttribute] = []
        if let subprotocol = handshake.subprotocol, !subprotocol.isEmpty {
            attributes.append(TranscriptAttribute(name: Attribute.subprotocol, value: subprotocol))
        }
        appendSystem(.open, text: "Connected", attributes: attributes)
    }

    func didStartClosing() {
        if state != .connecting { state = .closing }
    }

    func receive(_ messages: [TranscriptMessage]) {
        for message in messages where message.direction == .received {
            receivedCount += 1
            receivedBytes += Int64(message.byteCount)
        }
        transcript.append(contentsOf: messages, limits: .live)
    }

    /// Records a message just handed to the driver.
    func recordSent(_ message: OutgoingMessage, name: String) {
        var attributes: [TranscriptAttribute] = []
        if !name.isEmpty { attributes.append(TranscriptAttribute(name: Attribute.name, value: name)) }
        let entry: TranscriptMessage = switch message {
        case .text(let text):
            TranscriptMessage(offset: elapsed(), direction: .sent, kind: .text, text: text, attributes: attributes)
        case .binary(let data):
            TranscriptMessage(offset: elapsed(), direction: .sent, kind: .binary, data: data, attributes: attributes)
        }
        sentCount += 1
        sentBytes += Int64(entry.byteCount)
        transcript.append(entry, limits: .live)
    }

    func recordPing() {
        unansweredPings += 1
        transcript.append(TranscriptMessage(offset: elapsed(), direction: .sent, kind: .ping), limits: .live)
    }

    func recordPong(roundTrip: TimeInterval) {
        unansweredPings = 0
        lastPingRoundTrip = roundTrip
        let milliseconds = String(Int((roundTrip * 1000).rounded()))
        transcript.append(
            TranscriptMessage(offset: elapsed(), direction: .received, kind: .pong, attributes: [TranscriptAttribute(name: Attribute.roundTrip, value: milliseconds)]),
            limits: .live
        )
    }

    func appendSystem(_ kind: TranscriptMessage.Kind, text: String, attributes: [TranscriptAttribute] = []) {
        transcript.append(TranscriptMessage(offset: elapsed(), direction: .system, kind: kind, text: text, attributes: attributes), limits: .live)
    }

    /// Empties the live transcript; the cleared messages count as dropped.
    func clearTranscript() {
        transcript.removeAll()
    }

    // MARK: - Responses

    /// What the inspector shows while the connection is open.
    func provisionalResponse(requestId: UUID) -> HTTPResponseModel {
        var response = response(requestId: requestId, transcript: transcript)
        response.timing.total = elapsed()
        return response
    }

    /// The connection as recorded once it has ended.
    func finalResponse(endReason: MessageTranscript.EndReason, closeCode: Int?, closeReason: String?, handshake finalHandshake: ConnectionHandshake?, connection: ConnectionInfo?) -> HTTPResponseModel {
        if let finalHandshake { handshake = finalHandshake }
        var attributes: [TranscriptAttribute] = []
        if let closeCode { attributes.append(TranscriptAttribute(name: Attribute.code, value: String(closeCode))) }
        if let closeReason, !closeReason.isEmpty { attributes.append(TranscriptAttribute(name: Attribute.reason, value: closeReason)) }
        switch endReason {
        case .error(let message):
            appendSystem(.error, text: message, attributes: attributes)
        default:
            if openedAt != nil {
                appendSystem(.close, text: endReason.displayText, attributes: attributes)
            }
        }
        var final = transcript
        final.endReason = endReason
        var response = response(requestId: request.id, transcript: final)
        if handshake == nil, case .error(let message) = endReason {
            response.statusText = message
        }
        if let connection { response.connection = connection }
        return response
    }

    private func response(requestId: UUID, transcript: MessageTranscript) -> HTTPResponseModel {
        var response = HTTPResponseModel(
            id: responseId,
            statusCode: handshake?.statusCode ?? 0,
            statusText: handshake.map { HTTPURLResponse.localizedString(forStatusCode: $0.statusCode) } ?? "",
            headers: handshake?.headers ?? [],
            timing: handshake?.timing ?? ResponseTiming(),
            // Both directions: a connection's traffic is what it sent as much as what it got.
            size: receivedBytes + sentBytes,
            httpVersion: handshake?.httpVersion,
            requestId: requestId,
            timestamp: startedAt,
            transcript: transcript,
            connection: handshake?.connection
        )
        response.requestSnapshot = sentRequest
        if !scriptReport.isEmpty { response.scriptReport = scriptReport }
        return response
    }

    /// Attribute names on connection messages.
    enum Attribute {
        static let code = "code"
        static let reason = "reason"
        static let subprotocol = "subprotocol"
        static let name = "name"
        static let roundTrip = "rtt"
    }
}

/// The parts of a request its handshake is built from. When they change while connected, the
/// connection keeps its old handshake until the user reconnects.
nonisolated struct HandshakeFingerprint: Hashable, Sendable {
    var url: String
    var headers: [KeyValuePair]
    var queryParams: [KeyValuePair]
    var auth: AuthPolicy
    var subprotocols: [String]
    var settings: RequestSettings

    init(_ request: HTTPRequestModel) {
        url = request.url
        headers = request.headers
        queryParams = request.queryParams
        auth = request.auth
        subprotocols = request.webSocket?.subprotocols ?? []
        settings = request.settings
    }
}
