import CryptoKit
import Foundation
import Security
import Testing
@testable import Relay

/// Keys made for a test, in the PEM forms users paste.
enum TestKeys {
    static func pem(_ label: String, _ der: Data) -> String {
        let body = der.base64EncodedString(options: [.lineLength64Characters, .endLineWithLineFeed])
        return "-----BEGIN \(label)-----\n\(body)\n-----END \(label)-----\n"
    }

    /// A 2048-bit RSA key as PKCS#1 DER, and its public key.
    static func rsa() throws -> (pkcs1: Data, publicKey: SecKey) {
        let attributes: [CFString: Any] = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeySizeInBits: 2048]
        let key = try #require(SecKeyCreateRandomKey(attributes as CFDictionary, nil))
        let der = try #require(SecKeyCopyExternalRepresentation(key, nil) as Data?)
        return (der, try #require(SecKeyCopyPublicKey(key)))
    }

    /// PKCS#1 RSA key bytes wrapped in a PKCS#8 `PrivateKeyInfo`.
    static func pkcs8(wrappingRSA pkcs1: Data) -> Data {
        func element(_ tag: UInt8, _ content: Data) -> Data {
            var length = Data()
            if content.count < 0x80 {
                length.append(UInt8(content.count))
            } else {
                var bytes = withUnsafeBytes(of: UInt32(content.count).bigEndian, Array.init).drop { $0 == 0 }
                bytes.insert(0x80 | UInt8(bytes.count), at: bytes.startIndex)
                length.append(contentsOf: bytes)
            }
            return Data([tag]) + length + content
        }
        let rsaEncryption = Data([0x06, 0x09, 0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x01, 0x05, 0x00])
        return element(0x30, Data([0x02, 0x01, 0x00]) + element(0x30, rsaEncryption) + element(0x04, pkcs1))
    }

    static func verify(_ signature: Data, of data: Data, publicKey: SecKey, algorithm: SecKeyAlgorithm) -> Bool {
        SecKeyVerifySignature(publicKey, algorithm, data as CFData, signature as CFData, nil)
    }
}

struct JWTAuthTests {
    private func parts(_ token: String) -> [String] {
        token.components(separatedBy: ".")
    }

