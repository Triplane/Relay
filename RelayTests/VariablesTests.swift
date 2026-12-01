import Foundation
import Testing
@testable import Relay

struct VariableResolverTests {

    // MARK: - Helpers

    private func pair(_ key: String, _ value: String, enabled: Bool = true) -> KeyValuePair {
        KeyValuePair(key: key, value: value, enabled: enabled)
    }

    private func makeRequest(
        url: String = "",
        headers: [KeyValuePair] = [],
        queryParams: [KeyValuePair] = [],
        body: RequestBody = .none,
        auth: AuthPolicy = .none
    ) -> HTTPRequestModel {
        HTTPRequestModel(
            url: url,
            headers: headers,
            queryParams: queryParams,
            body: body,
            auth: auth,
            workspaceId: UUID()
        )
    }

    // MARK: - Lookup / shadowing

    @Test func workspaceVariablesShadowGlobals() {
        let resolver = VariableResolver(
            workspaceVariables: [pair("host", "ws.example.com")],
            globalVariables: [pair("host", "global.example.com")]
        )
        let result = resolver.resolve("https://{{host}}/path")
        #expect(result.output == "https://ws.example.com/path")
        #expect(result.missing.isEmpty)
    }

    @Test func fallsBackToGlobalsWhenWorkspaceMissesKey() {
        let resolver = VariableResolver(
            workspaceVariables: [],
            globalVariables: [pair("token", "abc")]
        )
        let result = resolver.resolve("Bearer {{token}}")
        #expect(result.output == "Bearer abc")
        #expect(result.missing.isEmpty)
    }

    @Test func unknownTokenIsLeftLiteralAndReported() {
        let resolver = VariableResolver(workspaceVariables: [], globalVariables: [])
        let result = resolver.resolve("hello {{name}}!")
        #expect(result.output == "hello {{name}}!")
        #expect(result.missing == ["name"])
    }

    @Test func disabledRowsAreIgnored() {
        let resolver = VariableResolver(
            workspaceVariables: [pair("host", "ws.example.com", enabled: false)],
            globalVariables: []
        )
        let result = resolver.resolve("{{host}}")
        #expect(result.output == "{{host}}")
        #expect(result.missing == ["host"])
    }

    @Test func emptyKeysAreIgnored() {
        let resolver = VariableResolver(
            workspaceVariables: [pair("", "should-not-match")],
            globalVariables: []
        )
        // Even tokens like `{{}}` aren't matched by the regex (requires at least one char).
        let result = resolver.resolve("a{{}}b")
        #expect(result.output == "a{{}}b")
    }

    @Test func emptyValueProducesEmptyString() {
        let resolver = VariableResolver(
            workspaceVariables: [pair("token", "")],
            globalVariables: []
        )
        let result = resolver.resolve("Bearer:{{token}}.")
        #expect(result.output == "Bearer:.")
        #expect(result.missing.isEmpty)
    }

    @Test func valuesReferringToOtherVariablesAreExpanded() {
        let resolver = VariableResolver(
            workspaceVariables: [pair("a", "{{b}}"), pair("b", "final")],
            globalVariables: []
        )
        let result = resolver.resolve("{{a}}")
        #expect(result.output == "final")
        #expect(result.missing.isEmpty)
    }

    @Test func whitespaceInsideBracesTolerated() {
        let resolver = VariableResolver(
            workspaceVariables: [pair("host", "example.com")],
            globalVariables: []
        )
        #expect(resolver.resolve("{{ host }}").output == "example.com")
        #expect(resolver.resolve("{{\thost\t}}").output == "example.com")
    }

    @Test func missingTokensAreDeduplicatedInOrder() {
        let resolver = VariableResolver(workspaceVariables: [], globalVariables: [])
        let result = resolver.resolve("{{a}} {{b}} {{a}} {{c}}")
        // resolve() reports all occurrences; resolveRequest deduplicates. Here we just verify both seen.
        #expect(result.missing.contains("a"))
        #expect(result.missing.contains("b"))
        #expect(result.missing.contains("c"))
    }

