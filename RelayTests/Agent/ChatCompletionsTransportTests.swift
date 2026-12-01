import Foundation
import Network
import Testing
@testable import Relay

/// Answers one HTTP request with an event stream, written in parts with a pause between them, so
/// the real URLSession transport is exercised rather than a stub.
private final class EventStreamServer: @unchecked Sendable {
    private let listener: NWListener
    private let parts: [String]
    private let lock = NSLock()
    private var received = ""

    init(parts: [String]) throws {
        self.parts = parts
        listener = try NWListener(using: .tcp, on: .any)
    }

    var request: String { lock.withLock { received } }

    func start() async -> UInt16 {
        listener.newConnectionHandler = { [self] connection in
            connection.start(queue: .global())
            connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [self] data, _, _, _ in
                lock.withLock { received = String(decoding: data ?? Data(), as: UTF8.self) }
                let head = "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nConnection: close\r\n\r\n"
                send(([head] + parts)[...], on: connection)
            }
        }
        return await withCheckedContinuation { continuation in
            listener.stateUpdateHandler = { [listener] state in
                if case .ready = state, let port = listener.port?.rawValue {
                    listener.stateUpdateHandler = nil
                    continuation.resume(returning: port)
                }
            }
            listener.start(queue: .global())
        }
    }

    private func send(_ remaining: ArraySlice<String>, on connection: NWConnection) {
        guard let part = remaining.first else {
            connection.send(content: nil, isComplete: true, completion: .contentProcessed { _ in connection.cancel() })
            return
        }
        connection.send(content: Data(part.utf8), completion: .contentProcessed { [self] _ in
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.05) {
                self.send(remaining.dropFirst(), on: connection)
            }
        })
    }

    func stop() {
        listener.cancel()
    }
}

private actor Deltas {
    private(set) var values: [AgentModelDelta] = []
    func add(_ delta: AgentModelDelta) { values.append(delta) }
}

struct ChatCompletionsTransportTests {
    @Test func streamsThroughURLSession() async throws {
        let server = try EventStreamServer(parts: [
            "data: {\"choices\":[{\"delta\":{\"content\":\"Hel\"},\"finish_reason\":null}]}\n\n",
            // An event cut in half across two writes.
            "data: {\"choices\":[{\"delta\":{\"content\":\"lo\"},",
            "\"finish_reason\":\"stop\"}]}\n\ndata: [DONE]\n\n",
        ])
        defer { server.stop() }
        let port = await server.start()

        var provider = IntelligenceProvider.Preset.ollama.makeProvider()
        provider.baseURL = "http://127.0.0.1:\(port)/v1"
        let client = AgentController.makeClient(provider: provider, apiKey: nil, model: ProviderModel(id: "local"))
        let deltas = Deltas()

        let reply = try await client.complete(AgentModelRequest(system: "s", messages: [.user("hi")], tools: [])) {
            await deltas.add($0)
        }

        #expect(reply.text == "Hello")
        #expect(reply.finish == .stop)
        #expect(server.request.hasPrefix("POST /v1/chat/completions HTTP/1.1"))
        // More than one delta means text arrived while the reply was still being written.
        #expect(await deltas.values.count > 1)
    }
}
