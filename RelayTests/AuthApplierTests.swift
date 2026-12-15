import Foundation
import Testing
@testable import Relay

private func header(_ name: String, in request: URLRequest) -> String? {
    request.value(forHTTPHeaderField: name)
}

struct APIKeyAuthTests {
    private func request(_ auth: AuthPolicy, url: String = "https://example.com/items", headers: [KeyValuePair] = [], query: [KeyValuePair] = []) -> HTTPRequestModel {
        HTTPRequestModel(url: url, headers: headers, queryParams: query, auth: auth, workspaceId: UUID())
    }

    private func build(_ request: HTTPRequestModel) throws -> URLRequest {
        try NetworkService.shared.buildRequest(from: request, defaults: RequestBuildDefaults(userAgent: nil, timeout: RequestPreferences.fallbackTimeout), fileBodies: .placeholder).urlRequest
    }

    @Test func sendsTheKeyAsAHeader() throws {
        let built = try build(request(.custom(.apiKey(APIKeyAuth(key: "X-API-Key", value: "k1")))))

        #expect(header("X-API-Key", in: built) == "k1")
        #expect(header("Authorization", in: built) == nil)
    }

    @Test func aHeaderTheUserTypedWins() throws {
        let built = try build(request(
            .custom(.apiKey(APIKeyAuth(key: "X-API-Key", value: "from-auth"))),
            headers: [KeyValuePair(key: "x-api-key", value: "typed")]
        ))

        #expect(header("X-API-Key", in: built) == "typed")
    }

    @Test func sendsTheKeyAsAnEncodedQueryParameter() throws {
        let built = try build(request(
            .custom(.apiKey(APIKeyAuth(key: "api_key", value: "a b&c", placement: .query))),
            query: [KeyValuePair(key: "page", value: "2")]
        ))

        #expect(built.url?.absoluteString == "https://example.com/items?page=2&api_key=a%20b%26c")
    }

    @Test func aParameterTheUserSendsWins() throws {
        let built = try build(request(
            .custom(.apiKey(APIKeyAuth(key: "api_key", value: "from-auth", placement: .query))),
            query: [KeyValuePair(key: "api_key", value: "typed")]
        ))

        #expect(built.url?.query == "api_key=typed")
    }

    @Test func aKeyWithoutANameSendsNothing() throws {
        let built = try build(request(.custom(.apiKey(APIKeyAuth(key: "", value: "k")))))

        #expect(built.allHTTPHeaderFields?.isEmpty ?? true)
        #expect(built.url?.query == nil)
    }

    @Test func bearerAndBasicStillSendAuthorization() throws {
        #expect(header("Authorization", in: try build(request(.bearer(token: "t")))) == "Bearer t")
        #expect(header("Authorization", in: try build(request(.basic(username: "u", password: "p")))) == "Basic dTpw")
    }

    @MainActor
    @Test func inheritedKeysResolveVariablesAndLockedOnesAreNotSent() throws {
        let appState = AppState(persistsChanges: false)
        let workspace = Workspace(
            name: "WS",
            variables: [KeyValuePair(key: "key", value: "resolved")],
            auth: .custom(.apiKey(APIKeyAuth(key: "X-Key", value: "{{key}}")))
        )
        appState.workspaces = [workspace]
        let request = HTTPRequestModel(url: "https://example.com", workspaceId: workspace.id)

        #expect(appState.preparedRequest(for: request).request.auth == .custom(.apiKey(APIKeyAuth(key: "X-Key", value: "resolved"))))

        appState.workspaces[0].auth = .custom(.apiKey(APIKeyAuth(key: "X-Key", value: FieldCipher.prefix + "c2VhbGVk")))
        #expect(appState.preparedRequest(for: request).request.auth == .none)
    }

    // MARK: Model

    @Test func onlyTheValueIsASecret() {
        var fields: [AuthField: String] = [:]
        AuthConfig.apiKey(APIKeyAuth(key: "X-Key", value: "v")).forEachField { fields[$0] = $1 }

        #expect(fields == [.text("key"): "X-Key", .secret("value"): "v"])
    }

