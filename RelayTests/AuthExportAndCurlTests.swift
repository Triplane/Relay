import Foundation
import Testing
@testable import Relay

struct CurlAuthImportTests {
    private func parse(_ command: String) throws -> CurlImportResult {
        try CurlCommandParser.parse(command, workspaceId: UUID())
    }

    @Test func digestAndNTLMFlagsPickTheScheme() throws {
        #expect(try parse("curl --digest -u 'u:p' https://e.com").request.auth == .custom(.digest(DigestAuth(username: "u", password: "p"))))
        #expect(try parse("curl -u 'u:p' --digest https://e.com").request.auth == .custom(.digest(DigestAuth(username: "u", password: "p"))))
        #expect(try parse(#"curl --ntlm -u 'CORP\alice:pw' https://e.com"#).request.auth == .custom(.ntlm(NTLMAuth(username: "alice", password: "pw", domain: "CORP"))))
        #expect(try parse("curl --ntlm -u 'bob:pw' https://e.com").request.auth == .custom(.ntlm(NTLMAuth(username: "bob", password: "pw"))))
    }

    @Test func awsSigV4TakesItsScopeAndSessionToken() throws {
        let result = try parse("curl --aws-sigv4 'aws:amz:us-east-1:execute-api' -u 'AK:SK' -H 'x-amz-security-token: ST' https://abc.execute-api.us-east-1.amazonaws.com/prod")

        guard case .awsSigV4(let aws) = result.request.auth.customAuth else {
            Issue.record("Expected AWS Signature, got \(result.request.auth)")
            return
        }
        #expect([aws.accessKeyId, aws.secretAccessKey, aws.region, aws.service, aws.sessionToken] == ["AK", "SK", "us-east-1", "execute-api", "ST"])
        #expect(result.request.headers.isEmpty)
    }

    @Test func awsRegionAndServiceComeFromTheHostWhenLeftOut() throws {
        let result = try parse("curl --aws-sigv4 'aws:amz' -u 'AK:SK' https://sts.eu-west-1.amazonaws.com/")

        guard case .awsSigV4(let aws) = result.request.auth.customAuth else {
            Issue.record("Expected AWS Signature")
            return
        }
        #expect(aws.region == "eu-west-1")
        #expect(aws.service == "sts")
    }

    @Test func anyauthAndNegotiateAreReported() throws {
        let anyauth = try parse("curl --anyauth -u 'u:p' https://e.com")
        #expect(anyauth.request.auth == .basic(username: "u", password: "p"))
        #expect(anyauth.warnings.kinds.contains(.anyAuthAsBasic))

        let negotiate = try parse("curl --negotiate -u ':' https://e.com")
        #expect(negotiate.request.auth == .none)
        #expect(negotiate.warnings.kinds.contains(.droppedNegotiateAuth))
    }
}

struct AuthCodeGenerationTests {
    private let runtime = ScriptRuntime()

    private func generate(_ id: String, _ request: HTTPRequestModel, redacted: Bool = false) throws -> CodeGenerationResult {
        let entry = try #require(CodeGeneratorRegistry.bundledSources().first { $0.id == id })
        let generator = CodeGenerator(manifest: try runtime.manifest(for: entry.source, id: entry.id), source: entry.source, isBuiltIn: true, fileURL: nil)
        var export = try #require(ExportRequestBuilder.build(from: request, defaultUserAgent: nil, redactingFoldedAuth: redacted))
        if redacted { export.auth = export.auth.redactingCredentials() }
        return try runtime.generate(generator, request: export)
    }

    private func request(_ auth: AuthConfig, method: HTTPMethod = .get, url: String = "https://api.example.com/items") -> HTTPRequestModel {
        HTTPRequestModel(method: method, url: url, auth: .custom(auth), workspaceId: UUID())
    }

    private var aws: AWSSigV4Auth {
        var aws = AWSSigV4Auth()
        aws.accessKeyId = "AK"
        aws.secretAccessKey = "SK"
        aws.region = "us-east-1"
        aws.service = "execute-api"
        return aws
    }

