import Foundation
import Testing
@testable import Relay

private let uuidPattern = "[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}"

private func matches(_ value: String, _ pattern: String) -> Bool {
    value.range(of: "^(?:\(pattern))$", options: .regularExpression) != nil
}

private func pair(_ key: String, _ value: String) -> KeyValuePair {
    KeyValuePair(key: key, value: value)
}

struct DynamicVariableResolverTests {
    private let generated = VariableResolver.DynamicValues.generated(.fixed(Date(timeIntervalSince1970: 1_700_000_000)))

    private func resolver(_ variables: [KeyValuePair] = [], dynamicValues: VariableResolver.DynamicValues) -> VariableResolver {
        VariableResolver(layers: [.init(scope: .global, variables: variables, location: .global)], dynamicValues: dynamicValues)
    }

    @Test func generatedValuesReplaceTokensWithOrWithoutSpaces() {
        let result = resolver(dynamicValues: generated).resolve("/{{$guid}}/{{ $guid }}/{{$timestamp}}")
        let parts = result.output.components(separatedBy: "/")
        #expect(matches(parts[1], uuidPattern))
        #expect(matches(parts[2], uuidPattern))
        #expect(parts[3] == "1700000000")
        #expect(result.missing.isEmpty)
    }

    @Test func eachOccurrenceGetsAFreshValue() {
        let output = resolver(dynamicValues: generated).resolve("{{$guid}} {{$guid}}").output
        let values = output.components(separatedBy: " ")
        #expect(values.count == 2 && values[0] != values[1])
    }

    @Test func aVariableHoldingADynamicTokenGeneratesPerUse() {
        let output = resolver([pair("id", "{{$guid}}")], dynamicValues: generated).resolve("{{id}} {{id}}").output
        let values = output.components(separatedBy: " ")
        #expect(values.allSatisfy { matches($0, uuidPattern) })
        #expect(values[0] != values[1])
    }

    @Test func aDefinedVariableShadowsTheDynamicOne() {
        let result = resolver([pair("$guid", "mine")], dynamicValues: generated).resolve("{{$guid}}")
        #expect(result.output == "mine")
        #expect(resolver([pair("$guid", "mine")], dynamicValues: .literal).matches(in: "{{$guid}}").first?.scope == .global)
    }

    @Test func aShadowingVariableThatCantExpandIsNotGenerated() {
        let result = resolver([pair("$guid", "{{$guid}}")], dynamicValues: generated).resolve("{{$guid}}")
        #expect(result.output == "{{$guid}}")
        #expect(result.missing == ["$guid"])
    }

    @Test func unknownAndMiscasedNamesAreMissing() {
        let result = resolver(dynamicValues: generated).resolve("{{$GUID}} {{$nope}}")
        #expect(result.output == "{{$GUID}} {{$nope}}")
        #expect(result.missing == ["$GUID", "$nope"])
    }

    @Test func literalModeKeepsTokensWithoutReportingThemMissing() {
        let result = resolver([pair("id", "{{ $guid }}")], dynamicValues: .literal).resolve("{{$randomInt}}-{{id}}")
        #expect(result.output == "{{$randomInt}}-{{ $guid }}")
        #expect(result.missing.isEmpty)
        #expect(VariableResolver(layers: []).resolve("{{$guid}}").output == "{{$guid}}")
    }

    @Test func dollarIsOnlyAllowedAtTheStart() {
        let result = resolver([pair("a$b", "x")], dynamicValues: generated).resolve("{{a$b}}")
        #expect(result.output == "{{a$b}}")
        #expect(result.missing.isEmpty)
    }

    @Test func matchesShowDynamicVariablesWithTheirExample() throws {
        let match = try #require(resolver(dynamicValues: .literal).matches(in: "x {{$randomInt}}").first)
        #expect(match.scope == .dynamic)
        #expect(match.name == "$randomInt")
        #expect(match.value == "802")
        #expect(match.range == NSRange(location: 2, length: 14))
        #expect(resolver(dynamicValues: .literal).matches(in: "{{$nope}}").isEmpty)
    }

