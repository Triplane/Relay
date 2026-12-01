import Foundation

/// What makes a request a connection rather than a send-and-wait HTTP request: one that opens,
/// exchanges messages in both directions and is closed later. Nil on `HTTPRequestModel` for HTTP.
///
/// Written as `{"<type>":{…}}`, like `AuthConfig`. A type this build doesn't know decodes as
/// `.unsupported`, is written back as it was, and never connects.
nonisolated enum ConnectionConfig: Hashable, Sendable {
    case webSocket(WebSocketConfig)
    case unsupported(UnsupportedConnection)

    var webSocket: WebSocketConfig? {
        if case .webSocket(let config) = self { config } else { nil }
    }
}

/// A connection type written by a newer Relay, kept as it was.
nonisolated struct UnsupportedConnection: Hashable, Sendable {
    var type: String
    var payload: JSONValue
}

/// A WebSocket request's own settings and saved messages. Its URL, headers, query parameters,
/// auth, scripts and request settings are the request's, and apply to the opening handshake.
nonisolated struct WebSocketConfig: Hashable, Sendable {
    /// URLSessionWebSocketTask's own default (1 MiB) is too small for many APIs.
    static let defaultMaximumMessageSize = 16 * 1024 * 1024

    /// Sent as `Sec-WebSocket-Protocol`, in order. May hold `{{tokens}}`.
    var subprotocols: [String]
    var messages: [SavedMessage]
    /// The message the composer shows.
    var selectedMessageId: UUID?
    /// Seconds between automatic pings; nil turns them off.
    var pingInterval: TimeInterval?
    /// The largest message the connection accepts, in bytes.
    var maximumMessageSize: Int

    init(
        subprotocols: [String] = [],
        messages: [SavedMessage] = [],
        selectedMessageId: UUID? = nil,
        pingInterval: TimeInterval? = nil,
        maximumMessageSize: Int = WebSocketConfig.defaultMaximumMessageSize
    ) {
        self.subprotocols = subprotocols
        self.messages = messages
        self.selectedMessageId = selectedMessageId
        self.pingInterval = pingInterval
        self.maximumMessageSize = maximumMessageSize
    }

    /// Whether any handshake or connection setting differs from a new request's.
    var hasCustomSettings: Bool {
        !subprotocols.isEmpty || pingInterval != nil || maximumMessageSize != Self.defaultMaximumMessageSize
    }

    /// The selected message, or the first.
    var selectedMessage: SavedMessage? {
        messages.first { $0.id == selectedMessageId } ?? messages.first
    }

    /// The config a new WebSocket request starts with: one empty JSON message to type into.
    static func starter() -> WebSocketConfig {
        let message = SavedMessage(name: "Message 1", format: .json)
        return WebSocketConfig(messages: [message], selectedMessageId: message.id)
    }
}

/// A message saved on a WebSocket request, sent on demand from the composer.
nonisolated struct SavedMessage: Codable, Identifiable, Hashable, Sendable {
    enum Format: String, Codable, CaseIterable, Sendable {
        case text, json, binary

        var displayName: String {
            switch self {
            case .text: "Text"
            case .json: "JSON"
            case .binary: "Binary"
            }
        }
    }

    var id: UUID
    var name: String
    var format: Format
    /// Text for text and JSON, which may hold `{{tokens}}`; base64 for binary.
    var body: String

    init(id: UUID = UUID(), name: String = "", format: Format = .text, body: String = "") {
        self.id = id
        self.name = name
        self.format = format
        self.body = body
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, format, body
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? container.decode(UUID.self, forKey: .id)) ?? UUID()
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        // A format added by a newer build reads as text, which sends the same characters.
        format = (try? container.decodeIfPresent(String.self, forKey: .format)).flatMap(Format.init(rawValue:)) ?? .text
        body = try container.decodeIfPresent(String.self, forKey: .body) ?? ""
    }

    /// The bytes a binary message carries, or nil when its body isn't valid base64.
    var binaryData: Data? {
        Data(base64Encoded: body.filter { !$0.isWhitespace })
    }
}

// MARK: - Coding

nonisolated extension ConnectionConfig: Codable {
    private static let webSocketKey = "webSocket"

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: AuthCodingKey.self)
        guard container.allKeys.count == 1, let key = container.allKeys.first else {
            throw DecodingError.dataCorrupted(DecodingError.Context(
                codingPath: decoder.codingPath,
                debugDescription: "A connection config holds exactly one type"
            ))
        }
        switch key.stringValue {
        case Self.webSocketKey:
            self = .webSocket(try container.decode(WebSocketConfig.self, forKey: key))
        default:
            self = .unsupported(UnsupportedConnection(type: key.stringValue, payload: try container.decode(JSONValue.self, forKey: key)))
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: AuthCodingKey.self)
        switch self {
        case .webSocket(let config):
            try container.encode(config, forKey: AuthCodingKey(Self.webSocketKey))
        case .unsupported(let connection):
            try container.encode(connection.payload, forKey: AuthCodingKey(connection.type))
        }
    }
}

nonisolated extension WebSocketConfig: Codable {
    // Every field has a default, so fields can be added without breaking files written before them.

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: AuthCodingKey.self)
        subprotocols = try container.value("subprotocols", default: [])
        messages = (try? container.decodeIfPresent([SavedMessage].self, forKey: "messages")) ?? []
        selectedMessageId = try? container.decodeIfPresent(UUID.self, forKey: "selectedMessageId")
        pingInterval = try container.decodeIfPresent(TimeInterval.self, forKey: "pingInterval")
        let size = try container.value("maximumMessageSize", default: Self.defaultMaximumMessageSize)
        maximumMessageSize = size > 0 ? size : Self.defaultMaximumMessageSize
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: AuthCodingKey.self)
        if !subprotocols.isEmpty { try container.encode(subprotocols, forKey: "subprotocols") }
        try container.encode(messages, forKey: "messages")
        try container.encodeIfPresent(selectedMessageId, forKey: "selectedMessageId")
        try container.encodeIfPresent(pingInterval, forKey: "pingInterval")
        try container.encode(maximumMessageSize, forKey: "maximumMessageSize")
    }
}
