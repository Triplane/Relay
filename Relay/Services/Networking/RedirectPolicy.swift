import Foundation

/// Whether and how a send follows redirects. URLSession proposes the next request; this decides
/// whether it goes out and adjusts its method, body and `Authorization` header.
nonisolated struct RedirectPolicy: Hashable, Sendable {
    var follows = true
    /// The most redirects followed; the next one fails the send.
    var maximum = NetworkPreferences.fallbackMaximumRedirects
    /// Whether a 301 or 302 repeats the original method and body. URLSession turns a POST into a
    /// GET, as browsers do; 303 always becomes a GET, and 307 and 308 always keep the method.
    var followsOriginalMethod = false
    /// Whether `Authorization` goes along to another scheme, host or port.
    var keepsAuthorizationAcrossOrigins = false

    enum Decision: Equatable {
        case follow(URLRequest)
        /// Deliver the redirect itself as the response.
        case stop
        /// Fail the send: `maximum` redirects have already been followed.
        case exceedLimit
    }

    /// What to do with a redirect. `original` is the request as first sent, `proposed` the one
    /// URLSession built from the `Location`, and `followed` how many redirects came before.
    func decide(statusCode: Int, original: URLRequest?, proposed: URLRequest, followed: Int) -> Decision {
        guard follows else { return .stop }
        guard followed < maximum else { return .exceedLimit }
        guard let original else { return .follow(proposed) }

        var next = proposed
        if followsOriginalMethod, statusCode == 301 || statusCode == 302,
           let method = original.httpMethod, method != next.httpMethod {
            next.httpMethod = method
            next.httpBody = original.httpBody
            if let contentType = original.value(forHTTPHeaderField: "Content-Type") {
                next.setValue(contentType, forHTTPHeaderField: "Content-Type")
            }
        }

        if let authorization = original.value(forHTTPHeaderField: "Authorization") {
            if Self.sameOrigin(original.url, next.url) || keepsAuthorizationAcrossOrigins {
                next.setValue(authorization, forHTTPHeaderField: "Authorization")
            } else {
                next.setValue(nil, forHTTPHeaderField: "Authorization")
            }
        }
        return .follow(next)
    }

    /// Same scheme, host and port, with default ports filled in.
    static func sameOrigin(_ lhs: URL?, _ rhs: URL?) -> Bool {
        guard let lhs, let rhs else { return false }
        return URLOrigin(url: lhs) == URLOrigin(url: rhs)
    }
}

/// A send that met more redirects than its limit.
nonisolated struct RedirectLimitError: LocalizedError, Equatable {
    var maximum: Int

    var errorDescription: String? {
        maximum == 1
            ? "Stopped after 1 redirect, the limit set for this request"
            : "Stopped after \(maximum) redirects, the limit set for this request"
    }
}
