import Foundation

/// The model-to-wire encoding rules shared by the send path (`NetworkService.buildURLRequest`) and
/// the code-generation path (`ExportRequestBuilder`).
///
/// These live here rather than inside `NetworkService` so a generated snippet cannot drift from
/// what Relay actually puts on the wire: scheme defaulting, query merging, percent-encoding, form
/// encoding, the `enabled && !key.isEmpty` filter and the implied `Content-Type` are each defined
/// once, and `NetworkService.buildRequest` and `ExportRequestBuilder` both call them.
nonisolated enum RequestEncoding {
    /// Rows the user has switched off, or left unnamed, never reach the wire.
    static func enabledPairs(_ pairs: [KeyValuePair]) -> [KeyValuePair] {
        pairs.filter { $0.enabled && !$0.key.isEmpty }
    }

    static func enabledParts(_ parts: [MultipartPart]) -> [MultipartPart] {
        parts.filter { $0.enabled && !$0.name.isEmpty }
    }

    /// Percent-encodes everything but RFC 3986's unreserved characters, as query parameters are.
    static func urlEncodedComponent(_ value: String) -> String {
        RFC3986.encode(value)
    }

    /// One name or value of an `application/x-www-form-urlencoded` body, as browsers write it: a
    /// space is `+`. Request bodies and OAuth 2 token requests both use it.
    static func formURLEncodedComponent(_ value: String) -> String {
        RFC3986.encode(value).replacingOccurrences(of: "%20", with: "+")
    }

    /// The URL a request resolves to: one typed without a scheme gains one (`withDefaultScheme`,
    /// `ws(s)` for a connection), and enabled query parameters are appended to any query the URL
    /// already carries.
    static func resolvedComponents(for request: HTTPRequestModel) -> URLComponents? {
        let urlString = withDefaultScheme(request.url.trimmingCharacters(in: .whitespacesAndNewlines), webSocket: request.isConnection)
        guard var components = URLComponents(string: urlString) else { return nil }

        // Add query params
        let enabledParams = enabledPairs(request.queryParams)
        if !enabledParams.isEmpty {
            var encodedParts = components.percentEncodedQuery.map { [$0] } ?? []
            for param in enabledParams {
                let key = urlEncodedComponent(param.key)
                let value = urlEncodedComponent(param.value)
                encodedParts.append("\(key)=\(value)")
            }
            components.percentEncodedQuery = encodedParts.joined(separator: "&")
        }

        return components
    }

    /// `urlString` with the scheme it's sent with when it was typed without one: `http://` for a
    /// loopback, private-network or `.local` host, which rarely serves TLS, and `https://` for any
    /// other; `ws://` and `wss://` by the same rule for a WebSocket. A URL that already starts with
    /// a scheme comes back unchanged.
    static func withDefaultScheme(_ urlString: String, webSocket: Bool = false) -> String {
        guard !hasScheme(urlString) else { return urlString }
        let host = URLComponents(string: "http://\(urlString)")?.host
        let secure = host.map(isLocalHost) != true
        let scheme = webSocket ? (secure ? "wss" : "ws") : (secure ? "https" : "http")
        return "\(scheme)://\(urlString)"
    }

    /// `urlString` with an `http(s)://` scheme turned into `ws(s)://` (`webSocket`), or the other
    /// way round. Any other scheme, and a URL without one, comes back unchanged.
    static func replacingScheme(of urlString: String, webSocket: Bool) -> String {
        let pairs = webSocket
            ? [("https://", "wss://"), ("http://", "ws://")]
            : [("wss://", "https://"), ("ws://", "http://")]
        let leading = urlString.prefix { $0.isWhitespace }
        let rest = urlString.dropFirst(leading.count)
        for (from, to) in pairs where rest.lowercased().hasPrefix(from) {
            return String(leading) + to + String(rest.dropFirst(from.count))
        }
        return urlString
    }

    /// `replacingScheme(of:webSocket:)` for a parsed URL.
    static func replacingScheme(of url: URL, webSocket: Bool) -> URL {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        let swaps = webSocket ? ["https": "wss", "http": "ws"] : ["wss": "https", "ws": "http"]
        guard let scheme = components.scheme?.lowercased(), let swapped = swaps[scheme] else { return url }
        components.scheme = swapped
        return components.url ?? url
    }

    /// The `http(s)` URL a WebSocket request's opening handshake is built, signed and matched
    /// against the jar as: the URL with its default `ws(s)` scheme, then that scheme swapped.
    static func handshakeURL(for urlString: String) -> String {
        replacingScheme(
            of: withDefaultScheme(urlString.trimmingCharacters(in: .whitespacesAndNewlines), webSocket: true),
            webSocket: false
        )
    }

    /// Whether `scheme` is `ws` or `wss`, in any case.
    static func isWebSocketScheme(_ scheme: String?) -> Bool {
        guard let scheme = scheme?.lowercased() else { return false }
        return scheme == "ws" || scheme == "wss"
    }

    /// Whether `urlString` starts with `scheme://`. A `://` later on, such as in a query parameter
    /// holding another URL, doesn't count.
    static func hasScheme(_ urlString: String) -> Bool {
        urlString.prefixMatch(of: /[A-Za-z][A-Za-z0-9+.\-]*:\/\//) != nil
    }

    /// Whether `host` is this machine, a private or link-local network address, or an mDNS
    /// (`.local`) name.
    static func isLocalHost(_ host: String) -> Bool {
        var host = host.lowercased()
        if host.hasPrefix("["), host.hasSuffix("]") {
            host = String(host.dropFirst().dropLast())
        }
        if host.hasSuffix(".") {
            host.removeLast()
        }

        if host == "localhost" || host.hasSuffix(".localhost") || host.hasSuffix(".local") {
            return true
        }

        // IPv6: loopback, link-local (fe80::/10) and unique local (fc00::/7) addresses.
        if host.contains(":") {
            return host == "::1" || host == "::"
                || host.hasPrefix("fe8") || host.hasPrefix("fe9") || host.hasPrefix("fea") || host.hasPrefix("feb")
                || host.hasPrefix("fc") || host.hasPrefix("fd")
        }

        // IPv4: unspecified, loopback, private and link-local ranges.
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        let octets = parts.compactMap { UInt8($0) }
        guard parts.count == 4, octets.count == 4 else { return false }
        switch (octets[0], octets[1]) {
        case (0, _), (127, _), (10, _), (192, 168), (169, 254):
            return true
        case (172, 16...31):
            return true
        default:
            return false
        }
    }

    static func formURLEncodedBody(_ pairs: [KeyValuePair]) -> String {
        enabledPairs(pairs)
            .map { "\(formURLEncodedComponent($0.key))=\(formURLEncodedComponent($0.value))" }
            .joined(separator: "&")
    }

    /// The `Content-Type` a body implies. Only applied when the user has not set the header
    /// themselves, matching `buildURLRequest`.
    static func defaultContentType(for body: RequestBody, multipartBoundary: @autoclosure () -> String) -> String? {
        switch body {
        case .none: nil
        case .json: "application/json"
        case .formURLEncoded: "application/x-www-form-urlencoded"
        case .multipartFormData: "multipart/form-data; boundary=\(multipartBoundary())"
        case .raw(_, let contentType): contentType
        case .graphQL: "application/json"
        }
    }

    /// The `Accept` a GraphQL body sends when the user hasn't set one, per GraphQL over HTTP.
    static let graphQLAccept = "application/graphql-response+json, application/json"

    /// The value a `Host` header would carry, bracketing IPv6 literals.
    static func hostHeaderValue(from components: URLComponents) -> String? {
        guard var host = components.host, !host.isEmpty else { return nil }
        if host.contains(":"), !host.hasPrefix("[") {
            host = "[\(host)]"
        }
        if let port = components.port {
            host += ":\(port)"
        }
        return host
    }

    // MARK: - Decoding

    /// Splits a URL's query off into decoded rows (`+` as a space), keeping any fragment on the URL.
    static func extractQuery(from url: String) -> (url: String, params: [KeyValuePair]) {
        guard let question = url.firstIndex(of: "?") else { return (url, []) }
        let fragment = url[question...].firstIndex(of: "#")
        let queryEnd = fragment ?? url.endIndex
        let queryStart = url.index(after: question)
        let query = String(url[queryStart..<queryEnd])
        let base = String(url[..<question]) + (fragment.map { String(url[$0...]) } ?? "")
        return (base, decodeFormPairs(query))
    }

    /// Decodes `a=1&b=2` into rows, reading `+` as a space.
    static func decodeFormPairs(_ value: String) -> [KeyValuePair] {
        value.split(separator: "&", omittingEmptySubsequences: false).map { component in
            let text = String(component)
            if let equals = text.firstIndex(of: "=") {
                return KeyValuePair(
                    key: decodeQueryComponent(String(text[..<equals]), plusAsSpace: true),
                    value: decodeQueryComponent(String(text[text.index(after: equals)...]), plusAsSpace: true)
                )
            }
            return KeyValuePair(key: decodeQueryComponent(text, plusAsSpace: true), value: "")
        }
    }

    static func decodeQueryComponent(_ value: String, plusAsSpace: Bool) -> String {
        let normalized = plusAsSpace ? value.replacingOccurrences(of: "+", with: " ") : value
        return normalized.removingPercentEncoding ?? normalized
    }
}
