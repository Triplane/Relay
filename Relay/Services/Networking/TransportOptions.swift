import Foundation

/// How one send reaches the server, beyond the request itself: its timeout, redirect policy,
/// certificate verification and proxy. `AppState` builds it from the request's resolved settings
/// (`RequestSettings`) and Settings → Network (`transportOptions(for:)`); `NetworkService` applies
/// it to the send's session and delegate, and OAuth 2 token requests use it too.
nonisolated struct TransportOptions: Sendable {
    /// The request timeout in seconds; nil uses Settings → Requests' default.
    var timeout: TimeInterval?
    var redirects = RedirectPolicy()
    var verifiesCertificates = true
    var proxy = ProxyRoute.system
    var certificates = CertificateSelection()

    init(
        timeout: TimeInterval? = nil,
        redirects: RedirectPolicy = RedirectPolicy(),
        verifiesCertificates: Bool = true,
        proxy: ProxyRoute = .system,
        certificates: CertificateSelection = CertificateSelection()
    ) {
        self.timeout = timeout
        self.redirects = redirects
        self.verifiesCertificates = verifiesCertificates
        self.proxy = proxy
        self.certificates = certificates
    }

    init(_ settings: ResolvedRequestSettings, proxy: ProxyRoute = .system, certificates: CertificateSelection = CertificateSelection()) {
        self.init(
            timeout: settings.timeout,
            redirects: settings.redirectPolicy,
            verifiesCertificates: settings.verifiesCertificates,
            proxy: proxy,
            certificates: certificates
        )
    }

    /// How the send answers the server's challenges.
    func challengeResponder(ntlm: NTLMAuth? = nil) -> ChallengeResponder {
        ChallengeResponder(ntlm: ntlm, verifiesCertificates: verifiesCertificates, certificates: certificates)
    }

    /// Loads the client certificate for the first host the request connects to, so one that
    /// can't be read fails the send with its reason rather than going unanswered.
    func checkClientCertificate(for url: URL?) throws {
        guard let url, let host = url.host,
              let certificate = certificates.clientCertificate(host: host, port: CertificateSelection.port(of: url)) else { return }
        _ = try ClientIdentityLoader.identity(for: certificate)
    }

    /// Settings → Network's defaults, through the system's proxy.
    static func configured() -> TransportOptions {
        TransportOptions(.defaults())
    }

    /// An ephemeral session configuration that reaches the network this way.
    func sessionConfiguration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        proxy.apply(to: configuration)
        return configuration
    }
}

/// How a response's connection was made, where that's worth showing: an untrusted certificate
/// that was accepted, the proxy and client certificate it used, or why the send failed. Nil on a response when
/// there's nothing to say.
nonisolated struct ConnectionInfo: Codable, Hashable, Sendable {
    /// The server's certificate failed verification and was accepted because the request turned
    /// verification off.
    var acceptedUntrustedCertificate = false
    /// The `URLError.Code` of a send that failed, for hints such as turning verification off.
    var errorCode: Int?
    /// The custom proxy the send went through, such as "HTTP proxy 127.0.0.1:8080".
    var proxy: String?
    /// The name of the client certificate presented to the server.
    var clientCertificate: String?

    init(acceptedUntrustedCertificate: Bool = false, errorCode: Int? = nil, proxy: String? = nil, clientCertificate: String? = nil) {
        self.acceptedUntrustedCertificate = acceptedUntrustedCertificate
        self.errorCode = errorCode
        self.proxy = proxy
        self.clientCertificate = clientCertificate
    }

    var isEmpty: Bool { self == ConnectionInfo() }

    /// Whether the send failed because the server's certificate wasn't trusted.
    var failedCertificateVerification: Bool {
        guard let errorCode else { return false }
        return Self.certificateErrorCodes.contains(URLError.Code(rawValue: errorCode))
    }

    private static let certificateErrorCodes: Set<URLError.Code> = [
        .serverCertificateUntrusted,
        .serverCertificateHasBadDate,
        .serverCertificateHasUnknownRoot,
        .serverCertificateNotYetValid,
        .secureConnectionFailed,
    ]

    private enum CodingKeys: String, CodingKey {
        case acceptedUntrustedCertificate, errorCode, proxy, clientCertificate
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        acceptedUntrustedCertificate = (try? container.decodeIfPresent(Bool.self, forKey: .acceptedUntrustedCertificate)) ?? false
        errorCode = (try? container.decodeIfPresent(Int.self, forKey: .errorCode)) ?? nil
        proxy = (try? container.decodeIfPresent(String.self, forKey: .proxy)) ?? nil
        clientCertificate = (try? container.decodeIfPresent(String.self, forKey: .clientCertificate)) ?? nil
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        if acceptedUntrustedCertificate {
            try container.encode(true, forKey: .acceptedUntrustedCertificate)
        }
        try container.encodeIfPresent(errorCode, forKey: .errorCode)
        try container.encodeIfPresent(proxy, forKey: .proxy)
        try container.encodeIfPresent(clientCertificate, forKey: .clientCertificate)
    }

    /// Whether the server wanted a client certificate it didn't get.
    var neededClientCertificate: Bool {
        errorCode.map { URLError.Code(rawValue: $0) } == .clientCertificateRequired
            || errorCode.map { URLError.Code(rawValue: $0) } == .clientCertificateRejected
    }
}
