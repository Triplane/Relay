import Foundation

/// How Relay's own calls go out (listing a provider's models, the Agent's model calls, Docs
/// Search): through Settings → Network's proxy, the way URL imports go, on an ephemeral session
/// with no cookies or cache. A request's own transport settings don't apply; these aren't sends.
nonisolated struct ProxiedTransport: Sendable {
    /// Why a call got no reply. Each caller turns it into its own error, through the `error`
    /// argument of `data` and `lines`; cancelling throws `CancellationError` instead.
    enum Failure: Error, Sendable {
        /// Settings → Network's custom proxy can't be used, such as one without a host.
        case misconfigured(String)
        /// The request failed before a reply came, or the reply broke off.
        case unreachable(String)
        /// The reply wasn't HTTP.
        case unreadable
    }

    /// Makes a session for one call, or throws a `Failure`. Tests give one whose configuration
    /// answers for the server.
    var makeSession: @Sendable () throws -> URLSession

    /// Settings → Network's proxy, read for each call.
    static let standard = ProxiedTransport {
        let proxy = ProxyPreferences.route(usesProxy: true, password: { KeychainProxyPasswordStore().load() })
        if case .misconfigured(let message) = proxy {
            throw Failure.misconfigured(message)
        }
        return URLSession(configuration: TransportOptions(proxy: proxy).sessionConfiguration())
    }

    /// The whole reply.
    func data(for request: URLRequest, error makeError: @Sendable (Failure) -> Error) async throws -> (Data, HTTPURLResponse) {
        let session = try session(makeError)
        defer { session.finishTasksAndInvalidate() }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw Self.converted(error, makeError)
        }
        guard let http = response as? HTTPURLResponse else { throw makeError(.unreadable) }
        return (data, http)
    }

    private func session(_ makeError: (Failure) -> Error) throws -> URLSession {
        do {
            return try makeSession()
        } catch let failure as Failure {
            throw makeError(failure)
        } catch {
            throw makeError(.unreachable(error.localizedDescription))
        }
    }

    /// The reply's head, and its body as it arrives, a line (or 4 KB) at a time, so streamed text
    /// shows as it's written.
    func lines(for request: URLRequest, error makeError: @escaping @Sendable (Failure) -> Error) async throws -> (AsyncThrowingStream<Data, Error>, HTTPURLResponse) {
        let session = try session(makeError)
        let bytes: URLSession.AsyncBytes
        let response: URLResponse
        do {
            (bytes, response) = try await session.bytes(for: request)
        } catch {
            session.invalidateAndCancel()
            throw Self.converted(error, makeError)
        }
        guard let http = response as? HTTPURLResponse else {
            session.invalidateAndCancel()
            throw makeError(.unreadable)
        }

        let stream = AsyncThrowingStream<Data, Error> { continuation in
            let task = Task {
                var buffer = Data()
                do {
                    for try await byte in bytes {
                        buffer.append(byte)
                        if byte == 0x0A || buffer.count >= 4096 {
                            continuation.yield(buffer)
                            buffer.removeAll(keepingCapacity: true)
                        }
                    }
                    if !buffer.isEmpty { continuation.yield(buffer) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: Self.converted(error, makeError))
                }
                session.finishTasksAndInvalidate()
            }
            continuation.onTermination = { _ in
                task.cancel()
                session.invalidateAndCancel()
            }
        }
        return (stream, http)
    }

    /// A URLSession error as the caller's error, or `CancellationError` for a cancelled call.
    private static func converted(_ error: Error, _ makeError: (Failure) -> Error) -> Error {
        switch error {
        case let error as URLError where error.code == .cancelled: CancellationError()
        case is CancellationError: CancellationError()
        default: makeError(.unreachable(error.localizedDescription))
        }
    }
}
