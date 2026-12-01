import Foundation
import Testing
@testable import Relay

struct JSONValueTests {
    @Test func decodesEachKindDistinctly() throws {
        let value = try JSONValue.decode(Data(#"{"b":true,"i":1,"d":1.5,"s":"x","n":null,"a":[1,"y"]}"#.utf8))

        #expect(value["b"] == .bool(true))
        #expect(value["i"] == .integer(1))
        #expect(value["d"] == .double(1.5))
        #expect(value["s"] == .string("x"))
        #expect(value["n"] == .null)
        #expect(value["a"] == .array([.integer(1), .string("y")]))
    }

    @Test func roundTripsWithSortedKeys() throws {
        let value: JSONValue = ["z": 1, "a": ["nested": true], "url": "http://x/y"]
        let text = value.encodedString()

        #expect(text == #"{"a":{"nested":true},"url":"http://x/y","z":1}"#)
        #expect(try JSONValue.decode(Data(text.utf8)) == value)
    }
}

struct MCPDispatcherTests {
    private let dispatcher = MCPDispatcher(serverVersion: "9.9") { name, arguments in
        guard name == "echo" else { return .unknownTool }
        return .result(.success(.object(arguments.raw)))
    }

    private func send(_ json: String) async throws -> JSONValue? {
        guard let data = await dispatcher.handle(Data(json.utf8)) else { return nil }
        return try JSONValue.decode(data)
    }

    @Test func initializeEchoesASupportedVersion() async throws {
        let response = try #require(try await send(
            #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26","capabilities":{}}}"#
        ))

        #expect(response["id"] == .integer(1))
        #expect(response["result"]?["protocolVersion"] == "2025-03-26")
        #expect(response["result"]?["serverInfo"]?["name"] == "relay")
        #expect(response["result"]?["serverInfo"]?["version"] == "9.9")
        #expect(response["result"]?["capabilities"]?["tools"] != nil)
    }

    @Test func initializeOffersTheLatestVersionForAnUnknownOne() async throws {
        let response = try #require(try await send(
            #"{"jsonrpc":"2.0","id":"a","method":"initialize","params":{"protocolVersion":"1999-01-01"}}"#
        ))

        #expect(response["id"] == "a")
        #expect(response["result"]?["protocolVersion"] == .string(MCPDispatcher.latestProtocolVersion))
    }

    @Test func pingReturnsAnEmptyResult() async throws {
        let response = try #require(try await send(#"{"jsonrpc":"2.0","id":7,"method":"ping"}"#))
        #expect(response["result"] == [:])
    }

    @Test func toolsListAdvertisesEveryToolWithAnObjectSchema() async throws {
        let dispatcher = MCPDispatcher(serverVersion: "1") { _, _ in .unknownTool }
        let data = try #require(await dispatcher.handle(Data(#"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#.utf8)))
        let tools = try #require(try JSONValue.decode(data)["result"]?["tools"]?.arrayValue)

        #expect(tools.compactMap { $0["name"]?.stringValue } == [
            "list_requests", "get_active_workspace", "add_draft", "add_draft_from_curl", "import_openapi", "import_collection", "export_collection",
            "list_generators", "get_generator",
            "generate_code", "test_generator", "create_generator", "get_scripts", "set_scripts", "get_request", "update_request", "send_request",
            "list_variables", "set_variables", "get_auth", "set_auth", "create_folder", "move_item", "rename_item", "delete_item",
            "get_response", "list_history"
        ])
        #expect(tools.allSatisfy { $0["inputSchema"]?["type"] == "object" })
    }

    @Test func toolsCallWrapsTheResult() async throws {
        let response = try #require(try await send(
            #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"echo","arguments":{"x":1}}}"#
        ))

        #expect(response["result"]?["isError"] == false)
        #expect(response["result"]?["structuredContent"] == ["x": 1])
        #expect(response["result"]?["content"]?.arrayValue?.first?["type"] == "text")
    }

    @Test func unknownToolIsAnInvalidParamsError() async throws {
        let response = try #require(try await send(
            #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"nope"}}"#
        ))
        #expect(response["error"]?["code"] == .integer(Int64(JSONRPCError.invalidParams)))
    }

    @Test func nonObjectArgumentsAreAnInvalidParamsError() async throws {
        let response = try #require(try await send(
            #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"echo","arguments":[1]}}"#
        ))
        #expect(response["error"]?["code"] == .integer(Int64(JSONRPCError.invalidParams)))
    }

    @Test func protocolErrors() async throws {
        let parse = try #require(try await send("{not json"))
        #expect(parse["error"]?["code"] == .integer(Int64(JSONRPCError.parseError)))
        #expect(parse["id"] == .null)

        let batch = try #require(try await send(#"[{"jsonrpc":"2.0","id":1,"method":"ping"}]"#))
        #expect(batch["error"]?["code"] == .integer(Int64(JSONRPCError.invalidRequest)))

        let wrongVersion = try #require(try await send(#"{"jsonrpc":"1.0","id":1,"method":"ping"}"#))
        #expect(wrongVersion["error"]?["code"] == .integer(Int64(JSONRPCError.invalidRequest)))

        let missingMethod = try #require(try await send(#"{"jsonrpc":"2.0","id":1}"#))
        #expect(missingMethod["error"]?["code"] == .integer(Int64(JSONRPCError.invalidRequest)))

        let unknownMethod = try #require(try await send(#"{"jsonrpc":"2.0","id":1,"method":"resources/list"}"#))
        #expect(unknownMethod["error"]?["code"] == .integer(Int64(JSONRPCError.methodNotFound)))
    }

    @Test func notificationsAndClientResponsesGetNoReply() async throws {
        #expect(try await send(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#) == nil)
        #expect(try await send(#"{"jsonrpc":"2.0","method":"unknown/notification"}"#) == nil)
        #expect(try await send(#"{"jsonrpc":"2.0","id":5,"result":{}}"#) == nil)
    }
}