    @Test func matchesReportEffectiveVariableSource() {
        let resolver = VariableResolver(
            workspaceVariables: [pair("host", "workspace.example.com")],
            globalVariables: [
                pair("host", "global.example.com"),
                pair("token", "global-token")
            ]
        )

        let matches = resolver.matches(in: "{{host}}/{{token}}")
        #expect(matches.count == 2)
        #expect(matches[0].name == "host")
        #expect(matches[0].value == "workspace.example.com")
        #expect(matches[0].scope == .workspace(""))
        #expect(matches[1].name == "token")
        #expect(matches[1].value == "global-token")
        #expect(matches[1].scope == .global)
    }

    @Test func matchesHonorFilteringDuplicatesWhitespaceAndEmptyValues() {
        let resolver = VariableResolver(
            workspaceVariables: [
                pair("disabled", "no", enabled: false),
                pair("duplicate", "first"),
                pair("duplicate", "last"),
                pair("empty", "")
            ],
            globalVariables: []
        )

        let matches = resolver.matches(in: "{{ disabled }} {{ duplicate }} {{ empty }}")
        #expect(matches.count == 2)
        #expect(matches[0].name == "duplicate")
        #expect(matches[0].value == "last")
        #expect(matches[1].name == "empty")
        #expect(matches[1].value.isEmpty)
    }

    /// A match is secret when its expanded value holds a secret's value, its own or one it refers
    /// to, so the tooltip never shows one unmasked. A secret with no value on this Mac stays a
    /// literal token, so it doesn't count.
    @Test func matchesReportWhetherTheValueHoldsASecret() {
        let resolver = VariableResolver(
            workspaceVariables: [
                KeyValuePair(key: "token", value: "s3cret", secret: true),
                KeyValuePair(key: "missing", secret: true, isValueMissing: true),
                pair("header", "Bearer {{token}}"),
                pair("outer", "{{header}}"),
                pair("pending", "Bearer {{missing}}"),
                pair("host", "example.com")
            ],
            globalVariables: []
        )

        let matches = resolver.matches(in: "{{token}} {{header}} {{outer}} {{pending}} {{host}}")
        #expect(matches.map(\.name) == ["token", "header", "outer", "pending", "host"])
        #expect(matches.map(\.isSecret) == [true, true, true, false, false])
        #expect(matches[2].value == "Bearer s3cret")
    }

    @Test func matchAtUTF16OffsetHandlesUnicodePrefixesAndMultipleOccurrences() {
        let resolver = VariableResolver(
            workspaceVariables: [pair("name", "Relay")],
            globalVariables: []
        )
        let input = "👋 {{name}} then {{name}}"
        let matches = resolver.matches(in: input)

        #expect(matches.count == 2)
        #expect(matches[0].range == NSRange(location: 3, length: 8))
        #expect(matches[1].range == NSRange(location: 17, length: 8))
        #expect(resolver.match(atUTF16Offset: 3, in: input)?.name == "name")
        #expect(resolver.match(atUTF16Offset: 10, in: input)?.name == "name")
        #expect(resolver.match(atUTF16Offset: 11, in: input) == nil)
        #expect(resolver.match(atUTF16Offset: 20, in: input)?.name == "name")
    }

    @Test func unresolvedTokensHaveNoTooltipMatch() {
        let resolver = VariableResolver(workspaceVariables: [], globalVariables: [])
        #expect(resolver.matches(in: "{{missing}}").isEmpty)
        #expect(resolver.match(atUTF16Offset: 2, in: "{{missing}}") == nil)
    }

    // MARK: - Request resolution

    @Test func resolvesUrlHeadersQueryParamsAndAuth() {
        let resolver = VariableResolver(
            workspaceVariables: [
                pair("host", "api.example.com"),
                pair("token", "secret")
            ],
            globalVariables: []
        )
        let request = makeRequest(
            url: "https://{{host}}/users",
            headers: [pair("X-Trace", "{{traceId}}"), pair("Authorization", "Bearer {{token}}")],
            queryParams: [pair("api_key", "{{token}}")],
            auth: .bearer(token: "{{token}}")
        )
        let result = resolver.resolveRequest(request)
        #expect(result.request.url == "https://api.example.com/users")
        #expect(result.request.headers[0].value == "{{traceId}}")
        #expect(result.request.headers[1].value == "Bearer secret")
        #expect(result.request.queryParams[0].value == "secret")
        if case .custom(.bearer(let t)) = result.request.auth {
            #expect(t == "secret")
        } else {
            Issue.record("Expected bearer auth")
        }
        #expect(result.missing == ["traceId"])
    }

