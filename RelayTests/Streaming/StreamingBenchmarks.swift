import Foundation
import Testing
@testable import Relay

/// Serves a fixed body in 64 KB chunks, as a fast server would.
private final class BulkBodyProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var body = Data()
    nonisolated(unsafe) static var contentType = "application/octet-stream"

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": Self.contentType])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        var offset = 0
        while offset < Self.body.count {
            let end = min(offset + 64 * 1024, Self.body.count)
            client?.urlProtocol(self, didLoad: Self.body.subdata(in: offset..<end))
            offset = end
        }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

/// Compares `NetworkService`'s delegate-driven loading with `URLSession.data(for:)`, so the
/// streaming path doesn't slow ordinary responses down, and times parsing an event stream.
/// Run in Release with `TEST_RUNNER_RELAY_BENCHMARK=1`.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["RELAY_BENCHMARK"] != nil))
struct StreamingBenchmarks {
    private static let iterations = 5

    private func median(_ durations: [Duration]) -> Duration {
        durations.sorted()[durations.count / 2]
    }

    @Test func timeLoading() async throws {
        let clock = ContinuousClock()
        let network = NetworkService(protocolClasses: [BulkBodyProtocol.self])
        let request = HTTPRequestModel(url: "https://example.com/bulk", workspaceId: UUID())
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [BulkBodyProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }

        var rows = ["body               data(for:)            NetworkService"]
        for megabytes in [1, 20] {
            BulkBodyProtocol.contentType = "application/octet-stream"
            BulkBodyProtocol.body = Data((0..<(megabytes * 1024 * 1024)).map { UInt8(truncatingIfNeeded: $0) })
            var plain: [Duration] = []
            var relay: [Duration] = []
            for _ in 0..<Self.iterations {
                plain.append(try await clock.measure { _ = try await session.data(from: URL(string: "https://example.com/bulk")!) })
                relay.append(await clock.measure { _ = await network.send(request) })
            }
            rows.append("\(megabytes) MB binary".padding(toLength: 19, withPad: " ", startingAt: 0)
                + "\(median(plain))".padding(toLength: 22, withPad: " ", startingAt: 0) + "\(median(relay))")
        }

        BulkBodyProtocol.contentType = "text/event-stream"
        let events = (0..<100_000).map { #"data: {"index": \#($0), "delta": "some streamed text"}"# + "\n\n" }.joined()
        BulkBodyProtocol.body = Data(events.utf8)
        var streamed: [Duration] = []
        for _ in 0..<Self.iterations {
            streamed.append(await clock.measure { _ = await network.send(request) })
        }
        let size = ByteCountFormatter.string(fromByteCount: Int64(events.utf8.count), countStyle: .binary)
        rows.append("100k events (\(size))".padding(toLength: 41, withPad: " ", startingAt: 0) + "\(median(streamed))")

        let table = rows.joined(separator: "\n")
        print(table)
        Attachment.record(table, named: "streaming-timings.txt")
    }
}
