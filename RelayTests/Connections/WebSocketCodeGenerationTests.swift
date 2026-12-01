import Foundation
import Testing
@testable import Relay

/// Code export for WebSocket requests: the export data, and the generators Relay ships for them.
@MainActor
struct WebSocketCodeGenerationTests {
    private let runtime = ScriptRuntime()

    private func bundled(_ id: String) throws -> CodeGenerator {
        let entry = try #require(CodeGeneratorRegistry.bundledSources().first { $0.id == id }, "no bundled generator named \(id)")
        let manifest = try runtime.manifest(for: entry.source, id: entry.id)
        return CodeGenerator(manifest: manifest, source: entry.source, isBuiltIn: true, fileURL: nil)
    }

    private func generate(_ id: String, _ request: HTTPRequestModel, cookies: [StoredCookie] = []) throws -> CodeGenerationResult {
        try runtime.generate(bundled(id), request: CodeGenFixtures.exportRequest(for: request, cookies: cookies))
    }

    // MARK: - Export data

    @Test func anHTTPExportHasNoWebSocketData() throws {
        let export = try CodeGenFixtures.exportRequest(for: CodeGenFixtures.getWithQuery)
        let object = try #require(try export.jsonObject() as? [String: Any])

        #expect(export.kind == .http)
        #expect(object["kind"] as? String == "http")
        #expect(object["webSocket"] == nil)
    }

    @Test func aWebSocketExportCarriesItsSettingsAndMessages() throws {
        let export = try CodeGenFixtures.exportRequest(for: CodeGenFixtures.webSocketBearer)
        let object = try #require(try export.jsonObject() as? [String: Any])
        let webSocket = try #require(export.webSocket)

        #expect(object["kind"] as? String == "websocket")
        #expect(export.method == "GET")
        #expect(export.body.type == .none)
        #expect(export.url == "wss://stream.example.com/v1/feed?channel=updates")
        #expect(export.urlParts.scheme == "wss")
        #expect(export.auth == .bearer(token: "sk-test-123"))
        // Blank subprotocols are dropped and the rest trimmed, as connecting sends them.
        #expect(webSocket.subprotocols == ["graphql-transport-ws", "json"])
        #expect(!export.headers.contains { $0.name == "Sec-WebSocket-Protocol" })
        #expect(webSocket.messages.map(\.format) == ["text", "json", "binary"])
        #expect(webSocket.messages[2].text == "AAEC")
        #expect(webSocket.selectedMessageIndex == 1)
        #expect(webSocket.pingInterval == 30)
        #expect(webSocket.maximumMessageSize == WebSocketConfig.defaultMaximumMessageSize)
    }

    @Test func aTypedSubprotocolHeaderWinsOverTheList() throws {
        let export = try CodeGenFixtures.exportRequest(for: CodeGenFixtures.webSocketLocalTypedProtocol)

        #expect(export.webSocket?.subprotocols == [])
        #expect(export.headers.contains { $0.name == "Sec-WebSocket-Protocol" && $0.value == "chat" })
        // A local host typed without a scheme gets ws, as connecting does.
        #expect(export.url == "ws://localhost:8080/chat")
    }

    @Test func aURLThatIsAVariableExportsAsWritten() throws {
        let export = try CodeGenFixtures.exportRequest(for: CodeGenFixtures.webSocketTokenURL)
        #expect(export.url == "{{baseUrl}}/socket")
    }

    /// A WebSocket's handshake is signed as its https URL, so the export's signature has to be the
    /// one connecting sends.
    @Test func aSignedHandshakeIsSignedAsConnectingSignsIt() throws {
        var aws = AWSSigV4Auth()
        aws.accessKeyId = "AK"
        aws.secretAccessKey = "SK"
        aws.region = "us-east-1"
        aws.service = "execute-api"
        var request = HTTPRequestModel(
            url: "wss://abc.execute-api.us-east-1.amazonaws.com/prod",
            auth: .custom(.awsSigV4(aws)),
            workspaceId: UUID()
        )
        request.webSocket = WebSocketConfig()

        let export = try CodeGenFixtures.exportRequest(for: request, defaultUserAgent: nil)
        let signed = try #require(export.auth.headers)
        let date = try #require(signed.first { $0.name.caseInsensitiveCompare("X-Amz-Date") == .orderedSame }?.value)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        let signingDate = try #require(formatter.date(from: date))

        let handshake = try NetworkService.shared.buildHandshake(
            from: request,
            cookies: [],
            defaults: RequestBuildDefaults(userAgent: RequestPreferences.fallbackUserAgent, timeout: 30),
            signing: .fixed(signingDate)
        ).urlRequest
        let authorization = try #require(signed.first { $0.name.caseInsensitiveCompare("Authorization") == .orderedSame }?.value)
        #expect(authorization == handshake.value(forHTTPHeaderField: "Authorization"))
        #expect(export.url == "wss://abc.execute-api.us-east-1.amazonaws.com/prod")
    }

