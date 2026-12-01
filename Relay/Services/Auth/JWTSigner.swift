import CryptoKit
import Foundation
import Security

/// Builds and signs the JWT for a `JWTAuth`.
nonisolated enum JWTSigner {
    /// The signed token, with `iat` and `exp` counted from `now` when asked for.
    static func token(for auth: JWTAuth, now: Date) throws -> String {
        var header = try jsonObject(auth.extraHeader, named: "header")
        header["alg"] = auth.algorithm.rawValue
        header["typ"] = header["typ"] ?? "JWT"

        var claims = try jsonObject(auth.payload, named: "payload")
        let issuedAt = Int(now.timeIntervalSince1970)
        if auth.addsIssuedAt {
            claims["iat"] = issuedAt
        }
        let expiresIn = auth.expiresIn.trimmingCharacters(in: .whitespaces)
        if !expiresIn.isEmpty {
            guard let seconds = Int(expiresIn) else {
                throw AuthError("JWT expiry must be a whole number of seconds, not “\(expiresIn)”.")
            }
            claims["exp"] = issuedAt + seconds
        }

        let signingInput = try encoded(header) + "." + encoded(claims)
        let signature = try sign(Data(signingInput.utf8), algorithm: auth.algorithm, auth: auth)
        return signingInput + "." + signature.base64URLEncodedString()
    }

    /// The JWS signature of `signingInput` with the key or secret in `auth`.
    static func sign(_ signingInput: Data, algorithm: JWTAuth.Algorithm, auth: JWTAuth) throws -> Data {
        switch algorithm {
        case .hs256, .hs384, .hs512:
            let key: Data
            if auth.secretIsBase64 {
                guard let decoded = Data(base64OrBase64URL: auth.secret) else {
                    throw AuthError("The JWT secret isn't valid base64.")
                }
                key = decoded
            } else {
                key = Data(auth.secret.utf8)
            }
            return switch algorithm {
            case .hs384: AuthCrypto.hmac(SHA384.self, key: key, data: signingInput)
            case .hs512: AuthCrypto.hmac(SHA512.self, key: key, data: signingInput)
            default: AuthCrypto.hmac(SHA256.self, key: key, data: signingInput)
            }
        case .rs256, .rs384, .rs512, .ps256, .ps384, .ps512:
            let key = try AuthCrypto.rsaPrivateKey(pem: auth.privateKey)
            let secAlgorithm: SecKeyAlgorithm = switch algorithm {
            case .rs256: .rsaSignatureMessagePKCS1v15SHA256
            case .rs384: .rsaSignatureMessagePKCS1v15SHA384
            case .rs512: .rsaSignatureMessagePKCS1v15SHA512
            // Security's PSS uses a salt as long as the hash, as RFC 7518 requires.
            case .ps256: .rsaSignatureMessagePSSSHA256
            case .ps384: .rsaSignatureMessagePSSSHA384
            default: .rsaSignatureMessagePSSSHA512
            }
            return try AuthCrypto.rsaSign(signingInput, key: key, algorithm: secAlgorithm)
        case .es256, .es384, .es512:
            // JWS wants the raw r‖s signature, not DER.
            do {
                return switch algorithm {
                case .es256: try P256.Signing.PrivateKey(pemRepresentation: auth.privateKey).signature(for: signingInput).rawRepresentation
                case .es384: try P384.Signing.PrivateKey(pemRepresentation: auth.privateKey).signature(for: signingInput).rawRepresentation
                default: try P521.Signing.PrivateKey(pemRepresentation: auth.privateKey).signature(for: signingInput).rawRepresentation
                }
            } catch let error as AuthError {
                throw error
            } catch {
                throw AuthError("The private key isn't a valid EC key for \(algorithm.rawValue).")
            }
        }
    }

    private static func jsonObject(_ text: String, named name: String) throws -> [String: Any] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return [:] }
        guard let object = try? JSONSerialization.jsonObject(with: Data(trimmed.utf8)) as? [String: Any] else {
            throw AuthError("The JWT \(name) isn't a JSON object.")
        }
        return object
    }

    private static func encoded(_ object: [String: Any]) throws -> String {
        try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
            .base64URLEncodedString()
    }
}
