import CryptoKit
import Foundation
import Security

/// Why auth couldn't be applied to a request. The message is shown as the response's status.
nonisolated struct AuthError: LocalizedError, Equatable {
    let message: String

    init(_ message: String) {
        self.message = message
    }

    var errorDescription: String? { message }
}

nonisolated extension Data {
    /// Base64url without padding (RFC 4648 §5), as JWTs and PKCE use.
    func base64URLEncodedString() -> String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// Decodes base64 or base64url, with or without padding.
    init?(base64OrBase64URL text: String) {
        var base64 = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
        self.init(base64Encoded: base64)
    }

}

/// A PEM block: its label (`RSA PRIVATE KEY`, `PRIVATE KEY`, …) and DER bytes.
nonisolated struct PEMBlock: Equatable {
    let label: String
    let der: Data

    /// The first block in `text`.
    init(_ text: String) throws {
        let lines = text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
        guard let begin = lines.firstIndex(where: { $0.hasPrefix("-----BEGIN ") && $0.hasSuffix("-----") }) else {
            throw AuthError("The private key isn't in PEM format. Paste it including its -----BEGIN … KEY----- line.")
        }
        let label = String(lines[begin].dropFirst("-----BEGIN ".count).dropLast("-----".count))
        guard let end = lines[begin...].firstIndex(of: "-----END \(label)-----") else {
            throw AuthError("The private key is missing its -----END \(label)----- line.")
        }
        let body = lines[(begin + 1)..<end].filter { !$0.contains(":") }.joined()
        guard let der = Data(base64Encoded: body) else {
            throw AuthError("The private key's PEM data isn't valid base64.")
        }
        self.label = label
        self.der = der
    }
}

nonisolated enum AuthCrypto {
    /// An RSA private key from a PKCS#1 (`RSA PRIVATE KEY`) or PKCS#8 (`PRIVATE KEY`) PEM.
    static func rsaPrivateKey(pem: String) throws -> SecKey {
        let block = try PEMBlock(pem)
        let pkcs1: Data
        switch block.label {
        case "RSA PRIVATE KEY":
            pkcs1 = block.der
        case "PRIVATE KEY":
            pkcs1 = try DER.pkcs8PrivateKey(block.der)
        case "ENCRYPTED PRIVATE KEY":
            throw AuthError("Encrypted private keys aren't supported. Export the key without a passphrase.")
        default:
            throw AuthError("Expected an RSA private key, found \(block.label).")
        }
        let attributes: [CFString: Any] = [
            kSecAttrKeyType: kSecAttrKeyTypeRSA,
            kSecAttrKeyClass: kSecAttrKeyClassPrivate
        ]
        var error: Unmanaged<CFError>?
        guard let key = SecKeyCreateWithData(pkcs1 as CFData, attributes as CFDictionary, &error) else {
            throw AuthError("The RSA private key couldn't be read.")
        }
        return key
    }

    static func rsaSign(_ data: Data, key: SecKey, algorithm: SecKeyAlgorithm) throws -> Data {
        var error: Unmanaged<CFError>?
        guard let signature = SecKeyCreateSignature(key, algorithm, data as CFData, &error) as Data? else {
            let reason = (error?.takeRetainedValue()).map { CFErrorCopyDescription($0) as String } ?? "unknown error"
            throw AuthError("RSA signing failed: \(reason)")
        }
        return signature
    }

    static func hmac<H: HashFunction>(_ hash: H.Type, key: Data, data: Data) -> Data {
        Data(HMAC<H>.authenticationCode(for: data, using: SymmetricKey(data: key)))
    }
}

/// Just enough DER to unwrap a PKCS#8 private key.
nonisolated enum DER {
    /// The key inside a PKCS#8 `PrivateKeyInfo`:
    /// `SEQUENCE { INTEGER version, SEQUENCE algorithm, OCTET STRING privateKey, … }`.
    static func pkcs8PrivateKey(_ der: Data) throws -> Data {
        var reader = Reader(bytes: [UInt8](der))
        var info = try reader.child(tag: 0x30)
        _ = try info.child(tag: 0x02)
        _ = try info.child(tag: 0x30)
        return Data(try info.child(tag: 0x04).bytes)
    }

    private struct Reader {
        var bytes: [UInt8]
        var offset = 0

        /// The contents of the next element, which must have `tag`.
        mutating func child(tag: UInt8) throws -> Reader {
            guard offset < bytes.count, bytes[offset] == tag else { throw invalid }
            offset += 1
            guard offset < bytes.count else { throw invalid }
            var length = Int(bytes[offset])
            offset += 1
            if length & 0x80 != 0 {
                let count = length & 0x7f
                guard count > 0, count <= 4, offset + count <= bytes.count else { throw invalid }
                length = bytes[offset..<(offset + count)].reduce(0) { $0 << 8 | Int($1) }
                offset += count
            }
            guard offset + length <= bytes.count else { throw invalid }
            defer { offset += length }
            return Reader(bytes: Array(bytes[offset..<(offset + length)]))
        }

        private var invalid: AuthError { AuthError("The private key isn't valid PKCS#8.") }
    }
}
