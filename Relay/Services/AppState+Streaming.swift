import Foundation

extension AppState {
    /// Whether a request's response is streaming right now.
    func isStreaming(_ requestId: UUID) -> Bool {
        liveStreams[requestId] != nil
    }

    /// Ends a streaming response and keeps what arrived: post-response scripts run and the response
    /// is recorded as if the server had closed it. Before a stream has opened this is a cancel.
    func stopStream(_ requestId: UUID) {
        guard let live = liveStreams[requestId] else {
            cancelRequest(requestId)
            return
        }
        live.state = .stopping
        live.control.stop()
    }

    /// Applies a send's stream update. The caller has checked that the send is still current.
    func applyStreamUpdate(_ update: StreamUpdate, for requestId: UUID, control: StreamControl) {
        if case .head(let head) = update {
            liveStreams[requestId] = LiveStream(head: head, control: control)
            noteStreamOpened(requestId)
            return
        }
        liveStreams[requestId]?.apply(update)
    }
}
