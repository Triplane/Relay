import Foundation
import Testing
@testable import Relay

private func okResult(for request: HTTPRequestModel, status: Int = 200) -> NetworkService.SendOutcome {
    NetworkService.SendOutcome.received(NetworkService.SendResult(
        response: HTTPResponseModel(statusCode: status, statusText: "OK", requestId: request.id),
        setCookies: []
    ))
}

@MainActor
struct RequestCancellationTests {
    private func makeAppState(sender: @escaping AppState.RequestSender) -> (AppState, UUID) {
        let (appState, draftId, _) = TestAppState.withDraft(url: "https://example.com", workspaceName: "Cancel Tests", sender: sender)
        return (appState, draftId)
    }

    @Test func completedSendRecordsResponseAndHistory() async {
        let (appState, draftId) = makeAppState { request, _ in okResult(for: request) }

        appState.sendRequest(draftId)

        #expect(await eventually { appState.responses[draftId] != nil })
        #expect(appState.responses[draftId]?.statusCode == 200)
        #expect(appState.history.count == 1)
        #expect(!appState.loadingRequests.contains(draftId))
    }

    @Test func sendsSignWithTheAppStatesClock() async throws {
        let signedAt = Recorder<Int>()
        let (appState, draftId) = makeAppState { request, context in
            signedAt.add(Int(context.signing.now().timeIntervalSince1970))
            return okResult(for: request)
        }
        let fixed = Date(timeIntervalSince1970: 1_700_000_000)
        appState.environment.authSigning = AuthSigningEnvironment(now: { fixed }, randomBytes: { Data(count: $0) })

        appState.sendRequest(draftId)

        #expect(await eventually { appState.responses[draftId] != nil })
        #expect(signedAt.values == [1_700_000_000])
    }

