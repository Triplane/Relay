import Foundation
import Testing
@testable import Relay

/// `StoredCookie`'s bridge to `HTTPCookie`, which decides where a jar cookie is sent and what the
/// jar holds after a send reads every cookie back out of the session's storage.
struct CookieTests {
    private func cookieHeader(for url: String, _ cookies: [StoredCookie]) -> String? {
        let request = URLRequest(url: URL(string: url)!)
        return NetworkService.shared.requestHeaders(for: request, cookies: cookies)
            .first { $0.key == "Cookie" }?.value
    }

    @Test func aHostOnlyCookieGoesOnlyToItsHost() {
        let cookie = StoredCookie(domain: "example.com", name: "session", value: "s1", hostOnly: true)
        #expect(cookieHeader(for: "https://example.com/", [cookie]) == "session=s1")
        #expect(cookieHeader(for: "https://api.example.com/", [cookie]) == nil)
    }

    @Test func aDomainCookieAlsoGoesToSubdomains() {
        // Typed without the dot, as the cookie sheet allows.
        let cookie = StoredCookie(domain: "example.com", name: "session", value: "s1", hostOnly: false)
        #expect(cookieHeader(for: "https://example.com/", [cookie]) == "session=s1")
        #expect(cookieHeader(for: "https://api.example.com/", [cookie]) == "session=s1")
    }

    @Test func aDottedDomainMarkedHostOnlyIsHostOnly() {
        let cookie = StoredCookie(domain: ".example.com", name: "session", value: "s1", hostOnly: true)
        #expect(cookie.normalizedDomain == "example.com")
        #expect(cookieHeader(for: "https://api.example.com/", [cookie]) == nil)
    }

    @Test func flagsSurviveTheRoundTripThroughHTTPCookie() throws {
        for hostOnly in [true, false] {
            for isHTTPOnly in [true, false] {
                let cookie = StoredCookie(
                    domain: "example.com",
                    name: "n",
                    value: "v",
                    isSecure: true,
                    isHTTPOnly: isHTTPOnly,
                    sameSite: "Strict",
                    hostOnly: hostOnly
                )
                let back = StoredCookie(httpCookie: try #require(cookie.httpCookie()))
                #expect(back.hostOnly == hostOnly)
                #expect(back.isHTTPOnly == isHTTPOnly)
                #expect(back.isSecure)
                #expect(back.sameSite == "Strict")
                #expect(back.domain == cookie.normalizedDomain)
            }
        }
    }
}


struct SetCookieHeaderTests {
    @Test func splitsJoinedCookiesButNotTheirDates() {
        let joined = "first=1; Path=/; Expires=Wed, 21 Oct 2037 07:28:00 GMT, second=2; Path=/,third=3"
        #expect(SetCookieHeader.split(joined) == [
            "first=1; Path=/; Expires=Wed, 21 Oct 2037 07:28:00 GMT",
            "second=2; Path=/",
            "third=3",
        ])
    }
}
