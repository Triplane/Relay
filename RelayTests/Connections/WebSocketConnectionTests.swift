import Foundation
import Testing
@testable import Relay

/// Connections through the real `WebSocketDriver` to a local `WebSocketTestServer`.
@MainActor
@Suite(.serialized)
struct WebSocketConnectionTests {
    private func makeAppState(url: String) -> (AppState, UUID, UUID) {
        TestAppState.withDraft(url: url, kind: .webSocket, workspaceName: "WebSocket Tests")
    }

    private func startServer(_ configure: (WebSocketTestServer) -> Void = { _ in }) async throws -> WebSocketTestServer {
        let server = WebSocketTestServer()
        configure(server)
        try await server.start()
        return server
    }

    private func texts(_ transcript: MessageTranscript?, _ direction: TranscriptMessage.Direction) -> [String] {
        (transcript?.messages ?? []).filter { $0.direction == direction && $0.kind == .text }.compactMap(\.text)
    }

    @Test func sendsAndReceivesTextThenRecordsTheConnectionOnDisconnect() async throws {
        let server = try await startServer()
        defer { server.stop() }
        let (appState, id, _) = makeAppState(url: server.url)

        appState.connect(id)
        #expect(await eventually { appState.isConnected(id) })
        #expect(appState.connection(for: id)?.handshake?.statusCode == 101)

        appState.sendMessage(SavedMessage(name: "Hello", format: .text, body: "hello"), on: id)
        #expect(await eventually { texts(appState.connection(for: id)?.transcript, .received) == ["hello"] })

        appState.disconnect(id)
        #expect(await eventually { appState.connection(for: id) == nil && appState.history.count == 1 })

        let entry = try #require(appState.history.first)
        let response = try #require(entry.response)
        #expect(response.statusCode == 101)
        #expect(response.transcript?.endReason == .disconnected)
        #expect(texts(response.transcript, .sent) == ["hello"])
        #expect(texts(response.transcript, .received) == ["hello"])
        #expect(response.transcript?.messages.first { $0.direction == .sent }?.attribute("name") == "Hello")
        #expect(response.requestSnapshot?.url.hasPrefix("ws://127.0.0.1") == true)
        #expect(appState.responses[id]?.id == response.id)
    }

