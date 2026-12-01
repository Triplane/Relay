import Foundation
import Security
import Testing
@testable import Relay

enum CertificateFixtures {
    /// A PKCS#12 identity for "Relay Test Client", issued by "Relay Test CA", with the passphrase
    /// `relay-test`. Made with OpenSSL 3 defaults (AES-256, PBKDF2).
    static let clientPKCS12 = """
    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
    """

    /// "Relay Test CA", which issued the client certificate.
    static let caPEM = """
    -----BEGIN CERTIFICATE-----
    MIIDEzCCAfugAwIBAgIUQSFEdpWE5s+YoXzzSxYtlvocwzEwDQYJKoZIhvcNAQEL
    BQAwGDEWMBQGA1UEAwwNUmVsYXkgVGVzdCBDQTAgFw0yNjEwMTkxOTM1MDlaGA8y
    MTI2MDkyNTE5MzUwOVowGDEWMBQGA1UEAwwNUmVsYXkgVGVzdCBDQTCCASIwDQYJ
    KoZIhvcNAQEBBQADggEPADCCAQoCggEBAOLN7pzCiFSAvi/UHSG3rOY7Inoc3+uy
    pYm9z9TEN+D36cRCXj8sL+f8IxSfgL3KN9DlKi7klvA1brGCGcZDOWG7TTR9tADZ
    tUWu49lz/nRp6OnNXfBHBHNbnSdG0oF3zcPWh9Z3/oLu2EdyTplrDi4FA6Gx+FfV
    e6zEmwQ7JyrC5Tmmd3tvgRsifWeqnxMeOhm8ZOkvz20SRmiQn3XkgVt7gyzHKZ16
    8JfpAQD02VALER0I+Oa4dQrjhsnir4nX2HlSjqn1BlQCnqHA5i3wUp59NQT5ql6J
    5FfxevxYJPNgLEN39Wj2CprfKy7Hx4+xxDEfWEslV+sPxTJDumOIeM8CAwEAAaNT
    MFEwHQYDVR0OBBYEFPG/VokdSoYUn8vKJ8iLNKsMALG0MB8GA1UdIwQYMBaAFPG/
    VokdSoYUn8vKJ8iLNKsMALG0MA8GA1UdEwEB/wQFMAMBAf8wDQYJKoZIhvcNAQEL
    BQADggEBAHhENuwTZHn+EMKutkqmvXk9k7CIc79DQ1Fm5+Wezqvk+iT5ccongKlA
    lCAekgvgFN55Yjuo3yOcbYVvBFc1nB4ReWebNPX8CNy2P9xnMDt5l1pFG5BV8FK2
    2luMNHL680a1JiC9kxvMKc5PLLAx3UlOYjPwp9h1Qa30lNF6OswmcfbOdlLeMnbE
    jE4XC8AAtKIoJ7fsjZ/kvIDOMkrfxaPD5f4qmC+wJub0W4LU34mOq0Cl7Og1YFom
    1oXdh9eD7pkp2LU0fdhuhqw9SyOasYunAFxiKiq/nqJcuDPZjNfxgbv/9ZpTdfU9
    F83jRTSkkFfnJMH8MkWYQlFuf3Zl5AA=
    -----END CERTIFICATE-----
    """

