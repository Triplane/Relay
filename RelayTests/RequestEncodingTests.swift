import Foundation
import Testing
@testable import Relay

struct DefaultSchemeTests {
    @Test(arguments: [
        ("localhost:8080/userinfo", "http://localhost:8080/userinfo"),
        ("localhost", "http://localhost"),
        ("LOCALHOST:3000", "http://LOCALHOST:3000"),
        ("api.localhost/users", "http://api.localhost/users"),
        ("127.0.0.1:5000", "http://127.0.0.1:5000"),
        ("127.1.2.3", "http://127.1.2.3"),
        ("0.0.0.0:8000", "http://0.0.0.0:8000"),
        ("10.0.0.5/health", "http://10.0.0.5/health"),
        ("172.16.0.1", "http://172.16.0.1"),
        ("172.31.255.255", "http://172.31.255.255"),
        ("192.168.1.20:8443", "http://192.168.1.20:8443"),
        ("169.254.169.254/latest/meta-data", "http://169.254.169.254/latest/meta-data"),
        ("printer.local/status", "http://printer.local/status"),
        ("[::1]:8080/", "http://[::1]:8080/"),
        ("[fe80::1]", "http://[fe80::1]"),
        ("[fd12:3456::1]:80", "http://[fd12:3456::1]:80"),
        ("user:pass@localhost:8080", "http://user:pass@localhost:8080"),
    ])
    func localHostsDefaultToHTTP(url: String, expected: String) {
        #expect(RequestEncoding.withDefaultScheme(url) == expected)
    }

    @Test(arguments: [
        ("example.com", "https://example.com"),
        ("api.example.com:8443/v1", "https://api.example.com:8443/v1"),
        ("8.8.8.8", "https://8.8.8.8"),
        ("172.15.0.1", "https://172.15.0.1"),
        ("172.32.0.1", "https://172.32.0.1"),
        ("192.169.0.1", "https://192.169.0.1"),
        ("[2001:db8::1]", "https://[2001:db8::1]"),
        ("localhost.example.com", "https://localhost.example.com"),
        ("local.example.com", "https://local.example.com"),
        ("10.0.0", "https://10.0.0"),
        ("", "https://"),
    ])
    func otherHostsDefaultToHTTPS(url: String, expected: String) {
        #expect(RequestEncoding.withDefaultScheme(url) == expected)
    }

    @Test(arguments: [
        "http://example.com",
        "https://localhost:8080",
        "HTTPS://example.com",
        "ws://localhost:9000/socket",
        "custom+scheme.v1-x://thing",
    ])
    func urlsWithASchemeAreUnchanged(url: String) {
        #expect(RequestEncoding.withDefaultScheme(url) == url)
    }

    @Test func aSchemeLaterInTheURLDoesNotCount() {
        #expect(RequestEncoding.withDefaultScheme("localhost:8080/login?next=http://foo")
            == "http://localhost:8080/login?next=http://foo")
        #expect(RequestEncoding.withDefaultScheme("example.com/redirect?to=https://other.com")
            == "https://example.com/redirect?to=https://other.com")
    }

    @Test func resolvedComponentsUseTheDefaultScheme() throws {
        var request = HTTPRequestModel(url: "  localhost:8080/userinfo  ", workspaceId: UUID())
        request.queryParams = [KeyValuePair(key: "a", value: "1")]
        let components = try #require(RequestEncoding.resolvedComponents(for: request))
        #expect(components.scheme == "http")
        #expect(components.host == "localhost")
        #expect(components.port == 8080)
        #expect(components.url?.absoluteString == "http://localhost:8080/userinfo?a=1")

        request.url = "example.com/users?next=http://foo"
        request.queryParams = []
        let remote = try #require(RequestEncoding.resolvedComponents(for: request))
        #expect(remote.scheme == "https")
        #expect(remote.host == "example.com")
    }

    @MainActor @Test func theResponseSummaryUsesTheSameScheme() {
        #expect(ResponseHeadersView.buildFullURL(from: "localhost:8080/userinfo", queryParams: [])
            == "http://localhost:8080/userinfo")
        #expect(ResponseHeadersView.buildFullURL(from: "example.com", queryParams: [])
            == "https://example.com")
    }
}
