import Foundation
@testable import Relay

/// Builds sessions and runs scripts against fixed requests and responses.
nonisolated enum ScriptTestSupport {
    static let workspaceId = UUID(uuidString: "00000000-0000-0000-0000-0000000000AA")!
    static let environmentId = UUID(uuidString: "00000000-0000-0000-0000-0000000000BB")!
    static let collectionId = UUID(uuidString: "00000000-0000-0000-0000-0000000000CC")!

    static func request(
        url: String = "https://api.example.com/users?page=1",
        method: HTTPMethod = .get,
        headers: [KeyValuePair] = [KeyValuePair(key: "Accept", value: "application/json")],
        body: RequestBody = .none
    ) -> HTTPRequestModel {
        var request = HTTPRequestModel(name: "Get Users", method: method, url: url, headers: headers, workspaceId: workspaceId)
        request.body = body
        return request
    }

    static func response(
        status: Int = 200,
        body: String = #"{"token":"abc","items":[{"id":1},{"id":2}]}"#,
        headers: [KeyValuePair] = [KeyValuePair(key: "Content-Type", value: "application/json")],
        for request: HTTPRequestModel? = nil
    ) -> HTTPResponseModel {
        var response = HTTPResponseModel(
            statusCode: status,
            statusText: HTTPURLResponse.localizedString(forStatusCode: status),
            headers: headers,
            bodyData: Data(body.utf8),
            timing: ResponseTiming(dnsLookup: 0, tcpConnection: 0, tlsHandshake: 0, serverProcessing: 0.1, contentTransfer: 0.02, total: 0.12),
            size: Int64(body.utf8.count),
            mimeType: "application/json",
            requestId: request?.id ?? UUID()
        )
        response.requestSnapshot = RequestSnapshot(method: "GET", url: request?.url ?? "https://api.example.com/users", headers: [], queryParams: [])
        return response
    }

    /// Environment, collection, workspace and global layers, in precedence order.
    static func layers(
        environment: [KeyValuePair]? = [KeyValuePair(key: "baseUrl", value: "https://staging.example.com")],
        collection: [KeyValuePair]? = [],
        workspace: [KeyValuePair] = [],
        globals: [KeyValuePair] = []
    ) -> [VariableResolver.Layer] {
        var layers: [VariableResolver.Layer] = []
        if let environment {
            layers.append(.init(scope: .environment("Staging"), variables: environment, location: .environment(workspaceId: workspaceId, environmentId: environmentId)))
        }
        if let collection {
            layers.append(.init(scope: .collection("API"), variables: collection, location: .collection(collectionId)))
        }
        layers.append(.init(scope: .workspace("Work"), variables: workspace, location: .workspace(workspaceId)))
        layers.append(.init(scope: .global, variables: globals, location: .global))
        return layers
    }

    static func level(_ source: String, phase: ScriptPhase, owner: ScriptOwner? = nil, name: String = "Get Users") -> ScriptLevelSource {
        ScriptLevelSource(owner: owner ?? .request(UUID(uuidString: "00000000-0000-0000-0000-000000000001")!), name: name, phase: phase, source: source)
    }

    static func session(
        request: HTTPRequestModel = request(),
        layers: [VariableResolver.Layer] = layers(),
        transport: ScriptTransport? = nil,
        timeout: TimeInterval = 5,
        runner: RequestScriptRunner = RequestScriptRunner()
    ) -> ScriptSession {
        runner.makeSession(ScriptSession.Configuration(
            request: request,
            info: ScriptInfo(requestName: request.name, requestId: request.id.uuidString, collectionName: "API"),
            variables: ScriptVariableState(layers: layers),
            transport: transport,
            timeout: timeout
        ))
    }

    /// Runs one post-response script against `response()`.
    static func runPost(
        _ source: String,
        response: HTTPResponseModel = response(),
        request: HTTPRequestModel = request(),
        layers: [VariableResolver.Layer] = layers(),
        transport: ScriptTransport? = nil,
        timeout: TimeInterval = 5
    ) async -> ScriptPhaseOutcome {
        let session = session(request: request, layers: layers, transport: transport, timeout: timeout)
        defer { session.close() }
        return await session.run(.postResponse, levels: [level(source, phase: .postResponse)], response: response, sentRequest: request)
    }

    /// JavaScript that keeps its thread busy for `seconds`, then ends. Runaway tests use it instead
    /// of `while (true) {}`, which would leave the abandoned thread spinning for the rest of the
    /// test run and slow every other test.
    static func busyWait(seconds: TimeInterval) -> String {
        "const end = Date.now() + \(Int(seconds * 1000)); while (Date.now() < end) {}"
    }

    /// Polls `condition` until it holds or `seconds` pass, for state another thread sets at a time
    /// the test can't observe (a runaway confirmed after its grace period).
    static func eventually(within seconds: TimeInterval = 10, _ condition: @Sendable () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition() {
            if Date() > deadline { return false }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return true
    }

    /// Runs one pre-request script.
    static func runPre(
        _ source: String,
        request: HTTPRequestModel = request(),
        layers: [VariableResolver.Layer] = layers(),
        transport: ScriptTransport? = nil,
        timeout: TimeInterval = 5
    ) async -> ScriptPhaseOutcome {
        let session = session(request: request, layers: layers, transport: transport, timeout: timeout)
        defer { session.close() }
        return await session.run(.preRequest, levels: [level(source, phase: .preRequest)])
    }
}

extension ScriptPhaseOutcome {
    var logMessages: [String] { report.logs.map(\.message) }
    var errorMessages: [String] { report.errors.map(\.message) }

    func test(named name: String) -> ScriptTestResult? {
        report.tests.first { $0.name == name }
    }
}

extension AppState {
    /// Allows every script as it is now, as if the user had written them all in Relay. Tests of
    /// the script pipeline call this before sending; `ScriptApprovalTests` covers approval itself.
    func approveAllScripts() {
        for id in requests.keys { approveScripts(of: .request(id)) }
        for workspace in workspaces {
            for collection in workspace.collections {
                approveScripts(of: .collection(collection.id))
                for id in collection.items.allItemIds() where collection.items.item(withId: id)?.isFolder == true {
                    approveScripts(of: .folder(id))
                }
            }
        }
    }
}