    /// The client certificate on its own, for a trust evaluation against the CA.
    static let clientPEM = """
    -----BEGIN CERTIFICATE-----
    MIIDBjCCAe6gAwIBAgIUDdnxNag/eY8118VKYY+Yjt4VKl0wDQYJKoZIhvcNAQEL
    BQAwGDEWMBQGA1UEAwwNUmVsYXkgVGVzdCBDQTAgFw0yNjEwMTkxOTM1MDlaGA8y
    MTI2MDkyNTE5MzUwOVowHDEaMBgGA1UEAwwRUmVsYXkgVGVzdCBDbGllbnQwggEi
    MA0GCSqGSIb3DQEBAQUAA4IBDwAwggEKAoIBAQDmzJ/b+t/RDn0uIaop8VmBMtcI
    FtDGk6UCeX28cn3AsuQQ+DTrg7AFLvmBF/QFDwkVzPofaOtcwH7JYXg0nPAS8fPG
    kX1E6QmjfUz/KKz/erZhcISr9AkwWOP0QHnExKxeklj+IlmnEM9gOteJS1dMtf4s
    Y4jzHcYyEnjmRA0M+/wNduQKTKM9wKAKvt1KdHs+B+o5P+t2qiBGrWL5h5ecUo0N
    DXECDojMwTGiToV6q7fdJihW1l1tIigIgT0+RSFiriSBLIK+x3xSOSyvrVXuMAzG
    79/f6iKSWDIk4HPUYo1T2AwHW1K+6YSjUycKg2fmCSCPoH2N0UKnKblYDfnRAgMB
    AAGjQjBAMB0GA1UdDgQWBBSx+ZWZWXGhzg2znBPof70Kl04w8TAfBgNVHSMEGDAW
    gBTxv1aJHUqGFJ/LyifIizSrDACxtDANBgkqhkiG9w0BAQsFAAOCAQEA3JAslW6V
    55rmcWypZUSbSm8VjPifY7aSIzsEhCP4sgPyhb+W17lsFimgOcLZbJAKG9HMhzmT
    hP9mRLOhFrHRJ8tlKHUuvTqd0WYiNGrBiy8qyX/6uSqvFrFs5VeHXrGXxMMC7hHp
    ypTuuvI4fvK0ZHG7IPnjzEJgEnsDLJWI2EWUyzmn05at2vpNJJilR1FjF3oBxSlp
    x5tJwqwuT8RK0cHIrdTUirv43BFeAp+Zfx7ol9w6SPNptZk/5nXisW5qthQX2PXD
    OkBDHJuxG3/oXagviCM6VN4JnSJWF7TavwJcTq8APusOgkrvYXClASX08io1UaQ3
    UcPQbRKoUkOKaA==
    -----END CERTIFICATE-----
    """

    /// The same identity without its CA, as many exported certificates are.
    static let leafOnlyPKCS12 = """
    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\
    bWVjIcojRwQQRoBvDCBHjEZJ7LCcAKgR8gICCAA=
    """

    static var clientPKCS12Data: Data { Data(base64Encoded: clientPKCS12)! }

    static func clientCertificate(hosts: [String] = ["api.example.com"], passphrase: String = "relay-test", name: String = "Test Client") -> ClientCertificate {
        ClientCertificate(name: name, hosts: hosts, pkcs12: clientPKCS12Data, passphrase: passphrase)
    }
}

struct CertificateMatcherTests {
    private func certificate(_ name: String, _ hosts: [String], isEnabled: Bool = true) -> ClientCertificate {
        ClientCertificate(name: name, hosts: hosts, pkcs12: Data([1]), passphrase: "", isEnabled: isEnabled)
    }

    @Test func patternsMatchHostsSubdomainsAndPorts() {
        #expect(CertificateMatcher.specificity(of: "api.example.com", host: "API.example.com", port: 443) == 3)
        #expect(CertificateMatcher.specificity(of: "api.example.com:8443", host: "api.example.com", port: 8443) == 4)
        #expect(CertificateMatcher.specificity(of: "api.example.com:8443", host: "api.example.com", port: 443) == nil)
        #expect(CertificateMatcher.specificity(of: "*.example.com", host: "api.example.com", port: 443) == 1)
        #expect(CertificateMatcher.specificity(of: "*.example.com:443", host: "a.b.example.com", port: 443) == 2)
        #expect(CertificateMatcher.specificity(of: "*.example.com", host: "example.com", port: 443) == nil)
        #expect(CertificateMatcher.specificity(of: "example.com", host: "notexample.com", port: 443) == nil)
        #expect(CertificateMatcher.specificity(of: " ", host: "example.com", port: 443) == nil)
    }

    @Test func theClosestMatchWinsAndTheWorkspaceComesFirst() {
        let wildcard = certificate("Wildcard", ["*.example.com"])
        let exact = certificate("Exact", ["api.example.com"])
        let global = certificate("Global", ["api.example.com:443"])

        #expect(CertificateMatcher.clientCertificate(host: "api.example.com", port: 443, levels: [[wildcard, exact], []])?.name == "Exact")
        #expect(CertificateMatcher.clientCertificate(host: "api.example.com", port: 443, levels: [[wildcard], [global]])?.name == "Wildcard")
        #expect(CertificateMatcher.clientCertificate(host: "api.example.com", port: 443, levels: [[], [global]])?.name == "Global")
        #expect(CertificateMatcher.clientCertificate(host: "other.test", port: 443, levels: [[wildcard], [global]]) == nil)
    }

    @Test func turnedOffAndLockedCertificatesAreSkipped() {
        let off = certificate("Off", ["api.example.com"], isEnabled: false)
        var locked = certificate("Locked", ["api.example.com"])
        locked.passphrase = "relay-enc:v1:AAAA"
        let fallback = certificate("Fallback", ["*.example.com"])

        #expect(locked.isLocked)
        #expect(CertificateMatcher.clientCertificate(host: "api.example.com", port: 443, levels: [[off, locked], [fallback]])?.name == "Fallback")
    }