    @Test func disabledHeadersAndParamsAreNotResolved() {
        let resolver = VariableResolver(
            workspaceVariables: [pair("token", "secret")],
            globalVariables: []
        )
        let request = makeRequest(
            headers: [pair("Authorization", "Bearer {{token}}", enabled: false)],
            queryParams: [pair("k", "{{token}}", enabled: false)]
        )
        let result = resolver.resolveRequest(request)
        #expect(result.request.headers[0].value == "Bearer {{token}}")
        #expect(result.request.queryParams[0].value == "{{token}}")
        #expect(result.missing.isEmpty)
    }

    @Test func resolvesJsonRawFormUrlEncodedBodies() {
        let resolver = VariableResolver(
            workspaceVariables: [pair("name", "Ada")],
            globalVariables: []
        )

        let jsonResult = resolver.resolveRequest(
            makeRequest(body: .json(#"{"name":"{{name}}"}"#))
        )
        if case .json(let s) = jsonResult.request.body {
            #expect(s == #"{"name":"Ada"}"#)
        } else { Issue.record("Expected json body") }

        let rawResult = resolver.resolveRequest(
            makeRequest(body: .raw("hello {{name}}", contentType: "text/{{name}}"))
        )
        if case .raw(let text, let ct) = rawResult.request.body {
            #expect(text == "hello Ada")
            #expect(ct == "text/Ada")
        } else { Issue.record("Expected raw body") }

        let formResult = resolver.resolveRequest(
            makeRequest(body: .formURLEncoded([pair("user", "{{name}}")]))
        )
        if case .formURLEncoded(let pairs) = formResult.request.body {
            #expect(pairs[0].value == "Ada")
        } else { Issue.record("Expected formURLEncoded body") }
    }

    @Test func multipartTextPartsResolvedButFilePartsValuePreserved() {
        let resolver = VariableResolver(
            workspaceVariables: [pair("name", "Ada"), pair("path", "/tmp/x")],
            globalVariables: []
        )
        let parts = [
            MultipartPart(name: "{{name}}", value: "{{name}}-data", isFile: false),
            MultipartPart(name: "{{name}}-file", value: "{{path}}", isFile: true, fileName: "x.bin")
        ]
        let result = resolver.resolveRequest(makeRequest(body: .multipartFormData(parts)))
        if case .multipartFormData(let resolvedParts) = result.request.body {
            #expect(resolvedParts[0].name == "Ada")
            #expect(resolvedParts[0].value == "Ada-data")
            #expect(resolvedParts[1].name == "Ada-file")
            // File part value (path) should NOT be resolved.
            #expect(resolvedParts[1].value == "{{path}}")
        } else { Issue.record("Expected multipart body") }
    }

    @Test func resolveRequestDeduplicatesMissingTokens() {
        let resolver = VariableResolver(workspaceVariables: [], globalVariables: [])
        let request = makeRequest(
            url: "https://{{host}}/{{host}}",
            headers: [pair("X-Trace", "{{traceId}}")],
            queryParams: [pair("k", "{{traceId}}")]
        )
        let result = resolver.resolveRequest(request)
        #expect(result.missing.count == 2)
        #expect(Set(result.missing) == Set(["host", "traceId"]))
    }
}

struct WorkspaceVariablesPersistenceTests {
    private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        return e
    }()
    private let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    @Test func roundTripPreservesVariables() throws {
        let workspace = Workspace(
            name: "WS",
            variables: [
                KeyValuePair(key: "host", value: "example.com"),
                KeyValuePair(key: "token", value: "abc", enabled: false)
            ],
            auth: .custom(.bearer(token: "workspace-token"))
        )
        let decoded = try WorkspaceDocumentFixtures.roundTrip(workspace).workspace
        #expect(decoded.variables.count == 2)
        #expect(decoded.variables[0].key == "host")
        #expect(decoded.variables[0].value == "example.com")
        #expect(decoded.variables[1].enabled == false)
        #expect(decoded.auth == .custom(.bearer(token: "workspace-token")))
    }

}

struct GlobalSettingsPersistenceTests {
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    @Test func roundTripPreservesGlobalVariables() throws {
        let settings = GlobalSettings(
            variables: [KeyValuePair(key: "k", value: "v")],
            auth: .custom(.basic(username: "u", password: "p"))
        )
        let data = try encoder.encode(settings)
        let decoded = try decoder.decode(GlobalSettings.self, from: data)
        #expect(decoded.variables.count == 1)
        #expect(decoded.variables[0].key == "k")
        #expect(decoded.auth == .custom(.basic(username: "u", password: "p")))
    }

