import Foundation

/// WebSocket connections. A connection belongs to its request, not a window: it's kept in
/// `connections` by request id, stays open when the window showing it closes, and closes when the
/// request goes away (including through undo) or the app quits.
///
/// Connecting runs in the same order as a send (`AppState.send`): pre-request ("pre-connect")
/// scripts on the request as written and their writes, then variables, inherited auth and cookies
/// (`preparedRequest`), the OAuth 2 token, and the handshake (`NetworkService.buildHandshake`). A
/// connection that ends, however it ends, is recorded in history through `finishSend` with its
/// handshake and transcript.
extension AppState {
    /// The close code for a connection the user, or Relay, ends normally.
    static let normalClosure = 1000
    /// The close code for a connection whose request went away or whose app is quitting.
    static let goingAway = 1001

    func connection(for requestId: UUID) -> ConnectionSession? {
        connections[requestId]
    }

    func isConnected(_ requestId: UUID) -> Bool {
        connections[requestId]?.isOpen == true
    }

    /// The connections that are open or opening, oldest first.
    var activeConnections: [(requestId: UUID, session: ConnectionSession)] {
        connections.map { ($0.key, $0.value) }.sorted { $0.session.startedAt < $1.session.startedAt }
    }

    // MARK: - Connecting

    /// Opens a connection for a WebSocket request, closing any it already has. `undo` is the
    /// connecting window's registrar, used only if a script clears a whole variable table.
    func connect(_ requestId: UUID, undoWith undo: UndoRegistrar? = nil) {
        guard let request = requests[requestId], request.kind == .webSocket,
              !request.url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }

        if connections[requestId] != nil {
            disconnect(requestId, code: Self.normalClosure, reason: "Reconnecting")
        }

        let session = ConnectionSession(request: request)
        connections[requestId] = session
        let chain = scriptChain(for: request)
        let skippedScripts = unapprovedScriptNotices(for: request)
        let transport = transportOptions(for: request)
        let scripts = chain.preRequest.isEmpty ? nil : makeScriptSession(for: request, transport: transport)

