import Foundation
import Testing
@testable import Relay

private func okSender(body: String = "{}", headers: [KeyValuePair] = []) -> AppState.RequestSender {
    { request, _ in
        NetworkService.SendOutcome.received(NetworkService.SendResult(
            response: HTTPResponseModel(statusCode: 200, statusText: "OK", headers: headers, bodyData: Data(body.utf8), mimeType: "application/json", requestId: request.id),
            setCookies: []
        ))
    }
}

@MainActor
struct MCPRequestToolsTests {
    @Test func getRequestReturnsTheRequestAsWritten() async {
        let fixture = await MCPFixture()
        let result = await fixture.call("get_request", ["requestId": .string(fixture.nestedRequest.id.uuidString)])

        #expect(!result.isError)
        #expect(result.structured["method"] == "POST")
        #expect(result.structured["url"] == "https://api.example.com/users")
        #expect(result.structured["body"]?["type"] == "json")
        #expect(result.structured["isDraft"] == false)
    }

    @Test func getRequestHidesSecrets() async {
        let fixture = await MCPFixture()
        var request = fixture.topLevelRequest
        request.headers = [
            KeyValuePair(key: "X-Api-Key", value: "{{apiKey}}"),
            KeyValuePair(key: "Authorization", value: "Bearer literal-token"),
            KeyValuePair(key: "X-Echo", value: "contains secret-key here"),
        ]
        request.auth = .custom(.bearer(token: "stored-bearer-token"))
        fixture.appState.requests[request.id] = request

        let result = await fixture.call("get_request", ["requestId": .string(request.id.uuidString)])
        let text = result.text
        #expect(text.contains("{{apiKey}}"))
        #expect(!text.contains("literal-token"))
        #expect(!text.contains("secret-key"))
        #expect(!text.contains("stored-bearer-token"))
        #expect(result.structured["auth"]?["fields"]?["token"] == "[secret]")
    }

    @Test func getRequestCanIncludeTheLastResponse() async {
        let fixture = await MCPFixture()
        let id = fixture.topLevelRequest.id
        let none = await fixture.call("get_request", ["requestId": .string(id.uuidString), "includeLastResponse": true])
        #expect(none.structured["lastResponse"] == .null)

        fixture.appState.responses[id] = HTTPResponseModel(statusCode: 401, statusText: "Unauthorized", requestId: id)
        let some = await fixture.call("get_request", ["requestId": .string(id.uuidString), "includeLastResponse": true])
        #expect(some.structured["lastResponse"]?["status"] == 401)
    }

    @Test func updateChangesOnlyWhatsGiven() async {
        let fixture = await MCPFixture()
        let id = fixture.nestedRequest.id
        let result = await fixture.call("update_request", ["requestId": .string(id.uuidString), "name": "Renamed"])

        #expect(!result.isError)
        #expect(result.structured["changed"] == true)
        #expect(fixture.appState.requests[id]?.name == "Renamed")
        #expect(fixture.appState.requests[id]?.body == .json("{\"name\":\"Ada\"}"))
        #expect(fixture.appState.requests[id]?.url == "https://api.example.com/users")
    }

    @Test func updateReportsNoChange() async {
        let fixture = await MCPFixture()
        let result = await fixture.call("update_request", ["requestId": .string(fixture.nestedRequest.id.uuidString), "name": "Create User"])
        #expect(result.structured["changed"] == false)
    }

    @Test func aQueryInTheURLBecomesRows() async {
        let fixture = await MCPFixture()
        let id = fixture.topLevelRequest.id
        _ = await fixture.call("update_request", ["requestId": .string(id.uuidString), "url": "https://api.example.com/users?page=2"])
        #expect(fixture.appState.requests[id]?.url == "https://api.example.com/users")
        #expect(fixture.appState.requests[id]?.queryParams.map(\.key) == ["page"])
    }

    @Test func aHiddenValueIsKept() async {
        let fixture = await MCPFixture()
        var request = fixture.topLevelRequest
        request.headers = [KeyValuePair(key: "Authorization", value: "Bearer real-value")]
        fixture.appState.requests[request.id] = request

        let result = await fixture.call("update_request", [
            "requestId": .string(request.id.uuidString),
            "headers": [["key": "authorization", "value": "[redacted]"], ["key": "Accept", "value": "*/*"]],
        ])
        #expect(!result.isError)
        #expect(fixture.appState.requests[request.id]?.headers.first?.value == "Bearer real-value")
    }

