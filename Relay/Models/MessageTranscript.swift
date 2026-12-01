import Foundation

/// A named value on a transcript message: an SSE event's `event`, `id` and `retry`, a WebSocket
/// close code, and so on.
nonisolated struct TranscriptAttribute: Codable, Hashable, Sendable {
    var name: String
    var value: String
}

/// One message in a streamed response or a connection: an SSE event or comment, a WebSocket frame,
/// or a note Relay adds about the stream itself.
nonisolated struct TranscriptMessage: Identifiable, Hashable, Sendable {
    enum Direction: String, Codable, Sendable {
        case received, sent, system
    }

    enum Kind: String, Codable, Sendable {
        /// WebSocket frames and generic chunks.
        case text, binary
        /// Server-sent events.
        case event, comment
        case ping, pong, open, close, error, notice
    }

    var id: UUID
    /// Seconds since the stream or connection opened.
    var offset: TimeInterval
    var direction: Direction
    var kind: Kind
    var text: String?
    var data: Data?
    /// Protocol details: SSE `event` / `id` / `retry`, WebSocket close code and reason, …
    var attributes: [TranscriptAttribute]

    init(
        id: UUID = UUID(),
        offset: TimeInterval,
        direction: Direction = .received,
        kind: Kind,
        text: String? = nil,
        data: Data? = nil,
        attributes: [TranscriptAttribute] = []
    ) {
        self.id = id
        self.offset = offset
        self.direction = direction
        self.kind = kind
        self.text = text
        self.data = data
        self.attributes = attributes
    }

    func attribute(_ name: String) -> String? {
        attributes.first { $0.name == name }?.value
    }

    /// The SSE event name, which defaults to `message`.
    var eventName: String? {
        kind == .event ? (attribute(ServerSentEventParser.Field.event) ?? "message") : nil
    }

    /// The payload's size in bytes. A binary payload stored as base64 text counts its bytes.
    var byteCount: Int {
        if data == nil, isBase64Text, let text {
            return Self.decodedLength(ofBase64: text)
        }
        return (text?.utf8.count ?? 0) + (data?.count ?? 0)
    }

    /// The attribute marking a binary payload kept as base64 `text`, as history stores it.
    static let encodingAttribute = "encoding"
    static let base64Encoding = "base64"

    /// Whether `text` holds a binary payload as base64 (`storingBinaryAsText()`).
    var isBase64Text: Bool {
        attribute(Self.encodingAttribute) == Self.base64Encoding
    }

    /// The binary payload, whether it's held as data or, in history, as base64 text.
    var payloadData: Data? {
        if let data { return data }
        guard isBase64Text, let text else { return nil }
        return Data(base64Encoded: text)
    }

    /// The same message with a binary payload moved into `text` as base64, so everything that
    /// transforms texts (sealing history) covers it too.
    func storingBinaryAsText() -> TranscriptMessage {
        guard let data else { return self }
        var message = self
        message.data = nil
        message.text = data.base64EncodedString()
        message.attributes.removeAll { $0.name == Self.encodingAttribute }
        message.attributes.append(TranscriptAttribute(name: Self.encodingAttribute, value: Self.base64Encoding))
        return message
    }

    private static func decodedLength(ofBase64 text: String) -> Int {
        let count = text.utf8.count
        let padding = text.utf8.reversed().prefix(2).prefix { $0 == UInt8(ascii: "=") }.count
        return max(0, count / 4 * 3 - padding)
    }

    /// What the message carries, counting attributes, for enforcing caps.
    var storageBytes: Int {
        attributes.reduce(byteCount) { $0 + $1.name.utf8.count + $1.value.utf8.count }
    }
}

nonisolated extension TranscriptMessage: Codable {
    // Unknown kinds and directions decode as notices from Relay, so a transcript written by
    // another build never stops history from loading.

    private enum CodingKeys: String, CodingKey {
        case id, offset, direction, kind, text, data, attributes
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? container.decode(UUID.self, forKey: .id)) ?? UUID()
        offset = (try? container.decode(TimeInterval.self, forKey: .offset)) ?? 0
        direction = (try? container.decodeIfPresent(String.self, forKey: .direction)).flatMap(Direction.init(rawValue:)) ?? .system
        kind = (try? container.decodeIfPresent(String.self, forKey: .kind)).flatMap(Kind.init(rawValue:)) ?? .notice
        text = try? container.decodeIfPresent(String.self, forKey: .text)
        data = try? container.decodeIfPresent(Data.self, forKey: .data)
        attributes = (try? container.decodeIfPresent([TranscriptAttribute].self, forKey: .attributes)) ?? []
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(offset, forKey: .offset)
        try container.encode(direction, forKey: .direction)
        try container.encode(kind, forKey: .kind)
        try container.encodeIfPresent(text, forKey: .text)
        try container.encodeIfPresent(data, forKey: .data)
        if !attributes.isEmpty { try container.encode(attributes, forKey: .attributes) }
    }
}

/// How many messages, and how many bytes of them, a transcript keeps before dropping the oldest.
nonisolated struct TranscriptLimits: Hashable, Sendable {
    var maximumMessages: Int
    var maximumBytes: Int

    /// While a stream or connection is open.
    static let live = TranscriptLimits(maximumMessages: 10_000, maximumBytes: 64 * 1024 * 1024)
    /// In a history entry.
    static let history = TranscriptLimits(maximumMessages: 2_000, maximumBytes: 8 * 1024 * 1024)

    /// The raw body kept while a response streams. Bytes past it are still parsed into events.
    static let maximumStreamedBodyBytes = 64 * 1024 * 1024
}