    @Test func caCertificatesWithoutHostsAreTrustedEverywhere() {
        let everywhere = TrustedCertificate(name: "Any", der: Data([1]))
        let scoped = TrustedCertificate(name: "Scoped", hosts: ["*.corp.test"], der: Data([1]))
        let off = TrustedCertificate(name: "Off", der: Data([1]), isEnabled: false)

        #expect(CertificateMatcher.trustedCertificates(host: "api.corp.test", port: 443, levels: [[scoped], [everywhere, off]]).map(\.name) == ["Scoped", "Any"])
        #expect(CertificateMatcher.trustedCertificates(host: "example.com", port: 443, levels: [[scoped], [everywhere]]).map(\.name) == ["Any"])
    }

    @Test func certificateSettingsAreLeftOutWhileEmpty() throws {
        #expect(!String(decoding: try JSONEncoder().encode(GlobalSettings()), as: UTF8.self).contains("certificates"))
        let settings = CertificateSettings(trustedCertificates: [TrustedCertificate(name: "CA", der: Data([1, 2]))])
        let workspace = Workspace(certificates: settings)
        let decoded = try WorkspaceDocumentFixtures.roundTrip(workspace).workspace
        #expect(decoded.certificates == settings)
        #expect(!WorkspaceDocumentFixtures.allText(try WorkspaceDocumentFixtures.project(Workspace())).contains("trustedCertificates"))
        let encoded = String(decoding: try JSONEncoder().encode(CertificateSettings(trustedCertificates: settings.trustedCertificates)), as: UTF8.self)
        #expect(!encoded.contains("clientCertificates"))
    }
}

struct ClientIdentityLoaderTests {
    @Test func readsAPKCS12IdentityWithItsPassphrase() throws {
        let summary = try ClientIdentityLoader.summary(ofPKCS12: CertificateFixtures.clientPKCS12Data, passphrase: "relay-test")
        #expect(summary.subject == "Relay Test Client")
        #expect(summary.expiresAt.map { $0 > Date() } == true)

        let identity = try ClientIdentityLoader.identity(for: CertificateFixtures.clientCertificate())
        #expect(identity.chain.count == 1)
        #expect(identity.credential.identity != nil)
    }

    @MainActor
    @Test func removingACertificateForgetsItsIdentity() throws {
        let fixture = CollectionFixture()
        let certificate = CertificateFixtures.clientCertificate()
        fixture.appState.setCertificates(CertificateSettings(clientCertificates: [certificate]), of: .workspace(fixture.workspaceId))
        _ = try ClientIdentityLoader.identity(for: certificate)

        fixture.appState.setCertificates(CertificateSettings(), of: .workspace(fixture.workspaceId))

        #expect(!ClientIdentityLoader.isCached(certificate.id))
    }

    @Test func aWrongPassphraseOrABadFileIsExplained() {
        #expect(throws: CertificateError("The passphrase for client certificate “Test Client” is wrong.")) {
            try ClientIdentityLoader.identity(for: CertificateFixtures.clientCertificate(passphrase: "nope"))
        }
        #expect(throws: CertificateError.self) {
            try ClientIdentityLoader.summary(ofPKCS12: Data("not a p12".utf8), passphrase: "")
        }
    }

    @Test func readsPEMAndDERCertificates() throws {
        let pem = Data((CertificateFixtures.caPEM + "\n" + CertificateFixtures.clientPEM).utf8)
        let ders = try ClientIdentityLoader.certificates(inPEMOrDER: pem)
        #expect(ders.count == 2)
        #expect(ClientIdentityLoader.summary(ofDER: ders[0])?.subject == "Relay Test CA")
        #expect(try ClientIdentityLoader.certificates(inPEMOrDER: ders[1]) == [ders[1]])
        #expect(throws: CertificateError.self) {
            try ClientIdentityLoader.certificates(inPEMOrDER: Data("hello".utf8))
        }
    }

    @Test func aSendFailsWhenItsCertificateCantBeLoaded() async {
        let transport = TransportOptions(certificates: CertificateSelection(clientLevels: [[CertificateFixtures.clientCertificate(passphrase: "nope")]]))
        let response = await NetworkService().send(
            HTTPRequestModel(url: "https://api.example.com/x", workspaceId: UUID()),
            context: NetworkService.SendContext(
                transport: transport
            )
        ).response
        #expect(response.statusCode == 0)
        #expect(response.statusText == "The passphrase for client certificate “Test Client” is wrong.")
    }
}

