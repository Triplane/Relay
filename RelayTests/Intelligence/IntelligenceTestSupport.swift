import Foundation
@testable import Relay

/// Answers provider requests in tests, recording what was asked.
nonisolated final class StubIntelligenceServer: @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest) async throws -> (Int, String)

    private let lock = NSLock()
    private var handler: Handler
    private var recorded: [URLRequest] = []

    init(_ handler: @escaping Handler) {
        self.handler = handler
    }

    var requests: [URLRequest] { lock.withLock { recorded } }

    func respond(_ handler: @escaping Handler) {
        lock.withLock { self.handler = handler }
    }

    var transport: IntelligenceClient.Transport {
        { [self] request in
            let handler = lock.withLock {
                recorded.append(request)
                return self.handler
            }
            let (status, body) = try await handler(request)
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: [:])!
            return (Data(body.utf8), response)
        }
    }

    static let modelsJSON = #"{"object":"list","data":[{"id":"gpt-5"},{"id":"gpt-5-mini"},{"id":"gpt-4.1"}]}"#
}

nonisolated func httpResponse(_ status: Int, url: String = "https://example.com") -> HTTPURLResponse {
    HTTPURLResponse(url: URL(string: url)!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: [:])!
}

/// A clock tests move by hand.
nonisolated final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current = Date(timeIntervalSince1970: 1_800_000_000)

    var now: Date { lock.withLock { current } }

    func advance(by interval: TimeInterval) {
        lock.withLock { current += interval }
    }
}
