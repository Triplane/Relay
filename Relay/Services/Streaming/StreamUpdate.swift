import Foundation

/// The status line and headers of a response that has started streaming.
nonisolated struct StreamHead: Sendable, Hashable {
    var statusCode: Int
    var headers: [KeyValuePair]
    var mimeType: String?
}

/// What a send reports while its response streams, before it returns. Updates arrive in order on
/// a background queue; messages are batched, about 30 times a second at most.
nonisolated enum StreamUpdate: Sendable {
    /// The response is an event stream. Sent once, before any messages.
    case head(StreamHead)
    case messages([TranscriptMessage])
    /// Bytes received so far, including any past the raw body's cap.
    case bytes(Int64)
}

/// Lets the user stop a streaming response and keep what has arrived. The send then returns the
/// response as if the server had closed it, with `endReason` `.stoppedByUser`.
nonisolated final class StreamControl: @unchecked Sendable {
    private let lock = NSLock()
    private var stopRequested = false
    private var stopHandler: (() -> Void)?

    init() {}

    var isStopRequested: Bool {
        lock.withLock { stopRequested }
    }

    func stop() {
        let handler = lock.withLock {
            stopRequested = true
            return stopHandler
        }
        handler?()
    }

    /// Sets what `stop()` does for the task currently loading. If a stop was already requested,
    /// the handler runs straight away.
    func onStop(_ handler: @escaping @Sendable () -> Void) {
        let alreadyStopped = lock.withLock {
            stopHandler = handler
            return stopRequested
        }
        if alreadyStopped { handler() }
    }
}
