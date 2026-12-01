import Foundation

nonisolated struct KeyCompletionConfiguration: Sendable {
    let candidates: [String]
    var excludesUsedKeys: Bool = false

    func suggestions(for query: String, excluding usedKeys: some Sequence<String>) -> [String] {
        let excludedKeys = excludesUsedKeys
            ? Set(usedKeys.map { $0.lowercased() })
            : []

        let availableCandidates = candidates.filter { candidate in
            !excludedKeys.contains(candidate.lowercased())
        }

        guard !query.isEmpty else {
            return availableCandidates.sorted(by: localizedHeaderOrder)
        }

        let prefixMatches = availableCandidates.filter { candidate in
            candidate != query && headerCompletionHasPrefix(candidate, query)
        }
        let substringMatches = availableCandidates.filter { candidate in
            candidate != query
                && !headerCompletionHasPrefix(candidate, query)
                && candidate.localizedCaseInsensitiveContains(query)
        }

        return prefixMatches.sorted(by: localizedHeaderOrder)
            + substringMatches.sorted(by: localizedHeaderOrder)
    }

    private func localizedHeaderOrder(_ lhs: String, _ rhs: String) -> Bool {
        lhs.localizedCaseInsensitiveCompare(rhs) == .orderedAscending
    }
}

nonisolated private func headerCompletionHasPrefix(_ candidate: String, _ query: String) -> Bool {
    candidate.range(of: query, options: [.caseInsensitive, .anchored]) != nil
}

nonisolated struct KeyCompletionSuggestion: Sendable, Equatable {
    let displayText: String
    let insertionText: String
    /// Secondary text shown after the title, such as a signature. Nil for none.
    let detail: String?
    /// A method's parameters, such as "(key, value)", shown straight after the title like Xcode's.
    let parameters: String?
    /// Shown below the list while the suggestion is selected. Nil for none.
    let documentation: KeyCompletionDocumentation?

    init(_ text: String) {
        displayText = text
        insertionText = text
        detail = nil
        parameters = nil
        documentation = nil
    }

    init(
        displayText: String,
        insertionText: String,
        detail: String? = nil,
        parameters: String? = nil,
        documentation: KeyCompletionDocumentation? = nil
    ) {
        self.displayText = displayText
        self.insertionText = insertionText
        self.detail = detail
        self.parameters = parameters
        self.documentation = documentation
    }
}

/// A suggestion's entry in the completion panel's documentation section, like Xcode's.
nonisolated struct KeyCompletionDocumentation: Sendable, Equatable {
    var name: String
    /// A method's parameters, such as "(key, value)", shown after the name.
    var parameters: String?
    var summary: String
}

extension KeyCompletionConfiguration {
    static let commonRequestHeaders = KeyCompletionConfiguration(
        candidates: [
            "Accept",
            "Accept-Charset",
            "Accept-Encoding",
            "Accept-Language",
            "Access-Control-Request-Headers",
            "Access-Control-Request-Method",
            "Authorization",
            "Cache-Control",
            "Connection",
            "Content-Disposition",
            "Content-Encoding",
            "Content-Length",
            "Content-Type",
            "Cookie",
            "Date",
            "Expect",
            "Forwarded",
            "From",
            "Host",
            "Idempotency-Key",
            "If-Match",
            "If-Modified-Since",
            "If-None-Match",
            "If-Range",
            "If-Unmodified-Since",
            "Keep-Alive",
            "Max-Forwards",
            "Origin",
            "Pragma",
            "Prefer",
            "Proxy-Authorization",
            "Range",
            "Referer",
            "TE",
            "Trailer",
            "Transfer-Encoding",
            "Upgrade",
            "User-Agent",
            "Via",
            "X-API-Key",
            "X-Correlation-ID",
            "X-Forwarded-For",
            "X-Forwarded-Host",
            "X-Forwarded-Proto",
            "X-Request-ID",
            "X-Requested-With"
        ],
        excludesUsedKeys: true
    )
}

