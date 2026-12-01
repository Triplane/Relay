import Foundation

/// A single cookie stored in a workspace's cookie jar. This is Relay's durable,
/// UI-editable representation; it bridges to/from Foundation's `HTTPCookie` for
/// parsing `Set-Cookie` responses and for domain/path/secure/expiry matching.
nonisolated struct StoredCookie: Codable, Identifiable, Hashable, Sendable {
    var id: UUID
    var domain: String        // e.g. "example.com" or ".example.com"
    var path: String          // defaults to "/"
    var name: String
    var value: String
    var expires: Date?        // nil == session cookie (no explicit expiry)
    var isSecure: Bool
    var isHTTPOnly: Bool
    var sameSite: String?     // "Lax" | "Strict" | "None" | nil
    var hostOnly: Bool        // true when the Set-Cookie had no explicit Domain attribute
    var createdAt: Date

    init(
        id: UUID = UUID(),
        domain: String = "",
        path: String = "/",
        name: String = "",
        value: String = "",
        expires: Date? = nil,
        isSecure: Bool = false,
        isHTTPOnly: Bool = false,
        sameSite: String? = nil,
        hostOnly: Bool = true,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.domain = domain
        self.path = path
        self.name = name
        self.value = value
        self.expires = expires
        self.isSecure = isSecure
        self.isHTTPOnly = isHTTPOnly
        self.sameSite = sameSite
        self.hostOnly = hostOnly
        self.createdAt = createdAt
    }

    /// A cookie with no value is considered blank/invalid and is ignored when sending.
    var isExpired: Bool {
        guard let expires else { return false }
        return expires < Date()
    }
}

// MARK: - Foundation HTTPCookie bridging

nonisolated extension StoredCookie {
    /// Build a `StoredCookie` from a Foundation `HTTPCookie` (e.g. one parsed from a
    /// `Set-Cookie` response header or read back out of an `HTTPCookieStorage`).
    init(httpCookie cookie: HTTPCookie) {
        let sameSiteString: String?
        switch cookie.sameSitePolicy {
        case .some(.sameSiteLax): sameSiteString = "Lax"
        case .some(.sameSiteStrict): sameSiteString = "Strict"
        default: sameSiteString = nil
        }

        self.init(
            domain: cookie.domain,
            path: cookie.path.isEmpty ? "/" : cookie.path,
            name: cookie.name,
            value: cookie.value,
            expires: cookie.expiresDate,
            isSecure: cookie.isSecure,
            isHTTPOnly: cookie.isHTTPOnly,
            sameSite: sameSiteString,
            hostOnly: !cookie.domain.hasPrefix("."),
            createdAt: Date()
        )
    }

    /// `domain` as Foundation reads `hostOnly`: without a leading dot a cookie goes only to that
    /// exact host, and with one to its subdomains too. `init(httpCookie:)` derives `hostOnly` from
    /// the dot, so this is also what keeps the flag across a send.
    var normalizedDomain: String {
        let bare = domain.hasPrefix(".") ? String(domain.drop { $0 == "." }) : domain
        guard !bare.isEmpty else { return domain }
        return hostOnly ? bare : "." + bare
    }

    /// Convert back to a Foundation `HTTPCookie` for seeding an `HTTPCookieStorage`,
    /// which then performs domain/path/secure/expiry matching natively.
    func httpCookie() -> HTTPCookie? {
        var properties: [HTTPCookiePropertyKey: Any] = [
            .domain: normalizedDomain,
            .path: path.isEmpty ? "/" : path,
            .name: name,
            .value: value
        ]
        if let expires {
            properties[.expires] = expires
        }
        if isSecure {
            properties[.secure] = "TRUE"
        }
        // Foundation has no constant for it, but reads this key. HttpOnly never changes which
        // requests carry the cookie; it's written so the flag survives the jar's round trip.
        if isHTTPOnly {
            properties[HTTPCookiePropertyKey("HttpOnly")] = "TRUE"
        }
        switch sameSite {
        case "Lax": properties[.sameSitePolicy] = HTTPCookieStringPolicy.sameSiteLax.rawValue
        case "Strict": properties[.sameSitePolicy] = HTTPCookieStringPolicy.sameSiteStrict.rawValue
        default: break
        }
        return HTTPCookie(properties: properties)
    }
}