    @Test func roundTripsAsACustomPolicy() throws {
        let policy = AuthPolicy.custom(.apiKey(APIKeyAuth(key: "k", value: "v", placement: .query)))
        let data = try JSONEncoder().encode(policy)
        let text = String(decoding: data, as: UTF8.self)

        #expect(text.contains(#""mode":"Custom""#))
        #expect(text.contains(#""in":"query""#))
        #expect(try JSONDecoder().decode(AuthPolicy.self, from: data) == policy)
    }

    @Test func missingFieldsAndUnknownPlacementsFallBack() throws {
        let config = try JSONDecoder().decode(AuthConfig.self, from: Data(#"{"apiKey":{"key":"k","in":"cookie"}}"#.utf8))

        #expect(config == .apiKey(APIKeyAuth(key: "k", value: "", placement: .header)))
    }
}

// MARK: - Export

struct AuthExportTests {
    private let runtime = ScriptRuntime()

    private func curl(_ export: ExportRequest) throws -> String {
        let entry = try #require(CodeGeneratorRegistry.bundledSources().first { $0.id == "curl" })
        let manifest = try runtime.manifest(for: entry.source, id: entry.id)
        let generator = CodeGenerator(manifest: manifest, source: entry.source, isBuiltIn: true, fileURL: nil)
        return try runtime.generate(generator, request: export).code
    }

    @MainActor
    @Test func apiKeysExportAsTheirHeaderAndAreRedactedWhenHidden() throws {
        let appState = AppState(persistsChanges: false)
        let workspace = Workspace(name: "WS", auth: .custom(.apiKey(APIKeyAuth(key: "X-API-Key", value: "secret-key"))))
        appState.workspaces = [workspace]
        let request = HTTPRequestModel(url: "https://example.com", workspaceId: workspace.id)

        let revealed = try #require(appState.exportRequest(for: request))
        #expect(revealed.auth == .none)
        #expect(try curl(revealed).contains("-H 'X-API-Key: secret-key'"))

        let hidden = try #require(appState.exportRequest(for: request, revealingCredentials: false))
        let code = try curl(hidden)
        #expect(!code.contains("secret-key"))
        #expect(code.contains("X-API-Key: \(ExportRequest.Auth.redactedValue)"))
    }

    @Test func queryKeysExportInTheURL() throws {
        let request = HTTPRequestModel(
            url: "https://example.com",
            auth: .custom(.apiKey(APIKeyAuth(key: "api_key", value: "k", placement: .query))),
            workspaceId: UUID()
        )

        let export = try #require(ExportRequestBuilder.build(from: request, defaultUserAgent: nil))

        #expect(export.url == "https://example.com?api_key=k")
    }
}

// MARK: - Sent snapshot

/// Answers every request with an empty 200 and remembers the last one.
private final class RecordingProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var lastRequest: URLRequest?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lastRequest = request
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: [:])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data())
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@Suite(.serialized)
struct SentSnapshotTests {
    private let network = NetworkService(protocolClasses: [RecordingProtocol.self])

    @Test func theSnapshotIsWhatWasSent() async throws {
        let request = HTTPRequestModel(
            method: .post,
            url: "https://example.com/upload",
            body: .multipartFormData([MultipartPart(name: "a", value: "b")]),
            auth: .custom(.apiKey(APIKeyAuth(key: "api_key", value: "k", placement: .query))),
            workspaceId: UUID()
        )

        let result = await network.send(request, context: NetworkService.SendContext())

        let sent = try #require(RecordingProtocol.lastRequest)
        let snapshot = try #require(result.sentRequest)
        let contentType = snapshot.headers.first { $0.key == "Content-Type" }?.value
        #expect(contentType == sent.value(forHTTPHeaderField: "Content-Type"))
        #expect(contentType?.hasPrefix("multipart/form-data; boundary=Relay-") == true)
        #expect(snapshot.queryParams.map(\.key) == ["api_key"])
        #expect(snapshot.url == "https://example.com/upload")
        #expect(snapshot.body == request.body)
    }

    @Test func nothingSentMeansNoSnapshot() async {
        let request = HTTPRequestModel(url: "not a url %", workspaceId: UUID())

        let result = await network.send(request, context: NetworkService.SendContext())

        #expect(result.sentRequest == nil)
        #expect(result.response.statusCode == 0)
    }
}
