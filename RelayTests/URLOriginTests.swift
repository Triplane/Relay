import Foundation
import Testing
@testable import Relay

struct URLOriginTests {
    @Test func defaultPortsAreFilledInAndLeftOutOfTheSerializedForm() {
        #expect(URLOrigin(string: "https://API.example.com/x") == URLOrigin(string: "https://api.example.com:443"))
        #expect(URLOrigin(string: "http://a.com")?.port == 80)
        #expect(URLOrigin(string: "wss://a.com")?.port == 443)
        #expect(URLOrigin(string: "https://a.com:443/path")?.serialized == "https://a.com")
        #expect(URLOrigin(string: "https://a.com:8443")?.serialized == "https://a.com:8443")
        #expect(URLOrigin(string: "ftp://a.com")?.port == nil)
        #expect(URLOrigin(string: "/relative") == nil)
    }

    @Test func differentSchemesOrPortsAreDifferentOrigins() {
        #expect(URLOrigin(string: "http://a.com") != URLOrigin(string: "https://a.com"))
        #expect(URLOrigin(string: "https://a.com:8443") != URLOrigin(string: "https://a.com"))
    }

    @Test func loopbackIsLocalhostAnIPv4LoopbackLiteralOrIPv6() {
        for host in ["localhost", "127.0.0.1", "127.1.2.3", "::1", "[::1]"] {
            #expect(URLOrigin.isLoopback(host: host), "\(host)")
        }
        for host in ["127.example.com", "127.0.0.1.nip.io", "128.0.0.1", "example.com", "localhost.example.com"] {
            #expect(!URLOrigin.isLoopback(host: host), "\(host)")
        }
    }

    @Test func aProviderNamedLikeALoopbackAddressIsntLocal() {
        #expect(IntelligenceProvider(kind: .compatible, name: "Ollama", baseURL: "http://127.0.0.1:11434/v1").isLocal)
        #expect(!IntelligenceProvider(kind: .compatible, name: "Remote", baseURL: "https://127.example.com/v1").isLocal)
    }

    @Test func connectionPortsDefaultTo443ForUnknownSchemes() {
        #expect(URLOrigin.connectionPort(of: URL(string: "http://a.com")!) == 80)
        #expect(URLOrigin.connectionPort(of: URL(string: "https://a.com:8443")!) == 8443)
        #expect(URLOrigin.connectionPort(of: URL(string: "custom://a.com")!) == 443)
    }
}
