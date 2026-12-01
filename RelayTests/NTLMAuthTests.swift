import Foundation
import Testing
@testable import Relay

struct NTLMChallengeResponderTests {
    private let auth = NTLMAuth(username: "alice", password: "pw", domain: "CORP")

    @Test func answersTheFirstNTLMChallengeWithTheDomainUser() {
        let (disposition, credential) = ChallengeResponder.response(
            authenticationMethod: NSURLAuthenticationMethodNTLM, previousFailureCount: 0, auth: auth
        )

        #expect(disposition == .useCredential)
        #expect(credential?.user == #"CORP\alice"#)
        #expect(credential?.password == "pw")
        #expect(credential?.persistence == URLCredential.Persistence.none)
    }

    @Test func aRefusedCredentialIsNotRetried() {
        let (disposition, credential) = ChallengeResponder.response(
            authenticationMethod: NSURLAuthenticationMethodNTLM, previousFailureCount: 1, auth: auth
        )
        #expect(disposition == .rejectProtectionSpace)
        #expect(credential == nil)
    }

    @Test func otherSchemesAndOtherAuthGetTheSystemDefault() {
        #expect(ChallengeResponder.response(authenticationMethod: NSURLAuthenticationMethodNTLM, previousFailureCount: 0, auth: nil).0 == .rejectProtectionSpace)
        #expect(ChallengeResponder.response(authenticationMethod: NSURLAuthenticationMethodNegotiate, previousFailureCount: 0, auth: auth).0 == .rejectProtectionSpace)
        #expect(ChallengeResponder.response(authenticationMethod: NSURLAuthenticationMethodHTTPDigest, previousFailureCount: 0, auth: auth).0 == .performDefaultHandling)
        #expect(ChallengeResponder.response(authenticationMethod: NSURLAuthenticationMethodServerTrust, previousFailureCount: 0, auth: auth).0 == .performDefaultHandling)
    }

    @Test func aUserWithoutADomainIsSentAsIs() {
        #expect(NTLMAuth(username: "bob", password: "x").qualifiedUsername == "bob")
    }

    @Test func roundTripsAndSealsOnlyThePassword() throws {
        let policy = AuthPolicy.custom(.ntlm(auth))
        #expect(try JSONDecoder().decode(AuthPolicy.self, from: JSONEncoder().encode(policy)) == policy)

        var secrets: [String] = []
        AuthConfig.ntlm(auth).forEachField { field, _ in
            if field.kind == .secret { secrets.append(field.name) }
        }
        #expect(secrets == ["password"])
    }
}

// MARK: - End to end

/// Raises an NTLM challenge and records the credential the session answers with.
private final class NTLMChallengeProtocol: URLProtocol, URLAuthenticationChallengeSender, @unchecked Sendable {
    nonisolated(unsafe) static var answered: URLCredential?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let space = URLProtectionSpace(host: "example.com", port: 443, protocol: "https", realm: nil, authenticationMethod: NSURLAuthenticationMethodNTLM)
        let challenge = URLAuthenticationChallenge(protectionSpace: space, proposedCredential: nil, previousFailureCount: 0, failureResponse: nil, error: nil, sender: self)
        client?.urlProtocol(self, didReceive: challenge)
    }

    override func stopLoading() {}

    private func finish(status: Int) {
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: [:])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data())
        client?.urlProtocolDidFinishLoading(self)
    }

    func use(_ credential: URLCredential, for challenge: URLAuthenticationChallenge) {
        Self.answered = credential
        finish(status: 200)
    }

    func continueWithoutCredential(for challenge: URLAuthenticationChallenge) { finish(status: 401) }
    func cancel(_ challenge: URLAuthenticationChallenge) { finish(status: 401) }
    func performDefaultHandling(for challenge: URLAuthenticationChallenge) { finish(status: 401) }
    func rejectProtectionSpaceAndContinue(with challenge: URLAuthenticationChallenge) { finish(status: 401) }
}

@Suite(.serialized)
struct NTLMSendTests {
    @Test func theSessionAnswersTheChallengeWithTheCredential() async {
        NTLMChallengeProtocol.answered = nil
        let network = NetworkService(protocolClasses: [NTLMChallengeProtocol.self])
        let request = HTTPRequestModel(url: "https://example.com/", auth: .custom(.ntlm(NTLMAuth(username: "alice", password: "pw", domain: "CORP"))), workspaceId: UUID())

        let result = await network.send(request, context: NetworkService.SendContext())

        #expect(result.response.statusCode == 200)
        #expect(NTLMChallengeProtocol.answered?.user == #"CORP\alice"#)
    }

    @Test func otherAuthLeavesTheChallengeUnanswered() async {
        NTLMChallengeProtocol.answered = nil
        let network = NetworkService(protocolClasses: [NTLMChallengeProtocol.self])
        let request = HTTPRequestModel(url: "https://example.com/", auth: .bearer(token: "t"), workspaceId: UUID())

        let result = await network.send(request, context: NetworkService.SendContext())

        #expect(result.response.statusCode == 401)
        #expect(NTLMChallengeProtocol.answered == nil)
    }
}