    @Test func resolversCompareByModeNotEnvironment() {
        #expect(resolver(dynamicValues: generated).resolvesLike(resolver(dynamicValues: .generated(.system))))
        #expect(!resolver(dynamicValues: generated).resolvesLike(resolver(dynamicValues: .literal)))
    }

    @Test func rowsResolveOnlyWhenEnabledAndReportEachMissingNameOnce() {
        let rows = [
            KeyValuePair(key: "{{a}}", value: "{{missing}}"),
            KeyValuePair(key: "X", value: "{{missing}} {{other}}"),
            KeyValuePair(key: "{{a}}", value: "{{gone}}", enabled: false),
        ]
        let resolver = VariableResolver(layers: [VariableResolver.Layer(scope: .workspace("Tests"), variables: [KeyValuePair(key: "a", value: "A")])])
        let result = resolver.resolveRows(rows)
        #expect(result.rows.map(\.key) == ["A", "X", "{{a}}"])
        #expect(result.missing == ["missing", "other"])
    }

    @Test func fanOutThroughADynamicVariableIsExpandedOnce() {
        // Each level doubles the references, so the top one, as deep as nesting goes, holds 2^9
        // dynamic tokens.
        var variables = [pair("v0", "{{$randomInt}} ")]
        for level in 1...9 {
            variables.append(pair("v\(level)", "{{v\(level - 1)}}{{v\(level - 1)}}"))
        }
        let clock = ContinuousClock()
        let started = clock.now
        let result = resolver(variables, dynamicValues: generated).resolve("{{v9}}")
        #expect(clock.now - started < .seconds(2))
        let values = result.output.split(separator: " ")
        #expect(values.count == 512)
        #expect(values.allSatisfy { Int($0).map { (0...1000).contains($0) } == true })
        #expect(Set(values).count > 200)
    }

    @Test func requestFieldsEachGetTheirOwnValue() {
        let request = HTTPRequestModel(
            url: "https://e.com/{{$guid}}",
            headers: [pair("X-Id", "{{$guid}}")],
            body: .json(#"{"n": {{$randomInt}}, "email": "{{$randomEmail}}"}"#),
            workspaceId: UUID()
        )
        let resolved = resolver(dynamicValues: .generated(.system)).resolveRequest(request)
        let urlId = String(resolved.request.url.dropFirst("https://e.com/".count))
        #expect(matches(urlId, uuidPattern))
        #expect(matches(resolved.request.headers[0].value, uuidPattern))
        #expect(urlId != resolved.request.headers[0].value)
        guard case .json(let json) = resolved.request.body else { Issue.record("Expected JSON"); return }
        #expect(matches(json, #"\{"n": [0-9]+, "email": "[^"]+@[a-z.]+"\}"#))
        #expect(resolved.missing.isEmpty)
    }
}

// MARK: - AppState

@MainActor
struct DynamicVariableAppStateTests {
    private let now = Date(timeIntervalSince1970: 1_700_000_000)

    @Test func aSendGeneratesValuesAndHistoryKeepsTheTokens() async {
        let sent = SentRequests()
        let appState = AppState(persistsChanges: false, environment: .test(sender: { request, _ in
            sent.append(request)
            return NetworkService.SendOutcome.received(NetworkService.SendResult(response: HTTPResponseModel(statusCode: 200, requestId: request.id), setCookies: []))
        }))
        appState.environment.dynamicVariables = .fixed(now)
        let workspace = Workspace(name: "W")
        appState.workspaces = [workspace]
        let draftId = appState.createDraft(in: workspace.id)
        appState.requests[draftId]?.url = "https://e.com/items/{{$timestamp}}?id={{$guid}}"

        appState.sendRequest(draftId)
        #expect(await eventually { appState.responses[draftId] != nil })

        let url = sent.all.first?.url ?? ""
        #expect(url.hasPrefix("https://e.com/items/1700000000?id="))
        #expect(matches(String(url.dropFirst("https://e.com/items/1700000000?id=".count)), uuidPattern))
        #expect(appState.history.first?.request.url == "https://e.com/items/{{$timestamp}}?id={{$guid}}")
    }

