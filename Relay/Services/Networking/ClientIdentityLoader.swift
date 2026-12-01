import Foundation
import Security

/// A client certificate ready to present: its identity and the rest of its chain.
nonisolated struct ClientIdentity: @unchecked Sendable {
    let identity: SecIdentity
    let chain: [SecCertificate]
    let name: String

    var credential: URLCredential {
        // CFNetwork reads the first element of a certificate array it's given, so an identity
        // without intermediates passes none rather than an empty one, which crashes.
        URLCredential(identity: identity, certificates: chain.isEmpty ? nil : chain, persistence: .forSession)
    }
}

/// A certificate that couldn't be read, or whose passphrase is wrong.
nonisolated struct CertificateError: LocalizedError, Equatable {
    var message: String

    init(_ message: String) {
        self.message = message
    }

    var errorDescription: String? { message }
}

/// Reads PKCS#12 identities and CA certificates. Identities are imported in memory only, so
/// nothing is added to the keychain, and kept for reuse by certificate and contents.
nonisolated enum ClientIdentityLoader {
    /// What the certificates list shows for one.
    struct Summary: Equatable {
        var subject: String
        var expiresAt: Date?
    }

    private static let lock = NSLock()
    /// Imported identities by certificate, with the file and passphrase they came from.
    nonisolated(unsafe) private static var cache: [UUID: (source: Int, identity: ClientIdentity)] = [:]

    /// The identity a client certificate holds.
    static func identity(for certificate: ClientCertificate) throws -> ClientIdentity {
        var hasher = Hasher()
        hasher.combine(certificate.pkcs12)
        hasher.combine(certificate.passphrase)
        let source = hasher.finalize()
        if let cached = lock.withLock({ cache[certificate.id] }), cached.source == source { return cached.identity }
        guard let data = certificate.pkcs12Data else {
            throw CertificateError("Client certificate “\(certificate.name)” can't be read. Add it again in the Workspaces window.")
        }
        let (identity, chain) = try importIdentity(data, passphrase: certificate.passphrase, name: certificate.name)
        let loaded = ClientIdentity(identity: identity, chain: chain, name: certificate.name)
        lock.withLock { cache[certificate.id] = (source, loaded) }
        return loaded
    }

    /// Forgets the identities of certificates that aren't in `ids`, so a removed certificate's
    /// decrypted identity doesn't stay in memory.
    static func retainIdentities(for ids: Set<UUID>) {
        lock.withLock {
            guard cache.keys.contains(where: { !ids.contains($0) }) else { return }
            cache = cache.filter { ids.contains($0.key) }
        }
    }

    /// Whether a certificate's identity is cached, for tests.
    static func isCached(_ id: UUID) -> Bool {
        lock.withLock { cache[id] != nil }
    }

    /// Checks a PKCS#12 file and its passphrase, for importing one.
    static func summary(ofPKCS12 data: Data, passphrase: String, name: String = "The certificate") throws -> Summary {
        let (identity, _) = try importIdentity(data, passphrase: passphrase, name: name)
        var certificate: SecCertificate?
        SecIdentityCopyCertificate(identity, &certificate)
        guard let certificate else { throw CertificateError("\(name) has no certificate.") }
        return summary(of: certificate)
    }

    private static func importIdentity(_ data: Data, passphrase: String, name: String) throws -> (SecIdentity, [SecCertificate]) {
        var items: CFArray?
        let options: [String: Any] = [
            kSecImportExportPassphrase as String: passphrase,
            kSecImportToMemoryOnly as String: true,
        ]
        let status = SecPKCS12Import(data as CFData, options as CFDictionary, &items)
        switch status {
        case errSecSuccess:
            break
        case errSecAuthFailed, errSecPkcs12VerifyFailure:
            throw CertificateError("The passphrase for client certificate “\(name)” is wrong.")
        default:
            let reason = SecCopyErrorMessageString(status, nil) as String? ?? "OSStatus \(status)"
            throw CertificateError("Client certificate “\(name)” isn't a PKCS#12 file Relay can read: \(reason)")
        }
        guard let first = (items as? [[String: Any]])?.first,
              let identityValue = first[kSecImportItemIdentity as String] else {
            throw CertificateError("Client certificate “\(name)” has no private key and certificate pair.")
        }
        // swiftlint:disable:next force_cast
        let identity = identityValue as! SecIdentity
        var leaf: SecCertificate?
        SecIdentityCopyCertificate(identity, &leaf)
        let chain = (first[kSecImportItemCertChain as String] as? [SecCertificate] ?? [])
            .filter { certificate in leaf.map { !CFEqual($0, certificate) } ?? true }
        return (identity, chain)
    }

    // MARK: - CA Certificates

    /// The DER certificates in a PEM or DER file, in order.
    static func certificates(inPEMOrDER data: Data) throws -> [Data] {
        if let text = String(data: data, encoding: .utf8), text.contains("-----BEGIN CERTIFICATE-----") {
            let blocks = text.components(separatedBy: "-----BEGIN CERTIFICATE-----").dropFirst()
            let ders = blocks.compactMap { block -> Data? in
                guard let body = block.components(separatedBy: "-----END CERTIFICATE-----").first else { return nil }
                return Data(base64Encoded: body.components(separatedBy: .whitespacesAndNewlines).joined())
            }
            guard !ders.isEmpty, ders.allSatisfy({ SecCertificateCreateWithData(nil, $0 as CFData) != nil }) else {
                throw CertificateError("The file's certificates can't be read.")
            }
            return ders
        }
        guard SecCertificateCreateWithData(nil, data as CFData) != nil else {
            throw CertificateError("The file isn't a PEM or DER certificate.")
        }
        return [data]
    }

    static func summary(ofDER der: Data) -> Summary? {
        SecCertificateCreateWithData(nil, der as CFData).map(summary(of:))
    }

    private static func summary(of certificate: SecCertificate) -> Summary {
        Summary(
            subject: SecCertificateCopySubjectSummary(certificate) as String? ?? "",
            expiresAt: SecCertificateCopyNotValidAfterDate(certificate) as Date?
        )
    }
}

/// The certificates a send can use: client certificates and CA certificates from the request's
/// workspace and then globals, matched to each host it connects to.
nonisolated struct CertificateSelection: Sendable {
    /// Client certificates by level, the workspace's first.
    var clientLevels: [[ClientCertificate]] = []
    var trustedLevels: [[TrustedCertificate]] = []

    func clientCertificate(host: String, port: Int) -> ClientCertificate? {
        CertificateMatcher.clientCertificate(host: host, port: port, levels: clientLevels)
    }

    /// The CA certificates trusted for a host, ready to add to its trust evaluation.
    func anchors(host: String, port: Int) -> [SecCertificate] {
        CertificateMatcher.trustedCertificates(host: host, port: port, levels: trustedLevels)
            .compactMap { $0.derData.flatMap { SecCertificateCreateWithData(nil, $0 as CFData) } }
    }

    /// The port a URL connects to.
    static func port(of url: URL) -> Int {
        URLOrigin.connectionPort(of: url)
    }
}