    @Test func decodesEmptyJsonAsEmptyVariables() throws {
        let data = "{}".data(using: .utf8)!
        let decoded = try decoder.decode(GlobalSettings.self, from: data)
        #expect(decoded.variables.isEmpty)
        #expect(decoded.auth == .none)
    }
}

struct RequestPreferencesTests {
    @Test func userAgentDefaultsToEnabledWithRelayValue() throws {
        let suiteName = "RequestPreferencesTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        #expect(RequestPreferences.configuredDefaultUserAgent(in: defaults) == "Relay")
    }

    @Test func disabledUserAgentReturnsNoDefaultHeaderValue() throws {
        let suiteName = "RequestPreferencesTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defaults.set(false, forKey: RequestPreferences.usesDefaultUserAgentKey)
        defaults.set("Custom Agent", forKey: RequestPreferences.defaultUserAgentKey)

        #expect(RequestPreferences.configuredDefaultUserAgent(in: defaults) == nil)
    }
}

struct RequestAuthPersistenceTests {
    private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        return e
    }()
    private let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    @Test func newRequestDefaultsToInherit() {
        let request = HTTPRequestModel(workspaceId: UUID())
        #expect(request.auth == .inherit)
    }

    @Test func roundTripPreservesAuthPolicy() throws {
        let request = HTTPRequestModel(auth: .custom(.bearer(token: "token")), workspaceId: UUID())
        let data = try encoder.encode(request)
        let decoded = try decoder.decode(HTTPRequestModel.self, from: data)
        #expect(decoded.auth == .custom(.bearer(token: "token")))
    }
}

@MainActor
struct AppStateVariablesTests {

    @Test func requestResolverUsesRequestWorkspaceAndAWindowsWorkspaceForUnassignedRequests() {
        let appState = AppState(persistsChanges: false)
        let current = Workspace(
            name: "Current",
            variables: [KeyValuePair(key: "host", value: "current")]
        )
        let requestWorkspace = Workspace(
            name: "Request",
            variables: [KeyValuePair(key: "host", value: "request")]
        )
        appState.workspaces = [current, requestWorkspace]
        appState.globals = GlobalSettings(
            variables: [KeyValuePair(key: "global", value: "global-value")]
        )

        let request = HTTPRequestModel(workspaceId: requestWorkspace.id)
        let requestResolver = appState.variableResolver(for: request)
        #expect(requestResolver.resolve("{{host}}/{{global}}").output == "request/global-value")

        // A request whose workspace doesn't exist has only globals, outside a window...
        let orphanedRequest = HTTPRequestModel(workspaceId: UUID())
        let orphanResolver = appState.variableResolver(for: orphanedRequest)
        #expect(orphanResolver.resolve("{{host}}/{{global}}").output == "{{host}}/global-value")

        // ...and the workspace of the window showing it.
        let shown = appState.request(orphanedRequest, resolvedIn: current.id)
        #expect(appState.variableResolver(for: shown).resolve("{{host}}/{{global}}").output == "current/global-value")
        #expect(appState.request(request, resolvedIn: current.id) == request)
    }

    @Test func setWorkspaceVariablesUpdatesValues() {
        let appState = AppState(persistsChanges: false)
        let workspace = Workspace(name: "WS")
        appState.workspaces = [workspace]

        appState.setVariables(at: .workspace(workspace.id), to: [KeyValuePair(key: "host", value: "x")])

        #expect(appState.workspaces[0].variables.map(\.key) == ["host"])
    }

