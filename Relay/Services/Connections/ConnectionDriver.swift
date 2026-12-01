import Foundation

/// The response to a connection's opening handshake: for a WebSocket, the `101 Switching
/// Protocols` and its headers, or the status a server refused it with.
nonisolated struct ConnectionHandshake: Hashable, Sendable {
    var statusCode: Int
    var headers: [KeyValuePair]
    /// The subprotocol the server chose, if any.
    var subprotocol: String?
    var timing: ResponseTiming
    var httpVersion: String?
    var connection: ConnectionInfo?
    /// Cookies the handshake response set, for the workspace's jar.
    var setCookies: [StoredCookie]

    init(
        statusCode: Int,
        headers: [KeyValuePair] = [],
        subprotocol: String? = nil,
        timing: ResponseTiming = ResponseTiming(),
        httpVersion: String? = nil,
        connection: ConnectionInfo? = nil,
        setCookies: [StoredCookie] = []
    ) {
        self.statusCode = statusCode
        self.headers = headers
        self.subprotocol = subprotocol
        self.timing = timing
        self.httpVersion = httpVersion
        self.connection = connection
        self.setCookies = setCookies
    }
}

/// What a driver reports about its connection, in order, on a background queue.
nonisolated enum DriverEvent: Sendable {
    /// The handshake succeeded. `openedAt` is the time transcript offsets count from, for messages
    /// sent and received alike.
    case opened(ConnectionHandshake, openedAt: Date)
    /// Messages received, batched about 30 times a second at most.
    case messages([TranscriptMessage])
    /// A ping's pong came back after `roundTrip` seconds.
    case pong(roundTrip: TimeInterval)
    /// The connection closed, by either side, with the close frame's code and reason. `handshake`
    /// has the final timing once the task's metrics are in. Always the last event.
    case closed(code: Int?, reason: String?, handshake: ConnectionHandshake?)
    /// The connection failed, before or after it opened. `handshake` holds what a refused
    /// handshake's response said, when URLSession exposes it. Always the last event.
    case failed(String, handshake: ConnectionHandshake?, connection: ConnectionInfo?)
}

/// A message to send over a connection.
nonisolated enum OutgoingMessage: Hashable, Sendable {
    case text(String)
    case binary(Data)
}

/// How a driver opens its connection.
nonisolated struct ConnectionOptions: Sendable {
    var transport: TransportOptions
    var ntlm: NTLMAuth?
    var maximumMessageSize: Int
    /// How long the handshake may take.
    var handshakeTimeout: TimeInterval
}

/// One connection's transport: a WebSocket today, later Socket.IO or MQTT on top of one. A
/// driver is used for a single connection; `ConnectionSession` turns its events into state.
nonisolated protocol ConnectionDriver: AnyObject, Sendable {
    /// Opens the connection with `request` as the handshake. `events` gets every `DriverEvent`,
    /// in order, ending with `.closed` or `.failed`.
    func connect(_ request: URLRequest, options: ConnectionOptions, events: @escaping @Sendable (DriverEvent) -> Void)
    func send(_ message: OutgoingMessage) async throws
    /// Sends a ping; its pong arrives as `.pong`.
    func ping()
    /// Closes the connection with a close frame, or abandons it if it hasn't opened yet.
    func close(code: Int, reason: String)
}

/// Makes the driver for each new connection; tests answer with a fake.
typealias ConnectionDriverFactory = @Sendable (HTTPRequestModel.Kind) -> ConnectionDriver
