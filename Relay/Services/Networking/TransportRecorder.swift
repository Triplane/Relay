import Foundation

/// The part of a session delegate shared by sends and connections: it answers authentication
/// challenges through a `ChallengeResponder`, notes what the response should say about how it was
/// reached (an accepted untrusted certificate, the client certificate presented), and keeps the
/// last task's metrics. Callbacks arrive on URLSession's queues, so everything is behind `lock`.
nonisolated final class TransportRecorder: @unchecked Sendable {
    private let challenges: ChallengeResponder
    private let proxy: String?
    private let lock = NSLock()
    private var collectedMetrics: URLSessionTaskMetrics?
    private var acceptedUntrustedCertificate = false
    private var clientCertificate: String?

    init(challenges: ChallengeResponder, proxy: String?) {
        self.challenges = challenges
        self.proxy = proxy
    }

    func answer(_ challenge: URLAuthenticationChallenge) -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        let answer = challenges.answer(challenge)
        if answer.acceptedUntrustedCertificate {
            lock.withLock { acceptedUntrustedCertificate = true }
        }
        if let presented = answer.clientCertificate {
            lock.withLock { clientCertificate = presented }
        }
        return (answer.disposition, answer.credential)
    }

    func record(_ metrics: URLSessionTaskMetrics) {
        lock.withLock { collectedMetrics = metrics }
    }

    /// The last task's metrics.
    var metrics: URLSessionTaskMetrics? {
        lock.withLock { collectedMetrics }
    }

    /// What the response should say about how it was reached, or nil when there's nothing.
    func connectionInfo(failure: URLError?) -> ConnectionInfo? {
        let (accepted, presented) = lock.withLock { (acceptedUntrustedCertificate, clientCertificate) }
        let info = ConnectionInfo(
            acceptedUntrustedCertificate: accepted,
            errorCode: failure?.code.rawValue,
            proxy: proxy,
            clientCertificate: presented
        )
        return info.isEmpty ? nil : info
    }
}