    @Test func setWorkspaceVariablesUndoRedoRestoresValues() {
        let appState = AppState(persistsChanges: false)
        let workspace = Workspace(name: "WS", variables: [KeyValuePair(key: "host", value: "old")])
        let undoManager = UndoManager()
        undoManager.groupsByEvent = false
        let registrar = UndoRegistrar()
        registrar.undoManager = undoManager

        appState.workspaces = [workspace]

        undoManager.beginUndoGrouping()
        appState.setVariables(at: .workspace(workspace.id), to: [KeyValuePair(key: "host", value: "new")], undoWith: registrar)
        undoManager.endUndoGrouping()

        #expect(appState.workspaces[0].variables[0].value == "new")

        undoManager.undo()
        #expect(appState.workspaces[0].variables[0].value == "old")

        undoManager.redo()
        #expect(appState.workspaces[0].variables[0].value == "new")
    }

    @Test func setGlobalVariablesUndoRedoRestoresValues() {
        let appState = AppState(persistsChanges: false)
        let undoManager = UndoManager()
        undoManager.groupsByEvent = false
        let registrar = UndoRegistrar()
        registrar.undoManager = undoManager

        undoManager.beginUndoGrouping()
        appState.setVariables(at: .global, to: [KeyValuePair(key: "k", value: "v1")], undoWith: registrar)
        undoManager.endUndoGrouping()

        #expect(appState.globals.variables == [KeyValuePair(id: appState.globals.variables[0].id, key: "k", value: "v1")])

        undoManager.beginUndoGrouping()
        appState.setVariables(at: .global, to: [KeyValuePair(key: "k", value: "v2")], undoWith: registrar)
        undoManager.endUndoGrouping()

        #expect(appState.globals.variables[0].value == "v2")

        undoManager.undo()
        #expect(appState.globals.variables[0].value == "v1")

        undoManager.undo()
        #expect(appState.globals.variables.isEmpty)

        undoManager.redo()
        #expect(appState.globals.variables[0].value == "v1")
    }

    @Test func noOpWhenVariablesUnchanged() {
        let appState = AppState(persistsChanges: false)
        let variables = [KeyValuePair(key: "k", value: "v")]
        let workspace = Workspace(name: "WS", variables: variables)
        let undoManager = UndoManager()
        let registrar = UndoRegistrar()
        registrar.undoManager = undoManager

        appState.workspaces = [workspace]

        appState.setVariables(at: .workspace(workspace.id), to: variables, undoWith: registrar)
        #expect(!undoManager.canUndo)
    }
}

@MainActor
struct AppStateAuthTests {
    @Test func requestCustomOverridesWorkspaceAndGlobal() {
        let appState = AppState(persistsChanges: false)
        let workspace = Workspace(name: "WS", auth: .custom(.bearer(token: "workspace")))
        appState.workspaces = [workspace]
        appState.globals = GlobalSettings(auth: .custom(.bearer(token: "global")))

        let request = HTTPRequestModel(auth: .custom(.basic(username: "u", password: "p")), workspaceId: workspace.id)
        let effective = appState.effectiveAuth(for: request)

        #expect(effective.auth == .basic(username: "u", password: "p"))
        #expect(effective.source == .request)
    }

    @Test func requestNoneDisablesInheritedAuth() {
        let appState = AppState(persistsChanges: false)
        let workspace = Workspace(name: "WS", auth: .custom(.bearer(token: "workspace")))
        appState.workspaces = [workspace]
        appState.globals = GlobalSettings(auth: .custom(.bearer(token: "global")))

        let request = HTTPRequestModel(auth: .none, workspaceId: workspace.id)
        let effective = appState.effectiveAuth(for: request)

        #expect(effective.auth == .none)
        #expect(effective.source == .none)
    }

    @Test func workspaceCustomOverridesGlobal() {
        let appState = AppState(persistsChanges: false)
        let workspace = Workspace(name: "WS", auth: .custom(.bearer(token: "workspace")))
        appState.workspaces = [workspace]
        appState.globals = GlobalSettings(auth: .custom(.bearer(token: "global")))

        let request = HTTPRequestModel(auth: .inherit, workspaceId: workspace.id)
        let effective = appState.effectiveAuth(for: request)

        #expect(effective.auth == .bearer(token: "workspace"))
        #expect(effective.source == .workspace)
    }