    @Test func aPresignedHandshakeKeepsItsWebSocketScheme() throws {
        var aws = AWSSigV4Auth()
        aws.accessKeyId = "AK"
        aws.secretAccessKey = "SK"
        aws.region = "us-east-1"
        aws.service = "execute-api"
        aws.placement = .query
        var request = HTTPRequestModel(url: "wss://abc.execute-api.us-east-1.amazonaws.com/prod", auth: .custom(.awsSigV4(aws)), workspaceId: UUID())
        request.webSocket = WebSocketConfig()

        let export = try CodeGenFixtures.exportRequest(for: request)
        #expect(export.url.hasPrefix("wss://abc.execute-api.us-east-1.amazonaws.com/prod?"))
        #expect(export.url.contains("X-Amz-Signature="))
    }

    @MainActor
    @Test func messagesAreResolvedWithTheRequestAndReportMissingVariables() throws {
        let appState = AppState(persistsChanges: false)
        let workspace = Workspace(name: "Main")
        appState.workspaces = [workspace]
        let workspaceId = workspace.id
        appState.setVariables(at: .workspace(workspaceId), to: [KeyValuePair(key: "channel", value: "news")])

        var request = HTTPRequestModel(url: "wss://example.com/socket", workspaceId: workspaceId)
        request.webSocket = WebSocketConfig(messages: [
            SavedMessage(name: "Join", format: .json, body: "{\"channel\":\"{{channel}}\",\"user\":\"{{user}}\"}"),
            SavedMessage(name: "Bytes", format: .binary, body: "e3t1c2VyfX0="),
        ])

        let resolved = try #require(appState.exportRequest(for: request))
        #expect(resolved.webSocket?.messages.first?.text == "{\"channel\":\"news\",\"user\":\"{{user}}\"}")
        #expect(resolved.webSocket?.messages.last?.text == "e3t1c2VyfX0=")
        #expect(resolved.meta.missingVariables == ["user"])

        let literal = try #require(appState.exportRequest(for: request, resolvingVariables: false))
        #expect(literal.webSocket?.messages.first?.text == "{\"channel\":\"{{channel}}\",\"user\":\"{{user}}\"}")
    }

    // MARK: - Bundled generators

    @Test func everyWebSocketGeneratorIsMarkedAsOne() throws {
        let ids = CodeGeneratorRegistry.bundledSources().map(\.id)
        let webSocket = ids.filter { $0.hasPrefix("ws-") }
        #expect(webSocket.count == 10)
        for id in ids {
            #expect(try bundled(id).manifest.kind == (id.hasPrefix("ws-") ? .webSocket : .http), "\(id) has the wrong kind")
        }
    }

    /// The raw handshake must hold everything connecting puts on the handshake request, plus the
    /// upgrade headers URLSession adds itself.
    @Test(arguments: ["webSocketBearer", "webSocketLocalTypedProtocol"])
    func rawHandshakeHasEveryHeaderConnectingSends(fixtureName: String) throws {
        let fixture = try #require(CodeGenFixtures.webSocketAll.first { $0.name == fixtureName })
        var request = fixture.request
        // Connecting puts the subprotocols on the handshake itself (`AppState.connect`).
        if let subprotocols = try CodeGenFixtures.exportRequest(for: request).webSocket?.subprotocols, !subprotocols.isEmpty {
            request.headers.append(KeyValuePair(key: "Sec-WebSocket-Protocol", value: subprotocols.joined(separator: ", ")))
            request.webSocket?.subprotocols = []
        }
        let handshake = try NetworkService.shared.buildHandshake(from: request, cookies: fixture.cookies, defaults: RequestBuildDefaults(userAgent: RequestPreferences.fallbackUserAgent, timeout: 30)).urlRequest
        let raw = try generate("ws-raw", fixture.request, cookies: fixture.cookies).code
        let lines = Set(raw.components(separatedBy: "\n"))

        for (name, value) in handshake.allHTTPHeaderFields ?? [:] where name != "User-Agent" {
            #expect(lines.contains("\(name): \(value)"), "raw handshake is missing \(name)")
        }
        #expect(lines.contains("User-Agent: \(CodeGenFixtures.userAgent)"))
        for header in ["Upgrade: websocket", "Connection: Upgrade", "Sec-WebSocket-Version: 13", "Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ=="] {
            #expect(lines.contains(header))
        }
    }

