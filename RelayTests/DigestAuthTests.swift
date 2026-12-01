import Foundation
import Testing
@testable import Relay

struct HTTPChallengeParserTests {
    @Test func parsesQuotedAndBareParameters() {
        let challenges = HTTPChallengeParser.parse(#"Digest realm="http-auth@example.org", qop="auth, auth-int", algorithm=SHA-256, nonce="7ypf/xlj9XXwfDPEoM4URrv/xwf94BcCAzFZH4GiTo0v""#)

        #expect(challenges.count == 1)
        #expect(challenges[0].scheme == "Digest")
        #expect(challenges[0]["realm"] == "http-auth@example.org")
        #expect(challenges[0]["qop"] == "auth, auth-int")
        #expect(challenges[0]["ALGORITHM"] == "SHA-256")
        #expect(challenges[0]["nonce"] == "7ypf/xlj9XXwfDPEoM4URrv/xwf94BcCAzFZH4GiTo0v")
    }

    @Test func splitsSeveralChallengesJoinedByCommas() {
        let challenges = HTTPChallengeParser.parse(#"Digest realm="a, b", nonce="n1", Basic realm="basic", Negotiate abc==, NTLM"#)

        #expect(challenges.map(\.scheme) == ["Digest", "Basic", "Negotiate", "NTLM"])
        #expect(challenges[0]["realm"] == "a, b")
        #expect(challenges[1]["realm"] == "basic")
        #expect(challenges[2]["token68"] == "abc==")
        #expect(challenges[3].parameters.isEmpty)
    }

    @Test func unescapesQuotedStrings() {
        let challenges = HTTPChallengeParser.parse(#"Digest realm="say \"hi\" \\ bye""#)
        #expect(challenges.first?["realm"] == #"say "hi" \ bye"#)
    }
}

struct DigestAuthenticatorTests {
    private let rfc7616 = HTTPChallenge(scheme: "Digest", parameters: [
        "realm": "http-auth@example.org",
        "qop": "auth, auth-int",
        "nonce": "7ypf/xlj9XXwfDPEoM4URrv/xwf94BcCAzFZH4GiTo0v",
        "opaque": "FQhe/qaU925kfnzjCev0ciny7QMkPqMAFRtzCUYo5tdS"
    ])
    private let cnonce = "f2/wE4q74E6zIJEtWaHKaf5wv/H5QzzpXusqGemxURZJ"

    private func response(_ authorization: String) -> String? {
        HTTPChallengeParser.parse(authorization).first?["response"]
    }

    @Test func rfc7616MD5AndSHA256() {
        for (algorithm, expected) in [(DigestAuthenticator.Algorithm.md5, "8ca523f5e9506fed4657c9700eebdbec"), (.sha256, "753927fa0e85d155564e2e272a28d1802ca10daf4496794697cf8db5856cb6c1")] {
            var challenge = rfc7616
            challenge.parameters["algorithm"] = algorithm.headerName
            let header = DigestAuthenticator.authorization(
                challenge: challenge, algorithm: algorithm, method: "GET", uri: "/dir/index.html", body: Data(),
                username: "Mufasa", password: "Circle of Life", cnonce: cnonce
            )

            #expect(response(header) == expected)
            #expect(header.contains("qop=auth, nc=00000001, cnonce=\"\(cnonce)\""))
            #expect(header.contains(#"opaque="FQhe/qaU925kfnzjCev0ciny7QMkPqMAFRtzCUYo5tdS""#))
            #expect(header.contains("algorithm=\(algorithm.headerName)"))
        }
    }

    @Test func rfc2617() {
        let challenge = HTTPChallenge(scheme: "Digest", parameters: ["realm": "testrealm@host.com", "qop": "auth,auth-int", "nonce": "dcd98b7102dd2f0e8b11d0f600bfb0c093"])

        let header = DigestAuthenticator.authorization(
            challenge: challenge, algorithm: .md5, method: "GET", uri: "/dir/index.html", body: Data(),
            username: "Mufasa", password: "Circle Of Life", cnonce: "0a4f113b"
        )

        #expect(response(header) == "6629fae49393a05397450978507c4ef1")
        #expect(!header.contains("algorithm="))
    }

    /// Checked against an independent Python implementation.
    @Test func sessionAlgorithmsAndAuthInt() {
        let challenge = HTTPChallenge(scheme: "Digest", parameters: ["realm": "r", "qop": "auth-int", "nonce": "N", "algorithm": "SHA-256-sess"])

        let header = DigestAuthenticator.authorization(
            challenge: challenge, algorithm: .sha256Sess, method: "POST", uri: "/x", body: Data("body".utf8),
            username: "u", password: "p", cnonce: "C"
        )

        #expect(response(header) == "02f0e71f8dcdcc973b497688805dc0f95a4065611eb51e7e4d16c1e3e5466409")
        #expect(header.contains("qop=auth-int"))
    }

    @Test func rfc2069WithoutQop() {
        let challenge = HTTPChallenge(scheme: "Digest", parameters: ["realm": "r", "nonce": "N"])

        let header = DigestAuthenticator.authorization(
            challenge: challenge, algorithm: .md5, method: "GET", uri: "/x", body: Data(),
            username: "u", password: "p", cnonce: "C"
        )

        #expect(response(header) == "4c3cc33d3b406e5d8e25c0ce239b7b12")
        #expect(!header.contains("nc="))
    }

    @Test func userhashSendsTheHashedUsername() {
        var challenge = rfc7616
        challenge.parameters["userhash"] = "true"
        challenge.parameters["algorithm"] = "SHA-256"

        let header = DigestAuthenticator.authorization(
            challenge: challenge, algorithm: .sha256, method: "GET", uri: "/", body: Data(),
            username: "Mufasa", password: "x", cnonce: "c"
        )

        #expect(header.contains(#"username="a947aad205e80e429958a387394944c6b496301e79f89d35a4cc23b6ee12b5b6""#))
        #expect(header.hasSuffix("userhash=true"))
    }

    @Test func picksTheStrongestSupportedChallenge() throws {
        let challenges = HTTPChallengeParser.parse(#"Digest realm="a", nonce="1", algorithm=MD5, Digest realm="a", nonce="2", algorithm=SHA-256, Basic realm="a""#)

        let (challenge, algorithm) = try #require(try DigestAuthenticator.preferredChallenge(in: challenges))

        #expect(algorithm == .sha256)
        #expect(challenge["nonce"] == "2")
    }

    @Test func unsupportedAlgorithmsAreReported() throws {
        let challenges = HTTPChallengeParser.parse(#"Digest realm="a", nonce="1", algorithm=SHA-512-256"#)

        #expect(throws: AuthError("The server asks for Digest auth with SHA-512-256, which Relay doesn't support.")) {
            try DigestAuthenticator.preferredChallenge(in: challenges)
        }
        #expect(try DigestAuthenticator.preferredChallenge(in: HTTPChallengeParser.parse(#"Basic realm="a""#)) == nil)
    }

    @Test func retriesOnceThenOnlyForAStaleNonce() throws {
        let url = URL(string: "https://example.com/dir/index.html?a=1")!
        let sent = URLRequest(url: url)
        let auth = DigestAuth(username: "u", password: "p")
        func challenge(stale: Bool) -> HTTPURLResponse {
            HTTPURLResponse(url: url, statusCode: 401, httpVersion: nil, headerFields: [
                "WWW-Authenticate": #"Digest realm="r", nonce="n", qop="auth""# + (stale ? ", stale=true" : "")
            ])!
        }

        let retry = try #require(try DigestAuthenticator.retry(after: challenge(stale: false), to: sent, auth: auth, attempt: 0, environment: .fixed(Date())))
        #expect(retry.value(forHTTPHeaderField: "Authorization")?.contains(#"uri="/dir/index.html?a=1""#) == true)

        #expect(try DigestAuthenticator.retry(after: challenge(stale: false), to: retry, auth: auth, attempt: 1, environment: .fixed(Date())) == nil)
        #expect(try DigestAuthenticator.retry(after: challenge(stale: true), to: retry, auth: auth, attempt: 1, environment: .fixed(Date())) != nil)
        #expect(try DigestAuthenticator.retry(after: challenge(stale: true), to: retry, auth: auth, attempt: 2, environment: .fixed(Date())) == nil)

        let ok = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: [:])!
        #expect(try DigestAuthenticator.retry(after: ok, to: sent, auth: auth, attempt: 0, environment: .fixed(Date())) == nil)
    }
}

// MARK: - End to end

/// A server that asks for Digest auth and accepts any answer to its current nonce. After
/// `staleAnswers` answers it reports the nonce stale once.
private final class DigestServerProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var requests: [URLRequest] = []
    nonisolated(unsafe) static var acceptsAnswers = true

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.requests.append(request)
        let answered = request.value(forHTTPHeaderField: "Authorization")?.hasPrefix("Digest ") == true
        let status = answered && Self.acceptsAnswers ? 200 : 401
        var headers: [String: String] = [:]
        if status == 401 {
            headers["WWW-Authenticate"] = #"Digest realm="test", nonce="abc", qop="auth", algorithm=SHA-256"#
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data())
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@Suite(.serialized)
struct DigestSendTests {
    private let network = NetworkService(protocolClasses: [DigestServerProtocol.self])

    private func send(_ request: HTTPRequestModel) async -> NetworkService.SendOutcome {
        await network.send(request, context: NetworkService.SendContext())
    }

    @Test func answersTheChallengeAndRecordsTheAnswer() async throws {
        DigestServerProtocol.requests = []
        DigestServerProtocol.acceptsAnswers = true
        let request = HTTPRequestModel(
            method: .post,
            url: "https://example.com/secure",
            body: .json("{}"),
            auth: .custom(.digest(DigestAuth(username: "u", password: "p"))),
            workspaceId: UUID()
        )

        let result = await send(request)

        #expect(result.response.statusCode == 200)
        #expect(DigestServerProtocol.requests.count == 2)
        #expect(DigestServerProtocol.requests[0].value(forHTTPHeaderField: "Authorization") == nil)
        let answer = try #require(DigestServerProtocol.requests[1].value(forHTTPHeaderField: "Authorization"))
        #expect(answer.hasPrefix(#"Digest username="u", realm="test", nonce="abc", uri="/secure", algorithm=SHA-256, qop=auth"#))
        #expect(result.sentRequest?.headers.first { $0.key == "Authorization" }?.value == answer)
    }

    @Test func wrongCredentialsStopAfterOneAnswer() async {
        DigestServerProtocol.requests = []
        DigestServerProtocol.acceptsAnswers = false
        let request = HTTPRequestModel(url: "https://example.com/secure", auth: .custom(.digest(DigestAuth(username: "u", password: "wrong"))), workspaceId: UUID())

        let result = await send(request)

        #expect(result.response.statusCode == 401)
        #expect(DigestServerProtocol.requests.count == 2)
    }

    @Test func aTypedAuthorizationHeaderIsSentAsIs() async {
        DigestServerProtocol.requests = []
        DigestServerProtocol.acceptsAnswers = true
        let request = HTTPRequestModel(
            url: "https://example.com/secure",
            headers: [KeyValuePair(key: "Authorization", value: "Digest typed")],
            auth: .custom(.digest(DigestAuth(username: "u", password: "p"))),
            workspaceId: UUID()
        )

        let result = await send(request)

        #expect(result.response.statusCode == 200)
        #expect(DigestServerProtocol.requests.count == 1)
    }
}

/// Redirects, then asks for Digest: `/cross` answers 302 to another host's `/secure`, `/same` 302
/// to this host's `/secure`, `/see-other` 303 to `/secure`, and `/secure` 401 until answered.
private final class RedirectingDigestProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var requests: [URLRequest] = []

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.requests.append(request)
        let url = request.url!
        let redirect: (status: Int, location: String)? = switch url.path {
        case "/cross": (302, "https://evil.example.net/secure")
        case "/same": (302, "/secure")
        case "/see-other": (303, "/secure")
        default: nil
        }
        if let redirect {
            let response = HTTPURLResponse(url: url, statusCode: redirect.status, httpVersion: "HTTP/1.1", headerFields: ["Location": redirect.location])!
            // As the HTTP loader does for 302 and 303: a GET without the body.
            let next = URLRequest(url: URL(string: redirect.location, relativeTo: url)!.absoluteURL)
            client?.urlProtocol(self, wasRedirectedTo: next, redirectResponse: response)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        let answered = request.value(forHTTPHeaderField: "Authorization")?.hasPrefix("Digest ") == true
        var headers: [String: String] = [:]
        if !answered {
            headers["WWW-Authenticate"] = #"Digest realm="test", nonce="abc", qop="auth", algorithm=SHA-256"#
        }
        let response = HTTPURLResponse(url: url, statusCode: answered ? 200 : 401, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data())
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

/// A Digest challenge after a redirect is answered only on the origin the user sent to, and as the
/// redirected request: its URL, method and body.
@Suite(.serialized)
struct DigestRedirectTests {
    private let network = NetworkService(protocolClasses: [RedirectingDigestProtocol.self])

    private func send(_ path: String, keepsAuthorization: Bool = false) async -> NetworkService.SendOutcome {
        RedirectingDigestProtocol.requests = []
        let request = HTTPRequestModel(
            method: .post,
            url: "https://example.com\(path)",
            body: .json(#"{"a":1}"#),
            auth: .custom(.digest(DigestAuth(username: "u", password: "p"))),
            workspaceId: UUID()
        )
        return await network.send(
            request,
            context: NetworkService.SendContext(
                transport: TransportOptions(redirects: RedirectPolicy(keepsAuthorizationAcrossOrigins: keepsAuthorization))
            )
        )
    }

    private var answers: [URLRequest] {
        RedirectingDigestProtocol.requests.filter { $0.value(forHTTPHeaderField: "Authorization") != nil }
    }

    @Test func aChallengeFromAnotherOriginIsNotAnswered() async {
        let result = await send("/cross")

        #expect(result.response.statusCode == 401)
        #expect(answers.isEmpty)
        #expect(RedirectingDigestProtocol.requests.map { $0.url?.host } == ["example.com", "evil.example.net"])
    }

    @Test func keepingAuthorizationAcrossOriginsAnswersIt() async {
        let result = await send("/cross", keepsAuthorization: true)

        #expect(result.response.statusCode == 200)
        #expect(answers.map { $0.url?.host } == ["evil.example.net"])
    }

    @Test func aSameOriginRedirectIsAnsweredAndKeepsItsChain() async throws {
        let result = await send("/same")

        #expect(result.response.statusCode == 200)
        let answer = try #require(answers.first)
        #expect(answer.url?.path == "/secure")
        #expect(answer.value(forHTTPHeaderField: "Authorization")?.contains(#"uri="/secure""#) == true)
        #expect(result.response.redirects?.map(\.statusCode) == [302])
    }

    @Test func aRetryAfterSeeOtherIsABodilessGet() async throws {
        let result = await send("/see-other")

        #expect(result.response.statusCode == 200)
        let answer = try #require(answers.first)
        #expect(answer.httpMethod == "GET")
        #expect(answer.httpBody == nil && answer.httpBodyStream == nil)
    }
}