    @Test func theSnapshotKeepsTheBodyWithItsVariablesResolved() async throws {
        let (appState, draftId) = makeAppState { request, _ in okResult(for: request) }
        appState.workspaces[0].variables = [KeyValuePair(key: "userId", value: "42")]
        appState.requests[draftId]?.method = .post
        appState.requests[draftId]?.body = .json(#"{"user": "{{userId}}"}"#)

        appState.sendRequest(draftId)

        #expect(await eventually { appState.responses[draftId] != nil })
        #expect(appState.responses[draftId]?.requestSnapshot?.body == .json(#"{"user": "42"}"#))
        #expect(appState.history.first?.request.body == .json(#"{"user": "{{userId}}"}"#))
        #expect(appState.history.first?.response?.requestSnapshot?.body == .json(#"{"user": "42"}"#))
    }

    @Test func historyKeepsABodySentAsWrittenOnce() async throws {
        let (appState, draftId) = makeAppState { request, _ in okResult(for: request) }
        appState.requests[draftId]?.method = .post
        appState.requests[draftId]?.body = .json(#"{"user": 42}"#)

        appState.sendRequest(draftId)

        #expect(await eventually { appState.responses[draftId] != nil })
        #expect(appState.responses[draftId]?.requestSnapshot?.body == .json(#"{"user": 42}"#))
        #expect(appState.history.first?.request.body == .json(#"{"user": 42}"#))
        #expect(appState.history.first?.response?.requestSnapshot != nil)
        #expect(appState.history.first?.response?.requestSnapshot?.body == nil)
    }

    @Test func preferencesComeFromTheAppStateNotTheBuilder() async throws {
        let userAgents = Recorder<String?>()
        let (appState, workspace) = TestAppState.make { request, context in
            userAgents.add(context.requestDefaults.userAgent)
            return okResult(for: request)
        }
        appState.environment.preferences = AppState.Preferences(
            requestDefaults: RequestBuildDefaults(userAgent: "Tests/1", timeout: 5),
            defaultMethod: .post,
            maxHistoryEntries: 10
        )
        let draftId = appState.createDraft(in: workspace.id)
        #expect(appState.requests[draftId]?.method == .post)
        appState.requests[draftId]?.url = "https://example.com"

        appState.sendRequest(draftId)

        #expect(await eventually { appState.responses[draftId] != nil })
        #expect(userAgents.values == ["Tests/1"])
    }

    @Test func aFailureIsAStatusZeroResponseThatSkipsPostResponseScripts() async throws {
        let (appState, draftId) = makeAppState { request, _ in
            .failed(NetworkService.SendFailure(.transport(.timedOut), "The request timed out.", requestId: request.id))
        }
        appState.requests[draftId]?.scripts = ScriptSet(postResponse: "console.log('ran')")
        appState.approveAllScripts()

        appState.sendRequest(draftId)

        #expect(await eventually { appState.responses[draftId] != nil })
        let response = try #require(appState.responses[draftId])
        #expect(response.statusCode == 0)
        #expect(response.statusText == "The request timed out.")
        #expect(response.scriptReport?.logs.isEmpty ?? true)
        #expect(appState.history.count == 1)
    }

    @Test func cancelledSendLeavesNoResponseOrHistory() async throws {
        let gate = Gate()
        let (appState, draftId) = makeAppState { request, _ in
            await gate.wait()
            return okResult(for: request)
        }

        let send = appState.sendRequest(draftId)
        #expect(appState.loadingRequests.contains(draftId))

        appState.cancelRequest(draftId)
        #expect(!appState.loadingRequests.contains(draftId))

        // The stub ignores cancellation, like a response already on its way back.
        await gate.open()
        await send?.value

        #expect(appState.responses[draftId] == nil)
        #expect(appState.history.isEmpty)
    }

    @Test func newerSendSupersedesOneInFlight() async throws {
        let gate = Gate()
        let calls = Counter()
        let (appState, draftId) = makeAppState { request, _ in
            if calls.next() == 1 {
                await gate.wait()
                return okResult(for: request, status: 500)
            }
            return okResult(for: request, status: 201)
        }

        let first = appState.sendRequest(draftId)
        appState.sendRequest(draftId)
        #expect(await eventually { appState.responses[draftId] != nil })

        // The first send finishing late must not overwrite the second's response.
        await gate.open()
        await first?.value

        #expect(appState.responses[draftId]?.statusCode == 201)
        #expect(appState.history.count == 1)
        #expect(!appState.loadingRequests.contains(draftId))
    }

    @Test func sendingFromHistoryRecordsANewEntryAndSelectsIt() async {
        let statuses = Counter()
        let (appState, draftId) = makeAppState { request, _ in
            okResult(for: request, status: 200 + statuses.next())
        }
        appState.sendRequest(draftId)
        #expect(await eventually { appState.history.count == 1 })
        let original = appState.history[0]

        let window = WindowState(appState: appState)
        window.selectHistoryEntry(original)
        window.sendCurrentRequest()
        #expect(window.isCurrentRequestLoading)

        #expect(await eventually { appState.history.count == 2 })
        let resent = appState.history[0]
        #expect(resent.id != original.id)
        #expect(resent.request.id == draftId)
        #expect(resent.request.url == original.request.url)
        #expect(resent.response?.statusCode == 202)

        // The original entry and the response shown for it are left alone.
        #expect(appState.history[1].id == original.id)
        #expect(appState.history[1].response?.statusCode == 201)
        // The entry's response is the window's to show, never stored under the entry's id.
        #expect(appState.responses[original.id] == nil)
        #expect(!appState.loadingRequests.contains(original.id))

        #expect(window.viewingHistoryEntryId == resent.id)
        #expect(window.currentResponse?.statusCode == 202)
    }

    @Test func sendingFromHistoryDoesNotMoveAWindowThatHasNavigatedAway() async {
        let gate = Gate()
        let (appState, draftId) = makeAppState { request, _ in
            await gate.wait()
            return okResult(for: request)
        }
        let entry = HistoryEntry(request: appState.requests[draftId]!)
        appState.history = [entry]

        let window = WindowState(appState: appState)
        window.selectHistoryEntry(entry)
        window.sendCurrentRequest()
        window.selectRequest(draftId)

        await gate.open()
        #expect(await eventually { appState.history.count == 2 })
        #expect(!window.isViewingHistory)
        #expect(window.currentRequestId == draftId)
        #expect(appState.responses[draftId] == nil)
    }
}

struct MultipartFileTests {
    private func temporaryFile(named name: String = "upload.txt", contents: String) throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("RelayTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(name)
        try Data(contents.utf8).write(to: url)
        return url
    }

    private func multipartRequest(filePath: String) -> HTTPRequestModel {
        HTTPRequestModel(
            method: .post,
            url: "https://example.com/upload",
            body: .multipartFormData([MultipartPart(name: "file", value: filePath, isFile: true)]),
            workspaceId: UUID()
        )
    }

    @Test func fileURLAcceptsPlainPathsAndFileURLs() {
        #expect(MultipartPart(value: "/tmp/a.txt", isFile: true).fileURL?.path == "/tmp/a.txt")
        #expect(MultipartPart(value: "/tmp/my file.txt", isFile: true).fileURL?.path == "/tmp/my file.txt")
        #expect(MultipartPart(value: "file:///tmp/a%20b.txt", isFile: true).fileURL?.path == "/tmp/a b.txt")
        #expect(MultipartPart(value: "~/a.txt", isFile: true).fileURL?.path == ("~/a.txt" as NSString).expandingTildeInPath)
        #expect(MultipartPart(value: "   ", isFile: true).fileURL == nil)
    }

    @Test func sendingReadsTheFileFromAPlainPath() throws {
        let url = try temporaryFile(named: "with space.txt", contents: "file-contents-123")
        let urlRequest = try NetworkService.shared.buildRequest(
            from: multipartRequest(filePath: url.path),
            defaults: .standard,
            fileBodies: .read
        ).urlRequest
        let body = String(decoding: try #require(urlRequest.httpBody), as: UTF8.self)
        #expect(body.contains("file-contents-123"))
        #expect(body.contains("filename=\"with space.txt\""))
        #expect(!body.contains(url.path))
    }

    @Test func namesAndFileNamesAreEscapedIntoOneHeaderLine() throws {
        let url = try temporaryFile(named: #"my "file".txt"#, contents: "contents")
        let request = HTTPRequestModel(
            method: .post,
            url: "https://example.com/upload",
            body: .multipartFormData([
                MultipartPart(name: "a\"b\r\nX-Injected: 1", value: "text"),
                MultipartPart(name: "upload", value: url.path, isFile: true, contentType: "text/plain\r\nX-Injected: 2"),
            ]),
            workspaceId: UUID()
        )
        let urlRequest = try NetworkService.shared.buildRequest(from: request, defaults: .standard, fileBodies: .read).urlRequest
        let body = String(decoding: try #require(urlRequest.httpBody), as: UTF8.self)
        let contentType = try #require(urlRequest.value(forHTTPHeaderField: "Content-Type"))
        let boundary = try #require(contentType.components(separatedBy: "boundary=").last)

        #expect(!body.contains("\r\nX-Injected"))
        let parts = body.components(separatedBy: "--\(boundary)").dropFirst().dropLast()
        #expect(parts.count == 2)
        let headers = parts.map { part in
            part.components(separatedBy: "\r\n\r\n")[0].split(separator: "\r\n", omittingEmptySubsequences: true).map(String.init)
        }
        #expect(headers[0] == [#"Content-Disposition: form-data; name="a%22b%0D%0AX-Injected: 1""#])
        #expect(headers[1] == [
            #"Content-Disposition: form-data; name="upload"; filename="my %22file%22.txt""#,
            "Content-Type: text/plainX-Injected: 2",
        ])
    }

    @Test func quotedParameterEscapesOnlyQuotesAndLineBreaks() {
        #expect(MultipartEncoding.quotedParameter("plain name.txt") == "plain name.txt")
        #expect(MultipartEncoding.quotedParameter("a\"b\r\nc\nd") == "a%22b%0D%0Ac%0Ad")
        #expect(MultipartEncoding.quotedParameter("naïve – ✓") == "naïve – ✓")
    }

    @Test func unreadableFileIsAnErrorNotATextValue() async {
        let missing = "/nonexistent/\(UUID().uuidString).bin"
        #expect(throws: NetworkService.RequestBuildError.unreadableFile(partName: "file", path: missing)) {
            try NetworkService.shared.buildRequest(from: multipartRequest(filePath: missing), defaults: .standard, fileBodies: .read).urlRequest
        }

        let response = await NetworkService.shared.send(multipartRequest(filePath: missing))
        #expect(response.statusCode == 0)
        #expect(response.statusText.contains("Couldn’t read file"))
    }

    @Test func previewUsesAPlaceholderInsteadOfReadingTheFile() throws {
        let missing = "/nonexistent/\(UUID().uuidString).bin"
        let urlRequest = try NetworkService.shared.buildRequest(
            from: multipartRequest(filePath: missing),
            defaults: .standard,
            fileBodies: .placeholder
        ).urlRequest
        let body = String(decoding: try #require(urlRequest.httpBody), as: UTF8.self)
        #expect(body.contains("<contents of"))
    }

    @Test func disabledMultipartPartsAreNotSent() throws {
        let request = HTTPRequestModel(
            method: .post,
            url: "https://example.com/upload",
            body: .multipartFormData([
                MultipartPart(name: "kept", value: "yes"),
                MultipartPart(name: "skipped", value: "no", enabled: false),
            ]),
            workspaceId: UUID()
        )
        let urlRequest = try NetworkService.shared.buildRequest(from: request, defaults: .standard, fileBodies: .read).urlRequest
        let body = String(decoding: try #require(urlRequest.httpBody), as: UTF8.self)
        #expect(body.contains("name=\"kept\""))
        #expect(!body.contains("skipped"))
    }

    @Test func multipartPartDecodesAsEnabledWhenTheFieldIsMissing() throws {
        let legacy = #"{ "id": "\#(UUID().uuidString)", "name": "a", "value": "1", "isFile": false }"#
        let decoded = try JSONDecoder().decode(MultipartPart.self, from: Data(legacy.utf8))
        #expect(decoded.enabled)

        let disabled = MultipartPart(name: "a", enabled: false)
        let roundTripped = try JSONDecoder().decode(MultipartPart.self, from: JSONEncoder().encode(disabled))
        #expect(roundTripped == disabled)
    }

    @Test func requestUsesTheGivenTimeout() throws {
        let request = HTTPRequestModel(url: "https://example.com", workspaceId: UUID())
        let urlRequest = try NetworkService.shared.buildRequest(from: request, defaults: RequestBuildDefaults(userAgent: RequestPreferences.fallbackUserAgent, timeout: 7), fileBodies: .read).urlRequest
        #expect(urlRequest.timeoutInterval == 7)
    }

    @Test func customMethodsAreSentAsTyped() throws {
        let request = HTTPRequestModel(
            method: try #require(HTTPMethod(rawValue: "propfind")),
            url: "https://example.com",
            body: .raw("<propfind/>", contentType: "application/xml"),
            workspaceId: UUID()
        )
        let urlRequest = try NetworkService.shared.buildRequest(from: request, defaults: .standard, fileBodies: .read).urlRequest

        #expect(urlRequest.httpMethod == "PROPFIND")
        #expect(urlRequest.httpBody == Data("<propfind/>".utf8))
    }
}

struct RequestSettingsPreferenceTests {
    private func withDefaults(_ body: (UserDefaults) throws -> Void) throws {
        let suiteName = "RequestSettingsPreferenceTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        try body(defaults)
    }

    @Test func defaultMethodFallsBackToGet() throws {
        try withDefaults { defaults in
            #expect(RequestPreferences.configuredDefaultMethod(in: defaults) == .get)
            defaults.set("POST", forKey: RequestPreferences.defaultMethodKey)
            #expect(RequestPreferences.configuredDefaultMethod(in: defaults) == .post)
            defaults.set("BOGUS", forKey: RequestPreferences.defaultMethodKey)
            #expect(RequestPreferences.configuredDefaultMethod(in: defaults) == .get)
        }
    }

    @Test func timeoutFallsBackAndClamps() throws {
        try withDefaults { defaults in
            #expect(RequestPreferences.configuredTimeout(in: defaults) == 30)
            defaults.set(12.5, forKey: RequestPreferences.defaultTimeoutKey)
            #expect(RequestPreferences.configuredTimeout(in: defaults) == 12.5)
            defaults.set(0.0, forKey: RequestPreferences.defaultTimeoutKey)
            #expect(RequestPreferences.configuredTimeout(in: defaults) == 1)
            defaults.set(1_000_000.0, forKey: RequestPreferences.defaultTimeoutKey)
            #expect(RequestPreferences.configuredTimeout(in: defaults) == 3600)
        }
    }

    @Test func streamingTimeoutFallsBackAndClamps() throws {
        try withDefaults { defaults in
            #expect(RequestPreferences.configuredStreamingTimeout(in: defaults) == 300)
            defaults.set(45.0, forKey: RequestPreferences.streamingTimeoutKey)
            #expect(RequestPreferences.configuredStreamingTimeout(in: defaults) == 45)
            defaults.set(0.0, forKey: RequestPreferences.streamingTimeoutKey)
            #expect(RequestPreferences.configuredStreamingTimeout(in: defaults) == 1)
            defaults.set(1_000_000.0, forKey: RequestPreferences.streamingTimeoutKey)
            #expect(RequestPreferences.configuredStreamingTimeout(in: defaults) == 86_400)
        }
    }

    @Test func maxHistoryEntriesFallsBackAndClamps() throws {
        try withDefaults { defaults in
            #expect(HistoryPreferences.configuredMaxEntries(in: defaults) == 100)
            defaults.set(40, forKey: HistoryPreferences.maxEntriesKey)
            #expect(HistoryPreferences.configuredMaxEntries(in: defaults) == 40)
            defaults.set(1, forKey: HistoryPreferences.maxEntriesKey)
            #expect(HistoryPreferences.configuredMaxEntries(in: defaults) == 10)
            defaults.set(9_999, forKey: HistoryPreferences.maxEntriesKey)
            #expect(HistoryPreferences.configuredMaxEntries(in: defaults) == 500)
        }
    }

    @MainActor
    @Test func newDraftsUseTheConfiguredMethod() {
        let appState = AppState(persistsChanges: false)
        let draftId = appState.createDraft(in: HTTPRequestModel.unassignedWorkspaceId)
        #expect(appState.requests[draftId]?.method == RequestPreferences.configuredDefaultMethod())
    }
}