    @Test func rawRendersTheHandshake() throws {
        let raw = try generate("ws-raw", CodeGenFixtures.webSocketBearer).code
        #expect(raw == """
        GET /v1/feed?channel=updates HTTP/1.1
        Host: stream.example.com
        Upgrade: websocket
        Connection: Upgrade
        Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==
        Sec-WebSocket-Version: 13
        X-Client: relay
        User-Agent: Relay
        Authorization: Bearer sk-test-123
        Sec-WebSocket-Protocol: graphql-transport-ws, json


        """)
    }

    @Test func websocatPassesEverySetting() throws {
        let code = try generate("ws-websocat", CodeGenFixtures.webSocketBearer).code
        #expect(code == """
        websocat \\
          -H 'X-Client: relay' \\
          -H 'User-Agent: Relay' \\
          -H 'Authorization: Bearer sk-test-123' \\
          --protocol 'graphql-transport-ws, json' \\
          --ping-interval 30 \\
          -B 16777216 \\
          'wss://stream.example.com/v1/feed?channel=updates'
        """)
    }

    @Test func theBrowserGeneratorSaysWhichHeadersItCantSend() throws {
        let result = try generate("ws-browser", CodeGenFixtures.webSocketBearer)

        #expect(result.code.hasPrefix(#"const socket = new WebSocket("wss://stream.example.com/v1/feed?channel=updates", ["graphql-transport-ws", "json"]);"#))
        let warning = try #require(result.logs.first)
        #expect(warning.hasPrefix("warning: "))
        #expect(warning.contains("X-Client, Authorization"))
        #expect(!warning.contains("User-Agent"))
    }

    @Test func librariesTakeSubprotocolsInTheirOwnOption() throws {
        let fixture = CodeGenFixtures.webSocketBearer

        let node = try generate("ws-node-ws", fixture).code
        #expect(node.contains("new WebSocket(\"wss://stream.example.com/v1/feed?channel=updates\", [\"graphql-transport-ws\", \"json\"], {"))
        #expect(node.contains("setInterval(() => socket.ping(), 30000)"))
        #expect(!node.contains("Sec-WebSocket-Protocol"))

        let python = try generate("ws-python-websockets", fixture).code
        #expect(python.contains("subprotocols=[\"graphql-transport-ws\", \"json\"],"))
        #expect(python.contains("user_agent_header=\"Relay\","))
        #expect(python.contains("ping_interval=30,"))
        #expect(!python.contains("Sec-WebSocket-Protocol"))

        let go = try generate("ws-go-gorilla", fixture).code
        #expect(go.contains("Subprotocols: []string{\"graphql-transport-ws\", \"json\"},"))
        #expect(go.contains("time.NewTicker(30 * time.Second)"))

        let csharp = try generate("ws-csharp-clientwebsocket", fixture).code
        #expect(csharp.contains("socket.Options.AddSubProtocol(\"json\");"))
        #expect(csharp.contains("socket.Options.KeepAliveInterval = TimeSpan.FromSeconds(30);"))

        // These have no subprotocol option, so they send the header.
        for id in ["ws-swift-urlsession", "ws-kotlin-okhttp", "ws-java-okhttp"] {
            #expect(try generate(id, fixture).code.contains("\"Sec-WebSocket-Protocol\""), "\(id) drops the subprotocols")
        }
    }

    @Test func pingsAreOffUnlessTheRequestSendsThem() throws {
        let fixture = CodeGenFixtures.webSocketTokenURL
        #expect(try generate("ws-python-websockets", fixture).code.contains("ping_interval=None,"))
        #expect(try generate("ws-csharp-clientwebsocket", fixture).code.contains("KeepAliveInterval = TimeSpan.Zero;"))
        #expect(!(try generate("ws-node-ws", fixture).code.contains("ping")))
    }

    @Test func digestAuthIsExplainedRatherThanDropped() throws {
        let result = try generate("ws-node-ws", CodeGenFixtures.webSocketDigest)
        #expect(result.logs.contains { $0.contains("Relay can't connect a WebSocket with") })
    }

    @Test func certificateVerificationFollowsTheRequestsSettings() throws {
        var export = try CodeGenFixtures.exportRequest(for: CodeGenFixtures.webSocketBearer)
        var settings = ResolvedRequestSettings.defaults(in: UserDefaults(suiteName: UUID().uuidString)!)
        settings.verifiesCertificates = false
        export.settings = ExportRequest.Settings(settings)

        func code(_ id: String) throws -> String { try runtime.generate(bundled(id), request: export).code }
        #expect(try code("ws-websocat").hasPrefix("websocat -k"))
        #expect(try code("ws-node-ws").contains("rejectUnauthorized: false"))
        #expect(try code("ws-python-websockets").contains("ssl_context.verify_mode = ssl.CERT_NONE"))
        #expect(try code("ws-go-gorilla").contains("InsecureSkipVerify: true"))
        #expect(try code("ws-csharp-clientwebsocket").contains("RemoteCertificateValidationCallback"))
    }
}
