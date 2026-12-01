import Foundation
import Testing
@testable import Relay

/// A server whose paths redirect: `/see-other` answers 303 to `/moved`, `/moved` 301 to another
/// host's `/final`, `/temporary` 307 to `/final`, `/found` 302 to `/final`, and everything else 200.
private final class RedirectServerProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var requests: [URLRequest] = []

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.requests.append(request)
        let url = request.url!
        let redirect: (status: Int, location: String, keepsMethod: Bool)? = switch url.path {
        case "/see-other": (303, "/moved", false)
        case "/moved": (301, "https://other.example.com/final", false)
        case "/temporary": (307, "/final", true)
        case "/found": (302, "/final", false)
        default: nil
        }
        guard let redirect else {
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "text/plain"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data("done".utf8))
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        let response = HTTPURLResponse(url: url, statusCode: redirect.status, httpVersion: "HTTP/1.1", headerFields: [
            "Location": redirect.location,
            "Set-Cookie": "step=\(redirect.status)",
        ])!
        // A URLProtocol builds the next request itself, as the HTTP loader would.
        var next = URLRequest(url: URL(string: redirect.location, relativeTo: url)!.absoluteURL)
        if redirect.keepsMethod {
            next.httpMethod = request.httpMethod
            next.httpBody = request.httpBody
        }
        client?.urlProtocol(self, wasRedirectedTo: next, redirectResponse: response)
        // When the redirect isn't followed, it's the response, as the HTTP loader would deliver it.
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@Suite(.serialized)
struct RedirectSendTests {
    private let network = NetworkService(protocolClasses: [RedirectServerProtocol.self])

    private func send(
        _ url: String,
        method: HTTPMethod = .post,
        headers: [KeyValuePair] = [],
        redirects: RedirectPolicy = RedirectPolicy()
    ) async -> NetworkService.SendOutcome {
        RedirectServerProtocol.requests = []
        let request = HTTPRequestModel(method: method, url: url, headers: headers, body: .json("{}"), workspaceId: UUID())
        return await network.send(
            request,
            context: NetworkService.SendContext(
                transport: TransportOptions(redirects: redirects)
            )
        )
    }

