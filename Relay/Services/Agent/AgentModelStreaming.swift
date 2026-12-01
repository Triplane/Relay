import Foundation

/// What every model client shares: reading a streamed reply through an assembler, deciding whether
/// and when to retry, and the URLSession transport. Pure apart from the transport.
nonisolated enum AgentModelStreaming {
    typealias Transport = @Sendable (URLRequest) async throws -> (AsyncThrowingStream<Data, Error>, HTTPURLResponse)

    static let maximumRetries = 3
    /// A longer wait than this is reported rather than sat through.
    static let maximumRetryDelay: TimeInterval = 30
    /// How often displayed text updates. Deltas between flushes are joined.
    static let flushInterval: Duration = .milliseconds(50)
    static let maximumErrorBodyBytes = 64 * 1024
    static let maximumPlainBodyBytes = 16 * 1024 * 1024

    // MARK: - Reading

    /// Reads a reply to its end, returning the assembler that holds it.
    static func read<Assembler: AgentReplyAssembling>(
        _ stream: AsyncThrowingStream<Data, Error>,
        response: HTTPURLResponse,
        assembler initial: Assembler,
        onDelta: @escaping @Sendable (AgentModelDelta) async -> Void
    ) async throws -> Assembler {
        var assembler = initial

        let isEventStream = response.mimeType?.lowercased() == "text/event-stream"
            || response.value(forHTTPHeaderField: "Content-Type")?.lowercased().contains("event-stream") == true
        guard isEventStream else {
            // A server that ignored `stream`: one JSON completion.
            let data = try await collect(stream, limit: maximumPlainBodyBytes)
            for delta in try assembler.consume(String(decoding: data, as: UTF8.self)) { await onDelta(delta) }
            if !assembler.hasFinished {
                throw (String(data: data, encoding: .utf8)?.isEmpty ?? true) ? AgentModelError.truncated : AgentModelError.unreadable
            }
            return assembler
        }

        var parser = ServerSentEventParser()
        var pending = PendingDeltas()
        let clock = ContinuousClock()
        var lastFlush = clock.now

        func consume(_ messages: [TranscriptMessage]) async throws {
            for message in messages where message.kind == .event {
                pending.append(try assembler.consume(message.text ?? ""))
                guard !assembler.isDone else { return }
            }
            // A search can run for seconds with nothing after it, so its row can't wait for more.
            if pending.hasWebSearch || clock.now - lastFlush >= flushInterval {
                for delta in pending.drain() { await onDelta(delta) }
                lastFlush = clock.now
            }
        }

        do {
            for try await chunk in stream {
                try await consume(parser.consume(chunk, at: 0))
                if parser.hasFailed { throw AgentModelError.unreadable }
                if assembler.isDone { break }
            }
            if !assembler.isDone {
                try await consume(parser.finish(at: 0))
            }
        } catch {
            // What had arrived still reaches the screen.
            for delta in pending.drain() { await onDelta(delta) }
            throw error
        }
        for delta in pending.drain() { await onDelta(delta) }
        return assembler
    }

    static func collect(_ stream: AsyncThrowingStream<Data, Error>, limit: Int) async throws -> Data {
        var data = Data()
        for try await chunk in stream {
            data.append(chunk.prefix(max(limit - data.count, 0)))
            if data.count >= limit { break }
        }
        return data
    }

    // MARK: - Errors and retries

    /// `error.code`, or `error.type` as Anthropic and some others send it.
    static func errorCode(_ data: Data) -> String? {
        guard let error = (try? JSONValue.decode(data))?.objectValue?["error"]?.objectValue else { return nil }
        return error["code"]?.stringValue ?? error["type"]?.stringValue
    }

    /// 529 is Anthropic's "overloaded".
    static func isRetryable(_ status: Int) -> Bool {
        [408, 425, 429, 500, 502, 503, 504, 529].contains(status)
    }

    /// Errors another try can't fix, even on a status that's usually worth retrying.
    static func isFinal(_ error: AgentModelError) -> Bool {
        switch error {
        case .quotaExceeded, .contextExceeded, .toolsUnsupported, .webSearchUnsupported: true
        default: false
        }
    }

    /// The server's own wait if it gave one, otherwise 1, 2 then 4 seconds with some jitter.
    static func retryDelay(for response: HTTPURLResponse, attempt: Int) -> TimeInterval {
        if let milliseconds = response.value(forHTTPHeaderField: "retry-after-ms").flatMap(Double.init) {
            return milliseconds / 1000
        }
        if let seconds = response.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init) {
            return seconds
        }
        return pow(2, Double(attempt)) + Double.random(in: 0...0.25)
    }

    // MARK: - Transport

    /// Through `ProxiedTransport`, like model listing, a line at a time so text appears as it's
    /// written.
    static let urlSessionTransport: Transport = { request in
        try await ProxiedTransport.standard.lines(for: request) { failure in
            switch failure {
            case .misconfigured(let message), .unreachable(let message): AgentModelError.unreachable(message)
            case .unreadable: AgentModelError.unreadable
            }
        }
    }
}

/// Deltas waiting to be shown, with neighbouring ones of a kind joined.
private nonisolated struct PendingDeltas {
    private var deltas: [AgentModelDelta] = []

    var hasWebSearch: Bool {
        deltas.contains { if case .webSearch = $0 { true } else { false } }
    }

    mutating func append(_ new: [AgentModelDelta]) {
        for delta in new {
            switch (deltas.last, delta) {
            case (.text(let head)?, .text(let tail)):
                deltas[deltas.count - 1] = .text(head + tail)
            case (.reasoning(let head)?, .reasoning(let tail)):
                deltas[deltas.count - 1] = .reasoning(head + tail)
            default:
                deltas.append(delta)
            }
        }
    }

    mutating func drain() -> [AgentModelDelta] {
        defer { deltas = [] }
        return deltas
    }
}
