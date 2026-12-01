import Foundation

/// A model request as the Developer menu's Copy Last Model Request shows it: where it went, its
/// headers with the API key replaced, and its body.
nonisolated struct AgentModelRequestSnapshot: Sendable, Equatable {
    var sentAt: Date
    var method: String
    var url: String
    var headers: [String: String]
    var body: JSONValue

    static let redactedKey = "[redacted]"

    /// `urlRequest` with `apiKey`, wherever it appears in a header, replaced by `redactedKey`.
    init(_ urlRequest: URLRequest, apiKey: String?, sentAt: Date = Date()) {
        self.sentAt = sentAt
        method = urlRequest.httpMethod ?? "POST"
        url = urlRequest.url?.absoluteString ?? ""
        let key = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        headers = (urlRequest.allHTTPHeaderFields ?? [:]).mapValues { value in
            key.isEmpty ? value : value.replacingOccurrences(of: key, with: Self.redactedKey)
        }
        body = urlRequest.httpBody.flatMap { try? JSONValue.decode($0) }
            ?? .string(urlRequest.httpBody.map { String(decoding: $0, as: UTF8.self) } ?? "")
    }

    var json: JSONValue {
        .object([
            "sentAt": .string(ISO8601DateFormatter().string(from: sentAt)),
            "method": .string(method),
            "url": .string(url),
            "headers": .object(headers.mapValues(JSONValue.string)),
            "body": body,
        ])
    }
}

/// Passes each model call to `inner`, first recording the request a `ModelTurnDriver` is about to
/// send, when `isEnabled` (read as the turn starts). What's recorded is the call's first attempt: a retry is the same
/// request, while a recovery or a paused reply's continuation changes it a little.
nonisolated struct RecordingModelClient: AgentModelClient {
    let inner: any AgentModelClient
    let isEnabled: Bool
    let record: @Sendable (AgentModelRequestSnapshot) async -> Void

    func complete(
        _ request: AgentModelRequest,
        onDelta: @escaping @Sendable (AgentModelDelta) async -> Void
    ) async throws -> AgentModelReply {
        if isEnabled, let driver = inner as? ModelTurnDriver,
           let urlRequest = try? driver.urlRequest(for: request) {
            await record(AgentModelRequestSnapshot(urlRequest, apiKey: driver.apiKey))
        }
        return try await inner.complete(request, onDelta: onDelta)
    }
}
