import Foundation
import Testing
@testable import Relay

struct ConnectionConfigCodingTests {
    private func roundTrip(_ request: HTTPRequestModel) throws -> HTTPRequestModel {
        try JSONDecoder().decode(HTTPRequestModel.self, from: JSONEncoder().encode(request))
    }

    private func json(_ request: HTTPRequestModel) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as? [String: Any])
    }

    @Test func webSocketConfigRoundTrips() throws {
        let message = SavedMessage(name: "Subscribe", format: .json, body: #"{"op":"subscribe","token":"{{token}}"}"#)
        let config = WebSocketConfig(subprotocols: ["graphql-transport-ws"], messages: [message], selectedMessageId: message.id, pingInterval: 30, maximumMessageSize: 4 * 1024 * 1024)
        let request = HTTPRequestModel(url: "wss://example.com/socket", connection: .webSocket(config), workspaceId: UUID())

        let decoded = try roundTrip(request)
        #expect(decoded == request)
        #expect(decoded.kind == .webSocket)
        #expect(try json(request)["connection"] is [String: Any])
    }

    @Test func httpRequestsKeepTheirShapeWithoutAConnectionKey() throws {
        let request = HTTPRequestModel(url: "https://example.com", workspaceId: UUID())
        #expect(try json(request)["connection"] == nil)
        #expect(try roundTrip(request).connection == nil)
    }

    @Test func anUnknownConnectionTypeIsKeptAsWritten() throws {
        var object = try json(HTTPRequestModel(url: "mqtt://broker", workspaceId: UUID()))
        object["connection"] = ["mqtt": ["topics": ["a/b"], "qos": 1]]
        let request = try JSONDecoder().decode(HTTPRequestModel.self, from: JSONSerialization.data(withJSONObject: object))
        guard case .unsupported(let unsupported) = request.connection else {
            Issue.record("expected an unsupported connection, got \(String(describing: request.connection))")
            return
        }
        #expect(unsupported.type == "mqtt")
        #expect(request.kind == .unsupported)

        let written = try json(request)
        let connection = try #require(written["connection"] as? [String: Any])
        let mqtt = try #require(connection["mqtt"] as? [String: Any])
        #expect(mqtt["topics"] as? [String] == ["a/b"])
        #expect(mqtt["qos"] as? Int == 1)
    }

    @Test func missingConfigFieldsTakeTheirDefaults() throws {
        let config = try JSONDecoder().decode(ConnectionConfig.self, from: Data(#"{"webSocket":{}}"#.utf8))
        let webSocket = try #require(config.webSocket)
        #expect(webSocket.subprotocols.isEmpty)
        #expect(webSocket.messages.isEmpty)
        #expect(webSocket.pingInterval == nil)
        #expect(webSocket.maximumMessageSize == WebSocketConfig.defaultMaximumMessageSize)
    }

    @Test func anUnknownMessageFormatReadsAsText() throws {
        let message = try JSONDecoder().decode(SavedMessage.self, from: Data(#"{"name":"x","format":"cbor","body":"hi"}"#.utf8))
        #expect(message.format == .text)
        #expect(message.body == "hi")
    }

    @Test func aConnectionIsAlwaysABodilessGet() throws {
        let request = HTTPRequestModel(method: .post, url: "wss://example.com", body: .json("{}"), connection: .webSocket(WebSocketConfig()), workspaceId: UUID())
        #expect(request.method == .get)
        #expect(request.body == .none)
        #expect(try roundTrip(request).method == .get)
    }

    @Test func anOlderBuildReadsAWebSocketAsAGet() throws {
        let request = HTTPRequestModel(url: "wss://example.com/socket", connection: .webSocket(.starter()), workspaceId: UUID())
        var object = try json(request)
        object.removeValue(forKey: "connection")
        // What a build without connections sees: the rest of the request as written.
        let older = try JSONDecoder().decode(HTTPRequestModel.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(older.kind == .http)
        #expect(older.method == .get)
        #expect(older.url == "wss://example.com/socket")
    }
}

struct RequestKindSwitchingTests {
    @Test func httpToWebSocketKeepsTheSharedFieldsAndTheBody() {
        var request = HTTPRequestModel(
            name: "Feed",
            method: .post,
            url: "https://api.example.com/feed",
            headers: [KeyValuePair(key: "X-Key", value: "1")],
            queryParams: [KeyValuePair(key: "room", value: "a")],
            body: .json(#"{"a":1}"#),
            auth: .custom(.bearer(token: "t")),
            scripts: ScriptSet(preRequest: "1"),
            settings: RequestSettings(timeout: 5),
            workspaceId: UUID()
        )
        request.switchKind(to: .webSocket)

        #expect(request.kind == .webSocket)
        #expect(request.url == "wss://api.example.com/feed")
        #expect(request.method == .get)
        #expect(request.body == .none)
        #expect(request.inactiveBodies == [.json(#"{"a":1}"#)])
        #expect(request.name == "Feed")
        #expect(request.headers.map(\.key) == ["X-Key"])
        #expect(request.queryParams.map(\.key) == ["room"])
        #expect(request.auth == .custom(.bearer(token: "t")))
        #expect(request.scripts.preRequest == "1")
        #expect(request.settings.timeout == 5)
        #expect(request.webSocket?.messages.count == 1)

        request.switchKind(to: .http)
        #expect(request.kind == .http)
        #expect(request.url == "https://api.example.com/feed")
        #expect(request.body == .json(#"{"a":1}"#))
        #expect(request.method == .post)
        #expect(request.inactiveBodies.isEmpty)
    }

    @Test func plainHTTPBecomesPlainWebSocket() {
        var request = HTTPRequestModel(url: "http://localhost:8080/ws", workspaceId: UUID())
        request.switchKind(to: .webSocket)
        #expect(request.url == "ws://localhost:8080/ws")
        request.switchKind(to: .http)
        #expect(request.url == "http://localhost:8080/ws")
        #expect(request.method == .get)
    }

    @Test func newRequestsOfEachKind() {
        let workspaceId = UUID()
        #expect(HTTPRequestModel.new(.webSocket, workspaceId: workspaceId, method: .get).webSocket?.selectedMessage != nil)
        #expect(HTTPRequestModel.new(.http, workspaceId: workspaceId, method: .get).connection == nil)
    }

    @MainActor
    @Test func creatingWebSocketDraftsAndRequestsIsUndoable() {
        let appState = AppState(persistsChanges: false)
        let workspace = Workspace(name: "W", collections: [Collection(name: "C")])
        appState.workspaces = [workspace]
        let undoManager = UndoManager()
        undoManager.groupsByEvent = false
        let registrar = UndoRegistrar()
        registrar.undoManager = undoManager

        undoManager.beginUndoGrouping()
        let draftId = appState.createDraft(in: workspace.id, kind: .webSocket, undoWith: registrar)
        undoManager.endUndoGrouping()
        #expect(appState.requests[draftId]?.kind == .webSocket)
        undoManager.beginUndoGrouping()
        let requestId = appState.createRequest(in: .collection(workspace.collections[0].id), kind: .webSocket, undoWith: registrar)
        undoManager.endUndoGrouping()
        #expect(requestId.flatMap { appState.requests[$0] }?.kind == .webSocket)

        undoManager.undo()
        #expect(requestId.flatMap { appState.requests[$0] } == nil)
        undoManager.undo()
        #expect(appState.requests[draftId] == nil)
    }
}

struct WebSocketURLTests {
    @Test(arguments: [
        ("example.com/socket", "wss://example.com/socket"),
        ("localhost:8080", "ws://localhost:8080"),
        ("192.168.1.10/ws", "ws://192.168.1.10/ws"),
        ("ws://example.com", "ws://example.com"),
    ])
    func defaultSchemes(url: String, expected: String) {
        #expect(RequestEncoding.withDefaultScheme(url, webSocket: true) == expected)
    }

    @Test func replacingSchemesLeavesOthersAlone() {
        #expect(RequestEncoding.replacingScheme(of: "HTTPS://a.com", webSocket: true) == "wss://a.com")
        #expect(RequestEncoding.replacingScheme(of: "wss://a.com/x?y=http://b", webSocket: false) == "https://a.com/x?y=http://b")
        #expect(RequestEncoding.replacingScheme(of: "{{base}}/ws", webSocket: true) == "{{base}}/ws")
        #expect(RequestEncoding.replacingScheme(of: "ftp://a.com", webSocket: false) == "ftp://a.com")
    }

    @Test func handshakeIsSignedAsHTTPAndSentAsWebSocket() throws {
        let request = HTTPRequestModel(
            url: "wss://api.example.com:8443/socket",
            queryParams: [KeyValuePair(key: "room", value: "1")],
            auth: .custom(.bearer(token: "abc")),
            connection: .webSocket(WebSocketConfig()),
            workspaceId: UUID()
        )
        let cookie = StoredCookie(domain: "api.example.com", path: "/", name: "session", value: "s1", isSecure: true, hostOnly: true)
        let handshake = try NetworkService.shared.buildHandshake(from: request, cookies: [cookie], defaults: RequestBuildDefaults(userAgent: RequestPreferences.fallbackUserAgent, timeout: 10))

        #expect(handshake.urlRequest.url?.absoluteString == "wss://api.example.com:8443/socket?room=1")
        #expect(handshake.urlRequest.httpMethod == "GET")
        #expect(handshake.urlRequest.value(forHTTPHeaderField: "Authorization") == "Bearer abc")
        #expect(handshake.urlRequest.value(forHTTPHeaderField: "Cookie") == "session=s1")
        #expect(handshake.sentRequest.url == "wss://api.example.com:8443/socket")
        #expect(handshake.sentRequest.queryParams.map(\.key) == ["room"])
    }

    @Test func aManualCookieHeaderWins() throws {
        let request = HTTPRequestModel(
            url: "ws://localhost/socket",
            headers: [KeyValuePair(key: "Cookie", value: "mine=1")],
            connection: .webSocket(WebSocketConfig()),
            workspaceId: UUID()
        )
        let cookie = StoredCookie(domain: "localhost", path: "/", name: "jar", value: "2", hostOnly: true)
        let handshake = try NetworkService.shared.buildHandshake(from: request, cookies: [cookie], defaults: RequestBuildDefaults(userAgent: RequestPreferences.fallbackUserAgent, timeout: 10))
        #expect(handshake.urlRequest.value(forHTTPHeaderField: "Cookie") == "mine=1")
    }

    @Test func otherSchemesAreRefused() {
        let request = HTTPRequestModel(url: "ftp://example.com", connection: .webSocket(WebSocketConfig()), workspaceId: UUID())
        #expect(throws: NetworkService.RequestBuildError.webSocketScheme) {
            try NetworkService.shared.buildHandshake(from: request, cookies: [], defaults: RequestBuildDefaults(userAgent: RequestPreferences.fallbackUserAgent, timeout: 10))
        }
    }

    @Test func subprotocolsResolveVariables() {
        let request = HTTPRequestModel(
            url: "wss://example.com",
            connection: .webSocket(WebSocketConfig(subprotocols: ["{{proto}}", "plain", "{{missing}}"])),
            workspaceId: UUID()
        )
        let resolver = VariableResolver(layers: [VariableResolver.Layer(scope: .global, variables: [KeyValuePair(key: "proto", value: "chat.v2")])])
        let resolved = resolver.resolveRequest(request)
        #expect(resolved.request.webSocket?.subprotocols == ["chat.v2", "plain", "{{missing}}"])
        #expect(resolved.missing == ["missing"])
    }
}

struct ConnectionTranscriptTests {
    @Test func binaryIsKeptAsBase64TextForHistory() {
        let bytes = Data([1, 2, 3, 255])
        let transcript = MessageTranscript(messages: [
            TranscriptMessage(offset: 0, direction: .received, kind: .binary, data: bytes),
            TranscriptMessage(offset: 1, direction: .sent, kind: .text, text: "hi"),
        ])
        let stored = transcript.storingBinaryAsText()
        let binary = stored.messages[0]
        #expect(binary.data == nil)
        #expect(binary.text == bytes.base64EncodedString())
        #expect(binary.isBase64Text)
        #expect(binary.payloadData == bytes)
        #expect(binary.byteCount == bytes.count)
        #expect(stored.messages[1] == transcript.messages[1])
    }

    @Test func sealingCoversBinaryFramesAndSavedMessages() throws {
        let cipher = FieldCipher(keyStore: InMemorySecretStore())
        let message = SavedMessage(name: "Auth", body: #"{"token":"secret"}"#)
        let request = HTTPRequestModel(url: "wss://example.com", connection: .webSocket(WebSocketConfig(subprotocols: ["bearer.secret"], messages: [message])), workspaceId: UUID())
        var response = HTTPResponseModel(statusCode: 101, requestId: request.id)
        response.transcript = MessageTranscript(messages: [
            TranscriptMessage(offset: 0, direction: .received, kind: .binary, data: Data("private".utf8)).storingBinaryAsText(),
        ])
        let entry = HistoryEntry(request: request, response: response)

        let sealed = cipher.sealed(entry)
        let sealedText = try #require(sealed.response?.transcript?.messages.first?.text)
        #expect(FieldCipher.isSealed(sealedText))
        #expect(FieldCipher.isSealed(try #require(sealed.request.webSocket?.messages.first?.body)))
        #expect(FieldCipher.isSealed(try #require(sealed.request.webSocket?.subprotocols.first)))

        let opened = cipher.opened(sealed)
        #expect(opened.response?.transcript?.messages.first?.payloadData == Data("private".utf8))
        #expect(opened.request.webSocket == request.webSocket)
    }

    @Test func clearingCountsMessagesAsDropped() {
        var transcript = MessageTranscript(messages: [TranscriptMessage(offset: 0, kind: .text, text: "a"), TranscriptMessage(offset: 1, kind: .text, text: "b")])
        transcript.removeAll()
        #expect(transcript.isEmpty)
        #expect(transcript.droppedCount == 2)
        #expect(transcript.storageBytes == 0)
    }

    @Test func disconnectedRoundTrips() throws {
        let transcript = MessageTranscript(endReason: .disconnected)
        let decoded = try JSONDecoder().decode(MessageTranscript.self, from: JSONEncoder().encode(transcript))
        #expect(decoded.endReason == .disconnected)
    }

    @Test func messageCountLeavesOutPingsAndNotes() {
        let transcript = MessageTranscript(messages: [
            TranscriptMessage(offset: 0, direction: .system, kind: .open, text: "Connected"),
            TranscriptMessage(offset: 0, direction: .sent, kind: .text, text: "a"),
            TranscriptMessage(offset: 0, direction: .received, kind: .binary, data: Data([1])),
            TranscriptMessage(offset: 0, direction: .sent, kind: .ping),
            TranscriptMessage(offset: 0, direction: .received, kind: .pong),
        ])
        #expect(transcript.messageCount == 2)
    }

    @Test func filterByDirectionAndPings() {
        let messages = [
            TranscriptMessage(offset: 0, direction: .system, kind: .open, text: "Connected"),
            TranscriptMessage(offset: 0, direction: .sent, kind: .text, text: "out"),
            TranscriptMessage(offset: 0, direction: .received, kind: .text, text: "in"),
            TranscriptMessage(offset: 0, direction: .sent, kind: .ping),
        ]
        var filter = TranscriptFilter()
        #expect(filter.apply(to: messages).count == 3)
        filter.showsPings = true
        #expect(filter.apply(to: messages).count == 4)
        filter.showsPings = false
        filter.direction = .received
        #expect(filter.apply(to: messages).compactMap(\.text) == ["Connected", "in"])
    }

    @Test func binaryEditorText() {
        #expect(WebSocketMessagesEditorView.data(from: "48 65\n6c 6C 6f", input: .hex) == Data("Hello".utf8))
        #expect(WebSocketMessagesEditorView.data(from: "0x4865", input: .hex) == Data("He".utf8))
        #expect(WebSocketMessagesEditorView.data(from: "486", input: .hex) == nil)
        #expect(WebSocketMessagesEditorView.data(from: "zz", input: .hex) == nil)
        #expect(WebSocketMessagesEditorView.data(from: "SGVsbG8=", input: .base64) == Data("Hello".utf8))
        #expect(WebSocketMessagesEditorView.hex(Data([0, 255, 16])) == "00 ff 10")
    }
}

struct WebSocketImportTests {
    @Test func curlWithAWebSocketURLMakesAWebSocketDraft() throws {
        let result = try CurlCommandParser.parse("curl -H 'Authorization: Bearer x' 'wss://example.com/socket?room=1'", workspaceId: UUID())
        #expect(result.request.kind == .webSocket)
        #expect(result.request.url == "wss://example.com/socket")
        #expect(result.request.queryParams.map(\.key) == ["room"])
        #expect(result.request.headers.map(\.key) == ["Authorization"])
        #expect(result.warnings.isEmpty)
    }

    @Test func curlDataOnAWebSocketIsDroppedWithAWarning() throws {
        let result = try CurlCommandParser.parse("curl -X POST -d 'hi' ws://localhost:9000", workspaceId: UUID())
        #expect(result.request.kind == .webSocket)
        #expect(result.request.body == .none)
        #expect(result.warnings.kinds == [.droppedWebSocketMethod("POST"), .droppedWebSocketBody])
    }
}

@MainActor
struct WebSocketMCPTests {
    @Test func addDraftMakesAWebSocketRequest() async throws {
        let fixture = await MCPFixture()
        let result = await fixture.call("add_draft", [
            "url": "https://example.com/socket",
            "kind": "websocket",
            "subprotocols": ["chat.v1"],
            "messages": [
                ["name": "Hello", "format": "json", "body": #"{"hi":true}"#],
                ["body": "AAE=", "format": "binary"],
            ],
            "method": "POST",
        ])
        #expect(!result.isError)
        #expect(result.structured["kind"]?.stringValue == "websocket")
        let draftId = try #require(result.structured["draftId"]?.stringValue.flatMap(UUID.init(uuidString:)))
        let draft = try #require(fixture.appState.requests[draftId])
        #expect(draft.kind == .webSocket)
        #expect(draft.url == "wss://example.com/socket")
        #expect(draft.method == .get)
        #expect(draft.webSocket?.subprotocols == ["chat.v1"])
        #expect(draft.webSocket?.messages.map(\.name) == ["Hello", "Message 2"])
        #expect(draft.webSocket?.messages.map(\.format) == [.json, .binary])
        #expect(result.structured["warnings"]?.arrayValue?.count == 1)
    }

    @Test func addDraftRefusesBadMessages() async {
        let fixture = await MCPFixture()
        let badFormat = await fixture.call("add_draft", ["url": "wss://a", "kind": "websocket", "messages": [["body": "x", "format": "xml"]]])
        #expect(badFormat.isError)
        let badBase64 = await fixture.call("add_draft", ["url": "wss://a", "kind": "websocket", "messages": [["body": "!!", "format": "binary"]]])
        #expect(badBase64.isError)
        let badKind = await fixture.call("add_draft", ["url": "wss://a", "kind": "socketio"])
        #expect(badKind.isError)
    }

    @Test func listRequestsReportsKinds() async throws {
        let fixture = await MCPFixture()
        _ = await fixture.call("add_draft", ["url": "wss://example.com", "kind": "websocket"])
        let result = await fixture.call("list_requests")
        let kinds = (result.structured["requests"]?.arrayValue ?? []).compactMap { $0["kind"]?.stringValue }
        #expect(kinds.contains("websocket"))
        #expect(kinds.contains("http"))
    }

    @Test func generateCodeUsesWebSocketGeneratorsForConnections() async throws {
        let fixture = await MCPFixture()
        let added = await fixture.call("add_draft", ["url": "wss://example.com/socket", "kind": "websocket", "subprotocols": ["chat"]])
        let draftId = try #require(added.structured["draftId"]?.stringValue)

        let http = await fixture.call("generate_code", ["requestId": .string(draftId), "generatorId": "curl"])
        #expect(http.isError)
        #expect(http.text.contains("ws-raw"), "\(http.text)")
        #expect(!http.text.contains("python-requests"))

        let raw = await fixture.call("generate_code", ["requestId": .string(draftId), "generatorId": "ws-raw"])
        #expect(!raw.isError, "\(raw.text)")
        #expect(raw.structured["kind"] == "websocket")
        #expect(raw.text.hasPrefix("GET /socket HTTP/1.1"))
        #expect(raw.text.contains("Sec-WebSocket-Protocol: chat"))
    }

    @Test func listGeneratorsFiltersByKind() async throws {
        let fixture = await MCPFixture()
        let webSocket = try #require(await fixture.call("list_generators", ["kind": "websocket"]).structured["generators"]?.arrayValue)
        #expect(webSocket.contains { $0["id"] == "ws-node-ws" })
        #expect(webSocket.allSatisfy { $0["kind"] == "websocket" })

        let all = try #require(await fixture.call("list_generators").structured["generators"]?.arrayValue)
        #expect(all.contains { $0["id"] == "curl" && $0["kind"] == "http" })
        #expect(all.count > webSocket.count)

        #expect(await fixture.call("list_generators", ["kind": "mqtt"]).isError)
    }

    @Test func createGeneratorTestsAWebSocketGeneratorAgainstAWebSocketRequest() async throws {
        let fixture = await MCPFixture()
        let source = """
        var manifest = { id: 'ws-lines', name: 'Lines', group: 'Custom', kind: 'websocket' };
        function generate(req, r) {
          return [req.url, req.webSocket.subprotocols.join(',')].concat(req.webSocket.messages.map(function (m) { return m.text; })).join('\\n');
        }
        """
        let created = await fixture.call("create_generator", ["source": .string(source)])
        #expect(!created.isError, "\(created.text)")
        #expect(created.structured["kind"] == "websocket")
        #expect(created.structured["testOutputPreview"] == "wss://api.example.com/v1/stream\ngraphql-transport-ws\n{\"type\":\"subscribe\",\"channel\":\"updates\"}\nAAEC")
        #expect(created.structured["testedWith"]?.arrayValue?.count == GeneratorSamples.samples(for: .webSocket).count)
        #expect(fixture.appState.codeGenerators.generators(for: .webSocket).contains { $0.id == "ws-lines" })

        let mismatched = await fixture.call("create_generator", [
            "source": .string(source.replacingOccurrences(of: "ws-lines", with: "ws-lines-2")),
            "testRequestId": .string(fixture.topLevelRequest.id.uuidString)
        ])
        #expect(mismatched.isError)
        #expect(mismatched.text.contains("websocket"))
    }
}

@MainActor
struct SidebarConnectionTests {
    @Test func rowsShowBadgesAndConnectedDots() {
        let workspaceId = UUID()
        let webSocket = HTTPRequestModel(url: "wss://a", connection: .webSocket(WebSocketConfig()), workspaceId: workspaceId)
        let http = HTTPRequestModel(method: .post, url: "https://b", workspaceId: workspaceId)
        let snapshot = SidebarSnapshotBuilder.build(
            workspace: nil,
            requests: [webSocket.id: webSocket, http.id: http],
            draftIds: [webSocket.id, http.id],
            history: [],
            filter: "",
            connectedIds: [webSocket.id]
        )
        let drafts = (snapshot.sections.first { $0.key == .section(.drafts) }?.children ?? []).filter { $0.key != .addRow(.drafts) }
        #expect(drafts.map(\.badge) == [.webSocket, .method(.post)])
        #expect(drafts.map(\.isConnected) == [true, false])
        #expect(!drafts[0].hasSameContent(as: { var other = drafts[0]; other.isConnected = false; return other }()))
    }
}
