import CryptoKit
import Foundation
import Security

/// Signs requests with OAuth 1.0a (RFC 5849).
nonisolated enum OAuth1Signer {
    struct Signature: Equatable {
        var baseString: String
        var signature: String
        /// The protocol parameters sent, `oauth_signature` included, in order.
        var parameters: [(name: String, value: String)]

        static func == (lhs: Signature, rhs: Signature) -> Bool {
            lhs.baseString == rhs.baseString && lhs.signature == rhs.signature
                && lhs.parameters.map(\.name) == rhs.parameters.map(\.name)
                && lhs.parameters.map(\.value) == rhs.parameters.map(\.value)
        }
    }

    /// Signs `request` in place, putting the protocol parameters where `auth` asks: the
    /// `Authorization` header, the query string, or a form-encoded body.
    @discardableResult
    static func sign(_ request: inout URLRequest, auth: OAuth1Auth, environment: AuthSigningEnvironment) throws -> Signature {
        guard !auth.consumerKey.isEmpty else {
            throw AuthError("OAuth 1.0 needs a consumer key.")
        }
        guard let url = request.url, var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = components.scheme?.lowercased(), let host = components.host?.lowercased() else {
            throw AuthError("OAuth 1.0 needs a URL with a host.")
        }

        let body = request.httpBody ?? Data()
        let isFormBody = request.value(forHTTPHeaderField: "Content-Type")?
            .lowercased().hasPrefix("application/x-www-form-urlencoded") == true

        var protocolParameters: [(name: String, value: String)] = [("oauth_consumer_key", auth.consumerKey)]
        if !auth.token.isEmpty || auth.includesEmptyParameters {
            protocolParameters.append(("oauth_token", auth.token))
        }
        protocolParameters.append(("oauth_signature_method", auth.signatureMethod.rawValue))
        protocolParameters.append(("oauth_timestamp", auth.timestamp.isEmpty ? String(Int(environment.now().timeIntervalSince1970)) : auth.timestamp))
        protocolParameters.append(("oauth_nonce", auth.nonce.isEmpty ? environment.randomBytes(16).hexString : auth.nonce))
        if auth.includesVersion {
            protocolParameters.append(("oauth_version", "1.0"))
        }
        if !auth.callback.isEmpty || auth.includesEmptyParameters {
            protocolParameters.append(("oauth_callback", auth.callback))
        }
        if !auth.verifier.isEmpty || auth.includesEmptyParameters {
            protocolParameters.append(("oauth_verifier", auth.verifier))
        }
        if auth.includesBodyHash, !isFormBody {
            protocolParameters.append(("oauth_body_hash", bodyHash(body, method: auth.signatureMethod)))
        }

        var signedParameters = RFC3986.decodedPairs(ofQuery: components.percentEncodedQuery) + protocolParameters
        if isFormBody {
            signedParameters += formPairs(body)
        }
        let baseString = [
            (request.httpMethod ?? "GET").uppercased(),
            RFC3986.encode(baseURI(scheme: scheme, host: host, port: components.port, path: components.percentEncodedPath)),
            RFC3986.encode(normalized(signedParameters))
        ].joined(separator: "&")
        let signature = try sign(baseString, auth: auth)
        protocolParameters.append(("oauth_signature", signature))

        switch auth.placement {
        case .query:
            let added = protocolParameters.map { "\(RFC3986.encode($0.name))=\(RFC3986.encode($0.value))" }.joined(separator: "&")
            let existing = components.percentEncodedQuery ?? ""
            components.percentEncodedQuery = existing.isEmpty ? added : existing + "&" + added
            if let signedURL = components.url { request.url = signedURL }
        case .body where isFormBody:
            let added = protocolParameters.map { "\(RFC3986.encode($0.name))=\(RFC3986.encode($0.value))" }.joined(separator: "&")
            request.httpBody = body.isEmpty ? Data(added.utf8) : body + Data("&\(added)".utf8)
        case .header, .body:
            var fields = auth.realm.isEmpty ? [] : ["realm=\(HTTPHeaderValue.quotedString(auth.realm))"]
            fields += protocolParameters.map { "\(RFC3986.encode($0.name))=\"\(RFC3986.encode($0.value))\"" }
            request.setValue("OAuth " + fields.joined(separator: ", "), forHTTPHeaderField: "Authorization")
        }

        return Signature(baseString: baseString, signature: signature, parameters: protocolParameters)
    }

    /// Scheme and host in lowercase, the port only when it isn't the default, and the path as sent.
    static func baseURI(scheme: String, host: String, port: Int?, path: String) -> String {
        var uri = "\(scheme)://\(host)"
        if let port, !URLOrigin.isDefault(port: port, forScheme: scheme) {
            uri += ":\(port)"
        }
        return uri + (path.isEmpty ? "/" : path)
    }

    /// Every parameter's name and value encoded, sorted by name then value, and joined.
    static func normalized(_ parameters: [(name: String, value: String)]) -> String {
        let encoded: [(name: String, value: String)] = parameters.map { (RFC3986.encode($0.name), RFC3986.encode($0.value)) }
        let sorted = encoded.sorted { lhs, rhs in
            lhs.name == rhs.name ? lhs.value < rhs.value : lhs.name < rhs.name
        }
        return sorted.map { "\($0.name)=\($0.value)" }.joined(separator: "&")
    }

    /// The pairs of a form-encoded body, where `+` means a space.
    static func formPairs(_ body: Data) -> [(name: String, value: String)] {
        let text = String(decoding: body, as: UTF8.self)
        guard !text.isEmpty else { return [] }
        return text.split(separator: "&", omittingEmptySubsequences: true).map { pair in
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map {
                String($0).replacingOccurrences(of: "+", with: " ")
            }
            return (parts[0].removingPercentEncoding ?? parts[0], parts.count > 1 ? (parts[1].removingPercentEncoding ?? parts[1]) : "")
        }
    }

    private static func sign(_ baseString: String, auth: OAuth1Auth) throws -> String {
        let key = RFC3986.encode(auth.consumerSecret) + "&" + RFC3986.encode(auth.tokenSecret)
        let data = Data(baseString.utf8)
        switch auth.signatureMethod {
        case .plaintext:
            return key
        case .hmacSHA1:
            return AuthCrypto.hmac(Insecure.SHA1.self, key: Data(key.utf8), data: data).base64EncodedString()
        case .hmacSHA256:
            return AuthCrypto.hmac(SHA256.self, key: Data(key.utf8), data: data).base64EncodedString()
        case .hmacSHA512:
            return AuthCrypto.hmac(SHA512.self, key: Data(key.utf8), data: data).base64EncodedString()
        case .rsaSHA1, .rsaSHA256, .rsaSHA512:
            let privateKey = try AuthCrypto.rsaPrivateKey(pem: auth.privateKey)
            let algorithm: SecKeyAlgorithm = switch auth.signatureMethod {
            case .rsaSHA1: .rsaSignatureMessagePKCS1v15SHA1
            case .rsaSHA256: .rsaSignatureMessagePKCS1v15SHA256
            default: .rsaSignatureMessagePKCS1v15SHA512
            }
            return try AuthCrypto.rsaSign(data, key: privateKey, algorithm: algorithm).base64EncodedString()
        }
    }

    /// The body's hash, with the signature method's hash function (SHA-1 for PLAINTEXT).
    private static func bodyHash(_ body: Data, method: OAuth1Auth.SignatureMethod) -> String {
        switch method {
        case .hmacSHA256, .rsaSHA256: Data(SHA256.hash(data: body)).base64EncodedString()
        case .hmacSHA512, .rsaSHA512: Data(SHA512.hash(data: body)).base64EncodedString()
        case .hmacSHA1, .rsaSHA1, .plaintext: Data(Insecure.SHA1.hash(data: body)).base64EncodedString()
        }
    }
}