    @Test func recordsEachRedirectInOrder() async throws {
        let result = await send("https://example.com/see-other")
        let response = result.response

        #expect(response.statusCode == 200)
        #expect(response.bodyString == "done")
        let hops = try #require(response.redirects)
        #expect(hops.count == 2)

        #expect(hops[0].method == "POST")
        #expect(hops[0].url == "https://example.com/see-other")
        #expect(hops[0].statusCode == 303)
        #expect(hops[0].nextMethod == "GET")
        #expect(hops[0].location == "https://example.com/moved")
        #expect(hops[0].headers.contains { $0.key == "Location" && $0.value == "/moved" })

        #expect(hops[1].method == "GET")
        #expect(hops[1].url == "https://example.com/moved")
        #expect(hops[1].statusCode == 301)
        #expect(hops[1].location == "https://other.example.com/final")

        #expect(RedirectServerProtocol.requests.map { $0.url?.absoluteString } == [
            "https://example.com/see-other",
            "https://example.com/moved",
            "https://other.example.com/final",
        ])
        // The snapshot is still what the user sent.
        #expect(result.sentRequest?.url == "https://example.com/see-other")
    }

    @Test func aTemporaryRedirectKeepsTheMethod() async throws {
        let hops = try #require(await send("https://example.com/temporary").response.redirects)
        #expect(hops.count == 1)
        #expect(hops[0].statusCode == 307)
        #expect(hops[0].method == "POST")
        #expect(hops[0].nextMethod == "POST")
        #expect(hops[0].location == "https://example.com/final")
    }

    @Test func notFollowingReturnsTheRedirectItself() async throws {
        let response = await send("https://example.com/see-other", redirects: RedirectPolicy(follows: false)).response

        #expect(response.statusCode == 303)
        #expect(response.headers.contains { $0.key == "Location" && $0.value == "/moved" })
        #expect(response.redirects == nil)
        #expect(RedirectServerProtocol.requests.count == 1)
    }

    @Test func aRedirectPastTheLimitFailsTheSend() async {
        let response = await send("https://example.com/see-other", redirects: RedirectPolicy(maximum: 1)).response

        #expect(response.statusCode == 0)
        #expect(response.statusText == "Stopped after 1 redirect, the limit set for this request")
        #expect(RedirectServerProtocol.requests.count == 2)

        let withinLimit = await send("https://example.com/see-other", redirects: RedirectPolicy(maximum: 2)).response
        #expect(withinLimit.statusCode == 200)
    }

    @Test func aFoundRedirectCanKeepTheOriginalMethodAndBody() async throws {
        let switched = try #require(await send("https://example.com/found").response.redirects)
        #expect(switched.first?.nextMethod == "GET")

        let kept = try #require(await send("https://example.com/found", redirects: RedirectPolicy(followsOriginalMethod: true)).response.redirects)
        #expect(kept.first?.nextMethod == "POST")
        let final = try #require(RedirectServerProtocol.requests.last)
        #expect(final.httpMethod == "POST")
        #expect(final.value(forHTTPHeaderField: "Content-Type") == "application/json")
    }

    @Test func authorizationIsDroppedAcrossOriginsUnlessKept() async throws {
        let authorization = [KeyValuePair(key: "Authorization", value: "Bearer secret")]

        _ = await send("https://example.com/moved", method: .get, headers: authorization)
        #expect(RedirectServerProtocol.requests.last?.url?.host == "other.example.com")
        #expect(RedirectServerProtocol.requests.last?.value(forHTTPHeaderField: "Authorization") == nil)

        _ = await send("https://example.com/moved", method: .get, headers: authorization, redirects: RedirectPolicy(keepsAuthorizationAcrossOrigins: true))
        #expect(RedirectServerProtocol.requests.last?.value(forHTTPHeaderField: "Authorization") == "Bearer secret")

        _ = await send("https://example.com/temporary", headers: authorization)
        #expect(RedirectServerProtocol.requests.last?.value(forHTTPHeaderField: "Authorization") == "Bearer secret")
    }

    @Test func aResponseWithoutRedirectsHasNone() async {
        let response = await send("https://example.com/final", method: .get).response
        #expect(response.statusCode == 200)
        #expect(response.redirects == nil)
    }
}

struct RedirectPolicyTests {
    private func request(_ url: String, method: String = "POST", authorization: String? = nil) -> URLRequest {
        var request = URLRequest(url: URL(string: url)!)
        request.httpMethod = method
        request.httpBody = Data("{}".utf8)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let authorization { request.setValue(authorization, forHTTPHeaderField: "Authorization") }
        return request
    }

    private func proposed(_ url: String, method: String = "GET") -> URLRequest {
        var request = URLRequest(url: URL(string: url)!)
        request.httpMethod = method
        return request
    }

    @Test func stopsWhenNotFollowingAndAtTheLimit() {
        let original = request("https://a.example/x")
        #expect(RedirectPolicy(follows: false).decide(statusCode: 302, original: original, proposed: proposed("https://a.example/y"), followed: 0) == .stop)
        #expect(RedirectPolicy(maximum: 2).decide(statusCode: 302, original: original, proposed: proposed("https://a.example/y"), followed: 2) == .exceedLimit)
        #expect(RedirectPolicy(maximum: 2).decide(statusCode: 302, original: original, proposed: proposed("https://a.example/y"), followed: 1) != .exceedLimit)
    }

