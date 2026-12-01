import Foundation
import Observation

/// A response that is still streaming, shown while its send is in flight. It's shared by every
/// window showing the request, isn't persisted, and goes away when the send finishes.
@Observable
final class LiveStream {
    enum State: Equatable {
        case streaming
        /// The user asked to stop; the send is finishing with what arrived.
        case stopping
    }

    let head: StreamHead
    private(set) var transcript = MessageTranscript()
    private(set) var byteCount: Int64 = 0
    let startedAt: Date
    var state = State.streaming
    /// The id the finished response takes too, so views keyed by it carry their state across.
    let responseId = UUID()
    @ObservationIgnored let control: StreamControl

    init(head: StreamHead, control: StreamControl, startedAt: Date = Date()) {
        self.head = head
        self.control = control
        self.startedAt = startedAt
    }

    func apply(_ update: StreamUpdate) {
        switch update {
        case .head:
            break
        case .messages(let messages):
            transcript.append(contentsOf: messages, limits: .live)
        case .bytes(let count):
            byteCount = count
        }
    }

    /// What the inspector shows while the stream is open: the head and the events so far. The raw
    /// body arrives with the finished response.
    func provisionalResponse(requestId: UUID) -> HTTPResponseModel {
        HTTPResponseModel(
            id: responseId,
            statusCode: head.statusCode,
            statusText: HTTPURLResponse.localizedString(forStatusCode: head.statusCode),
            headers: head.headers,
            timing: ResponseTiming(total: Date().timeIntervalSince(startedAt)),
            size: byteCount,
            mimeType: head.mimeType,
            requestId: requestId,
            timestamp: startedAt,
            transcript: transcript
        )
    }
}
