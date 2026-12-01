import Foundation
import Testing
@testable import Relay

/// The Hawk README's protocol example; the payload variant's MAC comes from an independent
/// Python implementation that reproduces the README's values.
struct HawkTests {
    private func auth() -> HawkAuth {
        var auth = HawkAuth()
        auth.id = "dh37fgj492je"
        auth.key = "werxhqb98rpaxn39848xrunpaw3489ruxnpa98w4rxn"
        auth.timestamp = "1353832234"
        auth.nonce = "j4h3g2"
        auth.ext = "some-app-ext-data"
        return auth
    }

    private func sign(_ auth: HawkAuth, contentType: String? = nil, body: String? = nil) throws -> (URLRequest, HawkSigner.Signature) {
        var request = URLRequest(url: URL(string: "http://example.com:8000/resource/1?b=1&a=2")!)
        if let contentType { request.setValue(contentType, forHTTPHeaderField: "Content-Type") }
        request.httpBody = body.map { Data($0.utf8) }
        let signature = try HawkSigner.sign(&request, auth: auth, environment: .fixed(Date(timeIntervalSince1970: 1_700_000_000)))
        return (request, signature)
    }

    @Test func readmeProtocolExample() throws {
        let (signed, signature) = try sign(auth())

        #expect(signature.normalizedString == "hawk.1.header\n1353832234\nj4h3g2\nGET\n/resource/1?b=1&a=2\nexample.com\n8000\n\nsome-app-ext-data\n")
        #expect(signature.mac == "6R4rV5iE+NPoym+WwjeHzjAGXUtLNIxmo1vpMofpLAE=")
        #expect(signed.value(forHTTPHeaderField: "Authorization") == #"Hawk id="dh37fgj492je", ts="1353832234", nonce="j4h3g2", ext="some-app-ext-data", mac="6R4rV5iE+NPoym+WwjeHzjAGXUtLNIxmo1vpMofpLAE=""#)
    }

    @Test func payloadHashCoversTheContentTypeAndBody() throws {
        var withHash = auth()
        withHash.includesPayloadHash = true

        let (signed, signature) = try sign(withHash, contentType: "text/plain; charset=utf-8", body: "Thank you for flying Hawk")

        #expect(signature.payloadHash == "Yi9LfIIFRtBEPt74PVmbTF/xVAwPn7ub15ePICfgnuY=")
        #expect(signature.mac == "ArGpyWnFZnNR5S/pa/FAuYBoey8SOhmpdj/I0IIZWNI=")
        #expect(signed.value(forHTTPHeaderField: "Authorization")?.contains(#"hash="Yi9LfIIFRtBEPt74PVmbTF/xVAwPn7ub15ePICfgnuY=""#) == true)
    }

    @Test func defaultPortsAndGeneratedValues() throws {
        var generated = auth()
        generated.timestamp = ""
        generated.nonce = ""
        var request = URLRequest(url: URL(string: "https://example.com/")!)

        let signature = try HawkSigner.sign(&request, auth: generated, environment: .fixed(Date(timeIntervalSince1970: 1_700_000_000)))

        let lines = signature.normalizedString.components(separatedBy: "\n")
        #expect(lines[1] == "1700000000")
        #expect(lines[2] == Data(repeating: 0xA5, count: 6).base64URLEncodedString())
        #expect(lines[6] == "443")
    }

    @Test func appAndDelegationAreSignedAndSent() throws {
        var delegated = auth()
        delegated.app = "app-1"
        delegated.dlg = "user-2"

        let (signed, signature) = try sign(delegated)

        #expect(signature.normalizedString.hasSuffix("some-app-ext-data\napp-1\nuser-2\n"))
        #expect(signed.value(forHTTPHeaderField: "Authorization")?.hasSuffix(#", app="app-1", dlg="user-2""#) == true)
    }

    @Test func missingCredentialsStopTheSend() {
        var missing = auth()
        missing.key = ""
        let model = HTTPRequestModel(url: "https://example.com", auth: .custom(.hawk(missing)), workspaceId: UUID())

        #expect(throws: NetworkService.RequestBuildError.auth("Hawk needs a key ID and a key.")) {
            try NetworkService.shared.buildRequest(from: model, defaults: .standard, fileBodies: .placeholder).urlRequest
        }
    }

    @Test func roundTrips() throws {
        var hawk = auth()
        hawk.algorithm = .sha1
        hawk.includesPayloadHash = true
        let policy = AuthPolicy.custom(.hawk(hawk))

        #expect(try JSONDecoder().decode(AuthPolicy.self, from: JSONEncoder().encode(policy)) == policy)
    }
}
