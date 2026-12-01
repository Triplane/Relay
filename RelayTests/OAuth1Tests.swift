import Foundation
import Security
import Testing
@testable import Relay

/// Expected values are the OAuth Core 1.0a Appendix A example, RFC 5849 §3.4.1.1's base string
/// and Twitter's documented signature, all reproduced by an independent Python implementation.
struct OAuth1Tests {
    private func photosAuth() -> OAuth1Auth {
        var auth = OAuth1Auth()
        auth.consumerKey = "dpf43f3p2l4k3l03"
        auth.consumerSecret = "kd94hf93k423kf44"
        auth.token = "nnch734d00sl2jdk"
        auth.tokenSecret = "pfkkdhi9sl3r4s00"
        auth.nonce = "kllo9940pd9333jh"
        auth.timestamp = "1191242096"
        return auth
    }

    private func request(_ url: String, method: String = "GET", contentType: String? = nil, body: String? = nil) -> URLRequest {
        var request = URLRequest(url: URL(string: url)!)
        request.httpMethod = method
        if let contentType { request.setValue(contentType, forHTTPHeaderField: "Content-Type") }
        request.httpBody = body.map { Data($0.utf8) }
        return request
    }

    private func sign(_ request: URLRequest, _ auth: OAuth1Auth) throws -> (URLRequest, OAuth1Signer.Signature) {
        var request = request
        let signature = try OAuth1Signer.sign(&request, auth: auth, environment: .fixed(Date(timeIntervalSince1970: 1_700_000_000)))
        return (request, signature)
    }

    // MARK: Published examples

    @Test func coreAppendixA() throws {
        let (signed, signature) = try sign(request("http://photos.example.net/photos?file=vacation.jpg&size=original"), photosAuth())

        #expect(signature.baseString == "GET&http%3A%2F%2Fphotos.example.net%2Fphotos&file%3Dvacation.jpg%26oauth_consumer_key%3Ddpf43f3p2l4k3l03%26oauth_nonce%3Dkllo9940pd9333jh%26oauth_signature_method%3DHMAC-SHA1%26oauth_timestamp%3D1191242096%26oauth_token%3Dnnch734d00sl2jdk%26oauth_version%3D1.0%26size%3Doriginal")
        #expect(signature.signature == "tR3+Ty81lMeYAr/Fid0kMTYa/WM=")
        #expect(signed.value(forHTTPHeaderField: "Authorization") == #"OAuth oauth_consumer_key="dpf43f3p2l4k3l03", oauth_token="nnch734d00sl2jdk", oauth_signature_method="HMAC-SHA1", oauth_timestamp="1191242096", oauth_nonce="kllo9940pd9333jh", oauth_version="1.0", oauth_signature="tR3%2BTy81lMeYAr%2FFid0kMTYa%2FWM%3D""#)
    }

    @Test func rfc5849BaseStringIncludesQueryAndFormParameters() throws {
        var auth = OAuth1Auth()
        auth.consumerKey = "9djdj82h48djs9d2"
        auth.token = "kkk9d7dh3k39sjv7"
        auth.timestamp = "137131201"
        auth.nonce = "7d8f3e4a"
        auth.realm = "Example"
        auth.includesVersion = false

        let (signed, signature) = try sign(
            request("http://example.com/request?b5=%3D%253D&a3=a&c%40=&a2=r%20b", method: "POST", contentType: "application/x-www-form-urlencoded", body: "c2&a3=2+q"),
            auth
        )

        #expect(signature.baseString == "POST&http%3A%2F%2Fexample.com%2Frequest&a2%3Dr%2520b%26a3%3D2%2520q%26a3%3Da%26b5%3D%253D%25253D%26c%2540%3D%26c2%3D%26oauth_consumer_key%3D9djdj82h48djs9d2%26oauth_nonce%3D7d8f3e4a%26oauth_signature_method%3DHMAC-SHA1%26oauth_timestamp%3D137131201%26oauth_token%3Dkkk9d7dh3k39sjv7")
        #expect(signed.value(forHTTPHeaderField: "Authorization")?.hasPrefix(#"OAuth realm="Example", oauth_consumer_key="#) == true)
    }

    @Test func twitterDocumentedSignature() throws {
        var auth = OAuth1Auth()
        auth.consumerKey = "xvz1evFS4wEEPTGEFPHBog"
        auth.consumerSecret = "kAcSOqF21Fu85e7zjz7ZN2U4ZRhfV3WpwPAoE3Z7kBw"
        auth.token = "370773112-GmHxMAgYyLbNEtIKZeRNFsMKPR9EyMZeS9weJAEb"
        auth.tokenSecret = "LswwdoUaIvS8ltyTt5jkRh4J50vUPVVHtR2YPi5kE"
        auth.nonce = "kYjzVBB8Y0ZFabxSWbWovY3uYSQ2pTgmZeNu2VS4cg"
        auth.timestamp = "1318622958"

        let (_, signature) = try sign(
            request(
                "https://api.twitter.com/1.1/statuses/update.json?include_entities=true",
                method: "POST",
                contentType: "application/x-www-form-urlencoded",
                body: "status=Hello%20Ladies%20%2B%20Gentlemen%2C%20a%20signed%20OAuth%20request%21"
            ),
            auth
        )

        #expect(signature.signature == "hCtSmYh+iHYCEqBWrE7C7hYmtUk=")
    }

    // MARK: Methods

