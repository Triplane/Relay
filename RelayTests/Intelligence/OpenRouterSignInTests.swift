import CryptoKit
import Foundation
import Testing
@testable import Relay

struct OpenRouterSignInTests {
    @Test func authorizeURLCarriesPKCEAndCallback() throws {
        let attempt = OpenRouterSignIn.begin(randomBytes: { Data(repeating: 0x2A, count: $0) })
        let components = try #require(URLComponents(url: attempt.url, resolvingAgainstBaseURL: false))
        let items = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })

        #expect(components.scheme == "https")
        #expect(components.host == "openrouter.ai")
        #expect(components.path == "/auth")
        #expect(items["callback_url"] == "relay://intelligence/openrouter")
        #expect(items["code_challenge_method"] == "S256")
        #expect(items["state"] == attempt.state)
        #expect(items["key_label"] == "Relay")

        let expectedChallenge = Data(SHA256.hash(data: Data(attempt.verifier.utf8))).base64URLEncodedString()
        #expect(items["code_challenge"] == expectedChallenge)
        // The callback URL's reserved characters are percent-encoded in the query.
        #expect(attempt.url.absoluteString.contains("callback_url=relay%3A%2F%2Fintelligence%2Fopenrouter"))
    }

    @Test func readsCodeFromCallback() throws {
        let url = URL(string: "relay://intelligence/openrouter?code=abc123&state=s1")!
        #expect(try OpenRouterSignIn.code(from: url, expectedState: "s1") == "abc123")
    }

    @Test func refusesAnotherAttemptsState() {
        let url = URL(string: "relay://intelligence/openrouter?code=abc123&state=old")!
        #expect(throws: IntelligenceError.signInRejected) {
            try OpenRouterSignIn.code(from: url, expectedState: "s1")
        }
    }

    @Test func refusesMissingCode() {
        let url = URL(string: "relay://intelligence/openrouter?state=s1")!
        #expect(throws: IntelligenceError.signInRejected) {
            try OpenRouterSignIn.code(from: url, expectedState: "s1")
        }
    }

    @Test func reportsAnError() {
        let url = URL(string: "relay://intelligence/openrouter?error=access_denied&error_description=Denied&state=s1")!
        #expect(throws: IntelligenceError.signInFailed("Denied")) {
            try OpenRouterSignIn.code(from: url, expectedState: "s1")
        }
    }

    @Test func keyRequestPostsCodeAndVerifier() throws {
        let request = try OpenRouterSignIn.keyRequest(code: "c", verifier: "v")
        #expect(request.url?.absoluteString == "https://openrouter.ai/api/v1/auth/keys")
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
        let body = try #require(JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: String])
        #expect(body == ["code": "c", "code_verifier": "v", "code_challenge_method": "S256"])
    }

    @Test func parsesKey() throws {
        #expect(try OpenRouterSignIn.parseKey(Data(#"{"key":"sk-or-v1-x","user_id":"u"}"#.utf8), httpResponse(200)) == "sk-or-v1-x")
        #expect(throws: IntelligenceError.signInRejected) {
            try OpenRouterSignIn.parseKey(Data(#"{"error":"Invalid code"}"#.utf8), httpResponse(403))
        }
        #expect(throws: IntelligenceError.unreadable) {
            try OpenRouterSignIn.parseKey(Data("{}".utf8), httpResponse(200))
        }
    }
}