nonisolated struct HeaderValueCompletionConfiguration: Sendable {
    // Lowercased header name -> curated, most-common-first list of values.
    let valuesByHeader: [String: [String]]
    var displayTextByInsertionText: [String: String] = [:]

    func suggestions(forHeaderKey key: String, query: String) -> [KeyCompletionSuggestion] {
        guard let values = valuesByHeader[key.lowercased()] else { return [] }
        let candidates = values.map { value in
            KeyCompletionSuggestion(
                displayText: displayTextByInsertionText[value] ?? value,
                insertionText: value
            )
        }
        guard !query.isEmpty else { return candidates }

        // Prefix matches first, then substring matches; each group keeps curated order.
        let prefixMatches = candidates.filter { candidate in
            candidate.insertionText != query
                && (headerCompletionHasPrefix(candidate.displayText, query)
                    || headerCompletionHasPrefix(candidate.insertionText, query))
        }
        let substringMatches = candidates.filter { candidate in
            candidate.insertionText != query
                && !prefixMatches.contains(candidate)
                && (candidate.displayText.localizedCaseInsensitiveContains(query)
                    || candidate.insertionText.localizedCaseInsensitiveContains(query))
        }

        return prefixMatches + substringMatches
    }
}

private enum CommonUserAgents {
    static let chromeMacOS = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/152.0.0.0 Safari/537.36"
    static let chromeWindows = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/152.0.0.0 Safari/537.36"
    static let safariMacOS = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15"
    static let edgeWindows = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/152.0.0.0 Safari/537.36 Edg/152.0.0.0"
    static let firefoxMacOS = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10.15; rv:154.0) Gecko/20100101 Firefox/154.0"
    static let firefoxWindows = "Mozilla/5.0 (Windows NT 10.0; Win64; x64; rv:154.0) Gecko/20100101 Firefox/154.0"
    static let curl = "curl/8.22.0"
    static let postman = "PostmanRuntime/7.56.1"
    static let googlebot = "Mozilla/5.0 (compatible; Googlebot/2.1; +http://www.google.com/bot.html)"
}

extension HeaderValueCompletionConfiguration {
    static let commonHeaderValues = HeaderValueCompletionConfiguration(
        valuesByHeader: [
            "accept": [
                "application/json",
                "application/xml",
                "text/plain",
                "text/html",
                "application/x-www-form-urlencoded",
                "multipart/form-data",
                "application/octet-stream",
                "*/*"
            ],
            "accept-charset": [
                "utf-8",
                "iso-8859-1",
                "us-ascii",
                "*"
            ],
            "content-type": [
                "application/json",
                "application/x-www-form-urlencoded",
                "multipart/form-data",
                "text/plain",
                "text/html",
                "application/xml",
                "text/xml",
                "application/octet-stream"
            ],
            "accept-encoding": [
                "gzip, deflate, br",
                "gzip",
                "deflate",
                "br",
                "zstd",
                "identity",
                "*"
            ],
            "accept-language": [
                "en-US,en;q=0.9",
                "en-GB,en;q=0.9",
                "en",
                "es-ES,es;q=0.9",
                "fr-FR,fr;q=0.9",
                "de-DE,de;q=0.9",
                "ja-JP,ja;q=0.9",
                "zh-CN,zh;q=0.9"
            ],
            "content-encoding": [
                "gzip",
                "deflate",
                "br",
                "zstd",
                "identity"
            ],
            "cache-control": [
                "no-cache",
                "no-store",
                "max-age=0",
                "no-transform",
                "must-revalidate",
                "public",
                "private"
            ],
            "connection": [
                "keep-alive",
                "close"
            ],
            "user-agent": [
                CommonUserAgents.chromeMacOS,
                CommonUserAgents.chromeWindows,
                CommonUserAgents.safariMacOS,
                CommonUserAgents.edgeWindows,
                CommonUserAgents.firefoxMacOS,
                CommonUserAgents.firefoxWindows,
                CommonUserAgents.curl,
                CommonUserAgents.postman,
                CommonUserAgents.googlebot
            ]
        ],
        displayTextByInsertionText: [
            CommonUserAgents.chromeMacOS: "Chrome — macOS",
            CommonUserAgents.chromeWindows: "Chrome — Windows",
            CommonUserAgents.safariMacOS: "Safari — macOS",
            CommonUserAgents.edgeWindows: "Edge — Windows",
            CommonUserAgents.firefoxMacOS: "Firefox — macOS",
            CommonUserAgents.firefoxWindows: "Firefox — Windows",
            CommonUserAgents.curl: "curl",
            CommonUserAgents.postman: "Postman",
            CommonUserAgents.googlebot: "Googlebot"
        ]
    )
}
