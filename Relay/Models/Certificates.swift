import Foundation

/// A client certificate (mTLS) Relay presents to the hosts it's for: a PKCS#12 identity, kept as
/// imported. It never goes into a workspace folder: it's kept whole in the local secret store.
nonisolated struct ClientCertificate: Codable, Hashable, Identifiable, Sendable {
    var id: UUID
    var name: String
    /// Host patterns it's presented to (`CertificateMatcher`): `api.example.com`,
    /// `*.example.com`, either with an optional `:port`.
    var hosts: [String]
    /// The PKCS#12 (.p12/.pfx) file, base64-encoded.
    var pkcs12: String
    var passphrase: String
    var isEnabled: Bool
    /// The certificate's subject and expiry, read at import, for the list.
    var subject: String
    var expiresAt: Date?

    init(
        id: UUID = UUID(),
        name: String,
        hosts: [String],
        pkcs12: Data,
        passphrase: String,
        isEnabled: Bool = true,
        subject: String = "",
        expiresAt: Date? = nil
    ) {
        self.id = id
        self.name = name
        self.hosts = hosts
        self.pkcs12 = pkcs12.base64EncodedString()
        self.passphrase = passphrase
        self.isEnabled = isEnabled
        self.subject = subject
        self.expiresAt = expiresAt
    }

    var pkcs12Data: Data? { Data(base64Encoded: pkcs12) }

    /// Still sealed from another Mac, so it can't be presented.
    var isLocked: Bool { FieldCipher.isSealed(pkcs12) || FieldCipher.isSealed(passphrase) }
}

/// A CA certificate trusted, on top of the system's roots, for the hosts it's for, such as a
/// company or local development CA. Not secret, so it's stored as is.
nonisolated struct TrustedCertificate: Codable, Hashable, Identifiable, Sendable {
    var id: UUID
    var name: String
    /// Host patterns it's trusted for; empty trusts it for every host.
    var hosts: [String]
    /// The DER certificate, base64-encoded.
    var der: String
    var isEnabled: Bool
    var subject: String
    var expiresAt: Date?

    init(
        id: UUID = UUID(),
        name: String,
        hosts: [String] = [],
        der: Data,
        isEnabled: Bool = true,
        subject: String = "",
        expiresAt: Date? = nil
    ) {
        self.id = id
        self.name = name
        self.hosts = hosts
        self.der = der.base64EncodedString()
        self.isEnabled = isEnabled
        self.subject = subject
        self.expiresAt = expiresAt
    }

    var derData: Data? { Data(base64Encoded: der) }
}

/// The certificates set on globals or a workspace. Left out of their JSON while empty.
nonisolated struct CertificateSettings: Codable, Hashable, Sendable {
    var clientCertificates: [ClientCertificate] = []
    var trustedCertificates: [TrustedCertificate] = []

    init(clientCertificates: [ClientCertificate] = [], trustedCertificates: [TrustedCertificate] = []) {
        self.clientCertificates = clientCertificates
        self.trustedCertificates = trustedCertificates
    }

    var isEmpty: Bool { clientCertificates.isEmpty && trustedCertificates.isEmpty }

    private enum CodingKeys: String, CodingKey {
        case clientCertificates, trustedCertificates
    }

    /// A list this build can't read is dropped rather than failing the file it's in.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        clientCertificates = (try? container.decodeIfPresent([ClientCertificate].self, forKey: .clientCertificates)) ?? []
        trustedCertificates = (try? container.decodeIfPresent([TrustedCertificate].self, forKey: .trustedCertificates)) ?? []
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        if !clientCertificates.isEmpty { try container.encode(clientCertificates, forKey: .clientCertificates) }
        if !trustedCertificates.isEmpty { try container.encode(trustedCertificates, forKey: .trustedCertificates) }
    }
}

/// Which certificates apply to a host. A pattern is a host name, optionally starting with `*.`
/// to match its subdomains (not the name itself), and optionally ending with `:port`. Hosts compare
/// without case, and a pattern without a port matches any port.
nonisolated enum CertificateMatcher {
    /// How closely a pattern matches, higher first, or nil when it doesn't: an exact host with its
    /// port, an exact host, a wildcard with the port, then a wildcard.
    static func specificity(of pattern: String, host: String, port: Int) -> Int? {
        var patternHost = pattern.trimmingCharacters(in: .whitespaces).lowercased()
        var patternPort: Int?
        if let colon = patternHost.lastIndex(of: ":"), let parsed = Int(patternHost[patternHost.index(after: colon)...]) {
            patternPort = parsed
            patternHost = String(patternHost[..<colon])
        }
        guard !patternHost.isEmpty else { return nil }
        if let patternPort, patternPort != port { return nil }
        let host = host.lowercased()
        let portBonus = patternPort == nil ? 0 : 1
        if patternHost == host { return 3 + portBonus }
        if patternHost.hasPrefix("*."), host.hasSuffix(patternHost.dropFirst()) { return 1 + portBonus }
        return nil
    }

    /// The client certificate to present to a host: the workspace's closest match, else the
    /// globals'. Turned off and locked certificates are skipped.
    static func clientCertificate(host: String, port: Int, levels: [[ClientCertificate]]) -> ClientCertificate? {
        for certificates in levels {
            let best = certificates
                .filter { $0.isEnabled && !$0.isLocked }
                .compactMap { certificate in
                    certificate.hosts.compactMap { specificity(of: $0, host: host, port: port) }.max().map { (certificate, $0) }
                }
                .max { $0.1 < $1.1 }
            if let best { return best.0 }
        }
        return nil
    }

    /// The CA certificates trusted for a host, from every level.
    static func trustedCertificates(host: String, port: Int, levels: [[TrustedCertificate]]) -> [TrustedCertificate] {
        levels.flatMap { $0 }.filter { certificate in
            certificate.isEnabled && (certificate.hosts.isEmpty || certificate.hosts.contains { specificity(of: $0, host: host, port: port) != nil })
        }
    }

    /// The hosts in a list typed as text, separated by commas, spaces or new lines.
    static func hosts(in text: String) -> [String] {
        ProxyServer.bypassHosts(in: text)
    }
}
