import Foundation
import Security

/// How a send answers challenges from the URL loading system.
///
/// - NTLM is a connection-level handshake that URLSession performs itself, so Relay only supplies
///   the credential; every other HTTP scheme gets the 401 back, which Digest then answers itself.
/// - Server trust is the system's evaluation, with the CA certificates trusted for the host added
///   as anchors, unless the request turned certificate verification off, in which case a
///   certificate that fails it is accepted and the response says so.
/// - A server that asks for a client certificate gets the one matched to its host, if any.
nonisolated struct ChallengeResponder: Sendable {
    var ntlm: NTLMAuth?
    var verifiesCertificates = true
    var certificates = CertificateSelection()

    /// A challenge's answer, whether it accepted a certificate the system doesn't trust, and the
    /// client certificate it presented.
    struct Answer {
        var disposition: URLSession.AuthChallengeDisposition
        var credential: URLCredential?
        var acceptedUntrustedCertificate = false
        var clientCertificate: String?
    }

    func answer(_ challenge: URLAuthenticationChallenge) -> Answer {
        let space = challenge.protectionSpace
        if space.authenticationMethod == NSURLAuthenticationMethodServerTrust, let trust = space.serverTrust {
            return answerServerTrust(trust, host: space.host, port: space.port)
        }
        if space.authenticationMethod == NSURLAuthenticationMethodClientCertificate {
            return answerClientCertificate(host: space.host, port: space.port)
        }
        let (disposition, credential) = Self.response(
            authenticationMethod: space.authenticationMethod,
            previousFailureCount: challenge.previousFailureCount,
            auth: ntlm
        )
        return Answer(disposition: disposition, credential: credential)
    }

    /// The answer to a server trust challenge.
    func answerServerTrust(_ trust: SecTrust, host: String, port: Int) -> Answer {
        let anchors = certificates.anchors(host: host, port: port)
        if !anchors.isEmpty {
            // The system's roots stay trusted alongside the added ones.
            SecTrustSetAnchorCertificates(trust, anchors as CFArray)
            SecTrustSetAnchorCertificatesOnly(trust, false)
            if SecTrustEvaluateWithError(trust, nil) {
                return Answer(disposition: .useCredential, credential: URLCredential(trust: trust))
            }
        }
        // Verification on: the system evaluates and fails the load itself, with its own error.
        guard !verifiesCertificates else { return Answer(disposition: .performDefaultHandling) }
        let trusted = anchors.isEmpty && SecTrustEvaluateWithError(trust, nil)
        return Answer(
            disposition: .useCredential,
            credential: URLCredential(trust: trust),
            acceptedUntrustedCertificate: !trusted
        )
    }

    /// The answer when a server asks for a client certificate: the one matched to its host, or
    /// none. One that can't be loaded was already reported before the send started, for its
    /// first host.
    func answerClientCertificate(host: String, port: Int) -> Answer {
        guard let certificate = certificates.clientCertificate(host: host, port: port),
              let identity = try? ClientIdentityLoader.identity(for: certificate) else {
            return Answer(disposition: .performDefaultHandling)
        }
        return Answer(disposition: .useCredential, credential: identity.credential, clientCertificate: certificate.name)
    }

    /// The answer to an HTTP authentication challenge (anything but server trust).
    static func response(
        authenticationMethod: String,
        previousFailureCount: Int,
        auth: NTLMAuth?
    ) -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        switch authenticationMethod {
        case NSURLAuthenticationMethodNTLM:
            // Once the server has refused the credential, stop, so the 401 comes back rather
            // than the handshake repeating.
            guard let auth, previousFailureCount == 0 else { return (.rejectProtectionSpace, nil) }
            return (.useCredential, URLCredential(user: auth.qualifiedUsername, password: auth.password, persistence: .none))
        case NSURLAuthenticationMethodNegotiate:
            // Kerberos isn't supported; declining lets the system fall back to NTLM when the
            // server offers both.
            return (.rejectProtectionSpace, nil)
        default:
            // Basic and Digest find no stored credential and return the 401.
            return (.performDefaultHandling, nil)
        }
    }
}