    @Test func exportKeepsDynamicTokensAndDoesntCallThemMissing() throws {
        let appState = AppState(persistsChanges: false)
        let workspace = Workspace(name: "W")
        appState.workspaces = [workspace]
        let draftId = appState.createDraft(in: workspace.id)
        appState.requests[draftId]?.url = "https://e.com/items/{{$guid}}"
        appState.requests[draftId]?.headers = [pair("X-Request-Id", "{{$randomUUID}}")]

        let request = try #require(appState.requests[draftId])
        let export = try #require(appState.exportRequest(for: request))
        #expect(export.url == "https://e.com/items/{{$guid}}")
        #expect(export.headers.contains { $0.value == "{{$randomUUID}}" })
        #expect(export.meta.missingVariables.isEmpty)
        #expect(appState.preparedRequest(for: request).request.url == "https://e.com/items/{{$guid}}")
    }

    @Test func anOAuth2TokenIsFoundAcrossSendsThatGenerateAFreshValue() async throws {
        let server = FakeTokenServer([(200, #"{"access_token":"t1","expires_in":3600}"#), (200, #"{"access_token":"t2","expires_in":3600}"#)])
        let appState = AppState(
            persistsChanges: false,
            environment: .test(sender: { request, _ in
            NetworkService.SendOutcome.received(NetworkService.SendResult(response: HTTPResponseModel(statusCode: 200, requestId: request.id), setCookies: []))
        }, oauth2Transport: server.transport)
        )
        appState.environment.authSigning = .fixed(now)
        var auth = OAuth2Auth()
        auth.grantType = .clientCredentials
        auth.tokenURL = "https://auth.example.com/token"
        auth.clientId = "client"
        auth.clientSecret = "secret"
        auth.scope = "read {{$randomInt}}"
        let workspace = Workspace(name: "W", auth: .custom(.oauth2(auth)))
        appState.workspaces = [workspace]
        let draftId = appState.createDraft(in: workspace.id)
        appState.requests[draftId]?.url = "https://api.example.com/items"

        for _ in 0..<2 {
            appState.responses[draftId] = nil
            appState.sendRequest(draftId)
            #expect(await eventually { appState.responses[draftId] != nil })
        }

        #expect(server.requestCount == 1)
        // The token request itself carries a generated value.
        #expect(matches(server.form(of: 0)["scope"] ?? "", "read [0-9]+"))
        // Stored under the config as written, where the Auth tab looks for it.
        #expect(appState.storedOAuth2Token(for: auth, owner: .workspace(workspace.id))?.accessToken == "t1")
    }
}

/// Requests a stubbed sender received.
private final class SentRequests: @unchecked Sendable {
    private let lock = NSLock()
    private var requests: [HTTPRequestModel] = []

    func append(_ request: HTTPRequestModel) {
        lock.withLock { requests.append(request) }
    }

    var all: [HTTPRequestModel] {
        lock.withLock { requests }
    }
}

// MARK: - Scripts

struct DynamicVariableScriptTests {
    @Test func replaceInGeneratesValues() async {
        let outcome = await ScriptTestSupport.runPre("""
        const a = pm.variables.replaceIn('{{$randomInt}}');
        const b = bru.interpolate('{{$guid}}');
        console.log(/^[0-9]+$/.test(a) && Number(a) <= 1000, /^[0-9a-f-]{36}$/.test(b));
        console.log(pm.variables.replaceIn('{{$guid}}') !== pm.variables.replaceIn('{{$guid}}'));
        console.log(String(pm.variables.get('$guid')));
        """)
        #expect(outcome.errorMessages.isEmpty)
        #expect(outcome.logMessages == ["true true", "true", "undefined"])
    }
}