    @Test func curlUsesItsOwnFlagsAndRoundTrips() throws {
        let digest = try generate("curl", request(.digest(DigestAuth(username: "u", password: "p")))).code
        #expect(digest.contains("--digest -u 'u:p'"))
        #expect(try CurlCommandParser.parse(digest, workspaceId: UUID()).request.auth == .custom(.digest(DigestAuth(username: "u", password: "p"))))

        let ntlm = try generate("curl", request(.ntlm(NTLMAuth(username: "alice", password: "pw", domain: "CORP")))).code
        #expect(ntlm.contains(#"--ntlm -u 'CORP\alice:pw'"#))

        var withToken = aws
        withToken.sessionToken = "ST"
        let signed = try generate("curl", request(.awsSigV4(withToken))).code
        #expect(signed.contains("--aws-sigv4 'aws:amz:us-east-1:execute-api'"))
        #expect(signed.contains("-u 'AK:SK'"))
        #expect(signed.contains("-H 'x-amz-security-token: ST'"))
        #expect(!signed.contains("Signature="))
        guard case .awsSigV4(let reparsed) = try CurlCommandParser.parse(signed, workspaceId: UUID()).request.auth.customAuth else {
            Issue.record("Expected the command to read back as AWS Signature")
            return
        }
        #expect(reparsed == withToken)
    }

    @Test func otherGeneratorsCarryTheComputedSignature() throws {
        let fetch = try generate("fetch", request(.awsSigV4(aws)))
        #expect(fetch.code.contains("AWS4-HMAC-SHA256 Credential=AK/"))
        #expect(fetch.code.contains("X-Amz-Date"))

        var hawk = HawkAuth()
        hawk.id = "id"
        hawk.key = "key"
        let python = try generate("python-requests", request(.hawk(hawk))).code
        #expect(python.contains(#""Authorization": "Hawk id=\"id\""#))
        #expect(python.contains("# The hawk signature below was computed when this code was generated"))

        var oauth1 = OAuth1Auth()
        oauth1.consumerKey = "ck"
        oauth1.consumerSecret = "cs"
        let axios = try generate("axios", request(.oauth1(oauth1))).code
        #expect(axios.contains(#""Authorization": "OAuth oauth_consumer_key=\"ck\""#))
    }

    @Test func presignedURLsCarryTheSignatureInTheURL() throws {
        var presign = aws
        presign.placement = .query
        let export = try #require(ExportRequestBuilder.build(from: request(.awsSigV4(presign)), defaultUserAgent: nil))

        #expect(export.auth == .none)
        #expect(export.url.contains("X-Amz-Signature="))

        let hidden = try #require(ExportRequestBuilder.build(from: request(.awsSigV4(presign)), defaultUserAgent: nil, redactingFoldedAuth: true))
        #expect(!hidden.url.contains("X-Amz-Signature=0") && hidden.url.contains("X-Amz-Signature=%E2%80%A2"))
    }

    @Test func hiddenCredentialsAreRedactedEverywhere() throws {
        let code = try generate("curl", request(.awsSigV4(aws)), redacted: true).code
        #expect(!code.contains("SK"))
        #expect(code.contains("-u 'AK:\(ExportRequest.Auth.redactedValue)'"))

        let fetch = try generate("fetch", request(.awsSigV4(aws)), redacted: true).code
        #expect(!fetch.contains("AWS4-HMAC-SHA256 Credential"))
    }

    @Test func clientsWithDigestSupportUseItAndOthersSaySo() throws {
        let digest = AuthConfig.digest(DigestAuth(username: "u", password: "p"))

        let python = try generate("python-requests", request(digest)).code
        #expect(python.contains("from requests.auth import HTTPDigestAuth"))
        #expect(python.contains(#"auth = HTTPDigestAuth("u", "p")"#))

        #expect(try generate("httpie", request(digest)).code.contains("-A digest -a 'u:p'"))
        #expect(try generate("php-curl", request(digest)).code.contains("CURLAUTH_DIGEST"))

        let fetch = try generate("fetch", request(digest))
        #expect(fetch.logs.contains { $0.contains("Digest auth") })
    }

    @Test func pythonBearerWithoutOtherHeadersDefinesItsHeaders() throws {
        let bearer = HTTPRequestModel(url: "https://api.example.com", auth: .bearer(token: "t"), workspaceId: UUID())

        let python = try generate("python-requests", bearer).code
        #expect(!python.contains("**headers"))
        #expect(python.contains(#"headers={"Authorization": "Bearer t"}"#))
    }

    @Test func axiosAndGuzzleWriteOneHeadersOption() throws {
        let bearer = HTTPRequestModel(
            url: "https://api.example.com",
            headers: [KeyValuePair(key: "Accept", value: "application/json")],
            auth: .bearer(token: "t"),
            workspaceId: UUID()
        )

        let axios = try generate("axios", bearer).code
        #expect(axios.components(separatedBy: "headers:").count == 2)
        #expect(axios.contains(#""Authorization": "Bearer t""#))

        let guzzle = try generate("guzzle", bearer).code
        #expect(guzzle.components(separatedBy: "'headers' =>").count == 2)
    }
}
