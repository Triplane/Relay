import Foundation

/// A WebSocket connection on `URLSessionWebSocketTask`, so it shares the proxy, certificate trust,
/// client certificates and NTLM handling of HTTP sends (`TransportOptions`, `TransportRecorder`).
///
/// URLSession's request timeout would end a socket that goes quiet, so the session's timeouts are
/// effectively off and a watchdog enforces the handshake timeout instead. Received messages are
/// batched about 30 times a second; every event goes out in order on `delivery`. Delegate
/// callbacks, the receive loop, the watchdog and the caller arrive on different queues, so state
/// is behind `lock`.
nonisolated final class WebSocketDriver: NSObject, ConnectionDriver, URLSessionWebSocketDelegate, @unchecked Sendable {
    private static let flushInterval: TimeInterval = 1.0 / 30
    /// How long a close may wait for the server's close frame before the connection is let go.
    static let closeGracePeriod: TimeInterval = 2
    /// Long enough never to end an open socket; URLSession has no "off".
    private static let unlimitedTimeout: TimeInterval = 60 * 60 * 24 * 365

    private let lock = NSLock()
    private let delivery = DispatchQueue(label: "Relay.WebSocketDriver.delivery", qos: .userInitiated)
    private let timers = DispatchQueue(label: "Relay.WebSocketDriver.timers", qos: .utility)

    private var session: URLSession?
    private var task: URLSessionWebSocketTask?
    private var recorder: TransportRecorder?
    private var events: (@Sendable (DriverEvent) -> Void)?
    private var startedAt = Date()
    private var openedAt: Date?
    private var handshake: ConnectionHandshake?
    /// Set once `.closed` or `.failed` has gone out; nothing follows it.
    private var finished = false
    /// The close frame received, or the one sent when we closed first.
    private var closeCode: Int?
    private var closeReason: String?
    private var closedByUs = false
    private var watchdog: DispatchSourceTimer?
    private var pending: [TranscriptMessage] = []
    private var flushScheduled = false

    func connect(_ request: URLRequest, options: ConnectionOptions, events: @escaping @Sendable (DriverEvent) -> Void) {
        lock.withLock {
            self.events = events
            startedAt = Date()
        }
        if case .misconfigured(let message) = options.transport.proxy {
            finish(.failed(message, handshake: nil, connection: nil))
            return
        }
        do {
            try options.transport.checkClientCertificate(for: request.url.map { RequestEncoding.replacingScheme(of: $0, webSocket: false) })
        } catch {
            finish(.failed(error.localizedDescription, handshake: nil, connection: nil))
            return
        }

        let recorder = TransportRecorder(
            challenges: options.transport.challengeResponder(ntlm: options.ntlm),
            proxy: options.transport.proxy.displayName
        )
        // The handshake carries the jar's cookies itself (`NetworkService.buildHandshake`), and
        // `Set-Cookie` is read from its response (URLSession keeps no cookies for a WebSocket
        // task), so the session's own store stays out of it.
        let configuration = NetworkService.shared.sessionConfiguration(transport: options.transport, cookies: [], captureCookies: false, for: nil)
        configuration.timeoutIntervalForRequest = Self.unlimitedTimeout
        configuration.timeoutIntervalForResource = Self.unlimitedTimeout
        var request = request
        request.timeoutInterval = Self.unlimitedTimeout

        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        let task = session.webSocketTask(with: request)
        task.maximumMessageSize = options.maximumMessageSize
        lock.withLock {
            self.session = session
            self.task = task
            self.recorder = recorder
        }
        startWatchdog(after: options.handshakeTimeout)
        task.resume()
    }

    func send(_ message: OutgoingMessage) async throws {
        guard let task = lock.withLock({ finished ? nil : task }) else {
            throw URLError(.networkConnectionLost)
        }
        switch message {
        case .text(let text): try await task.send(.string(text))
        case .binary(let data): try await task.send(.data(data))
        }
    }

    func ping() {
        guard let task = lock.withLock({ finished || openedAt == nil ? nil : task }) else { return }
        let sentAt = CFAbsoluteTimeGetCurrent()
        task.sendPing { [weak self] error in
            guard error == nil, let self else { return }
            let roundTrip = CFAbsoluteTimeGetCurrent() - sentAt
            self.deliver(.pong(roundTrip: roundTrip))
        }
    }

    func close(code: Int, reason: String) {
        let (task, opened) = lock.withLock { () -> (URLSessionWebSocketTask?, Bool) in
            guard !finished, !closedByUs else { return (nil, true) }
            closedByUs = true
            closeCode = code
            closeReason = reason.isEmpty ? nil : reason
            return (self.task, openedAt != nil)
        }
        guard let task else { return }
        guard opened else {
            // Nothing to close politely before the handshake completes.
            task.cancel()
            finish(.closed(code: nil, reason: nil, handshake: nil))
            return
        }
        let closeCode = URLSessionWebSocketTask.CloseCode(rawValue: code) ?? .normalClosure
        task.cancel(with: closeCode, reason: reason.isEmpty ? nil : Data(reason.utf8))
        // Some servers never answer the close frame; don't keep the connection waiting on them.
        timers.asyncAfter(deadline: .now() + Self.closeGracePeriod) { [weak self] in
            self?.finishClosed()
        }
    }

    // MARK: - Receiving

    private func receiveNext() {
        guard let task = lock.withLock({ finished ? nil : task }) else { return }
        task.receive { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let message):
                self.enqueue(self.transcriptMessage(for: message))
                self.receiveNext()
            case .failure:
                // The close, or the failure, arrives through the delegate with its details.
                break
            }
        }
    }

    private func transcriptMessage(for message: URLSessionWebSocketTask.Message) -> TranscriptMessage {
        let offset = lock.withLock { openedAt.map { Date().timeIntervalSince($0) } ?? 0 }
        switch message {
        case .string(let text):
            return TranscriptMessage(offset: offset, direction: .received, kind: .text, text: text)
        case .data(let data):
            return TranscriptMessage(offset: offset, direction: .received, kind: .binary, data: data)
        @unknown default:
            return TranscriptMessage(offset: offset, direction: .system, kind: .notice, text: "Received a message Relay can't read")
        }
    }

    private func enqueue(_ message: TranscriptMessage) {
        let schedule = lock.withLock { () -> Bool in
            guard !finished else { return false }
            pending.append(message)
            guard !flushScheduled else { return false }
            flushScheduled = true
            return true
        }
        guard schedule else { return }
        delivery.asyncAfter(deadline: .now() + Self.flushInterval) { [weak self] in
            self?.flush()
        }
    }

    /// Delivers the messages waiting. Runs on `delivery`.
    private func flush() {
        let (messages, events) = lock.withLock { () -> ([TranscriptMessage], (@Sendable (DriverEvent) -> Void)?) in
            flushScheduled = false
            let messages = pending
            pending.removeAll()
            return (messages, events)
        }
        guard !messages.isEmpty else { return }
        events?(.messages(messages))
    }

    private func deliver(_ event: DriverEvent) {
        let events = lock.withLock { finished ? nil : self.events }
        guard let events else { return }
        delivery.async { events(event) }
    }

    // MARK: - Ending

    /// Sends the last event, after any messages still waiting, and lets the session go.
    private func finish(_ event: DriverEvent) {
        let (events, session, watchdog) = lock.withLock { () -> ((@Sendable (DriverEvent) -> Void)?, URLSession?, DispatchSourceTimer?) in
            guard !finished else { return (nil, nil, nil) }
            finished = true
            let result = (self.events, self.session, self.watchdog)
            self.events = nil
            self.watchdog = nil
            return result
        }
        watchdog?.cancel()
        guard let events else { return }
        delivery.async { [weak self] in
            let messages = self?.lock.withLock { () -> [TranscriptMessage] in
                let messages = self?.pending ?? []
                self?.pending.removeAll()
                return messages
            } ?? []
            if !messages.isEmpty { events(.messages(messages)) }
            events(event)
        }
        session?.invalidateAndCancel()
    }

    /// Ends a connection that closed normally, with whichever close frame was seen. One that
    /// closes before its handshake completed, without being asked to, was refused.
    private func finishClosed() {
        let (code, reason, opened, closedByUs, task) = lock.withLock { (closeCode, closeReason, openedAt != nil, self.closedByUs, self.task) }
        guard opened || closedByUs else {
            finishRefused(task: task, error: nil)
            return
        }
        finish(.closed(code: code, reason: reason, handshake: finalHandshake()))
    }

    /// Ends a connection whose handshake didn't succeed, with whatever status and headers
    /// URLSession kept of the response (never its body).
    private func finishRefused(task: URLSessionTask?, error: (any Error)?) {
        let refused = handshake(from: task?.response, subprotocol: nil)
        let message: String = if let refused, refused.statusCode != 101 {
            "The server refused the WebSocket handshake with status \(refused.statusCode)"
        } else if let error {
            error.localizedDescription
        } else {
            "The server closed the connection before the WebSocket handshake completed"
        }
        finish(.failed(message, handshake: refused?.statusCode == 101 ? nil : refused, connection: recorder?.connectionInfo(failure: error as? URLError)))
    }

    private func startWatchdog(after timeout: TimeInterval) {
        let timer = DispatchSource.makeTimerSource(queue: timers)
        timer.schedule(deadline: .now() + max(timeout, 0.1))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            let task = self.lock.withLock { self.openedAt == nil && !self.finished ? self.task : nil }
            guard let task else { return }
            task.cancel()
            self.finish(.failed(URLError(.timedOut).localizedDescription, handshake: nil, connection: self.recorder?.connectionInfo(failure: URLError(.timedOut))))
        }
        lock.withLock { watchdog = timer }
        timer.resume()
    }

    /// The handshake with its timing from the task's metrics, which arrive only as it ends.
    private func finalHandshake() -> ConnectionHandshake? {
        let (handshake, metrics) = lock.withLock { (self.handshake, recorder?.metrics) }
        guard var handshake else { return nil }
        if let transaction = metrics?.transactionMetrics.last {
            let total = handshake.timing.total
            handshake.timing = NetworkService.stages(of: transaction)
            handshake.timing.total = total
        }
        return handshake
    }

    private func handshake(from response: URLResponse?, subprotocol: String?) -> ConnectionHandshake? {
        guard let response = response as? HTTPURLResponse else { return nil }
        let headers = response.allHeaderFields.map { KeyValuePair(key: "\($0.key)", value: "\($0.value)") }
            .sorted { $0.key.localizedCaseInsensitiveCompare($1.key) == .orderedAscending }
        var setCookies: [StoredCookie] = []
        // Cookies and certificates are matched against the `http(s)` form.
        if let url = response.url.map({ RequestEncoding.replacingScheme(of: $0, webSocket: false) }) {
            // The response joins several `Set-Cookie` headers with commas, which `HTTPCookie`
            // misreads when a cookie's date has one; split them first.
            setCookies = SetCookieHeader.cookies(from: response, for: url).map(StoredCookie.init(httpCookie:))
        }
        let (startedAt, recorder) = lock.withLock { (self.startedAt, self.recorder) }
        // The delegate names the subprotocol only when it was offered through URLSession's own
        // `protocols`; the response header says which one the server chose either way.
        let chosen = subprotocol.flatMap { $0.isEmpty ? nil : $0 }
            ?? (response.value(forHTTPHeaderField: "Sec-WebSocket-Protocol")).flatMap { $0.isEmpty ? nil : $0 }
        return ConnectionHandshake(
            statusCode: response.statusCode,
            headers: headers,
            subprotocol: chosen,
            timing: ResponseTiming(total: Date().timeIntervalSince(startedAt)),
            httpVersion: NetworkService.httpVersion(of: recorder?.metrics) ?? "HTTP/1.1",
            connection: recorder?.connectionInfo(failure: nil),
            setCookies: setCookies
        )
    }

    // MARK: - URLSessionWebSocketDelegate

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) {
        let handshake = handshake(from: webSocketTask.response, subprotocol: `protocol`)
            ?? ConnectionHandshake(statusCode: 101, subprotocol: `protocol`)
        let (openedAt, watchdog) = lock.withLock { () -> (Date, DispatchSourceTimer?) in
            let now = Date()
            self.openedAt = now
            self.handshake = handshake
            let watchdog = self.watchdog
            self.watchdog = nil
            return (now, watchdog)
        }
        watchdog?.cancel()
        deliver(.opened(handshake, openedAt: openedAt))
        receiveNext()
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        lock.withLock {
            // The server's close frame, or its answer to ours.
            self.closeCode = closeCode.rawValue
            if let reason, !reason.isEmpty {
                self.closeReason = String(decoding: reason, as: UTF8.self)
            }
        }
        finishClosed()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        let (opened, closedByUs) = lock.withLock { (openedAt != nil, self.closedByUs) }
        if let urlError = error as? URLError, urlError.code == .cancelled || closedByUs {
            finishClosed()
            return
        }
        guard let error else {
            finishClosed()
            return
        }
        if opened {
            finish(.failed(error.localizedDescription, handshake: finalHandshake(), connection: recorder?.connectionInfo(failure: error as? URLError)))
        } else {
            finishRefused(task: task, error: error)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        lock.withLock { recorder }?.record(metrics)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didReceive challenge: URLAuthenticationChallenge
    ) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        guard let recorder = lock.withLock({ recorder }) else { return (.performDefaultHandling, nil) }
        return recorder.answer(challenge)
    }
}