struct CertificateChallengeTests {
    private func trust(for pem: String) throws -> SecTrust {
        let der = try #require(try ClientIdentityLoader.certificates(inPEMOrDER: Data(pem.utf8)).first)
        let certificate = try #require(SecCertificateCreateWithData(nil, der as CFData))
        var trust: SecTrust?
        #expect(SecTrustCreateWithCertificates(certificate, SecPolicyCreateBasicX509(), &trust) == errSecSuccess)
        return try #require(trust)
    }

    private var caSelection: CertificateSelection {
        let der = try! ClientIdentityLoader.certificates(inPEMOrDER: Data(CertificateFixtures.caPEM.utf8))[0]
        return CertificateSelection(trustedLevels: [[TrustedCertificate(name: "CA", hosts: ["*.corp.test"], der: der)]])
    }

    @Test func aTrustedCAVerifiesTheHostsItsFor() throws {
        let responder = ChallengeResponder(certificates: caSelection)

        let trusted = responder.answerServerTrust(try trust(for: CertificateFixtures.clientPEM), host: "api.corp.test", port: 443)
        #expect(trusted.disposition == .useCredential)
        #expect(!trusted.acceptedUntrustedCertificate)

        let elsewhere = responder.answerServerTrust(try trust(for: CertificateFixtures.clientPEM), host: "example.com", port: 443)
        #expect(elsewhere.disposition == .performDefaultHandling)
    }

    @Test func aClientCertificateIsPresentedToItsHostOnly() throws {
        let responder = ChallengeResponder(certificates: CertificateSelection(clientLevels: [[CertificateFixtures.clientCertificate()]]))

        let presented = responder.answerClientCertificate(host: "api.example.com", port: 443)
        #expect(presented.disposition == .useCredential)
        #expect(presented.credential?.identity != nil)
        #expect(presented.clientCertificate == "Test Client")

        // An identity without intermediates, as a credential CFNetwork can read.
        let leafOnly = ClientCertificate(name: "Leaf", hosts: ["leaf.example.com"], pkcs12: Data(base64Encoded: CertificateFixtures.leafOnlyPKCS12)!, passphrase: "relay-test")
        let leafAnswer = ChallengeResponder(certificates: CertificateSelection(clientLevels: [[leafOnly]])).answerClientCertificate(host: "leaf.example.com", port: 443)
        #expect(leafAnswer.credential?.identity != nil)
        #expect(leafAnswer.credential?.certificates.isEmpty == true)

        let elsewhere = responder.answerClientCertificate(host: "other.example.com", port: 443)
        #expect(elsewhere.disposition == .performDefaultHandling)
        #expect(elsewhere.clientCertificate == nil)
    }
}

/// The certificates of a request's workspace and globals reach its send, and edits are undo steps.
@MainActor
struct CertificateAppStateTests {
    private let fixture = CollectionFixture()

    @Test func sendsUseTheWorkspacesCertificatesThenTheGlobals() {
        let appState = fixture.appState
        appState.environment.proxyRoute = { _ in .system }
        let workspaceCertificate = CertificateFixtures.clientCertificate(hosts: ["*.example.com"], name: "Workspace")
        let globalCertificate = CertificateFixtures.clientCertificate(hosts: ["api.example.com"], name: "Global")
        appState.setCertificates(CertificateSettings(clientCertificates: [workspaceCertificate]), of: .workspace(fixture.workspaceId))
        appState.setCertificates(CertificateSettings(clientCertificates: [globalCertificate]), of: .globals)

        let options = appState.transportOptions(for: appState.requests[fixture.deepId]!)
        #expect(options.certificates.clientCertificate(host: "api.example.com", port: 443)?.name == "Workspace")
        #expect(options.certificates.clientCertificate(host: "other.test", port: 443) == nil)

        let unassigned = HTTPRequestModel(workspaceId: HTTPRequestModel.unassignedWorkspaceId)
        #expect(appState.transportOptions(for: unassigned).certificates.clientCertificate(host: "api.example.com", port: 443)?.name == "Global")
    }

    @Test func eachEditIsOneUndoStep() {
        let appState = fixture.appState
        let added = CertificateSettings(trustedCertificates: [TrustedCertificate(name: "CA", der: Data([1]))])
        fixture.perform { appState.setCertificates(added, of: .workspace(fixture.workspaceId), undoWith: fixture.registrar) }
        #expect(appState.certificates(of: .workspace(fixture.workspaceId)) == added)

        fixture.undoManager.undo()
        #expect(appState.certificates(of: .workspace(fixture.workspaceId))?.isEmpty == true)
        fixture.undoManager.redo()
        #expect(appState.certificates(of: .workspace(fixture.workspaceId)) == added)
    }
}