    private func json(_ part: String) throws -> [String: Any] {
        let data = try #require(Data(base64OrBase64URL: part))
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    // MARK: Known answers

    @Test func hs256MatchesTheJWTIOExample() throws {
        let input = "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJzdWIiOiIxMjM0NTY3ODkwIiwibmFtZSI6IkpvaG4gRG9lIiwiaWF0IjoxNTE2MjM5MDIyfQ"
        var auth = JWTAuth()
        auth.secret = "your-256-bit-secret"

        let signature = try JWTSigner.sign(Data(input.utf8), algorithm: .hs256, auth: auth)

        #expect(signature.base64URLEncodedString() == "SflKxwRJSMeKKF2QT4fwpMeJf36POk6yJV_adQssw5c")
    }

    @Test func hs256MatchesRFC7515AppendixA1WithABase64Key() throws {
        let input = "eyJ0eXAiOiJKV1QiLA0KICJhbGciOiJIUzI1NiJ9.eyJpc3MiOiJqb2UiLA0KICJleHAiOjEzMDA4MTkzODAsDQogImh0dHA6Ly9leGFtcGxlLmNvbS9pc19yb290Ijp0cnVlfQ"
        var auth = JWTAuth()
        auth.secret = "AyM1SysPpbyDfgZld3umj1qzKObwVMkoqQ-EstJQLr_T-1qS0gZH75aKtMN3Yj0iPS4hcgUuTwjAzZr1Z9CAow"
        auth.secretIsBase64 = true

        let signature = try JWTSigner.sign(Data(input.utf8), algorithm: .hs256, auth: auth)

        #expect(signature.base64URLEncodedString() == "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk")
    }

    @Test func buildsTheWholeTokenWithClaimsFromTheClock() throws {
        var auth = JWTAuth()
        auth.secret = "s3cret"
        auth.payload = #"{ "sub": "1" }"#
        auth.addsIssuedAt = true
        auth.expiresIn = "60"

        let token = try JWTSigner.token(for: auth, now: Date(timeIntervalSince1970: 1_700_000_000))

        // Checked against Python's hmac and json with sorted keys.
        #expect(token == "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJleHAiOjE3MDAwMDAwNjAsImlhdCI6MTcwMDAwMDAwMCwic3ViIjoiMSJ9.5Wg4EiMZ6AJpWRd-ja8ltKL_PJ5X0kSTUYnwo4YCd6c")
    }

    @Test func extraHeaderFieldsAreKeptButAlgIsRelays() throws {
        var auth = JWTAuth()
        auth.algorithm = .hs384
        auth.extraHeader = #"{"kid":"key-1","alg":"none"}"#

        let header = try json(parts(try JWTSigner.token(for: auth, now: Date()))[0])

        #expect(header["kid"] as? String == "key-1")
        #expect(header["alg"] as? String == "HS384")
        #expect(header["typ"] as? String == "JWT")
    }

    // MARK: Asymmetric keys

    @Test(arguments: [JWTAuth.Algorithm.rs256, .rs384, .rs512, .ps256, .ps384, .ps512])
    func rsaSignaturesVerify(_ algorithm: JWTAuth.Algorithm) throws {
        let (pkcs1, publicKey) = try TestKeys.rsa()
        let verifying: SecKeyAlgorithm = switch algorithm {
        case .rs256: .rsaSignatureMessagePKCS1v15SHA256
        case .rs384: .rsaSignatureMessagePKCS1v15SHA384
        case .rs512: .rsaSignatureMessagePKCS1v15SHA512
        case .ps256: .rsaSignatureMessagePSSSHA256
        case .ps384: .rsaSignatureMessagePSSSHA384
        default: .rsaSignatureMessagePSSSHA512
        }
        // PKCS#1 for RS, PKCS#8 for PS, so both PEM forms are covered.
        var auth = JWTAuth()
        auth.algorithm = algorithm
        auth.privateKey = algorithm.rawValue.hasPrefix("RS")
            ? TestKeys.pem("RSA PRIVATE KEY", pkcs1)
            : TestKeys.pem("PRIVATE KEY", TestKeys.pkcs8(wrappingRSA: pkcs1))

        let token = try JWTSigner.token(for: auth, now: Date())
        let segments = parts(token)
        let signature = try #require(Data(base64OrBase64URL: segments[2]))

        #expect(TestKeys.verify(signature, of: Data((segments[0] + "." + segments[1]).utf8), publicKey: publicKey, algorithm: verifying))
    }

    @Test func ecSignaturesAreRawAndVerify() throws {
        let p256 = P256.Signing.PrivateKey()
        var auth = JWTAuth()
        auth.algorithm = .es256
        auth.privateKey = p256.pemRepresentation

        let segments = parts(try JWTSigner.token(for: auth, now: Date()))
        let signature = try #require(Data(base64OrBase64URL: segments[2]))

        #expect(signature.count == 64)
        let ecdsa = try P256.Signing.ECDSASignature(rawRepresentation: signature)
        #expect(p256.publicKey.isValidSignature(ecdsa, for: Data((segments[0] + "." + segments[1]).utf8)))

        auth.algorithm = .es384
        auth.privateKey = P384.Signing.PrivateKey().pemRepresentation
        #expect(try Data(base64OrBase64URL: parts(JWTSigner.token(for: auth, now: Date()))[2])?.count == 96)

        auth.algorithm = .es512
        auth.privateKey = P521.Signing.PrivateKey().pemRepresentation
        #expect(try Data(base64OrBase64URL: parts(JWTSigner.token(for: auth, now: Date()))[2])?.count == 132)
    }

    // MARK: Errors

    @Test func badInputGivesAClearError() {
        var auth = JWTAuth()
        auth.payload = "[1, 2]"
        #expect(throws: AuthError("The JWT payload isn't a JSON object.")) { try JWTSigner.token(for: auth, now: Date()) }

        auth.payload = "{}"
        auth.expiresIn = "soon"
        #expect(throws: AuthError("JWT expiry must be a whole number of seconds, not “soon”.")) { try JWTSigner.token(for: auth, now: Date()) }

        auth.expiresIn = ""
        auth.algorithm = .rs256
        auth.privateKey = "not a key"
        #expect(throws: AuthError.self) { try JWTSigner.token(for: auth, now: Date()) }

        auth.privateKey = "-----BEGIN ENCRYPTED PRIVATE KEY-----\nAAAA\n-----END ENCRYPTED PRIVATE KEY-----"
        #expect(throws: AuthError("Encrypted private keys aren't supported. Export the key without a passphrase.")) {
            try JWTSigner.token(for: auth, now: Date())
        }
    }