        session.preparation = Task {
            defer { scripts?.close() }
            let isCurrent = {
                !Task.isCancelled && !session.isAbandoned && self.connections[requestId] === session
            }
            var report = ScriptReport()
            for notice in skippedScripts { report.appendNotice(notice) }
            var working: HTTPRequestModel
            var local: [KeyValuePair]
            switch await self.runPreRequestScripts(for: request, chain: chain, session: scripts, report: &report, undoWith: undo, isCurrent: isCurrent) {
            case .proceed(let edited, let localVariables):
                working = edited
                local = localVariables
            case .stopped(let response):
                self.endConnection(session, trackedAs: requestId, with: response)
                return
            case .abandoned:
                return
            }
            session.scriptReport = report
            session.localVariables = local
            // A script may have changed the method or body; a connection has neither.
            working.enforceMethodForBody()

            let prepared = self.preparedRequest(for: working, localVariables: local, dynamicValues: .generated(self.environment.dynamicVariables))
            let resolved = prepared.request
            if case .custom(.digest) = resolved.auth {
                self.failConnection(session, trackedAs: requestId, "Digest auth isn't supported for WebSocket requests")
                return
            }

            var credentials = AuthCredentials.none
            if case .custom(.oauth2(let oauth2)) = resolved.auth {
                let owner = self.oauth2Owner(for: working)
                do {
                    let token = try await self.oauth2TokenForSending(oauth2, owner: owner, keyedBy: prepared.oauth2TokenKey)
                    credentials.oauth2Token = token.value(for: oauth2)
                } catch {
                    guard isCurrent() else { return }
                    self.failConnection(session, trackedAs: requestId, error.localizedDescription)
                    return
                }
                guard isCurrent() else { return }
            }

            var requestDefaults = self.preferences.requestDefaults
            if let timeout = transport.timeout { requestDefaults.timeout = timeout }
            let timeout = requestDefaults.timeout
            let handshake: (urlRequest: URLRequest, sentRequest: RequestSnapshot)
            do {
                handshake = try NetworkService.shared.buildHandshake(
                    from: resolved,
                    cookies: prepared.cookies,
                    defaults: requestDefaults,
                    credentials: credentials,
                    signing: self.environment.authSigning
                )
            } catch {
                self.failConnection(session, trackedAs: requestId, error.localizedDescription)
                return
            }
            var urlRequest = handshake.urlRequest
            let config = resolved.webSocket ?? WebSocketConfig()
            let subprotocols = config.subprotocols.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            if !subprotocols.isEmpty, urlRequest.value(forHTTPHeaderField: "Sec-WebSocket-Protocol") == nil {
                urlRequest.setValue(subprotocols.joined(separator: ", "), forHTTPHeaderField: "Sec-WebSocket-Protocol")
            }
            var sentRequest = handshake.sentRequest
            sentRequest.headers = NetworkService.shared.requestHeaders(for: urlRequest, cookies: [])
            session.sentRequest = sentRequest

            let options = ConnectionOptions(
                transport: transport,
                ntlm: NetworkService.ntlm(of: resolved),
                maximumMessageSize: config.maximumMessageSize,
                handshakeTimeout: timeout
            )
            self.open(session, with: urlRequest, options: options, trackedAs: requestId, pingInterval: config.pingInterval)
        }
    }

    /// Hands the handshake to a new driver. Its events hold the app state and session weakly,
    /// since the driver keeps them for as long as the connection lasts.
    private func open(_ session: ConnectionSession, with urlRequest: URLRequest, options: ConnectionOptions, trackedAs requestId: UUID, pingInterval: TimeInterval?) {
        let driver = environment.connectionDriver(.webSocket)
        session.driver = driver
        // Events arrive in order on a background queue; the main queue keeps that order.
        driver.connect(urlRequest, options: options) { [weak self, weak session] event in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, let session else { return }
                    self.handle(event, for: session, trackedAs: requestId, pingInterval: pingInterval)
                }
            }
        }
    }

    private func handle(_ event: DriverEvent, for session: ConnectionSession, trackedAs requestId: UUID, pingInterval: TimeInterval?) {
        switch event {
        case .opened(let handshake, let openedAt):
            guard !session.isAbandoned else { return }
            session.didOpen(handshake, at: openedAt)
            mergeCookies(handshake.setCookies, into: session.request.workspaceId)
            if let pingInterval, pingInterval > 0 {
                startPinging(session, every: pingInterval)
            }
        case .messages(let messages):
            session.receive(messages)
        case .pong(let roundTrip):
            session.recordPong(roundTrip: roundTrip)
        case .closed(let code, let reason, let handshake):
            let endReason: MessageTranscript.EndReason = session.endedByUser ? .disconnected : .serverClosed
            let response = session.finalResponse(endReason: endReason, closeCode: code, closeReason: reason, handshake: handshake, connection: nil)
            endConnection(session, trackedAs: requestId, with: response)
        case .failed(let message, let handshake, let connection):
            let response = session.finalResponse(endReason: .error(message), closeCode: nil, closeReason: nil, handshake: handshake, connection: connection)
            endConnection(session, trackedAs: requestId, with: response)
        }
    }

    /// Ends a connection that couldn't be opened, before any handshake went out.
    private func failConnection(_ session: ConnectionSession, trackedAs requestId: UUID, _ message: String) {
        let response = session.finalResponse(endReason: .error(message), closeCode: nil, closeReason: nil, handshake: nil, connection: nil)
        endConnection(session, trackedAs: requestId, with: response)
    }

    /// Records a connection that has ended in history and shows its response, unless it was
    /// abandoned before opening.
    private func endConnection(_ session: ConnectionSession, trackedAs requestId: UUID, with response: HTTPResponseModel) {
        guard !session.isFinished else { return }
        session.isFinished = true
        session.pinger?.cancel()
        session.preparation?.cancel()
        let isCurrent = connections[requestId] === session
        if isCurrent {
            connections.removeValue(forKey: requestId)
        }
        guard !session.isAbandoned else { return }
        finishSend(session.request, response: response, trackedAs: requestId) { [weak self] _, response in
            // A newer connection for the request shows its own state.
            guard let self, self.connections[requestId] == nil else { return }
            self.responses[requestId] = response
        }
    }

    // MARK: - While connected

    /// Sends a saved message, resolving its `{{tokens}}` now, against the variables as they are
    /// and the values pre-connect scripts set. Missing variables are sent as written and noted.
    func sendMessage(_ message: SavedMessage, on requestId: UUID) {
        guard let session = connections[requestId], session.isOpen, let driver = session.driver else { return }
        let outgoing: OutgoingMessage
        var missing: [String] = []
        switch message.format {
        case .text, .json:
            var layers = variableLayers(for: requests[requestId] ?? session.request)
            if !session.localVariables.isEmpty {
                layers.insert(VariableResolver.Layer(scope: .scriptLocal, variables: session.localVariables), at: 0)
            }
            let result = VariableResolver(layers: layers, dynamicValues: .generated(environment.dynamicVariables)).resolve(message.body)
            outgoing = .text(result.output)
            missing = result.missing
        case .binary:
            guard let data = message.binaryData else {
                session.appendSystem(.error, text: "“\(message.name)” isn’t valid base64, so it wasn’t sent")
                return
            }
            outgoing = .binary(data)
        }
        session.recordSent(outgoing, name: message.name)
        if !missing.isEmpty {
            let names = missing.map { "{{\($0)}}" }.joined(separator: ", ")
            session.appendSystem(.notice, text: "Sent with unresolved variables: \(names)")
        }
        Task { [weak session] in
            do {
                try await driver.send(outgoing)
            } catch {
                session?.appendSystem(.error, text: "Couldn’t send “\(message.name)”: \(error.localizedDescription)")
            }
        }
    }

    /// Sends a ping; its pong shows the round trip.
    func ping(_ requestId: UUID) {
        guard let session = connections[requestId], session.isOpen, let driver = session.driver else { return }
        session.recordPing()
        driver.ping()
    }

    /// Closes a connection with a close frame and records it. One still opening is abandoned,
    /// like a cancelled send: nothing is recorded.
    func disconnect(_ requestId: UUID, code: Int = AppState.normalClosure, reason: String = "") {
        guard let session = connections[requestId] else { return }
        session.endedByUser = true
        session.pinger?.cancel()
        if session.state == .connecting {
            session.isAbandoned = true
            session.preparation?.cancel()
            session.driver?.close(code: code, reason: reason)
            connections.removeValue(forKey: requestId)
            return
        }
        session.didStartClosing()
        session.driver?.close(code: code, reason: reason)
    }

    /// Closes every connection, as when the app quits.
    func disconnectAll(code: Int = AppState.goingAway, reason: String = "") {
        for requestId in Array(connections.keys) {
            disconnect(requestId, code: code, reason: reason)
        }
    }

    /// Closes every connection for quitting: each gets `gracePeriod` to exchange close frames, and
    /// any still open after it is recorded as it stands. Returns once history has been written.
    func closeAllConnectionsForTermination(gracePeriod: Duration = .milliseconds(500)) async {
        guard !connections.isEmpty else { return }
        disconnectAll(code: Self.goingAway, reason: "Going away")
        // Each closed connection removes itself; whatever's left at the deadline is recorded as is.
        if !connections.isEmpty {
            let drained = OneTimeWait()
            connectionDrainWaits.append(drained)
            let deadline = Task {
                try? await Task.sleep(for: gracePeriod)
                drained.finish()
            }
            await drained.value()
            deadline.cancel()
        }
        for (requestId, session) in connections {
            let response = session.finalResponse(endReason: .disconnected, closeCode: Self.goingAway, closeReason: "Going away", handshake: nil, connection: nil)
            endConnection(session, trackedAs: requestId, with: response)
        }
        await waitForHistoryWrites()
    }

    /// Empties a connection's live transcript. Not undoable; history keeps what's left.
    func clearTranscript(_ requestId: UUID) {
        connections[requestId]?.clearTranscript()
    }

    private func startPinging(_ session: ConnectionSession, every interval: TimeInterval) {
        session.pinger = Task { [weak session] in
            var warned = false
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(interval))
                guard !Task.isCancelled, let session, session.isOpen, let driver = session.driver else { return }
                // Two intervals without a pong is worth a note; the server decides whether to close.
                if session.unansweredPings >= 2, !warned {
                    session.appendSystem(.notice, text: "No pong for \(Int(interval * 2)) seconds")
                    warned = true
                } else if session.unansweredPings == 0 {
                    warned = false
                }
                session.recordPing()
                driver.ping()
            }
        }
    }

    /// Closes connections whose request has gone, and notes those whose handshake no longer
    /// matches the request. Run whenever `requests` changes while a connection is open.
    func reconcileConnections() {
        for (requestId, session) in connections {
            guard let request = requests[requestId] else {
                disconnect(requestId, code: Self.goingAway, reason: "Going away")
                continue
            }
            let needsReconnect = HandshakeFingerprint(request) != session.handshakeFingerprint
            if session.needsReconnect != needsReconnect {
                session.needsReconnect = needsReconnect
            }
        }
    }
}