    @Test func keepsTheOriginalMethodOnlyFor301And302() throws {
        let policy = RedirectPolicy(followsOriginalMethod: true)
        let original = request("https://a.example/x")
        for status in [301, 302] {
            guard case .follow(let next) = policy.decide(statusCode: status, original: original, proposed: proposed("https://a.example/y"), followed: 0) else {
                Issue.record("\(status) didn't follow")
                continue
            }
            #expect(next.httpMethod == "POST")
            #expect(next.httpBody == Data("{}".utf8))
            #expect(next.value(forHTTPHeaderField: "Content-Type") == "application/json")
        }
        guard case .follow(let seeOther) = policy.decide(statusCode: 303, original: original, proposed: proposed("https://a.example/y"), followed: 0) else {
            Issue.record("303 didn't follow")
            return
        }
        #expect(seeOther.httpMethod == "GET")

        guard case .follow(let unchanged) = RedirectPolicy().decide(statusCode: 302, original: original, proposed: proposed("https://a.example/y"), followed: 0) else {
            Issue.record("302 didn't follow")
            return
        }
        #expect(unchanged.httpMethod == "GET")
    }

    @Test func authorizationFollowsOnlyTheSameOriginUnlessKept() {
        let original = request("https://a.example/x", authorization: "Bearer t")
        func authorization(_ policy: RedirectPolicy, to url: String) -> String? {
            var next = proposed(url)
            next.setValue("Bearer t", forHTTPHeaderField: "Authorization")
            guard case .follow(let followed) = policy.decide(statusCode: 302, original: original, proposed: next, followed: 0) else { return "stopped" }
            return followed.value(forHTTPHeaderField: "Authorization")
        }

        #expect(authorization(RedirectPolicy(), to: "https://a.example:443/y") == "Bearer t")
        #expect(authorization(RedirectPolicy(), to: "https://b.example/y") == nil)
        #expect(authorization(RedirectPolicy(), to: "http://a.example/y") == nil)
        #expect(authorization(RedirectPolicy(), to: "https://a.example:8443/y") == nil)
        #expect(authorization(RedirectPolicy(keepsAuthorizationAcrossOrigins: true), to: "https://b.example/y") == "Bearer t")
    }
}

struct RedirectModelTests {
    private let hop = RedirectHop(
        method: "GET",
        url: "https://example.com/login?next=1",
        statusCode: 302,
        headers: [
            KeyValuePair(key: "Location", value: "https://app.example.com/callback?code=secret"),
            KeyValuePair(key: "Set-Cookie", value: "session=abc"),
            KeyValuePair(key: "Server", value: "nginx"),
        ],
        nextMethod: "GET",
        location: "https://app.example.com/callback?code=secret",
        timing: ResponseTiming(serverProcessing: 0.02, total: 0.05)
    )

    @Test func roundTripsAndDecodesOlderResponsesWithoutRedirects() throws {
        let response = HTTPResponseModel(statusCode: 200, requestId: UUID(), redirects: [hop])
        let decoded = try JSONDecoder().decode(HTTPResponseModel.self, from: JSONEncoder().encode(response))
        #expect(encodesTheSame(decoded.redirects, [hop]))

        var object = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(response)) as? [String: Any])
        object.removeValue(forKey: "redirects")
        let older = try JSONDecoder().decode(HTTPResponseModel.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(older.redirects == nil)

        let plain = try JSONEncoder().encode(HTTPResponseModel(statusCode: 200, requestId: UUID()))
        #expect(String(decoding: plain, as: UTF8.self).contains("redirects") == false)
    }

    @Test func historySealsRedirectURLsAndSensitiveHeaders() throws {
        let response = HTTPResponseModel(statusCode: 200, requestId: UUID(), redirects: [hop])
        let entry = HistoryEntry(request: HTTPRequestModel(workspaceId: UUID()), response: response)
        let sealed = FieldCipher.transformHistoryValues(in: entry) { "sealed(\($0))" }

        let sealedHop = try #require(sealed.response?.redirects?.first)
        #expect(sealedHop.url == "sealed(https://example.com/login?next=1)")
        #expect(sealedHop.location == "sealed(https://app.example.com/callback?code=secret)")
        #expect(sealedHop.headers.map(\.value) == [
            "sealed(https://app.example.com/callback?code=secret)",
            "sealed(session=abc)",
            "nginx",
        ])
        #expect(sealedHop.method == "GET")
        #expect(sealedHop.statusCode == 302)
    }
}
