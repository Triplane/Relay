import Foundation
import Testing
@testable import Relay

/// Script fields are left out of the JSON while empty, so files only change for items that use them.
struct ScriptSetCodingTests {
    private func json<T: Encodable>(_ value: T) throws -> [String: Any] {
        let data = try JSONEncoder().encode(value)
        return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @Test func emptyFieldsAreLeftOut() throws {
        #expect(try json(ScriptSet()).isEmpty)
        #expect(try json(ScriptSet(preRequest: "a")).keys.sorted() == ["preRequest"])
        let decoded = try JSONDecoder().decode(ScriptSet.self, from: Data("{}".utf8))
        #expect(decoded == ScriptSet())
    }

    @Test func enabledIsWrittenOnlyWhenOff() throws {
        #expect(try json(ScriptSet(preRequest: "a"))["enabled"] == nil)
        #expect(try json(ScriptSet(preRequest: "a", isEnabled: false))["enabled"] as? Bool == false)
        let decoded = try JSONDecoder().decode(ScriptSet.self, from: Data(#"{"preRequest":"a","enabled":false}"#.utf8))
        #expect(!decoded.isEnabled)
        #expect(!decoded.runs(.preRequest))
    }

    @Test func requestRoundTripsAndOmitsDefaults() throws {
        let plain = HTTPRequestModel(workspaceId: UUID())
        #expect(try json(plain)["scripts"] == nil)

        var scripted = plain
        scripted.scripts = ScriptSet(preRequest: "pm.variables.set('a', 1)", postResponse: "test('x', () => {})", isEnabled: false)
        let decoded = try JSONDecoder().decode(HTTPRequestModel.self, from: JSONEncoder().encode(scripted))
        #expect(decoded.scripts == scripted.scripts)
    }

    @Test func legacyRequestJSONDecodesWithoutScripts() throws {
        let legacy = """
        {"id":"\(UUID().uuidString)","name":"Old","method":"GET","url":"https://example.com","headers":[],"queryParams":[],
         "body":{"none":{}},"workspaceId":"\(UUID().uuidString)","createdAt":0,"updatedAt":0}
        """
        let request = try JSONDecoder().decode(HTTPRequestModel.self, from: Data(legacy.utf8))
        #expect(request.scripts.isEmpty)
        #expect(request.scripts.isEnabled)
    }

    @Test func folderAndCollectionRoundTrip() throws {
        let folder = CollectionFolder(name: "F", scripts: ScriptSet(postResponse: "x", isEnabled: false))
        let collection = Collection(name: "C", items: [.folder(folder)], scripts: ScriptSet(preRequest: "y"))
        let decoded = try WorkspaceDocumentFixtures.roundTrip(Workspace(collections: [collection])).workspace.collections[0]
        #expect(decoded.scripts == collection.scripts)
        #expect(decoded.items[0].folder?.scripts == folder.scripts)

        let empty = Workspace(collections: [Collection(name: "C", items: [.folder(name: "F")])])
        #expect(!WorkspaceDocumentFixtures.allText(try WorkspaceDocumentFixtures.project(empty)).contains("\"scripts\""))
    }
}

@MainActor
struct ScriptReportCodingTests {
    private let origin = ScriptOrigin(phase: .postResponse, owner: .request(UUID()), ownerName: "Get")

    @Test func responsesWithoutAReportStillDecode() throws {
        let response = HTTPResponseModel(statusCode: 200, requestId: UUID())
        let decoded = try JSONDecoder().decode(HTTPResponseModel.self, from: JSONEncoder().encode(response))
        #expect(decoded.scriptReport == nil)
    }

    @Test func reportRoundTripsOnTheResponse() throws {
        var response = HTTPResponseModel(statusCode: 200, requestId: UUID())
        response.scriptReport = ScriptReport(
            tests: [ScriptTestResult(kind: .assertion, name: "a", status: .failed, message: "m", origin: origin, line: 3)],
            logs: [ScriptLogEntry(level: .warn, message: "w", origin: origin)],
            errors: [ScriptErrorEntry(message: "e", origin: origin, line: 1)],
            notices: ["n"]
        )
        let decoded = try JSONDecoder().decode(HTTPResponseModel.self, from: JSONEncoder().encode(response))
        #expect(decoded.scriptReport == response.scriptReport)
    }

    @Test func unknownValuesFromNewerBuildsDecodeLeniently() throws {
        let json = """
        {"tests":[{"id":"\(UUID().uuidString)","kind":"future","name":"t","status":"maybe",
          "origin":{"phase":"postResponse","owner":{"kind":"request","id":"\(UUID().uuidString)"},"ownerName":""}}],
         "logs":"not an array"}
        """
        let report = try JSONDecoder().decode(ScriptReport.self, from: Data(json.utf8))
        #expect(report.tests.first?.kind == .test)
        #expect(report.tests.first?.status == .failed)
        #expect(report.logs.isEmpty)
    }

    @Test func mergeKeepsTheLimits() {
        var report = ScriptReport()
        let logs = (0..<(ScriptReport.maximumLogEntries + 10)).map { ScriptLogEntry(level: .log, message: "\($0)", origin: origin) }
        report.merge(ScriptReport(logs: logs))
        #expect(report.logs.count == ScriptReport.maximumLogEntries)
        #expect(report.notices.contains { $0.contains("truncated") })
    }

    @Test func historySealsReportTexts() {
        var response = HTTPResponseModel(statusCode: 200, requestId: UUID())
        response.scriptReport = ScriptReport(
            tests: [ScriptTestResult(kind: .test, name: "name stays", status: .failed, message: "secret-1", origin: origin)],
            logs: [ScriptLogEntry(level: .log, message: "secret-2", origin: origin)],
            errors: [ScriptErrorEntry(message: "secret-3", origin: origin)]
        )
        let entry = HistoryEntry(request: HTTPRequestModel(workspaceId: UUID()), response: response)

        let sealed = FieldCipher.transformHistoryValues(in: entry) { "sealed(\($0))" }
        let report = sealed.response?.scriptReport
        #expect(report?.tests.first?.name == "name stays")
        #expect(report?.tests.first?.message == "sealed(secret-1)")
        #expect(report?.logs.first?.message == "sealed(secret-2)")
        #expect(report?.errors.first?.message == "sealed(secret-3)")
    }

    @Test func testResultsKeepDistinctIdsForDuplicateNames() {
        let first = ResponseTestResult(ScriptTestResult(kind: .test, name: "same", status: .passed, origin: origin))
        let second = ResponseTestResult(ScriptTestResult(kind: .test, name: "same", status: .failed, origin: origin))
        #expect(first.id != second.id)
        #expect(second.status == .failed)
    }
}

struct ScriptVariableWritesTests {
    @Test func upsertKeepsTheEffectiveRow() throws {
        let rows = [
            KeyValuePair(key: "token", value: "old", description: "kept"),
            KeyValuePair(key: "token", value: "disabled", enabled: false)
        ]
        let updated = rows.upsertingScriptValue(key: "token", value: "new")
        #expect(updated[0].id == rows[0].id)
        #expect(updated[0].value == "new")
        #expect(updated[0].description == "kept")
        #expect(updated[1].value == "disabled")

        let appended = rows.upsertingScriptValue(key: "other", value: "1")
        #expect(appended.count == 3)
        #expect(appended.last?.key == "other")
    }

    @Test func aMissingSecretTakesTheScriptsValue() {
        let rows = [KeyValuePair(key: "token", secret: true, isValueMissing: true)]
        let updated = rows.upsertingScriptValue(key: "token", value: "new")
        #expect(updated[0].value == "new")
        #expect(updated[0].secret)
        #expect(!updated[0].isValueMissing)
    }

    @Test func removeLeavesDisabledRows() {
        let rows = [KeyValuePair(key: "a", value: "1"), KeyValuePair(key: "a", value: "2", enabled: false), KeyValuePair(key: "b", value: "3")]
        #expect(rows.removingScriptValue(key: "a").map(\.value) == ["2", "3"])
    }

    @Test func revertRestoresExactlyWhenNothingChangedSince() {
        let original = [KeyValuePair(key: "a", value: "1")]
        var applied = original
        applied[0].value = "2"
        #expect(VariableRows.revert(current: applied, applied: applied, original: original) == original)
    }

    @Test func revertKeepsLaterScriptChanges() {
        let a = KeyValuePair(key: "a", value: "1")
        let b = KeyValuePair(key: "b", value: "1")
        let original = [a, b]
        // The edit changes a, deletes b and adds c.
        var editedA = a
        editedA.value = "edited"
        let c = KeyValuePair(key: "c", value: "new")
        let applied = [editedA, c]
        // Then a script sets c and adds d.
        var scriptC = c
        scriptC.value = "script"
        let d = KeyValuePair(key: "d", value: "script")
        let current = [editedA, scriptC, d]

        let reverted = VariableRows.revert(current: current, applied: applied, original: original)
        #expect(reverted.map(\.key) == ["a", "b", "c", "d"])
        #expect(reverted.map(\.value) == ["1", "1", "script", "script"])
    }
}

struct ScriptVariableStateTests {
    private let layers: [VariableResolver.Layer] = [
        .init(scope: .folder("F"), variables: [KeyValuePair(key: "shared", value: "folder")], location: .folder(UUID())),
        .init(scope: .environment("Staging"), variables: [KeyValuePair(key: "shared", value: "env"), KeyValuePair(key: "host", value: "{{shared}}.example.com")], location: .environment(workspaceId: UUID(), environmentId: UUID())),
        .init(scope: .global, variables: [KeyValuePair(key: "g", value: "global")], location: .global)
    ]

    @Test func readsThroughTheChainAndScopes() {
        var state = ScriptVariableState(layers: layers)
        #expect(state.get("shared", in: .variables) == .value("folder"))
        #expect(state.get("shared", in: .environment) == .value("env"))
        #expect(state.get("host", in: .variables) == .value("{{shared}}.example.com"))
        #expect(state.get("missing", in: .variables) == .missing)
        #expect(state.environmentName == "Staging")

        _ = state.set("shared", "local", in: .variables)
        #expect(state.get("shared", in: .variables) == .value("local"))
        #expect(state.replaceIn("https://{{host}}/{{g}}") == "https://local.example.com/global")
        #expect(state.writes.isEmpty)
    }

    @Test func scopedWritesAreVisibleAndRecorded() {
        var state = ScriptVariableState(layers: layers)
        #expect(state.set("token", "t", in: .environment) == nil)
        #expect(state.get("token", in: .variables) == .value("t"))
        #expect(state.writes.count == 1)
        #expect(state.set("x", "1", in: .collectionVariables) != nil)
        #expect(state.set("x", "1", in: .folder) != nil)
        #expect(state.writes.count == 1)
    }

    @Test func lockedValuesReadAsLocked() {
        let state = ScriptVariableState(layers: [.init(scope: .global, variables: [KeyValuePair(key: "secret", secret: true, isValueMissing: true)], location: .global)])
        #expect(state.get("secret", in: .variables) == .locked)
        #expect(state.toObject(.globals).isEmpty)
    }
}

struct ScriptRequestBridgeTests {
    @Test func unchangedDataAppliesAsNil() throws {
        let request = ScriptTestSupport.request(body: .formURLEncoded([KeyValuePair(key: "a", value: "1")]))
        #expect(try ScriptRequestBridge.apply(ScriptRequestBridge.data(from: request), to: request) == nil)
    }

    @Test func multipartPartsKeepTheirBookmark() throws {
        let part = MultipartPart(name: "file", value: "/tmp/a.txt", isFile: true, bookmark: Data([1, 2, 3]))
        let request = ScriptTestSupport.request(method: .post, body: .multipartFormData([part]))
        var data = ScriptRequestBridge.data(from: request)
        data.headers.append(.init(key: "X", value: "1"))

        let applied = try #require(try ScriptRequestBridge.apply(data, to: request))
        guard case .multipartFormData(let parts) = applied.request.body else {
            Issue.record("expected multipart")
            return
        }
        #expect(parts.first?.bookmark == Data([1, 2, 3]))
        #expect(parts.first?.id == part.id)
    }

    @Test func invalidMethodThrows() {
        let request = ScriptTestSupport.request()
        var data = ScriptRequestBridge.data(from: request)
        data.method = "NOT A METHOD"
        #expect(throws: ScriptRequestBridge.BridgeError.self) { try ScriptRequestBridge.apply(data, to: request) }
    }

    @Test func bodyOnGetIsDroppedWithAWarning() throws {
        let request = ScriptTestSupport.request()
        var data = ScriptRequestBridge.data(from: request)
        data.body = .init(mode: "raw", raw: "x", language: "text")
        let applied = try #require(try ScriptRequestBridge.apply(data, to: request))
        #expect(applied.request.body == .none)
        #expect(applied.warnings.count == 1)
    }

    @Test func untouchedPartsKeepTheirExactShape() throws {
        let request = ScriptTestSupport.request(method: .patch, body: .raw(#"{"a":1}"#, contentType: "application/merge-patch+json"))
        var data = ScriptRequestBridge.data(from: request)
        data.headers.append(.init(key: "X-Sig", value: "s"))

        let applied = try #require(try ScriptRequestBridge.apply(data, to: request))
        #expect(applied.request.body == request.body)
        #expect(applied.request.headers.last?.key == "X-Sig")
    }

    @Test func editedRawBodiesKeepASpecificContentType() throws {
        let request = ScriptTestSupport.request(method: .patch, body: .raw("{}", contentType: "application/merge-patch+json"))
        var data = ScriptRequestBridge.data(from: request)
        data.body.raw = #"{"b":2}"#

        let applied = try #require(try ScriptRequestBridge.apply(data, to: request))
        #expect(applied.request.body == .raw(#"{"b":2}"#, contentType: "application/merge-patch+json"))
    }

    @Test func unsupportedBodyModesWarn() throws {
        let request = ScriptTestSupport.request(method: .post, body: .json("{}"))
        var data = ScriptRequestBridge.data(from: request)
        data.body.mode = "file"

        let applied = try #require(try ScriptRequestBridge.apply(data, to: request))
        #expect(applied.request.body == .json("{}"))
        #expect(applied.warnings.first?.contains("file") == true)
    }

    @Test func graphQLBodiesReachScriptsInPostmansShape() {
        let request = ScriptTestSupport.request(method: .post, body: .graphQL(GraphQLBody(query: "{ me { id } }", variables: #"{"a":1}"#, operationName: "")))
        let data = ScriptRequestBridge.data(from: request)

        #expect(data.body.mode == "graphql")
        #expect(data.body.graphql == ScriptRequestData.GraphQL(query: "{ me { id } }", variables: #"{"a":1}"#))
    }

    @Test func scriptsCanWriteGraphQLBodies() throws {
        let request = ScriptTestSupport.request(method: .post, body: .json("{}"))
        var data = ScriptRequestBridge.data(from: request)
        data.body = ScriptRequestData.Body(mode: "graphql", graphql: ScriptRequestData.GraphQL(query: "query A { a }", variables: "{}", operationName: "A"))

        let applied = try #require(try ScriptRequestBridge.apply(data, to: request))
        #expect(applied.request.body == .graphQL(GraphQLBody(query: "query A { a }", variables: "{}", operationName: "A")))
        #expect(applied.warnings.isEmpty)
    }

    @Test func graphQLVariablesSetAsAnObjectBecomeJSONText() throws {
        let json = #"{"mode":"graphql","graphql":{"query":"{ a }","variables":{"id":7}}}"#
        let body = try JSONDecoder().decode(ScriptRequestData.Body.self, from: Data(json.utf8))

        #expect(body.graphql?.query == "{ a }")
        let variables = try #require(body.graphql?.variables)
        #expect(try JSONSerialization.jsonObject(with: Data(variables.utf8)) as? [String: Int] == ["id": 7])
    }

    @Test func reasonPhrasesAreStandard() {
        #expect(ScriptRequestBridge.reasonPhrase(for: 200) == "OK")
        #expect(ScriptRequestBridge.reasonPhrase(for: 404) == "Not Found")
    }
}
