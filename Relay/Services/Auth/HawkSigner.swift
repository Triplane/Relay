import CryptoKit
import Foundation

/// Signs requests with Hawk's `Authorization: Hawk …` header.
nonisolated enum HawkSigner {
    struct Signature: Equatable {
        var normalizedString: String
        var mac: String
        var payloadHash: String?
        var header: String
    }

    @discardableResult
    static func sign(_ request: inout URLRequest, auth: HawkAuth, environment: AuthSigningEnvironment) throws -> Signature {
        guard !auth.id.isEmpty, !auth.key.isEmpty else {
            throw AuthError("Hawk needs a key ID and a key.")
        }
        guard let url = request.url, let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let host = components.host else {
            throw AuthError("Hawk needs a URL with a host.")
        }

        let timestamp = auth.timestamp.isEmpty ? String(Int(environment.now().timeIntervalSince1970)) : auth.timestamp
        let nonce = auth.nonce.isEmpty ? environment.randomBytes(6).base64URLEncodedString() : auth.nonce
        var resource = components.percentEncodedPath.isEmpty ? "/" : components.percentEncodedPath
        if let query = components.percentEncodedQuery {
            resource += "?\(query)"
        }
        let port = components.port ?? URLOrigin.defaultPort(forScheme: components.scheme) ?? 443

        let payloadHash: String? = auth.includesPayloadHash
            ? hash(payload: request.httpBody ?? Data(), contentType: request.value(forHTTPHeaderField: "Content-Type"), algorithm: auth.algorithm)
            : nil

        var normalized = [
            "hawk.1.header",
            timestamp,
            nonce,
            (request.httpMethod ?? "GET").uppercased(),
            resource,
            host.lowercased(),
            String(port),
            payloadHash ?? "",
            escapedExt(auth.ext)
        ].joined(separator: "\n") + "\n"
        if !auth.app.isEmpty {
            normalized += "\(auth.app)\n\(auth.dlg)\n"
        }
        let mac = digest(Data(normalized.utf8), key: Data(auth.key.utf8), algorithm: auth.algorithm).base64EncodedString()

        var fields = ["id=\(HTTPHeaderValue.quotedString(auth.id))", "ts=\"\(timestamp)\"", "nonce=\(HTTPHeaderValue.quotedString(nonce))"]
        if let payloadHash { fields.append("hash=\"\(payloadHash)\"") }
        if !auth.ext.isEmpty { fields.append("ext=\(HTTPHeaderValue.quotedString(auth.ext))") }
        fields.append("mac=\"\(mac)\"")
        if !auth.app.isEmpty {
            fields.append("app=\(HTTPHeaderValue.quotedString(auth.app))")
            if !auth.dlg.isEmpty { fields.append("dlg=\(HTTPHeaderValue.quotedString(auth.dlg))") }
        }
        let header = "Hawk " + fields.joined(separator: ", ")
        request.setValue(header, forHTTPHeaderField: "Authorization")

        return Signature(normalizedString: normalized, mac: mac, payloadHash: payloadHash, header: header)
    }

    /// The payload hash: the content type without parameters, lowercased, and the body.
    static func hash(payload: Data, contentType: String?, algorithm: HawkAuth.Algorithm) -> String {
        let mimeType = (contentType ?? "").split(separator: ";").first.map {
            $0.trimmingCharacters(in: .whitespaces).lowercased()
        } ?? ""
        var data = Data("hawk.1.payload\n\(mimeType)\n".utf8)
        data.append(payload)
        data.append(Data("\n".utf8))
        return switch algorithm {
        case .sha256: Data(SHA256.hash(data: data)).base64EncodedString()
        case .sha1: Data(Insecure.SHA1.hash(data: data)).base64EncodedString()
        }
    }

    private static func digest(_ data: Data, key: Data, algorithm: HawkAuth.Algorithm) -> Data {
        switch algorithm {
        case .sha256: AuthCrypto.hmac(SHA256.self, key: key, data: data)
        case .sha1: AuthCrypto.hmac(Insecure.SHA1.self, key: key, data: data)
        }
    }

    /// `ext` in the normalized string, with backslashes and newlines escaped as Hawk's reference
    /// implementation does.
    private static func escapedExt(_ ext: String) -> String {
        ext.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\n", with: "\\n")
    }
}
