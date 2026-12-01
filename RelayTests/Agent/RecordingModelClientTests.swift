import Foundation
import Synchronization
import Testing
@testable import Relay

/// The Developer menu's Copy Last Model Request (`RecordingModelClient`, `AgentModelRequestSnapshot`).
struct RecordingModelClientTests {
    private struct Refused: Error {}

    private let request = AgentModelRequest(system: "sys", messages: [.user("hi")], tools: [])

    private func driver(apiKey: String?) -> ModelTurnDriver {
        ModelTurnDriver(
            provider: IntelligenceProvider.Preset.anthropic.makeProvider(),
            apiKey: apiKey,
            adapter: AnthropicMessagesAdapter(model: ProviderModel(id: "claude-opus-5-5")),
            transport: { _ in throw Refused() }
        )
    }

    @Test func recordsTheRequestWithTheKeyRedacted() async throws {
        let recorded = Mutex<AgentModelRequestSnapshot?>(nil)
        let client = RecordingModelClient(inner: driver(apiKey: "sk-ant-secret"), isEnabled: true) { snapshot in
            recorded.withLock { $0 = snapshot }
        }
        await #expect(throws: Refused.self) {
            try await client.complete(request, onDelta: { _ in })
        }

        let snapshot = try #require(recorded.withLock { $0 })
        #expect(snapshot.method == "POST")
        #expect(snapshot.url.hasSuffix("/v1/messages"))
        #expect(snapshot.headers["x-api-key"] == AgentModelRequestSnapshot.redactedKey)
        #expect(!snapshot.json.encodedString().contains("sk-ant-secret"))
        #expect(snapshot.body["system"] != nil)
        #expect(snapshot.body["messages"]?.arrayValue?.isEmpty == false)
    }

    @Test func recordsNothingWhenOff() async {
        let recorded = Mutex(false)
        let client = RecordingModelClient(inner: driver(apiKey: "sk-ant"), isEnabled: false) { _ in
            recorded.withLock { $0 = true }
        }
        await #expect(throws: Refused.self) {
            try await client.complete(request, onDelta: { _ in })
        }
        #expect(!recorded.withLock { $0 })
    }
}