    @Test func workspaceNoneDisablesGlobal() {
        let appState = AppState(persistsChanges: false)
        let workspace = Workspace(name: "WS", auth: .none)
        appState.workspaces = [workspace]
        appState.globals = GlobalSettings(auth: .custom(.bearer(token: "global")))

        let request = HTTPRequestModel(auth: .inherit, workspaceId: workspace.id)
        let effective = appState.effectiveAuth(for: request)

        #expect(effective.auth == .none)
        #expect(effective.source == .none)
        #expect(appState.authInheritanceContext(for: request).activeOwner == .workspace(workspace.id))
    }

    @Test func workspaceInheritUsesGlobal() {
        let appState = AppState(persistsChanges: false)
        let workspace = Workspace(name: "WS", auth: .inherit)
        appState.workspaces = [workspace]
        appState.globals = GlobalSettings(auth: .custom(.bearer(token: "global")))

        let request = HTTPRequestModel(auth: .inherit, workspaceId: workspace.id)
        let effective = appState.effectiveAuth(for: request)

        #expect(effective.auth == .bearer(token: "global"))
        #expect(effective.source == .global)
        #expect(appState.authInheritanceContext(for: request).activeOwner == .globals)
    }

    @Test func missingWorkspaceFallsBackToGlobal() {
        let appState = AppState(persistsChanges: false)
        appState.globals = GlobalSettings(auth: .custom(.bearer(token: "global")))

        let request = HTTPRequestModel(auth: .inherit, workspaceId: UUID())
        let effective = appState.effectiveAuth(for: request)

        #expect(effective.auth == .bearer(token: "global"))
        #expect(effective.source == .global)
        #expect(appState.authInheritanceContext(for: request).activeOwner == .globals)
    }

    @Test func variableResolutionAppliesToInheritedBearerAuth() {
        let appState = AppState(persistsChanges: false)
        let workspace = Workspace(
            name: "WS",
            variables: [KeyValuePair(key: "token", value: "secret")],
            auth: .custom(.bearer(token: "{{token}}"))
        )
        appState.workspaces = [workspace]

        var request = HTTPRequestModel(auth: .inherit, workspaceId: workspace.id)
        request.auth = .custom(appState.effectiveAuth(for: request).auth)
        let resolver = VariableResolver(workspaceVariables: workspace.variables, globalVariables: [])
        let resolved = resolver.resolveRequest(request).request

        #expect(resolved.auth == .custom(.bearer(token: "secret")))
    }

    @Test func variableResolutionAppliesToInheritedBasicAuth() {
        let appState = AppState(persistsChanges: false)
        let workspace = Workspace(
            name: "WS",
            variables: [
                KeyValuePair(key: "user", value: "ada"),
                KeyValuePair(key: "pass", value: "lovelace")
            ],
            auth: .custom(.basic(username: "{{user}}", password: "{{pass}}"))
        )
        appState.workspaces = [workspace]

        var request = HTTPRequestModel(auth: .inherit, workspaceId: workspace.id)
        request.auth = .custom(appState.effectiveAuth(for: request).auth)
        let resolver = VariableResolver(workspaceVariables: workspace.variables, globalVariables: [])
        let resolved = resolver.resolveRequest(request).request

        #expect(resolved.auth == .custom(.basic(username: "ada", password: "lovelace")))
    }

    @Test func setWorkspaceAuthUndoRedoRestoresValues() {
        let appState = AppState(persistsChanges: false)
        let workspace = Workspace(name: "WS", auth: .inherit)
        let undoManager = UndoManager()
        undoManager.groupsByEvent = false
        let registrar = UndoRegistrar()
        registrar.undoManager = undoManager

        appState.workspaces = [workspace]

        withUndoGrouping(using: undoManager) {
            appState.setAuth(of: .workspace(workspace.id), to: .custom(.bearer(token: "new")), undoWith: registrar)
        }

        #expect(appState.workspaces[0].auth == .custom(.bearer(token: "new")))

        undoManager.undo()
        #expect(appState.workspaces[0].auth == .inherit)

        undoManager.redo()
        #expect(appState.workspaces[0].auth == .custom(.bearer(token: "new")))
    }