    @Test func aFailingTokenStopsTheSendWithItsMessage() {
        var auth = JWTAuth()
        auth.payload = "not json"
        let request = HTTPRequestModel(url: "https://example.com", auth: .custom(.jwt(auth)), workspaceId: UUID())

        #expect(throws: NetworkService.RequestBuildError.auth("The JWT payload isn't a JSON object.")) {
            try NetworkService.shared.buildRequest(from: request, defaults: .standard, fileBodies: .placeholder).urlRequest
        }
    }

    // MARK: Sending

    @Test func sendsTheTokenWithItsPrefixOrAsAParameter() throws {
        var auth = JWTAuth()
        auth.secret = "s3cret"
        auth.payload = #"{"sub":"1"}"#
        auth.addsIssuedAt = true
        auth.expiresIn = "60"
        let signing = AuthSigningEnvironment.fixed(Date(timeIntervalSince1970: 1_700_000_000))
        let token = "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJleHAiOjE3MDAwMDAwNjAsImlhdCI6MTcwMDAwMDAwMCwic3ViIjoiMSJ9.5Wg4EiMZ6AJpWRd-ja8ltKL_PJ5X0kSTUYnwo4YCd6c"

        let header = try NetworkService.shared.buildRequest(
            from: HTTPRequestModel(url: "https://example.com", auth: .custom(.jwt(auth)), workspaceId: UUID()),
            defaults: .standard,
            fileBodies: .placeholder,
            signing: signing
        ).urlRequest
        #expect(header.value(forHTTPHeaderField: "Authorization") == "Bearer \(token)")

        auth.placement = .query
        auth.queryParamName = "jwt"
        let query = try NetworkService.shared.buildRequest(
            from: HTTPRequestModel(url: "https://example.com", auth: .custom(.jwt(auth)), workspaceId: UUID()),
            defaults: .standard,
            fileBodies: .placeholder,
            signing: signing
        ).urlRequest
        #expect(query.url?.query == "jwt=\(token)")
    }

    @Test func secretsAndKeysAreSealedAndClaimsAreResolved() {
        var fields: [AuthField] = []
        AuthConfig.jwt(JWTAuth()).forEachField { field, _ in fields.append(field) }

        #expect(fields.filter { $0.kind == .secret }.map(\.name) == ["secret", "privateKey"])
        #expect(fields.contains(.text("payload")))
    }

    @Test func roundTripsWithEveryField() throws {
        var auth = JWTAuth()
        auth.algorithm = .es384
        auth.privateKey = "k"
        auth.payload = #"{"a":1}"#
        auth.placement = .query
        auth.addsIssuedAt = true
        auth.expiresIn = "30"

        let decoded = try JSONDecoder().decode(AuthPolicy.self, from: JSONEncoder().encode(AuthPolicy.custom(.jwt(auth))))

        #expect(decoded == .custom(.jwt(auth)))
    }
}