/// The messages of a streamed response or a connection, oldest first.
nonisolated struct MessageTranscript: Hashable, Sendable {
    /// Why a stream or connection ended.
    enum EndReason: Hashable, Sendable {
        case serverClosed
        case stoppedByUser
        /// The user closed a connection.
        case disconnected
        case idleTimeout
        case capReached
        case error(String)

        var displayText: String {
            switch self {
            case .serverClosed: "Closed by server"
            case .stoppedByUser: "Stopped"
            case .disconnected: "Disconnected"
            case .idleTimeout: "Idle timeout"
            case .capReached: "Size limit reached"
            case .error(let message): message
            }
        }
    }

    private(set) var messages: [TranscriptMessage]
    /// Messages dropped at the front because the transcript hit its cap.
    private(set) var droppedCount: Int
    var endReason: EndReason?
    /// The `storageBytes` of `messages`, kept as they change.
    private(set) var storageBytes: Int

    init(messages: [TranscriptMessage] = [], droppedCount: Int = 0, endReason: EndReason? = nil) {
        self.messages = messages
        self.droppedCount = droppedCount
        self.endReason = endReason
        self.storageBytes = messages.reduce(0) { $0 + $1.storageBytes }
    }

    var isEmpty: Bool { messages.isEmpty }

    var eventCount: Int { messages.count(where: { $0.kind == .event }) }

    /// The text and binary messages sent and received, leaving out pings, pongs and Relay's notes.
    var messageCount: Int { messages.count(where: { $0.kind == .text || $0.kind == .binary }) }

    /// Removes every message, counting them as dropped.
    mutating func removeAll() {
        droppedCount += messages.count
        messages.removeAll()
        storageBytes = 0
    }

    /// The transcript with binary payloads kept as base64 text (`TranscriptMessage.storingBinaryAsText()`),
    /// as history stores it.
    func storingBinaryAsText() -> MessageTranscript {
        guard messages.contains(where: { $0.data != nil }) else { return self }
        var copy = self
        copy.messages = messages.map { $0.storingBinaryAsText() }
        copy.storageBytes = copy.messages.reduce(0) { $0 + $1.storageBytes }
        return copy
    }

    /// Appends messages, then drops the oldest until the transcript fits `limits`. The newest
    /// message is always kept.
    mutating func append(contentsOf newMessages: [TranscriptMessage], limits: TranscriptLimits) {
        guard !newMessages.isEmpty else { return }
        messages.append(contentsOf: newMessages)
        storageBytes += newMessages.reduce(0) { $0 + $1.storageBytes }
        enforce(limits)
    }

    mutating func append(_ message: TranscriptMessage, limits: TranscriptLimits) {
        append(contentsOf: [message], limits: limits)
    }

    /// The transcript cut down to `limits`, keeping the newest messages.
    func trimmed(to limits: TranscriptLimits) -> MessageTranscript {
        var copy = self
        copy.enforce(limits)
        return copy
    }

    private mutating func enforce(_ limits: TranscriptLimits) {
        var drop = max(0, messages.count - limits.maximumMessages)
        var bytes = storageBytes
        for index in 0..<drop { bytes -= messages[index].storageBytes }
        while bytes > limits.maximumBytes, drop < messages.count - 1 {
            bytes -= messages[drop].storageBytes
            drop += 1
        }
        guard drop > 0 else { return }
        messages.removeFirst(drop)
        droppedCount += drop
        storageBytes = bytes
    }

    /// The same transcript with every text and attribute value transformed, for sealing history.
    /// Attribute names are protocol vocabulary and stay as they are.
    func mapTexts(_ transform: (String) -> String) -> MessageTranscript {
        var copy = self
        copy.messages = messages.map { message in
            var message = message
            message.text = message.text.map(transform)
            message.attributes = message.attributes.map { TranscriptAttribute(name: $0.name, value: transform($0.value)) }
            return message
        }
        if case .error(let message) = endReason {
            copy.endReason = .error(transform(message))
        }
        copy.storageBytes = copy.messages.reduce(0) { $0 + $1.storageBytes }
        return copy
    }
}

nonisolated extension MessageTranscript: Codable {
    // Decodes leniently, like `ScriptReport`, so a transcript from another build never stops
    // history from loading. An end reason this build doesn't know decodes as nil.

    private enum CodingKeys: String, CodingKey {
        case messages, droppedCount, endReason, endMessage
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let messages = (try? container.decodeIfPresent([TranscriptMessage].self, forKey: .messages)) ?? []
        let droppedCount = (try? container.decodeIfPresent(Int.self, forKey: .droppedCount)) ?? 0
        let reason = (try? container.decodeIfPresent(String.self, forKey: .endReason)) ?? nil
        let endReason: EndReason? = switch reason {
        case "serverClosed": .serverClosed
        case "stoppedByUser": .stoppedByUser
        case "disconnected": .disconnected
        case "idleTimeout": .idleTimeout
        case "capReached": .capReached
        case "error": .error((try? container.decodeIfPresent(String.self, forKey: .endMessage)) ?? "Error")
        default: nil
        }
        self.init(messages: messages, droppedCount: droppedCount, endReason: endReason)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(messages, forKey: .messages)
        if droppedCount > 0 { try container.encode(droppedCount, forKey: .droppedCount) }
        switch endReason {
        case nil: break
        case .serverClosed: try container.encode("serverClosed", forKey: .endReason)
        case .stoppedByUser: try container.encode("stoppedByUser", forKey: .endReason)
        case .disconnected: try container.encode("disconnected", forKey: .endReason)
        case .idleTimeout: try container.encode("idleTimeout", forKey: .endReason)
        case .capReached: try container.encode("capReached", forKey: .endReason)
        case .error(let message):
            try container.encode("error", forKey: .endReason)
            try container.encode(message, forKey: .endMessage)
        }
    }
}