struct HTTPRequestParserTests {
    private func parse(_ text: String, limits: HTTPRequestParser.Limits = .init()) -> HTTPRequestParser.Outcome {
        HTTPRequestParser.parse(Data(text.utf8), limits: limits)
    }

    private func failureStatus(_ outcome: HTTPRequestParser.Outcome) -> Int? {
        if case .failure(let status, _) = outcome { return status }
        return nil
    }

    @Test func parsesACompleteRequest() throws {
        let text = "POST /mcp?x=1 HTTP/1.1\r\nHost: 127.0.0.1:1\r\nContent-Type: application/json\r\nContent-Length: 2\r\n\r\n{}"
        guard case .request(let request, let consumed) = parse(text) else {
            Issue.record("expected a request")
            return
        }

        #expect(request.method == "POST")
        #expect(request.path == "/mcp")
        #expect(request.headers["content-type"] == "application/json")
        #expect(request.body == Data("{}".utf8))
        #expect(consumed == text.utf8.count)
        #expect(request.keepAlive)
    }

    @Test func waitsForTheRestOfTheHeadersAndBody() {
        if case .needMoreData = parse("POST /mcp HTTP/1.1\r\nContent-Le") {} else { Issue.record("headers incomplete") }
        if case .needMoreData = parse("POST /mcp HTTP/1.1\r\nContent-Length: 5\r\n\r\n{}") {} else { Issue.record("body incomplete") }
    }

    @Test func leavesAPipelinedRequestInTheBuffer() throws {
        let first = "GET /a HTTP/1.1\r\nHost: x\r\n\r\n"
        let second = "GET /b HTTP/1.1\r\nHost: x\r\n\r\n"
        guard case .request(let request, let consumed) = parse(first + second) else {
            Issue.record("expected a request")
            return
        }
        #expect(request.path == "/a")
        #expect(consumed == first.utf8.count)
    }

    @Test func rejectsBadRequests() {
        #expect(failureStatus(parse("POST /mcp HTTP/1.1\r\nHost: x\r\n\r\n")) == 411)
        #expect(failureStatus(parse("POST /mcp HTTP/1.1\r\nContent-Length: 99999999\r\n\r\n")) == 413)
        #expect(failureStatus(parse("POST /mcp HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n")) == 501)
        #expect(failureStatus(parse("garbage\r\n\r\n")) == 400)
        #expect(failureStatus(parse("POST /mcp HTTP/1.1\r\nContent-Length: 1\r\nContent-Length: 2\r\n\r\n")) == 400)
        #expect(failureStatus(parse("POST /mcp HTTP/1.1\r\nContent-Length: -1\r\n\r\n")) == 400)
        #expect(failureStatus(parse("GET / HTTP/1.1\r\nX: a\r\n folded\r\n\r\n")) == 400)

        var small = HTTPRequestParser.Limits()
        small.maxHeaderBytes = 16
        #expect(failureStatus(parse("GET / HTTP/1.1\r\nX-Long-Header: value", limits: small)) == 431)
    }

