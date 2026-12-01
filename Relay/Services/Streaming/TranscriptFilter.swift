import Foundation

/// Which transcript messages the Events and Messages tabs show: by text, by SSE event name or by
/// direction, and whether comments (heartbeats) and pings are included.
nonisolated struct TranscriptFilter: Hashable, Sendable {
    var text = ""
    /// Only events with this name; nil for every message.
    var eventName: String?
    /// Only messages sent, or only those received; nil for both. Relay's own notes always show.
    var direction: TranscriptMessage.Direction?
    var showsComments = false
    var showsPings = false

    var isActive: Bool {
        !text.isEmpty || eventName != nil || direction != nil
    }

    func includes(_ message: TranscriptMessage) -> Bool {
        if message.kind == .comment && !showsComments { return false }
        if (message.kind == .ping || message.kind == .pong) && !showsPings { return false }
        if let eventName, message.eventName != eventName { return false }
        if let direction, message.direction != direction, message.direction != .system { return false }
        let query = text.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return true }
        return [message.text, message.eventName, message.attribute(ServerSentEventParser.Field.id), message.attribute("reason"), message.attribute("name")]
            .contains { $0?.localizedStandardContains(query) == true }
    }

    func apply(to messages: [TranscriptMessage]) -> [TranscriptMessage] {
        let hidesKinds = !showsComments || !showsPings
        guard isActive || hidesKinds else { return messages }
        return messages.filter(includes)
    }

    /// The SSE event names in `messages`, in the order they first appear.
    static func eventNames(in messages: [TranscriptMessage]) -> [String] {
        var seen = Set<String>()
        return messages.compactMap { message in
            guard let name = message.eventName, seen.insert(name).inserted else { return nil }
            return name
        }
    }
}

nonisolated extension TranscriptMessage {
    private struct ExportedLine: Encodable {
        var time: Double
        var direction: String?
        var kind: String
        var event: String?
        var id: String?
        var retry: String?
        var data: String?
        var base64: String?
    }

    /// The message as one line of JSON, for copying as NDJSON. Direction is left out for received
    /// messages, which is all of them for SSE.
    var ndjsonLine: String {
        let line = ExportedLine(
            time: (offset * 1000).rounded() / 1000,
            direction: direction == .received ? nil : direction.rawValue,
            kind: kind.rawValue,
            event: eventName,
            id: attribute(ServerSentEventParser.Field.id),
            retry: attribute(ServerSentEventParser.Field.retry),
            data: isBase64Text ? nil : text,
            base64: payloadData?.base64EncodedString()
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        return (try? encoder.encode(line)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }

    /// The time since the stream opened, as `+1.234 s`.
    var formattedOffset: String {
        String(format: "+%.3f s", offset)
    }

    /// The text pretty-printed when it's JSON, otherwise nil.
    var prettyPrintedJSON: String? {
        text.flatMap(JSONFormatter.format)
    }
}

nonisolated extension MessageTranscript {
    /// Every message as NDJSON.
    func ndjson(_ messages: [TranscriptMessage]? = nil) -> String {
        (messages ?? self.messages).map(\.ndjsonLine).joined(separator: "\n")
    }
}