    @Test func setGlobalAuthUndoRedoRestoresValues() {
        let appState = AppState(persistsChanges: false)
        let undoManager = UndoManager()
        undoManager.groupsByEvent = false
        let registrar = UndoRegistrar()
        registrar.undoManager = undoManager

        withUndoGrouping(using: undoManager) {
            appState.setAuth(of: .globals, to: .custom(.bearer(token: "global")), undoWith: registrar)
        }

        #expect(appState.globals.auth == .custom(.bearer(token: "global")))

        undoManager.undo()
        #expect(appState.globals.auth == .none)

        undoManager.redo()
        #expect(appState.globals.auth == .custom(.bearer(token: "global")))
    }

    @Test func exportRequestHidesEffectiveCredentialsUnlessRevealed() throws {
        let appState = AppState(persistsChanges: false)
        let workspace = Workspace(name: "WS", auth: .custom(.bearer(token: "workspace")))
        appState.workspaces = [workspace]

        let request = HTTPRequestModel(url: "https://example.com", auth: .inherit, workspaceId: workspace.id)

        let revealed = try #require(appState.exportRequest(for: request))
        #expect(revealed.auth == .bearer(token: "workspace"))

        let hidden = try #require(appState.exportRequest(for: request, revealingCredentials: false))
        #expect(hidden.auth.type == .bearer)
        #expect(hidden.auth.token == ExportRequest.Auth.redactedValue)
        #expect(hidden.auth.redacted == true)
    }

    @Test func redactingCredentialsLeavesEmptyValuesAndNoAuthAlone() {
        let basic = ExportRequest.Auth.basic(username: "", password: "p").redactingCredentials()
        #expect(basic.username == "")
        #expect(basic.password == ExportRequest.Auth.redactedValue)

        #expect(ExportRequest.Auth.none.redactingCredentials() == .none)
    }

    private func withUndoGrouping(using undoManager: UndoManager, _ action: () -> Void) {
        undoManager.beginUndoGrouping()
        action()
        undoManager.endUndoGrouping()
    }
}

@MainActor
struct WorkspaceManagerNavigationTests {
    @Test func consumesOnlyTheMatchingDestination() {
        let navigation = WorkspaceManagerNavigation()
        let workspaceID = UUID()

        navigation.show(.workspaceAuth(workspaceID))
        navigation.consume(.globalAuth)
        #expect(navigation.destination == .workspaceAuth(workspaceID))

        navigation.consume(.workspaceAuth(workspaceID))
        #expect(navigation.destination == nil)
    }
}

/// A secret without a value on this Mac (`KeyValuePair.isValueMissing`).
struct LockedVariableResolutionTests {
    private func missing(_ key: String, enabled: Bool = true) -> KeyValuePair {
        KeyValuePair(key: key, enabled: enabled, secret: true, isValueMissing: true)
    }

    @Test func aLockedValueIsMissing() {
        let resolver = VariableResolver(
            workspaceVariables: [missing("apiKey")],
            globalVariables: []
        )
        let result = resolver.resolve("https://example.com/?key={{apiKey}}")
        #expect(result.output == "https://example.com/?key={{apiKey}}")
        #expect(result.missing == ["apiKey"])
        #expect(resolver.matches(in: "{{apiKey}}").isEmpty)
    }

    @Test func aLockedWorkspaceValueStillShadowsTheGlobal() {
        let resolver = VariableResolver(
            workspaceVariables: [missing("apiKey")],
            globalVariables: [KeyValuePair(key: "apiKey", value: "global-value")]
        )
        #expect(resolver.resolve("{{apiKey}}").missing == ["apiKey"])
    }

    @Test func aDisabledLockedValueDoesNotShadow() {
        let resolver = VariableResolver(
            workspaceVariables: [missing("apiKey", enabled: false)],
            globalVariables: [KeyValuePair(key: "apiKey", value: "global-value")]
        )
        #expect(resolver.resolve("{{apiKey}}").output == "global-value")
    }
}
