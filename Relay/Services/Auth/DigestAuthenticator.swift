import CryptoKit
import Foundation

/// One challenge from a `WWW-Authenticate` header: a scheme and its parameters, with names in
/// lowercase.
nonisolated struct HTTPChallenge: Equatable {
    var scheme: String
    var parameters: [String: String]

    subscript(name: String) -> String? { parameters[name.lowercased()] }
}

/// Parses `WWW-Authenticate` values (RFC 9110 §11.6.1). One header can hold several challenges,
/// and Foundation joins repeated headers with commas, so commas separate both parameters and
/// challenges: a token followed by `=` is a parameter, any other token starts a new challenge
/// (or, straight after a scheme, is that challenge's token68).
nonisolated enum HTTPChallengeParser {
    static func parse(_ header: String) -> [HTTPChallenge] {
        var scanner = Scanner(text: Array(header))
        var challenges: [HTTPChallenge] = []
        var sawComma = false
        while true {
            while let character = scanner.peek, character == " " || character == "\t" || character == "," {
                if character == "," { sawComma = true }
                scanner.index += 1
            }
            guard let token = scanner.token() else { break }
            let atScheme = !sawComma && challenges.last?.parameters.isEmpty == true
            sawComma = false
            scanner.skip { $0 == " " || $0 == "\t" }

            if scanner.peek == "=", !challenges.isEmpty {
                scanner.index += 1
                if atScheme, scanner.peek == "=" || scanner.peek == nil || scanner.peek == "," {
                    // A token68 with padding, such as `Negotiate abc==`.
                    var padding = "="
                    while scanner.peek == "=" { padding += "="; scanner.index += 1 }
                    challenges[challenges.count - 1].parameters["token68"] = token + padding
                    continue
                }
                scanner.skip { $0 == " " || $0 == "\t" }
                let value = scanner.peek == "\"" ? scanner.quoted() : (scanner.token() ?? "")
                challenges[challenges.count - 1].parameters[token.lowercased()] = value
            } else if atScheme {
                challenges[challenges.count - 1].parameters["token68"] = token
            } else {
                challenges.append(HTTPChallenge(scheme: token, parameters: [:]))
            }
        }
        return challenges
    }

    private struct Scanner {
        let text: [Character]
        var index = 0

        var peek: Character? { index < text.count ? text[index] : nil }

        mutating func skip(while matches: (Character) -> Bool) {
            while let character = peek, matches(character) { index += 1 }
        }

        /// A run of token characters (anything but separators and whitespace).
        mutating func token() -> String? {
            let start = index
            skip { !" \t,=\"".contains($0) }
            return index > start ? String(text[start..<index]) : nil
        }

        /// A quoted string, unescaping `\x`.
        mutating func quoted() -> String {
            index += 1
            var value = ""
            while let character = peek, character != "\"" {
                index += 1
                if character == "\\", let escaped = peek {
                    value.append(escaped)
                    index += 1
                } else {
                    value.append(character)
                }
            }
            index += 1
            return value
        }
    }
}