    @Test func plaintextAndHMACSHA256() throws {
        var auth = photosAuth()
        auth.signatureMethod = .plaintext
        #expect(try sign(request("http://photos.example.net/photos"), auth).1.signature == "kd94hf93k423kf44&pfkkdhi9sl3r4s00")

        auth.signatureMethod = .hmacSHA256
        let (_, signature) = try sign(request("http://photos.example.net/photos?file=vacation.jpg&size=original"), auth)
        #expect(signature.signature == "WVPzl1j6ZsnkIjWr7e3OZ3jkenL57KwaLFhYsroX1hg=")
    }

    @Test func rsaSHA256Verifies() throws {
        let (pkcs1, publicKey) = try TestKeys.rsa()
        var auth = photosAuth()
        auth.signatureMethod = .rsaSHA256
        auth.privateKey = TestKeys.pem("RSA PRIVATE KEY", pkcs1)

        let (_, signature) = try sign(request("http://photos.example.net/photos"), auth)

        let bytes = try #require(Data(base64Encoded: signature.signature))
        #expect(TestKeys.verify(bytes, of: Data(signature.baseString.utf8), publicKey: publicKey, algorithm: .rsaSignatureMessagePKCS1v15SHA256))
    }

    // MARK: Parameters

    @Test func generatedTimestampAndNonceComeFromTheEnvironment() throws {
        var auth = photosAuth()
        auth.timestamp = ""
        auth.nonce = ""

        let (_, signature) = try sign(request("http://photos.example.net/photos"), auth)
        let parameters = Dictionary(uniqueKeysWithValues: signature.parameters.map { ($0.name, $0.value) })

        #expect(parameters["oauth_timestamp"] == "1700000000")
        #expect(parameters["oauth_nonce"] == String(repeating: "a5", count: 16))
    }

    @Test func emptyOptionalParametersAreLeftOutUnlessAsked() throws {
        var auth = photosAuth()
        auth.token = ""
        #expect(!(try sign(request("http://e.com/"), auth).1.parameters.map(\.name)).contains("oauth_token"))

        auth.includesEmptyParameters = true
        let names = try sign(request("http://e.com/"), auth).1.parameters.map(\.name)
        #expect(names.contains("oauth_token"))
        #expect(names.contains("oauth_callback"))
    }

    @Test func bodyHashIsOnlyForBodiesThatArentForms() throws {
        var auth = photosAuth()
        auth.includesBodyHash = true

        let json = try sign(request("http://e.com/", method: "POST", contentType: "application/json", body: "{}"), auth).1
        // SHA-1 of "{}".
        #expect(json.parameters.first { $0.name == "oauth_body_hash" }?.value == "vyGp6PvFo4RvsFtPoIWeCReyIC8=")

        let form = try sign(request("http://e.com/", method: "POST", contentType: "application/x-www-form-urlencoded", body: "a=1"), auth).1
        #expect(!form.parameters.map(\.name).contains("oauth_body_hash"))
    }

    // MARK: Placement

    @Test func queryPlacementAppendsTheParametersToTheURL() throws {
        var auth = photosAuth()
        auth.placement = .query

        let (signed, signature) = try sign(request("http://photos.example.net/photos?file=vacation.jpg&size=original"), auth)

        #expect(signed.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(signed.url?.query?.hasPrefix("file=vacation.jpg&size=original&oauth_consumer_key=dpf43f3p2l4k3l03&") == true)
        #expect(signed.url?.query?.hasSuffix("&oauth_signature=tR3%2BTy81lMeYAr%2FFid0kMTYa%2FWM%3D") == true)
        #expect(signature.signature == "tR3+Ty81lMeYAr/Fid0kMTYa/WM=")
    }

    @Test func bodyPlacementAppendsToAFormAndFallsBackToTheHeader() throws {
        var auth = photosAuth()
        auth.placement = .body

        let (form, _) = try sign(request("http://e.com/", method: "POST", contentType: "application/x-www-form-urlencoded", body: "a=1"), auth)
        let body = String(decoding: form.httpBody ?? Data(), as: UTF8.self)
        #expect(body.hasPrefix("a=1&oauth_consumer_key=dpf43f3p2l4k3l03&"))
        #expect(form.value(forHTTPHeaderField: "Authorization") == nil)

        let (json, _) = try sign(request("http://e.com/", method: "POST", contentType: "application/json", body: "{}"), auth)
        #expect(json.value(forHTTPHeaderField: "Authorization")?.hasPrefix("OAuth ") == true)
        #expect(json.httpBody == Data("{}".utf8))
    }

    @Test func baseURIDropsDefaultPortsAndLowercasesTheHost() {
        #expect(OAuth1Signer.baseURI(scheme: "https", host: "example.com", port: 443, path: "/a") == "https://example.com/a")
        #expect(OAuth1Signer.baseURI(scheme: "http", host: "example.com", port: 8080, path: "") == "http://example.com:8080/")
    }

    @Test func signsThroughTheSendPipeline() throws {
        let model = HTTPRequestModel(
            url: "http://photos.example.net/photos",
            queryParams: [KeyValuePair(key: "file", value: "vacation.jpg"), KeyValuePair(key: "size", value: "original")],
            auth: .custom(.oauth1(photosAuth())),
            workspaceId: UUID()
        )

        let built = try NetworkService.shared.buildRequest(from: model, defaults: .standard, fileBodies: .placeholder).urlRequest

        #expect(built.value(forHTTPHeaderField: "Authorization")?.contains(#"oauth_signature="tR3%2BTy81lMeYAr%2FFid0kMTYa%2FWM%3D""#) == true)
    }

    @Test func secretsAreTheConsumerAndTokenSecretsAndKey() {
        var secrets: [String] = []
        AuthConfig.oauth1(OAuth1Auth()).forEachField { field, _ in
            if field.kind == .secret { secrets.append(field.name) }
        }
        #expect(secrets == ["consumerSecret", "tokenSecret", "privateKey"])
    }
}
