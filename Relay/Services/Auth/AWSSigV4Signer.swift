import CryptoKit
import Foundation

/// RFC 3986 percent-encoding: everything but unreserved ASCII (`A–Z a–z 0–9 - . _ ~`), byte by
/// byte in uppercase hex. Signatures are computed over exactly these bytes, so the set is spelled
/// out here; query parameters and form bodies (`RequestEncoding`) use it too.
nonisolated enum RFC3986 {
    private static let unreserved: Set<UInt8> = Set(Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~".utf8))

    static func encode(_ text: String) -> String {
        var result = ""
        for byte in text.utf8 {
            if unreserved.contains(byte) {
                result.append(Character(UnicodeScalar(byte)))
            } else {
                result += String(format: "%%%02X", byte)
            }
        }
        return result
    }

    /// The name/value pairs of a percent-encoded query string, decoded. `+` is kept as a literal
    /// plus, as a URL query (unlike a form body) means it.
    static func decodedPairs(ofQuery query: String?) -> [(name: String, value: String)] {
        guard let query, !query.isEmpty else { return [] }
        return query.split(separator: "&", omittingEmptySubsequences: true).map { pair in
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            let name = String(parts[0]).removingPercentEncoding ?? String(parts[0])
            let value = parts.count > 1 ? (String(parts[1]).removingPercentEncoding ?? String(parts[1])) : ""
            return (name, value)
        }
    }
}

/// Signs requests with AWS Signature Version 4.
nonisolated enum AWSSigV4Signer {
    /// The intermediate values, for tests and troubleshooting.
    struct Signature: Equatable {
        var canonicalRequest: String
        var stringToSign: String
        var signature: String
        var signedHeaders: String
        var credentialScope: String
    }

    /// Headers left out of the signature: ones URLSession or proxies may add or change after
    /// signing, and the `Authorization` header that carries it.
    private static let unsignedHeaders: Set<String> = [
        "authorization", "user-agent", "expect", "connection", "content-length", "transfer-encoding",
        "cookie", "keep-alive", "proxy-authorization", "te", "upgrade"
    ]

    /// Signs `request` in place: adds the `X-Amz-*` headers and `Authorization`, or for a
    /// presigned URL, the `X-Amz-*` query parameters. The query string is rewritten in the
    /// canonical order and encoding, so what's sent is exactly what was signed.
    @discardableResult
    static func sign(_ request: inout URLRequest, auth: AWSSigV4Auth, now: Date) throws -> Signature {
        let accessKeyId = auth.accessKeyId.trimmingCharacters(in: .whitespaces)
        let region = auth.region.trimmingCharacters(in: .whitespaces)
        let service = auth.service.trimmingCharacters(in: .whitespaces).lowercased()
        guard !accessKeyId.isEmpty, !auth.secretAccessKey.isEmpty else {
            throw AuthError("AWS Signature needs an access key ID and secret access key.")
        }
        guard !region.isEmpty, !service.isEmpty else {
            throw AuthError("AWS Signature needs a region and a service name.")
        }
        guard let url = request.url, var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let host = components.host else {
            throw AuthError("AWS Signature needs a URL with a host.")
        }

        let amzDate = timestamp(now)
        let dateStamp = String(amzDate.prefix(8))
        let credentialScope = "\(dateStamp)/\(region)/\(service)/aws4_request"
        let isS3 = service == "s3"
        let sessionToken = auth.sessionToken.trimmingCharacters(in: .whitespacesAndNewlines)
        let method = (request.httpMethod ?? "GET").uppercased()
        let hostValue = hostHeader(host: host, port: components.port, scheme: components.scheme)

        var query = RFC3986.decodedPairs(ofQuery: components.percentEncodedQuery)
        var headers: [(name: String, value: String)]
        let payloadHash: String

        switch auth.placement {
        case .header:
            payloadHash = SHA256.hash(data: request.httpBody ?? Data()).hexString
            request.setValue(amzDate, forHTTPHeaderField: "X-Amz-Date")
            if !sessionToken.isEmpty {
                request.setValue(sessionToken, forHTTPHeaderField: "X-Amz-Security-Token")
            }
            if isS3 {
                request.setValue(payloadHash, forHTTPHeaderField: "x-amz-content-sha256")
            }
            headers = (request.allHTTPHeaderFields ?? [:]).map { ($0.key.lowercased(), $0.value) }
                .filter { !unsignedHeaders.contains($0.0) && $0.0 != "host" }
            headers.append(("host", hostValue))
        case .query:
            let expiresIn = auth.expiresIn.trimmingCharacters(in: .whitespaces)
            guard let seconds = Int(expiresIn.isEmpty ? "3600" : expiresIn), (1...604_800).contains(seconds) else {
                throw AuthError("A presigned URL must expire in 1 to 604800 seconds.")
            }
            payloadHash = isS3 ? "UNSIGNED-PAYLOAD" : SHA256.hash(data: request.httpBody ?? Data()).hexString
            headers = [("host", hostValue)]
            query.append(("X-Amz-Algorithm", "AWS4-HMAC-SHA256"))
            query.append(("X-Amz-Credential", "\(accessKeyId)/\(credentialScope)"))
            query.append(("X-Amz-Date", amzDate))
            query.append(("X-Amz-Expires", String(seconds)))
            if !sessionToken.isEmpty {
                query.append(("X-Amz-Security-Token", sessionToken))
            }
            query.append(("X-Amz-SignedHeaders", "host"))
        }

        let canonicalHeaders = headers
            .map { (name: $0.name, value: $0.value.split(whereSeparator: \.isWhitespace).joined(separator: " ")) }
            .sorted { $0.name < $1.name }
        let signedHeaders = canonicalHeaders.map(\.name).joined(separator: ";")
        let canonicalQuery = canonicalQueryString(query)
        let canonicalRequest = [
            method,
            canonicalURI(components.percentEncodedPath, isS3: isS3),
            canonicalQuery,
            canonicalHeaders.map { "\($0.name):\($0.value)\n" }.joined(),
            signedHeaders,
            payloadHash
        ].joined(separator: "\n")
        let stringToSign = [
            "AWS4-HMAC-SHA256",
            amzDate,
            credentialScope,
            SHA256.hash(data: Data(canonicalRequest.utf8)).hexString
        ].joined(separator: "\n")
        let signature = AuthCrypto.hmac(
            SHA256.self,
            key: signingKey(secret: auth.secretAccessKey, dateStamp: dateStamp, region: region, service: service),
            data: Data(stringToSign.utf8)
        ).hexString

        switch auth.placement {
        case .header:
            components.percentEncodedQuery = canonicalQuery.isEmpty ? nil : canonicalQuery
            request.setValue(
                "AWS4-HMAC-SHA256 Credential=\(accessKeyId)/\(credentialScope), SignedHeaders=\(signedHeaders), Signature=\(signature)",
                forHTTPHeaderField: "Authorization"
            )
        case .query:
            components.percentEncodedQuery = canonicalQuery + "&X-Amz-Signature=\(signature)"
        }
        if let signedURL = components.url {
            request.url = signedURL
        }

        return Signature(
            canonicalRequest: canonicalRequest,
            stringToSign: stringToSign,
            signature: signature,
            signedHeaders: signedHeaders,
            credentialScope: credentialScope
        )
    }

    static func signingKey(secret: String, dateStamp: String, region: String, service: String) -> Data {
        var key = AuthCrypto.hmac(SHA256.self, key: Data("AWS4\(secret)".utf8), data: Data(dateStamp.utf8))
        for part in [region, service, "aws4_request"] {
            key = AuthCrypto.hmac(SHA256.self, key: key, data: Data(part.utf8))
        }
        return key
    }

    /// The path as sent, with `.` and `..` segments resolved and, for every service but S3, each
    /// segment encoded a second time, as AWS's SDKs do.
    static func canonicalURI(_ percentEncodedPath: String, isS3: Bool) -> String {
        guard !percentEncodedPath.isEmpty else { return "/" }
        if isS3 { return percentEncodedPath }
        var segments: [String] = []
        let parts = percentEncodedPath.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        for (index, part) in parts.enumerated() {
            switch part {
            case ".":
                continue
            case "..":
                if segments.count > 1 { segments.removeLast() }
            case "" where index > 0 && index < parts.count - 1:
                continue
            default:
                segments.append(part)
            }
        }
        let path = segments.map(RFC3986.encode).joined(separator: "/")
        return path.hasPrefix("/") ? path : "/" + path
    }

    /// Names and values RFC 3986-encoded, then sorted by name and value.
    static func canonicalQueryString(_ pairs: [(name: String, value: String)]) -> String {
        let encoded: [(name: String, value: String)] = pairs.map { (RFC3986.encode($0.name), RFC3986.encode($0.value)) }
        let sorted = encoded.sorted { lhs, rhs in
            lhs.name == rhs.name ? lhs.value < rhs.value : lhs.name < rhs.name
        }
        return sorted.map { "\($0.name)=\($0.value)" }.joined(separator: "&")
    }

    private static func hostHeader(host: String, port: Int?, scheme: String?) -> String {
        let host = host.lowercased()
        guard let port else { return host }
        return URLOrigin.isDefault(port: port, forScheme: scheme) ? host : "\(host):\(port)"
    }

    private static func timestamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        return formatter.string(from: date)
    }
}

nonisolated extension Sequence where Element == UInt8 {
    var hexString: String { map { String(format: "%02x", $0) }.joined() }
}