/// Answers HTTP Digest challenges (RFC 7616, with RFC 2617 and 2069 compatibility).
nonisolated enum DigestAuthenticator {
    enum Algorithm: String, CaseIterable {
        case md5 = "MD5"
        case md5Sess = "MD5-SESS"
        case sha256 = "SHA-256"
        case sha256Sess = "SHA-256-SESS"

        var isSession: Bool { self == .md5Sess || self == .sha256Sess }
        var strength: Int { self == .sha256 || self == .sha256Sess ? 1 : 0 }

        /// The name as sent back, in the case RFC 7616 uses.
        var headerName: String {
            switch self {
            case .md5: "MD5"
            case .md5Sess: "MD5-sess"
            case .sha256: "SHA-256"
            case .sha256Sess: "SHA-256-sess"
            }
        }

        func hash(_ text: String) -> String {
            hash(Data(text.utf8))
        }

        func hash(_ data: Data) -> String {
            switch self {
            case .md5, .md5Sess: Insecure.MD5.hash(data: data).hexString
            case .sha256, .sha256Sess: SHA256.hash(data: data).hexString
            }
        }
    }

    /// The Digest challenge to answer: the strongest one Relay supports. Throws when the server
    /// only offers algorithms Relay doesn't support; nil when it offers no Digest challenge.
    static func preferredChallenge(in challenges: [HTTPChallenge]) throws -> (HTTPChallenge, Algorithm)? {
        let digests = challenges.filter { $0.scheme.caseInsensitiveCompare("Digest") == .orderedSame }
        guard !digests.isEmpty else { return nil }
        let supported = digests.compactMap { challenge -> (HTTPChallenge, Algorithm)? in
            guard let algorithm = Algorithm(rawValue: (challenge["algorithm"] ?? "MD5").uppercased()) else { return nil }
            return (challenge, algorithm)
        }
        guard let best = supported.max(by: { $0.1.strength < $1.1.strength }) else {
            let names = digests.compactMap { $0["algorithm"] }.joined(separator: ", ")
            throw AuthError("The server asks for Digest auth with \(names), which Relay doesn't support.")
        }
        return best
    }

    /// The `Authorization` value answering `challenge`.
    static func authorization(
        challenge: HTTPChallenge,
        algorithm: Algorithm,
        method: String,
        uri: String,
        body: Data,
        username: String,
        password: String,
        cnonce: String,
        nonceCount: Int = 1
    ) -> String {
        let realm = challenge["realm"] ?? ""
        let nonce = challenge["nonce"] ?? ""
        let offered = (challenge["qop"] ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        let qop: String? = offered.contains("auth") ? "auth" : (offered.contains("auth-int") ? "auth-int" : nil)
        let nc = String(format: "%08x", nonceCount)

        var ha1 = algorithm.hash("\(username):\(realm):\(password)")
        if algorithm.isSession {
            ha1 = algorithm.hash("\(ha1):\(nonce):\(cnonce)")
        }
        let ha2 = qop == "auth-int"
            ? algorithm.hash("\(method):\(uri):\(algorithm.hash(body))")
            : algorithm.hash("\(method):\(uri)")
        let response = if let qop {
            algorithm.hash("\(ha1):\(nonce):\(nc):\(cnonce):\(qop):\(ha2)")
        } else {
            algorithm.hash("\(ha1):\(nonce):\(ha2)")
        }

        let userhash = challenge["userhash"]?.lowercased() == "true"
        var fields = [
            "username=\(HTTPHeaderValue.quotedString(userhash ? algorithm.hash("\(username):\(realm)") : username))",
            "realm=\(HTTPHeaderValue.quotedString(realm))",
            "nonce=\(HTTPHeaderValue.quotedString(nonce))",
            "uri=\(HTTPHeaderValue.quotedString(uri))"
        ]
        if challenge["algorithm"] != nil {
            fields.append("algorithm=\(algorithm.headerName)")
        }
        if let qop {
            fields += ["qop=\(qop)", "nc=\(nc)", "cnonce=\(HTTPHeaderValue.quotedString(cnonce))"]
        }
        fields.append("response=\"\(response)\"")
        if let opaque = challenge["opaque"] {
            fields.append("opaque=\(HTTPHeaderValue.quotedString(opaque))")
        }
        if userhash {
            fields.append("userhash=true")
        }
        return "Digest " + fields.joined(separator: ", ")
    }

    /// The request to send after `response` to `sent`, answering its Digest challenge; nil when
    /// there's nothing to answer. `sent` is the request that drew the challenge: after a redirect,
    /// the redirected one, whose URL, method and body the answer is computed over and repeats.
    /// Whether the challenge's origin may be answered at all is the caller's call. A first 401 is
    /// always answered; another only when the server says the nonce was stale, so wrong
    /// credentials can't loop.
    static func retry(
        after response: HTTPURLResponse,
        to sent: URLRequest,
        auth: DigestAuth,
        attempt: Int,
        environment: AuthSigningEnvironment
    ) throws -> URLRequest? {
        guard response.statusCode == 401, attempt < 2,
              let header = response.value(forHTTPHeaderField: "WWW-Authenticate"),
              let (challenge, algorithm) = try preferredChallenge(in: HTTPChallengeParser.parse(header)) else { return nil }
        if attempt > 0, challenge["stale"]?.lowercased() != "true" { return nil }

        var retry = sent
        let url = response.url ?? sent.url
        retry.url = url
        var uri = "/"
        if let url, let components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            uri = components.percentEncodedPath.isEmpty ? "/" : components.percentEncodedPath
            if let query = components.percentEncodedQuery { uri += "?\(query)" }
        }
        retry.setValue(authorization(
            challenge: challenge,
            algorithm: algorithm,
            method: (sent.httpMethod ?? "GET").uppercased(),
            uri: uri,
            body: sent.httpBody ?? Data(),
            username: auth.username,
            password: auth.password,
            cnonce: environment.randomBytes(16).hexString
        ), forHTTPHeaderField: "Authorization")
        return retry
    }
}