    @Test func keepAliveFollowsTheHTTPVersion() {
        let http10 = HTTPRequest(method: "GET", target: "/", version: "HTTP/1.0", headers: [:], body: Data())
        let http10KeepAlive = HTTPRequest(method: "GET", target: "/", version: "HTTP/1.0", headers: ["connection": "keep-alive"], body: Data())
        let http11Close = HTTPRequest(method: "GET", target: "/", version: "HTTP/1.1", headers: ["connection": "close"], body: Data())

        #expect(!http10.keepAlive)
        #expect(http10KeepAlive.keepAlive)
        #expect(!http11Close.keepAlive)
    }
}

struct MCPHTTPRouterTests {
    private let token = "relay_secret"
    private let port: UInt16 = 47823

    private var router: MCPHTTPRouter {
        MCPHTTPRouter(token: token, port: port, dispatcher: MCPDispatcher(serverVersion: "1") { _, _ in .unknownTool })
    }

    private func request(
        method: String = "POST",
        path: String = "/mcp",
        headers: [String: String] = [:],
        body: String = #"{"jsonrpc":"2.0","id":1,"method":"ping"}"#
    ) -> HTTPRequest {
        var allHeaders = [
            "host": "127.0.0.1:\(port)",
            "authorization": "Bearer \(token)",
            "content-type": "application/json"
        ]
        allHeaders.merge(headers) { _, new in new }
        return HTTPRequest(method: method, target: path, version: "HTTP/1.1", headers: allHeaders.filter { !$0.value.isEmpty }, body: Data(body.utf8))
    }

    @Test func servesAnAuthorizedPost() async throws {
        let response = await router.handle(request())
        #expect(response.status == 200)
        #expect(response.header("Content-Type") == "application/json")
        #expect(try JSONValue.decode(response.body)["result"] == [:])
    }

    @Test func acceptsLocalhostNamesAndOrigins() async {
        #expect(await router.handle(request(headers: ["host": "localhost:\(port)"])).status == 200)
        #expect(await router.handle(request(headers: ["origin": "http://localhost:3000"])).status == 200)
        #expect(await router.handle(request(headers: ["authorization": "bearer \(token)"])).status == 200)
    }

    @Test func rejectsUnauthorizedRequests() async {
        let missing = await router.handle(request(headers: ["authorization": ""]))
        #expect(missing.status == 401)
        #expect(missing.header("WWW-Authenticate") != nil)
        #expect(await router.handle(request(headers: ["authorization": "Bearer wrong"])).status == 401)
        #expect(await router.handle(request(headers: ["authorization": "Basic \(token)"])).status == 401)
    }

    @Test func rejectsForeignHostsAndOrigins() async {
        #expect(await router.handle(request(headers: ["origin": "https://evil.com"])).status == 403)
        #expect(await router.handle(request(headers: ["host": "evil.com:\(port)"])).status == 403)
        #expect(await router.handle(request(headers: ["host": "127.0.0.1:1"])).status == 403)
        #expect(await router.handle(request(headers: ["host": ""])).status == 403)
    }

    @Test func rejectsOtherPathsMethodsAndHeaders() async {
        #expect(await router.handle(request(path: "/other")).status == 404)

        let get = await router.handle(request(method: "GET"))
        #expect(get.status == 405)
        #expect(get.header("Allow") == "POST")
        #expect(await router.handle(request(method: "DELETE")).status == 405)

        #expect(await router.handle(request(headers: ["mcp-protocol-version": "1999-01-01"])).status == 400)
        #expect(await router.handle(request(headers: ["content-type": "text/plain"])).status == 415)
    }

    @Test func acceptsNotificationsWith202() async {
        let response = await router.handle(request(body: #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#))
        #expect(response.status == 202)
        #expect(response.body.isEmpty)
    }
}

struct MCPTokenTests {
    @Test func generatesDistinctURLSafeTokens() {
        let first = MCPToken.generate()
        let second = MCPToken.generate()

        #expect(first != second)
        #expect(first.hasPrefix("relay_"))
        #expect(first.count == "relay_".count + 43)
        #expect(first.dropFirst(6).allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" })
    }

    @Test func comparesTokens() {
        #expect(MCPToken.constantTimeEquals("abc", "abc"))
        #expect(!MCPToken.constantTimeEquals("abc", "abd"))
        #expect(!MCPToken.constantTimeEquals("abc", "abcd"))
    }
}
