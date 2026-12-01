import Foundation
import Testing
@testable import Relay

/// Expected values are AWS's published examples where there is one (the SigV4 test suite's
/// `get-vanilla` and `get-vanilla-query-order-key-case`, the IAM ListUsers walkthrough, and the S3
/// GET Object and presigned URL examples). The rest come from an independent Python
/// implementation that reproduces all of those.
struct AWSSigV4Tests {
    private static let suiteDate = Date(timeIntervalSince1970: 1_440_938_160) // 20150830T123600Z
    private static let s3Date = Date(timeIntervalSince1970: 1_369_353_600)    // 20130524T000000Z

    private func auth(
        service: String = "service",
        accessKey: String = "AKIDEXAMPLE",
        secret: String = "wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY",
        placement: AWSSigV4Auth.Placement = .header
    ) -> AWSSigV4Auth {
        var auth = AWSSigV4Auth()
        auth.accessKeyId = accessKey
        auth.secretAccessKey = secret
        auth.region = "us-east-1"
        auth.service = service
        auth.placement = placement
        return auth
    }

    private func request(_ url: String, method: String = "GET", headers: [String: String] = [:], body: String? = nil) -> URLRequest {
        var request = URLRequest(url: URL(string: url)!)
        request.httpMethod = method
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        request.httpBody = body.map { Data($0.utf8) }
        return request
    }

    private func sign(_ request: URLRequest, _ auth: AWSSigV4Auth, at date: Date = suiteDate) throws -> (URLRequest, AWSSigV4Signer.Signature) {
        var request = request
        let signature = try AWSSigV4Signer.sign(&request, auth: auth, now: date)
        return (request, signature)
    }

    // MARK: Published examples