    @Test func echoesBinaryAndKeepsItAsBase64InHistory() async throws {
        let server = try await startServer()
        defer { server.stop() }
        let (appState, id, _) = makeAppState(url: server.url)
        let bytes = Data([0, 1, 2, 250, 255])

        appState.connect(id)
        #expect(await eventually { appState.isConnected(id) })
        appState.sendMessage(SavedMessage(name: "Bytes", format: .binary, body: bytes.base64EncodedString()), on: id)
        #expect(await eventually {
            appState.connection(for: id)?.transcript.messages.contains { $0.direction == .received && $0.data == bytes } == true
        })
        appState.disconnect(id)
        #expect(await eventually { appState.history.count == 1 })

        let received = try #require(appState.history.first?.response?.transcript?.messages.first { $0.direction == .received && $0.kind == .binary })
        #expect(received.data == nil)
        #expect(received.payloadData == bytes)
        #expect(received.byteCount == bytes.count)
    }

    @Test func invalidBase64IsNotSent() async throws {
        let server = try await startServer()
        defer { server.stop() }
        let (appState, id, _) = makeAppState(url: server.url)

        appState.connect(id)
        #expect(await eventually { appState.isConnected(id) })
        appState.sendMessage(SavedMessage(name: "Bad", format: .binary, body: "not base64!"), on: id)

        let transcript = try #require(appState.connection(for: id)?.transcript)
        #expect(!transcript.messages.contains { $0.direction == .sent })
        #expect(transcript.messages.last?.kind == .error)
        appState.disconnect(id)
    }

    @Test func handshakeCarriesHeadersAuthSubprotocolsAndCookies() async throws {
        let server = try await startServer {
            $0.subprotocol = "chat.v2"
            $0.responseHeaders = [("Set-Cookie", "session=abc; Path=/")]
        }
        defer { server.stop() }
        let (appState, id, workspaceId) = makeAppState(url: server.url + "/socket")
        appState.requests[id]?.headers = [KeyValuePair(key: "X-Client", value: "{{client}}")]
        appState.requests[id]?.auth = .custom(.bearer(token: "secret-token"))
        appState.requests[id]?.webSocket?.subprotocols = ["chat.v1", "chat.v2"]
        appState.workspaces[0].variables = [KeyValuePair(key: "client", value: "relay")]
        var jar = CookieJar(workspaceId: workspaceId)
        jar.merge([StoredCookie(domain: "127.0.0.1", path: "/", name: "theme", value: "dark", hostOnly: true)])
        appState.cookieJars[workspaceId] = jar

        appState.connect(id)
        #expect(await eventually { appState.isConnected(id) })

        let headers = try #require(server.handshakes.first)
        #expect(headers["x-client"] == "relay")
        #expect(headers["authorization"] == "Bearer secret-token")
        #expect(headers["sec-websocket-protocol"]?.contains("chat.v2") == true)
        #expect(headers["cookie"]?.contains("theme=dark") == true)
        #expect(appState.connection(for: id)?.handshake?.subprotocol == "chat.v2")
        #expect(appState.cookieJars[workspaceId]?.cookies.contains { $0.name == "session" && $0.value == "abc" } == true)
        appState.disconnect(id)
    }

    @Test func everyCookieInAJoinedSetCookieIsKept() async throws {
        // How `HTTPURLResponse` presents several `Set-Cookie` headers: joined with commas, which
        // the first cookie's date also contains.
        let server = try await startServer {
            $0.responseHeaders = [("Set-Cookie", "first=1; Path=/; Expires=Wed, 21 Oct 2037 07:28:00 GMT, second=2; Path=/")]
        }
        defer { server.stop() }
        let (appState, id, workspaceId) = makeAppState(url: server.url)

        appState.connect(id)
        #expect(await eventually { appState.isConnected(id) })

        let names = Set(appState.cookieJars[workspaceId]?.cookies.map(\.name) ?? [])
        #expect(names == ["first", "second"])
        appState.disconnect(id)
    }

    @Test func serverCloseIsRecordedWithItsCodeAndReason() async throws {
        let server = try await startServer()
        defer { server.stop() }
        let (appState, id, _) = makeAppState(url: server.url)

        appState.connect(id)
        #expect(await eventually { appState.isConnected(id) })
        appState.sendMessage(SavedMessage(name: "Close", body: "close:4000:bye"), on: id)

        #expect(await eventually { appState.connection(for: id) == nil && appState.history.count == 1 })
        let transcript = try #require(appState.history.first?.response?.transcript)
        #expect(transcript.endReason == .serverClosed)
        let close = try #require(transcript.messages.last { $0.kind == .close })
        #expect(close.attribute("code") == "4000")
        #expect(close.attribute("reason") == "bye")
    }

    @Test func quietConnectionOutlivesTheRequestTimeout() async throws {
        let server = try await startServer()
        defer { server.stop() }
        let (appState, id, _) = makeAppState(url: server.url)
        appState.requests[id]?.settings.timeout = 1

        appState.connect(id)
        #expect(await eventually { appState.isConnected(id) })
        try await Task.sleep(for: .seconds(2.5))
        #expect(appState.isConnected(id))

        appState.sendMessage(SavedMessage(body: "still here"), on: id)
        #expect(await eventually { texts(appState.connection(for: id)?.transcript, .received) == ["still here"] })
        appState.disconnect(id)
    }

    @Test func refusedHandshakeIsRecordedAsAFailure() async throws {
        let server = try await startServer { $0.refusesHandshakes = true }
        defer { server.stop() }
        let (appState, id, _) = makeAppState(url: server.url)
        appState.requests[id]?.settings.timeout = 2

        appState.connect(id)
        #expect(await eventually { appState.connection(for: id) == nil && appState.history.count == 1 })
        let response = try #require(appState.history.first?.response)
        #expect(response.statusCode != 101)
        if case .error = response.transcript?.endReason {} else {
            Issue.record("Expected an error end reason, got \(String(describing: response.transcript?.endReason))")
        }
    }

    @Test func nothingListeningFailsWithStatusZero() async throws {
        let (appState, id, _) = makeAppState(url: "ws://127.0.0.1:1")

        appState.connect(id)
        #expect(await eventually { appState.connection(for: id) == nil && appState.history.count == 1 })
        let response = try #require(appState.history.first?.response)
        #expect(response.statusCode == 0)
        #expect(!response.statusText.isEmpty)
    }

    @Test func preConnectScriptValuesResolveTheURLAndLaterMessages() async throws {
        let server = try await startServer()
        defer { server.stop() }
        let (appState, id, _) = makeAppState(url: server.url + "/{{path}}")
        appState.requests[id]?.scripts = ScriptSet(preRequest: """
            pm.variables.set("path", "live");
            pm.variables.set("greeting", "hi from script");
            """)
        appState.approveAllScripts()

        appState.connect(id)
        #expect(await eventually { appState.isConnected(id) })
        #expect(appState.connection(for: id)?.sentRequest?.url.hasSuffix("/live") == true)

        appState.sendMessage(SavedMessage(body: "{{greeting}} {{missing}}"), on: id)
        #expect(await eventually { texts(appState.connection(for: id)?.transcript, .received) == ["hi from script {{missing}}"] })
        #expect(appState.connection(for: id)?.transcript.messages.contains { $0.kind == .notice && $0.text?.contains("{{missing}}") == true } == true)
        appState.disconnect(id)
    }

    @Test func failingPreConnectScriptStopsTheConnection() async throws {
        let server = try await startServer()
        defer { server.stop() }
        let (appState, id, _) = makeAppState(url: server.url)
        appState.requests[id]?.scripts = ScriptSet(preRequest: "throw new Error('nope')")
        appState.approveAllScripts()

        appState.connect(id)
        #expect(await eventually { appState.connection(for: id) == nil && appState.history.count == 1 })
        #expect(appState.history.first?.response?.statusCode == 0)
        #expect(appState.history.first?.response?.statusText.contains("Pre-request script failed") == true)
        #expect(server.handshakes.isEmpty)
    }

    @Test func removingTheRequestClosesItsConnection() async throws {
        let server = try await startServer()
        defer { server.stop() }
        let (appState, id, _) = makeAppState(url: server.url)

        appState.connect(id)
        #expect(await eventually { appState.isConnected(id) })
        appState.deleteDraft(id)

        #expect(await eventually { appState.connection(for: id) == nil && appState.history.count == 1 })
    }

    @Test func reconnectingClosesThePreviousConnection() async throws {
        let server = try await startServer()
        defer { server.stop() }
        let (appState, id, _) = makeAppState(url: server.url)

        appState.connect(id)
        #expect(await eventually { appState.isConnected(id) })
        let first = appState.connection(for: id)
        appState.connect(id)
        #expect(await eventually { appState.isConnected(id) && appState.connection(for: id) !== first })
        #expect(await eventually { appState.history.count == 1 })
        #expect(server.handshakes.count == 2)
        appState.disconnect(id)
    }

    @Test func editingTheHandshakeWhileConnectedAsksForAReconnect() async throws {
        let server = try await startServer()
        defer { server.stop() }
        let (appState, id, _) = makeAppState(url: server.url)

        appState.connect(id)
        #expect(await eventually { appState.isConnected(id) })
        appState.requests[id]?.webSocket?.messages.append(SavedMessage(name: "Another"))
        #expect(appState.connection(for: id)?.needsReconnect == false)
        appState.requests[id]?.headers.append(KeyValuePair(key: "X-New", value: "1"))
        #expect(appState.connection(for: id)?.needsReconnect == true)
        appState.disconnect(id)
    }

    @Test func pingRecordsTheRoundTrip() async throws {
        let server = try await startServer()
        defer { server.stop() }
        let (appState, id, _) = makeAppState(url: server.url)

        appState.connect(id)
        #expect(await eventually { appState.isConnected(id) })
        appState.ping(id)
        #expect(await eventually { appState.connection(for: id)?.lastPingRoundTrip != nil })
        #expect(appState.connection(for: id)?.transcript.messages.contains { $0.kind == .pong } == true)
        appState.disconnect(id)
    }

    @Test func disconnectingWhileConnectingRecordsNothing() async throws {
        // Nothing answers on this port's handshake quickly enough to matter: the connection is
        // abandoned while it's still opening.
        let (appState, id, _) = makeAppState(url: "ws://10.255.255.1:9")
        appState.connect(id)
        #expect(appState.connection(for: id)?.state == .connecting)
        appState.disconnect(id)

        #expect(appState.connection(for: id) == nil)
        try await Task.sleep(for: .milliseconds(200))
        #expect(appState.history.isEmpty)
    }
}