    @Test func aPlaceholderWithNothingToKeepIsRefused() async {
        let fixture = await MCPFixture()
        let result = await fixture.call("update_request", [
            "requestId": .string(fixture.topLevelRequest.id.uuidString),
            "headers": [["key": "X-New", "value": "[redacted]"]],
        ])
        #expect(result.isError)
    }

    @Test func aPlaceholderCantBeWrittenIntoABody() async {
        let fixture = await MCPFixture()
        let result = await fixture.call("update_request", [
            "requestId": .string(fixture.nestedRequest.id.uuidString),
            "body": ["type": "json", "content": #"{"token":"[redacted]"}"#],
        ])
        #expect(result.isError)
        #expect(fixture.appState.requests[fixture.nestedRequest.id]?.body == .json("{\"name\":\"Ada\"}"))
    }

    @Test func setAndRemoveChangeOnlyTheRowsTheyName() async throws {
        let fixture = await MCPFixture()
        var request = fixture.topLevelRequest
        request.headers = [
            KeyValuePair(key: "Accept", value: "*/*"),
            KeyValuePair(key: "Authorization", value: "Bearer real-value"),
            KeyValuePair(key: "X-Debug", value: "1"),
            KeyValuePair(key: "accept", value: "text/html"),
        ]
        request.queryParams = [KeyValuePair(key: "page", value: "1"), KeyValuePair(key: "Page", value: "x")]
        fixture.appState.requests[request.id] = request

        let result = await fixture.call("update_request", [
            "requestId": .string(request.id.uuidString),
            "setHeaders": [["key": "ACCEPT", "value": "application/json"], ["key": "X-New", "value": "2"]],
            "removeHeaders": ["x-debug"],
            "setQueryParams": [["key": "page", "value": "2"]],
        ])
        #expect(!result.isError, "\(result.text)")

        let updated = try #require(fixture.appState.requests[request.id])
        #expect(updated.headers.map(\.key) == ["ACCEPT", "Authorization", "X-New"])
        #expect(updated.headers.map(\.value) == ["application/json", "Bearer real-value", "2"])
        #expect(updated.headers[0].id == request.headers[0].id)
        #expect(updated.queryParams.map(\.value) == ["2", "x"])
    }

    @Test func aSetRowCanKeepItsHiddenValue() async {
        let fixture = await MCPFixture()
        var request = fixture.topLevelRequest
        request.headers = [KeyValuePair(key: "Authorization", value: "Bearer real-value")]
        fixture.appState.requests[request.id] = request

        let result = await fixture.call("update_request", [
            "requestId": .string(request.id.uuidString),
            "setHeaders": [["key": "Authorization", "value": "[redacted]", "enabled": false]],
        ])
        #expect(!result.isError)
        #expect(fixture.appState.requests[request.id]?.headers.first?.value == "Bearer real-value")
        #expect(fixture.appState.requests[request.id]?.headers.first?.enabled == false)
    }

    @Test func replacingAndPatchingRowsTogetherIsRefused() async {
        let fixture = await MCPFixture()
        let id = fixture.topLevelRequest.id
        let headers = await fixture.call("update_request", [
            "requestId": .string(id.uuidString),
            "headers": [["key": "A", "value": "1"]],
            "removeHeaders": ["B"],
        ])
        let query = await fixture.call("update_request", [
            "requestId": .string(id.uuidString),
            "queryParams": [],
            "setQueryParams": [["key": "a", "value": "1"]],
        ])
        #expect(headers.isError)
        #expect(query.isError)
        #expect(fixture.appState.requests[id] == fixture.topLevelRequest)
    }

    @Test func aChangedBodyTypeKeepsTheOldBody() async {
        let fixture = await MCPFixture()
        let id = fixture.nestedRequest.id
        _ = await fixture.call("update_request", ["requestId": .string(id.uuidString), "body": ["type": "raw", "content": "hi"]])
        #expect(fixture.appState.requests[id]?.body.bodyType == .raw)
        #expect(fixture.appState.requests[id]?.inactiveBodies.first?.bodyType == .json)
    }

    @Test func updateCantChangeAWebSocketsMethod() async {
        let fixture = await MCPFixture()
        var request = fixture.topLevelRequest
        request.connection = .webSocket(WebSocketConfig.starter())
        fixture.appState.requests[request.id] = request
        #expect(await fixture.call("update_request", ["requestId": .string(request.id.uuidString), "method": "POST"]).isError)
    }

    @Test func updateRefusesAReadOnlyWorkspace() async {
        let fixture = await MCPFixture()
        fixture.appState.workspaceFileIssues[fixture.workspace.id] = [WorkspaceFileIssue(path: "x.json", message: "bad")]
        #expect(await fixture.call("update_request", ["requestId": .string(fixture.topLevelRequest.id.uuidString), "name": "N"]).isError)
    }

    @Test func updateIsUndoableInAWindow() async {
        let fixture = await MCPFixture()
        let undoManager = UndoManager()
        undoManager.groupsByEvent = false
        let registrar = UndoRegistrar()
        registrar.undoManager = undoManager
        let host = MCPToolHost(appState: fixture.appState, context: MCPToolContext(scopedWorkspaceId: fixture.workspace.id, undo: registrar, revealsCredentialsInCode: false))

        undoManager.beginUndoGrouping()
        _ = await host.call(name: "update_request", arguments: MCPArguments(["requestId": .string(fixture.nestedRequest.id.uuidString), "name": "Renamed"]))
        undoManager.endUndoGrouping()
        #expect(fixture.appState.requests[fixture.nestedRequest.id]?.name == "Renamed")

        undoManager.undo()
        #expect(fixture.appState.requests[fixture.nestedRequest.id]?.name == "Create User")
    }

    @Test func listCanFilterAndLimit() async {
        let fixture = await MCPFixture()
        let filtered = await fixture.call("list_requests", ["query": "create"])
        #expect(filtered.structured["totalCount"] == 1)
        #expect(filtered.structured["requests"]?.arrayValue?.first?["name"] == "Create User")

        let limited = await fixture.call("list_requests", ["limit": 1])
        #expect(limited.structured["requests"]?.arrayValue?.count == 1)
        #expect(limited.structured["totalCount"] == 3)
    }

    @Test func aFolderInThePathMatches() async {
        let fixture = await MCPFixture()
        #expect(await fixture.call("list_requests", ["query": "admin"]).structured["totalCount"] == 1)
    }
}

@MainActor
struct MCPSendRequestTests {
    @Test func returnsTheResponse() async {
        let fixture = await MCPFixture(sender: okSender(body: #"{"hello":"world"}"#))
        let id = fixture.topLevelRequest.id
        let result = await fixture.call("send_request", ["requestId": .string(id.uuidString)])

        #expect(!result.isError)
        #expect(result.structured["status"] == 200)
        #expect(result.structured["body"]?.stringValue?.contains("world") == true)
        #expect(fixture.appState.responses[id]?.statusCode == 200)
        #expect(fixture.appState.history.count == 1)
    }

    @Test func hidesSecretsInTheResponse() async {
        let headers = [KeyValuePair(key: "Set-Cookie", value: "sid=cookievalue123; Path=/"), KeyValuePair(key: "X-Note", value: "cookievalue123")]
        let fixture = await MCPFixture(sender: okSender(body: #"{"echo":"secret-key","password":"hunter22"}"#, headers: headers))
        let result = await fixture.call("send_request", ["requestId": .string(fixture.topLevelRequest.id.uuidString)])

        #expect(!result.text.contains("secret-key"))
        #expect(!result.text.contains("hunter22"))
        #expect(!result.text.contains("cookievalue123"))
    }

    @Test func capsALargeBody() async {
        let body = String(repeating: "a", count: MCPToolHost.maxResponseBodyCharacters + 100)
        let fixture = await MCPFixture(sender: { request, _ in
            NetworkService.SendOutcome.received(NetworkService.SendResult(response: HTTPResponseModel(statusCode: 200, bodyData: Data(body.utf8), requestId: request.id), setCookies: []))
        })
        let result = await fixture.call("send_request", ["requestId": .string(fixture.topLevelRequest.id.uuidString)])
        #expect(result.structured["bodyTruncated"] == true)
        #expect(result.structured["body"]?.stringValue?.count == MCPToolHost.maxResponseBodyCharacters)
    }

    @Test func leavesOutABinaryBody() async {
        let fixture = await MCPFixture(sender: { request, _ in
            NetworkService.SendOutcome.received(NetworkService.SendResult(response: HTTPResponseModel(statusCode: 200, bodyData: Data([0xFF, 0xD8, 0x00, 0xFF]), requestId: request.id), setCookies: []))
        })
        let result = await fixture.call("send_request", ["requestId": .string(fixture.topLevelRequest.id.uuidString)])
        #expect(result.structured["body"] == nil)
        #expect(result.structured["bodyOmitted"]?.stringValue?.contains("binary") == true)
    }

    @Test func aFailedSendIsAnError() async {
        let fixture = await MCPFixture(sender: { request, _ in
            NetworkService.SendOutcome.failed(NetworkService.SendFailure(.transport(.cannotConnectToHost), "Could not connect", requestId: request.id))
        })
        let result = await fixture.call("send_request", ["requestId": .string(fixture.topLevelRequest.id.uuidString)])
        #expect(result.isError)
        #expect(result.text.contains("Could not connect"))
    }

    @Test func refusesAWebSocket() async {
        let fixture = await MCPFixture(sender: okSender())
        var request = fixture.topLevelRequest
        request.connection = .webSocket(WebSocketConfig.starter())
        fixture.appState.requests[request.id] = request
        #expect(await fixture.call("send_request", ["requestId": .string(request.id.uuidString)]).isError)
    }

    @Test func refusesAnEmptyURL() async {
        let fixture = await MCPFixture(sender: okSender())
        fixture.appState.requests[fixture.topLevelRequest.id]?.url = "  "
        let result = await fixture.call("send_request", ["requestId": .string(fixture.topLevelRequest.id.uuidString)])
        #expect(result.isError)
        #expect(result.text.contains("no URL"))
    }

    @Test func aStreamLimitOutOfRangeIsRefused() async {
        let fixture = await MCPFixture(sender: okSender())
        #expect(await fixture.call("send_request", ["requestId": .string(fixture.topLevelRequest.id.uuidString), "maxStreamSeconds": 100]).isError)
    }
}

@MainActor
struct AwaitedSendTests {
    @Test func refusesARequestAlreadySending() async {
        let gate = Gate()
        let fixture = await MCPFixture(sender: { request, _ in
            await gate.wait()
            return NetworkService.SendOutcome.received(NetworkService.SendResult(response: HTTPResponseModel(statusCode: 200, requestId: request.id), setCookies: []))
        })
        let id = fixture.topLevelRequest.id
        fixture.appState.sendRequest(id)

        guard case .refused = await fixture.appState.sendRequestAndWait(id) else {
            Issue.record("Expected a refusal")
            return
        }
        await gate.open()
    }

    @Test func cancellingTheCallerEndsTheWaitAndTheSend() async {
        let fixture = await MCPFixture(sender: { request, _ in
            try? await Task.sleep(for: .seconds(30))
            return NetworkService.SendOutcome.received(NetworkService.SendResult(response: HTTPResponseModel(statusCode: 200, requestId: request.id), setCookies: []))
        })
        let id = fixture.topLevelRequest.id
        let appState = fixture.appState
        let waiting = Task { await appState.sendRequestAndWait(id) }
        #expect(await eventually { appState.loadingRequests.contains(id) })

        waiting.cancel()
        guard case .abandoned = await waiting.value else {
            Issue.record("Expected abandoned")
            return
        }
        #expect(appState.history.isEmpty)
        #expect(!appState.loadingRequests.contains(id))
    }

    @Test func aUserCancelEndsTheWait() async {
        let fixture = await MCPFixture(sender: { request, _ in
            try? await Task.sleep(for: .seconds(30))
            return NetworkService.SendOutcome.received(NetworkService.SendResult(response: HTTPResponseModel(statusCode: 200, requestId: request.id), setCookies: []))
        })
        let id = fixture.topLevelRequest.id
        let appState = fixture.appState
        let waiting = Task { await appState.sendRequestAndWait(id) }
        #expect(await eventually { appState.loadingRequests.contains(id) })

        appState.cancelRequest(id)
        guard case .abandoned = await waiting.value else {
            Issue.record("Expected abandoned")
            return
        }
    }

    @Test func aNewerSendSupersedesWithoutBeingCancelled() async {
        let gate = Gate()
        let fixture = await MCPFixture(sender: { request, _ in
            await gate.wait()
            return NetworkService.SendOutcome.received(NetworkService.SendResult(response: HTTPResponseModel(statusCode: 200, requestId: request.id), setCookies: []))
        })
        let id = fixture.topLevelRequest.id
        let appState = fixture.appState
        let waiting = Task { await appState.sendRequestAndWait(id) }
        #expect(await eventually { appState.loadingRequests.contains(id) })

        appState.sendRequest(id)
        guard case .abandoned = await waiting.value else {
            Issue.record("Expected abandoned")
            return
        }
        #expect(appState.loadingRequests.contains(id), "The newer send carries on")
        await gate.open()
        #expect(await eventually { appState.responses[id] != nil })
    }

    @Test func aPreRequestFailureFinishes() async {
        let fixture = await MCPFixture(sender: okSender())
        let id = fixture.topLevelRequest.id
        fixture.appState.requests[id]?.scripts = ScriptSet(preRequest: "throw new Error('nope')")
        fixture.appState.approveScripts(of: .request(id))

        guard case .finished(let response) = await fixture.appState.sendRequestAndWait(id) else {
            Issue.record("Expected a finished send")
            return
        }
        #expect(response.statusCode == 0)
    }

    @Test func stopsAStreamAtItsLimit() async {
        let gate = Gate()
        let fixture = await MCPFixture(sender: { request, context in
            context.streamControl?.onStop { Task { await gate.open() } }
            context.streamObserver?(.head(StreamHead(statusCode: 200, headers: [], mimeType: "text/event-stream")))
            await gate.wait()
            var transcript = MessageTranscript(messages: [TranscriptMessage(offset: 0, kind: .event, text: "tick")])
            transcript.endReason = context.streamControl?.isStopRequested == true ? .stoppedByUser : .serverClosed
            return NetworkService.SendOutcome.received(NetworkService.SendResult(response: HTTPResponseModel(statusCode: 200, requestId: request.id, transcript: transcript), setCookies: []))
        })
        guard case .finished(let response) = await fixture.appState.sendRequestAndWait(fixture.topLevelRequest.id, streamLimit: .milliseconds(150)) else {
            Issue.record("Expected a finished send")
            return
        }
        #expect(response.transcript?.endReason == .stoppedByUser)
    }

    @Test func abandonsWhatRunsPastTheOverallLimit() async {
        let fixture = await MCPFixture(sender: { request, _ in
            try? await Task.sleep(for: .seconds(30))
            return NetworkService.SendOutcome.received(NetworkService.SendResult(response: HTTPResponseModel(statusCode: 200, requestId: request.id), setCookies: []))
        })
        guard case .abandoned = await fixture.appState.sendRequestAndWait(fixture.topLevelRequest.id, overallLimit: .milliseconds(150)) else {
            Issue.record("Expected abandoned")
            return
        }
    }
}

@MainActor
struct MCPScopedToolsTests {
    private func scoped(_ fixture: MCPFixture) -> MCPToolHost {
        MCPToolHost(appState: fixture.appState, context: MCPToolContext(scopedWorkspaceId: fixture.workspace.id, undo: nil, revealsCredentialsInCode: false))
    }

    private func call(_ host: MCPToolHost, _ name: String, _ arguments: [String: JSONValue] = [:]) async -> MCPToolResult {
        guard case .result(let result) = await host.call(name: name, arguments: MCPArguments(arguments)) else {
            return .failure("unknown")
        }
        return result
    }

    private func fixtureWithForeignRequest() async -> (MCPFixture, HTTPRequestModel) {
        let fixture = await MCPFixture(sender: okSender())
        let foreign = HTTPRequestModel(name: "Foreign", url: "https://other.example.com", workspaceId: fixture.otherWorkspace.id)
        fixture.appState.requests[foreign.id] = foreign
        fixture.appState.draftIds.append(foreign.id)
        return (fixture, foreign)
    }

    @Test func cantReachAnotherWorkspacesRequest() async {
        let (fixture, foreign) = await fixtureWithForeignRequest()
        let host = scoped(fixture)
        #expect(await call(host, "get_request", ["requestId": .string(foreign.id.uuidString)]).isError)
        #expect(await call(host, "send_request", ["requestId": .string(foreign.id.uuidString)]).isError)
        #expect(await call(host, "update_request", ["requestId": .string(foreign.id.uuidString), "name": "x"]).isError)
        #expect(fixture.appState.requests[foreign.id]?.name == "Foreign")
    }

    @Test func listShowsOnlyItsWorkspace() async {
        let (fixture, foreign) = await fixtureWithForeignRequest()
        let result = await call(scoped(fixture), "list_requests")
        #expect(result.structured["workspaces"]?.arrayValue?.count == 1)
        #expect(!result.text.contains(foreign.id.uuidString))
    }

    @Test func everyIdArgumentIsScopeCheckedBeforeTheToolRuns() async throws {
        let (fixture, foreign) = await fixtureWithForeignRequest()
        let foreignCollection = try #require(fixture.appState.createCollection(in: fixture.otherWorkspace.id, name: "Foreign API", undoWith: nil))
        let foreignFolder = try #require(fixture.appState.createFolder(in: .collection(foreignCollection), name: "Admin", undoWith: nil))
        let host = scoped(fixture)
        let own = JSONValue.string(fixture.topLevelRequest.id.uuidString)

        #expect(await call(host, "get_scripts", ["collectionId": .string(foreignCollection.uuidString)]).isError)
        #expect(await call(host, "get_scripts", ["folderId": .string(foreignFolder.uuidString)]).isError)
        #expect(await call(host, "export_collection", ["collectionId": .string(foreignCollection.uuidString), "format": "postman"]).isError)
        #expect(await call(host, "list_history", ["requestId": .string(foreign.id.uuidString)]).isError)
        // An argument the tool would have ignored is still checked.
        #expect(await call(host, "get_auth", ["requestId": own, "workspaceId": .string(fixture.otherWorkspace.id.uuidString)]).isError)
        #expect(await call(host, "get_request", ["requestId": own, "collectionId": .string(foreignCollection.uuidString)]).isError)
        #expect(!(await call(host, "get_request", ["requestId": own])).isError)
    }

    @Test func cantBeTalkedIntoAnotherWorkspace() async {
        let (fixture, _) = await fixtureWithForeignRequest()
        let result = await call(scoped(fixture), "list_requests", ["workspaceId": .string(fixture.otherWorkspace.id.uuidString)])
        #expect(result.isError)
    }

    @Test func aDraftWithNoWorkspaceStaysInReachAndAdoptsTheChats() async {
        let fixture = await MCPFixture(sender: okSender())
        let loose = HTTPRequestModel(name: "Loose", url: "https://example.com", workspaceId: HTTPRequestModel.unassignedWorkspaceId)
        fixture.appState.requests[loose.id] = loose
        fixture.appState.draftIds.append(loose.id)

        let result = await call(scoped(fixture), "send_request", ["requestId": .string(loose.id.uuidString)])
        #expect(!result.isError)
        #expect(fixture.appState.requests[loose.id]?.workspaceId == fixture.workspace.id)
    }

    @Test func draftsGoInItsWorkspace() async {
        let fixture = await MCPFixture()
        let result = await call(scoped(fixture), "add_draft", ["url": "https://example.com"])
        #expect(result.structured["workspaceId"] == .string(fixture.workspace.id.uuidString))
    }

    @Test func importsGoInItsWorkspaceNotANewOne() async {
        let fixture = await MCPFixture()
        let spec = #"{"openapi":"3.0.0","info":{"title":"T","version":"1"},"paths":{"/a":{"get":{"responses":{"200":{"description":"ok"}}}}}}"#
        let result = await call(scoped(fixture), "import_openapi", ["spec": .string(spec), "destination": "newWorkspace"])
        #expect(!result.isError, "\(result.text)")
        #expect(fixture.appState.workspaces.count == 2)
    }

    @Test func generatedCodeHoldsNoCredentials() async throws {
        let fixture = await MCPFixture()
        let generator = try #require(fixture.appState.codeGenerators.generators(for: .http).first)
        var request = fixture.topLevelRequest
        request.auth = .custom(.bearer(token: "stored-bearer-token"))
        fixture.appState.requests[request.id] = request
        fixture.appState.cookieJars[fixture.workspace.id] = CookieJar(workspaceId: fixture.workspace.id, cookies: [
            StoredCookie(domain: "api.example.com", name: "sid", value: "cookie-value-123"),
        ])

        let result = await call(scoped(fixture), "generate_code", ["requestId": .string(request.id.uuidString), "generatorId": .string(generator.id)])
        #expect(!result.isError, "\(result.text)")
        #expect(!result.text.contains("secret-key"))
        #expect(!result.text.contains("stored-bearer-token"))
        #expect(!result.text.contains("cookie-value-123"))
    }

    @Test func agentToolsLeaveOutWorkspaceChoices() throws {
        let names = MCPToolCatalog.agentTools.map(\.name)
        #expect(!names.contains("get_active_workspace"))
        #expect(names.contains("send_request"))
        for tool in MCPToolCatalog.agentTools {
            let properties = try #require(tool.inputSchema["properties"]?.objectValue)
            #expect(properties["workspaceId"] == nil)
            #expect(properties["destination"] == nil)
            #expect(properties["resolveVariables"] == nil)
        }
    }

    @Test func agentToolsNeverMentionWhatTheyLeaveOut() {
        let names = MCPToolCatalog.agentTools.map(\.name)
        #expect(!names.contains("import_openapi"))
        let leftOut = ["workspaceId", "destination", "existingWorkspace", "newWorkspace", "resolveVariables", "get_active_workspace", "import_openapi"]
        for tool in MCPToolCatalog.agentTools {
            let text = tool.description + tool.inputSchema.encodedString()
            for word in leftOut {
                #expect(!text.contains(word), "\(tool.name) mentions \(word)")
            }
        }
    }

    @Test func updateRequestTakesTheSameBodyAsAddDraft() throws {
        func body(_ name: String) -> JSONValue? {
            MCPToolCatalog.all.first { $0.name == name }?.inputSchema["properties"]?["body"]
        }
        let draft = try #require(body("add_draft")?["properties"])
        #expect(body("update_request")?["properties"] == draft)
    }

    @Test func everyToolIsRegisteredOnceAndShownToTheAgent() {
        let names = MCPToolCatalog.tools.map(\.name)
        #expect(Set(names).count == names.count)
        #expect(MCPToolCatalog.all.map(\.name) == names)
        for tool in MCPToolCatalog.tools {
            #expect(MCPToolCatalog.tool(named: tool.name)?.name == tool.name)
            #expect((tool.kind == .edit) == MCPToolCatalog.editingTools.contains(tool.name), "\(tool.name)")
            #expect((tool.agent != nil) == MCPToolCatalog.agentTools.contains { $0.name == tool.name }, "\(tool.name)")
            if tool.agent != nil {
                #expect(AgentToolPresentation.spec(for: tool.name) != nil, "\(tool.name)")
            }
        }
        #expect(MCPToolCatalog.tool(named: "nope") == nil)
    }

    @Test func settingsAreDescribedPropertyByProperty() throws {
        for name in ["add_draft", "update_request"] {
            let settings = try #require(MCPToolCatalog.all.first { $0.name == name }?.inputSchema["properties"]?["settings"])
            let properties = try #require(settings["properties"]?.objectValue)
            #expect(Set(properties.keys) == [
                "timeout", "followsRedirects", "maximumRedirects", "followsOriginalMethod",
                "keepsAuthorizationAcrossOrigins", "verifiesCertificates", "usesProxy"
            ], "\(name)")
            #expect(properties["timeout"]?["type"] == "number")
            #expect(properties["maximumRedirects"]?["type"] == "integer")
            #expect(settings["additionalProperties"] == false)
        }
    }

    @Test func everyToolIsAReadAnEditOrASend() {
        for tool in MCPToolCatalog.all {
            let isRead = tool.annotations?["readOnlyHint"] == true
            let isEdit = MCPToolCatalog.editingTools.contains(tool.name)
            let isSend = tool.name == MCPToolCatalog.sendRequest
            #expect([isRead, isEdit, isSend].count { $0 } == 1, "\(tool.name)")
        }
    }
}

struct IntelligenceProviderLocalTests {
    @Test func tellsLocalFromRemote() {
        #expect(IntelligenceProvider.Preset.ollama.makeProvider().isLocal)
        #expect(IntelligenceProvider.Preset.lmStudio.makeProvider().isLocal)
        #expect(!IntelligenceProvider.Preset.openAI.makeProvider().isLocal)
    }
}