    @Test func getVanilla() throws {
        let (signed, signature) = try sign(request("https://example.amazonaws.com/"), auth())

        #expect(signature.canonicalRequest == """
        GET
        /

        host:example.amazonaws.com
        x-amz-date:20150830T123600Z

        host;x-amz-date
        e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855
        """)
        #expect(signature.stringToSign == """
        AWS4-HMAC-SHA256
        20150830T123600Z
        20150830/us-east-1/service/aws4_request
        bb579772317eb040ac9ed261061d46c1f17a8133879d6129b6e1c25292927e63
        """)
        #expect(signed.value(forHTTPHeaderField: "Authorization") == "AWS4-HMAC-SHA256 Credential=AKIDEXAMPLE/20150830/us-east-1/service/aws4_request, SignedHeaders=host;x-amz-date, Signature=5fa00fa31553b73ebf1942676e86291e8372ff2a2260956d9b8aae1d763fbf31")
        #expect(signed.value(forHTTPHeaderField: "X-Amz-Date") == "20150830T123600Z")
    }

    @Test func queryParametersAreSortedAndTheURLMatchesWhatWasSigned() throws {
        let (signed, signature) = try sign(request("https://example.amazonaws.com/?Param2=value2&Param1=value1"), auth())

        #expect(signature.signature == "b97d918cfa904a5beff61c982a1b6f458b799221646efd99d3219ec94cdf2500")
        #expect(signed.url?.query == "Param1=value1&Param2=value2")
    }

    @Test func iamListUsers() throws {
        let (_, signature) = try sign(
            request("https://iam.amazonaws.com/?Action=ListUsers&Version=2010-05-08", headers: ["Content-Type": "application/x-www-form-urlencoded; charset=utf-8"]),
            auth(service: "iam")
        )

        #expect(signature.signedHeaders == "content-type;host;x-amz-date")
        #expect(signature.signature == "5d672d79c15b13162d9279b0855cfba6789a8edb4c82c400e06b5924a6f2b5d7")
    }

    @Test func s3GetObjectSignsThePayloadHash() throws {
        let (signed, signature) = try sign(
            request("https://examplebucket.s3.amazonaws.com/test.txt", headers: ["Range": "bytes=0-9"]),
            auth(service: "s3", accessKey: "AKIAIOSFODNN7EXAMPLE", secret: "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY"),
            at: Self.s3Date
        )

        #expect(signed.value(forHTTPHeaderField: "x-amz-content-sha256") == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        #expect(signature.signedHeaders == "host;range;x-amz-content-sha256;x-amz-date")
        #expect(signature.signature == "f0e8bdb87c964420e857bd35b5d6ed310bd44f0170aba48dd91039c6036bdb41")
    }

    @Test func s3PresignedURL() throws {
        var presign = auth(service: "s3", accessKey: "AKIAIOSFODNN7EXAMPLE", secret: "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY", placement: .query)
        presign.expiresIn = "86400"

        let (signed, signature) = try sign(request("https://examplebucket.s3.amazonaws.com/test.txt"), presign, at: Self.s3Date)

        #expect(signature.signature == "aeeed9bbccd4d02ee5c0109b86d86835f995330da4c265957d157751f604d404")
        #expect(signed.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(signed.url?.absoluteString == "https://examplebucket.s3.amazonaws.com/test.txt?X-Amz-Algorithm=AWS4-HMAC-SHA256&X-Amz-Credential=AKIAIOSFODNN7EXAMPLE%2F20130524%2Fus-east-1%2Fs3%2Faws4_request&X-Amz-Date=20130524T000000Z&X-Amz-Expires=86400&X-Amz-SignedHeaders=host&X-Amz-Signature=aeeed9bbccd4d02ee5c0109b86d86835f995330da4c265957d157751f604d404")
    }

    // MARK: Reference implementation

    @Test func headerValuesAreTrimmedAndCollapsed() throws {
        let (_, signature) = try sign(request("https://example.amazonaws.com/", headers: ["My-Header1": "  value1   with   spaces  "]), auth())

        #expect(signature.canonicalRequest.contains("my-header1:value1 with spaces\n"))
        #expect(signature.signature == "1d3c8dacf13d565cb88f90460a561e5caf0231c1f593a60fc93953ac77d13c58")
    }

    @Test func theBodyIsHashed() throws {
        let (_, signature) = try sign(
            request("https://example.amazonaws.com/", method: "POST", headers: ["Content-Type": "application/x-www-form-urlencoded"], body: "Param1=value1"),
            auth()
        )

        #expect(signature.signature == "ff11897932ad3f4e8b18135d722051e5ac45fc38421b1da7b9d196a0fe09473a")
    }

    @Test func aSessionTokenIsSentAndSigned() throws {
        var withToken = auth()
        withToken.sessionToken = "token/with+chars="

        let (signed, signature) = try sign(request("https://example.amazonaws.com/"), withToken)

        #expect(signed.value(forHTTPHeaderField: "X-Amz-Security-Token") == "token/with+chars=")
        #expect(signature.signedHeaders == "host;x-amz-date;x-amz-security-token")
        #expect(signature.signature == "88dab026a20829404496ad7802861771469a212408b7ad78e3beb7577b652978")
    }

    @Test func aNonDefaultPortIsPartOfTheHost() throws {
        let (_, signature) = try sign(request("http://localhost:4566/"), auth())

        #expect(signature.canonicalRequest.contains("host:localhost:4566\n"))
        #expect(signature.signature == "a636265caf3516b11377cce3809bf95d3063e35d0bd250c3b66873b01700367c")
    }

    @Test func pathsAreEncodedTwiceExceptForS3() throws {
        let (_, signature) = try sign(request("https://example.amazonaws.com/a%20b/%E1%88%B4"), auth())

        #expect(signature.canonicalRequest.components(separatedBy: "\n")[1] == "/a%2520b/%25E1%2588%25B4")
        #expect(signature.signature == "e9d8665373fed7762b3e2e661f671155634544940c97a67fd5efade7ceb8c358")
        #expect(AWSSigV4Signer.canonicalURI("/a%20b/%E1%88%B4", isS3: true) == "/a%20b/%E1%88%B4")
    }

    @Test func dotSegmentsAndRepeatedSlashesAreNormalized() {
        #expect(AWSSigV4Signer.canonicalURI("/a/./b/../c//d/", isS3: false) == "/a/c/d/")
        #expect(AWSSigV4Signer.canonicalURI("", isS3: false) == "/")
        #expect(AWSSigV4Signer.canonicalURI("/..", isS3: false) == "/")
    }

    @Test func rfc3986EncodingLeavesOnlyUnreservedASCII() {
        #expect(RFC3986.encode("a-Z_0.~ /+=&é") == "a-Z_0.~%20%2F%2B%3D%26%C3%A9")
    }

    // MARK: Pipeline

    @Test func requestsAreSignedLastWithTheirFinalHeaders() throws {
        let model = HTTPRequestModel(
            method: .post,
            url: "https://example.amazonaws.com/",
            body: .json("{}"),
            auth: .custom(.awsSigV4(auth())),
            workspaceId: UUID()
        )

        let built = try NetworkService.shared.buildRequest(
            from: model,
            defaults: RequestBuildDefaults(userAgent: "Relay", timeout: RequestPreferences.fallbackTimeout),
            fileBodies: .placeholder,
            signing: .fixed(Self.suiteDate)
        ).urlRequest

        let authorization = try #require(built.value(forHTTPHeaderField: "Authorization"))
        // The body's Content-Type is signed; the User-Agent URLSession may rewrite is not.
        #expect(authorization.contains("SignedHeaders=content-type;host;x-amz-date,"))
    }

    @Test func aTypedAuthorizationHeaderIsLeftAlone() throws {
        let model = HTTPRequestModel(
            url: "https://example.amazonaws.com/",
            headers: [KeyValuePair(key: "Authorization", value: "Custom")],
            auth: .custom(.awsSigV4(auth())),
            workspaceId: UUID()
        )

        let built = try NetworkService.shared.buildRequest(from: model, defaults: .standard, fileBodies: .placeholder).urlRequest

        #expect(built.value(forHTTPHeaderField: "Authorization") == "Custom")
        #expect(built.value(forHTTPHeaderField: "X-Amz-Date") == nil)
    }

    @Test func missingSettingsStopTheSend() {
        var incomplete = auth()
        incomplete.region = ""
        let model = HTTPRequestModel(url: "https://example.amazonaws.com/", auth: .custom(.awsSigV4(incomplete)), workspaceId: UUID())

        #expect(throws: NetworkService.RequestBuildError.auth("AWS Signature needs a region and a service name.")) {
            try NetworkService.shared.buildRequest(from: model, defaults: .standard, fileBodies: .placeholder).urlRequest
        }
    }

    @Test func onlyTheSecretAndSessionTokenAreSecrets() {
        var secrets: [String] = []
        AuthConfig.awsSigV4(AWSSigV4Auth()).forEachField { field, _ in
            if field.kind == .secret { secrets.append(field.name) }
        }
        #expect(secrets == ["secretAccessKey", "sessionToken"])
    }
}
