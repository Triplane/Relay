import Foundation

/// Turns a `text/event-stream` body into transcript messages as it arrives, following the WHATWG
/// "event stream interpretation" rules. Chunks may split lines, line endings and UTF-8 sequences
/// anywhere; the output doesn't depend on where they fall.
///
/// Comments are kept as `comment` messages so heartbeats can be seen, though the spec ignores them.
nonisolated struct ServerSentEventParser: Sendable {
    /// Attribute names on event messages.
    enum Field {
        static let event = "event"
        static let id = "id"
        static let retry = "retry"
        /// On an event whose data passed `maximumEventBytes`: the text is cut there.
        static let truncated = "truncated"
    }

    static let defaultMaximumLineBytes = 8 * 1024 * 1024

    let maximumLineBytes: Int
    /// The most data one event keeps, across all its `data:` lines; the rest is dropped and the
    /// event marked `truncated`.
    let maximumEventBytes: Int

    private var lineBuffer: [UInt8] = []
    /// A CR ended the last chunk, so an LF starting the next one belongs to the same line ending.
    private var pendingCR = false
    private var isFirstLine = true
    private var dataBuffer = ""
    private var dataBytes = 0
    private var isDataTruncated = false
    private var hasData = false
    private var eventType = ""
    private var lastEventId = ""
    private var retry: String?
    /// Whether the current event has any fields yet, for reporting an incomplete final event.
    private var hasPendingFields = false
    /// A line went over `maximumLineBytes`; nothing more is parsed.
    private(set) var hasFailed = false

    init(maximumLineBytes: Int = Self.defaultMaximumLineBytes, maximumEventBytes: Int = Self.defaultMaximumLineBytes) {
        self.maximumLineBytes = maximumLineBytes
        self.maximumEventBytes = maximumEventBytes
    }

    private static let cr: UInt8 = 0x0D
    private static let lf: UInt8 = 0x0A

    /// Parses the next chunk of the body. `offset` is the time since the stream opened, stamped on
    /// every message the chunk completes.
    mutating func consume(_ chunk: Data, at offset: TimeInterval) -> [TranscriptMessage] {
        guard !hasFailed, !chunk.isEmpty else { return [] }
        var output: [TranscriptMessage] = []
        chunk.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            let bytes = raw.bindMemory(to: UInt8.self)
            let count = bytes.count
            var index = 0
            if pendingCR {
                pendingCR = false
                if bytes[0] == Self.lf { index = 1 }
            }
            while index < count {
                var end = index
                while end < count, bytes[end] != Self.cr, bytes[end] != Self.lf { end += 1 }
                if end > index {
                    lineBuffer.append(contentsOf: UnsafeBufferPointer(rebasing: bytes[index..<end]))
                    if lineBuffer.count > maximumLineBytes {
                        fail(at: offset, into: &output)
                        return
                    }
                }
                guard end < count else { break }
                processLine(at: offset, into: &output)
                if bytes[end] == Self.cr {
                    if end + 1 < count {
                        if bytes[end + 1] == Self.lf { end += 1 }
                    } else {
                        pendingCR = true
                    }
                }
                index = end + 1
            }
        }
        return output
    }

    /// Ends the stream. An event that wasn't finished with a blank line isn't dispatched, as the
    /// spec requires; it's reported as a notice instead.
    mutating func finish(at offset: TimeInterval) -> [TranscriptMessage] {
        defer {
            lineBuffer.removeAll()
            resetEvent()
            pendingCR = false
        }
        let hasPartialLine = !lineBuffer.isEmpty && lineBuffer.first != 0x3A  // ":" starts a comment
        guard !hasFailed, hasPendingFields || hasPartialLine else { return [] }
        return [TranscriptMessage(
            offset: offset,
            direction: .system,
            kind: .notice,
            text: "Incomplete final event: the stream ended before the blank line that dispatches it, so it was dropped."
        )]
    }

    private mutating func fail(at offset: TimeInterval, into output: inout [TranscriptMessage]) {
        hasFailed = true
        lineBuffer = []
        resetEvent()
        let limit = ByteCountFormatter.string(fromByteCount: Int64(maximumLineBytes), countStyle: .binary)
        output.append(TranscriptMessage(
            offset: offset,
            direction: .system,
            kind: .error,
            text: "A line was longer than \(limit), so events are no longer parsed. The raw body is still recorded."
        ))
    }

    private mutating func processLine(at offset: TimeInterval, into output: inout [TranscriptMessage]) {
        var line = String(decoding: lineBuffer, as: UTF8.self)
        lineBuffer.removeAll(keepingCapacity: true)
        if isFirstLine {
            isFirstLine = false
            if line.hasPrefix("\u{FEFF}") { line.removeFirst() }
        }

        guard !line.isEmpty else {
            dispatch(at: offset, into: &output)
            return
        }

        if line.hasPrefix(":") {
            output.append(TranscriptMessage(offset: offset, kind: .comment, text: Self.value(after: line.dropFirst())))
            return
        }

        let field: Substring
        let value: String
        if let colon = line.firstIndex(of: ":") {
            field = line[..<colon]
            value = Self.value(after: line[line.index(after: colon)...])
        } else {
            field = line[...]
            value = ""
        }

        switch field {
        case "event":
            eventType = value
            hasPendingFields = true
        case "data":
            appendData(value + "\n")
            hasData = true
            hasPendingFields = true
        case "id":
            if !value.contains("\0") { lastEventId = value }
            hasPendingFields = true
        case "retry":
            if !value.isEmpty, value.utf8.allSatisfy({ (0x30...0x39).contains($0) }) {
                retry = value
            }
            hasPendingFields = true
        default:
            break
        }
    }

    /// Adds a data line to the event, up to `maximumEventBytes`.
    private mutating func appendData(_ line: String) {
        guard !isDataTruncated else { return }
        let bytes = line.utf8.count
        if dataBytes + bytes <= maximumEventBytes {
            dataBuffer += line
            dataBytes += bytes
            return
        }
        // Cut at the limit on a character boundary.
        var kept = Substring(line).utf8.prefix(maximumEventBytes - dataBytes)
        while String(kept) == nil, !kept.isEmpty { kept = kept.dropLast() }
        dataBuffer += String(kept) ?? ""
        dataBytes = maximumEventBytes
        isDataTruncated = true
    }

    /// A value with the single space the spec allows after the colon removed.
    private static func value(after rest: Substring) -> String {
        String(rest.hasPrefix(" ") ? rest.dropFirst() : rest)
    }

    private mutating func dispatch(at offset: TimeInterval, into output: inout [TranscriptMessage]) {
        defer { resetEvent() }
        guard hasData else {
            if let retry {
                output.append(TranscriptMessage(
                    offset: offset,
                    kind: .notice,
                    text: "Reconnection time set to \(retry) ms",
                    attributes: [TranscriptAttribute(name: Field.retry, value: retry)]
                ))
            }
            return
        }
        var data = dataBuffer
        if data.hasSuffix("\n") { data.removeLast() }
        var attributes = [TranscriptAttribute(name: Field.event, value: eventType.isEmpty ? "message" : eventType)]
        if !lastEventId.isEmpty { attributes.append(TranscriptAttribute(name: Field.id, value: lastEventId)) }
        if let retry { attributes.append(TranscriptAttribute(name: Field.retry, value: retry)) }
        if isDataTruncated { attributes.append(TranscriptAttribute(name: Field.truncated, value: "true")) }
        output.append(TranscriptMessage(offset: offset, kind: .event, text: data, attributes: attributes))
    }

    /// Clears the event being built. The last event id carries over, as the spec requires.
    private mutating func resetEvent() {
        dataBuffer = ""
        dataBytes = 0
        isDataTruncated = false
        hasData = false
        eventType = ""
        retry = nil
        hasPendingFields = false
    }
}
