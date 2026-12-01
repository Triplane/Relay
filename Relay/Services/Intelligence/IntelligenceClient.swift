import Foundation

/// Why a provider couldn't be used. Messages are one short sentence for Settings → Intelligence.
nonisolated enum IntelligenceError: Error, LocalizedError, Equatable, Sendable {
    case invalidURL
    case missingKey
    case unauthorized
    case notFound
    case http(Int, String?)
    case unreachable(String)
    case unreadable
    case signInFailed(String)
    case signInRejected

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            "Enter an http or https base URL."
        case .missingKey:
            "Enter an API key."
        case .unauthorized:
            "The API key was rejected."
        case .notFound:
            "This server has no models endpoint."
        case .http(let status, let message):
            message.map { "HTTP \(status): \($0)" } ?? "The server returned HTTP \(status)."
        case .unreachable(let message):
            "Couldn't reach the server. \(message)"
        case .unreadable:
            "The server's reply couldn't be read."
        case .signInFailed(let message):
            "OpenRouter didn't sign you in: \(message)"
        case .signInRejected:
            "OpenRouter didn't accept the sign-in."
        }
    }
}

/// Lists a provider's models: `/models` on OpenAI-compatible APIs, Anthropic's `/v1/models` and
/// Gemini's native `/v1beta/models`. Listing is also how a provider's settings are checked. Pure
/// apart from `Transport`, so tests answer for the server.
nonisolated enum IntelligenceClient {
    typealias Transport = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

    static let timeout: TimeInterval = 20

    /// Through `ProxiedTransport`, so Settings → Network's proxy applies. Docs Search uses it too.
    static let urlSessionTransport: Transport = { request in
        try await ProxiedTransport.standard.data(for: request) { failure in
            switch failure {
            case .misconfigured(let message), .unreachable(let message): IntelligenceError.unreachable(message)
            case .unreadable: IntelligenceError.unreadable
            }
        }
    }

    // MARK: - Requests

    /// `base` with `path` appended, after checking it's an http(s) URL with a host. Surrounding
    /// whitespace and trailing slashes are ignored.
    static func endpoint(_ base: String, appending path: String) throws -> URL {
        var trimmed = base.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        guard let components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = components.host, !host.isEmpty,
              components.query == nil, components.fragment == nil,
              let url = URL(string: trimmed + "/" + path) else {
            throw IntelligenceError.invalidURL
        }
        return url
    }

    /// The most pages of models a check reads. Anthropic's and Google's lists are paged.
    static let maximumModelPages = 10

    /// The request for one page of the provider's models. Anthropic's is its own `/v1/models`, with
    /// its key in `x-api-key`; Google's is Gemini's native `/v1beta/models` beside the compatible
    /// endpoint, since that one says nothing about context or output limits.
    static func modelsRequest(for provider: IntelligenceProvider, apiKey: String?, pageToken: String? = nil) throws -> URLRequest {
        let key = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        var request: URLRequest
        switch provider.kind {
        case .anthropic:
            let url = try endpoint(provider.baseURL, appending: "models")
            request = URLRequest(url: url.appendingQuery([("limit", "1000"), ("after_id", pageToken)]), timeoutInterval: timeout)
            if let key { request.setValue(key, forHTTPHeaderField: "x-api-key") }
            request.setValue(AnthropicMessages.apiVersion, forHTTPHeaderField: "anthropic-version")
        case .google:
            let url = try endpoint(googleNativeBase(provider.baseURL), appending: "models")
            request = URLRequest(url: url.appendingQuery([("pageSize", "1000"), ("pageToken", pageToken)]), timeoutInterval: timeout)
            if let key { request.setValue(key, forHTTPHeaderField: "x-goog-api-key") }
        case .openAI, .xAI, .openRouter, .compatible:
            request = URLRequest(url: try endpoint(provider.baseURL, appending: "models"), timeoutInterval: timeout)
            if let key { request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        }
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        addAttribution(to: &request, for: provider.kind)
        return request
    }

    /// Gemini's native API base for its OpenAI-compatible one: `…/v1beta/openai` becomes `…/v1beta`.
    static func googleNativeBase(_ base: String) -> String {
        var trimmed = base.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        if trimmed.hasSuffix("/openai") { trimmed.removeLast("/openai".count) }
        return trimmed
    }

    /// OpenRouter names the calling app from these headers on its activity page.
    static let openRouterAttribution = ["X-Title": "Relay"]

    static func addAttribution(to request: inout URLRequest, for kind: IntelligenceProvider.Kind) {
        guard kind == .openRouter else { return }
        for (field, value) in openRouterAttribution { request.setValue(value, forHTTPHeaderField: field) }
    }

    // MARK: - Responses

    /// The models in a `/models` reply, sorted by id and unique (the first entry for an id wins).
    /// Accepts OpenAI's `{"data": [{"id": …}]}`, which OpenRouter, xAI, Groq, Ollama and LM Studio
    /// also return, or a bare array of the same objects.
    static func parseModels(_ data: Data) throws -> [ProviderModel] {
        let parsed = try? JSONValue.decode(data)
        guard let entries = parsed?["data"]?.arrayValue ?? parsed?.arrayValue else {
            throw IntelligenceError.unreadable
        }
        return sortedUnique(entries.compactMap(ProviderModel.init(entry:)))
    }

    /// One page of a provider's models, and the token for the next page if there is one.
    static func parseModelPage(_ data: Data, for kind: IntelligenceProvider.Kind) throws -> (models: [ProviderModel], next: String?) {
        switch kind {
        case .anthropic:
            // `{"data": [...], "has_more": true, "last_id": "…"}`
            guard let object = (try? JSONValue.decode(data))?.objectValue,
                  let list = object["data"]?.arrayValue else { throw IntelligenceError.unreadable }
            let next = object["has_more"]?.boolValue == true ? object["last_id"]?.stringValue?.nilIfEmpty : nil
            return (list.compactMap(ProviderModel.init(anthropicEntry:)), next)
        case .google:
            // `{"models": [...], "nextPageToken": "…"}`; an account with none leaves `models` out.
            guard let object = (try? JSONValue.decode(data))?.objectValue else {
                throw IntelligenceError.unreadable
            }
            let list = object["models"]?.arrayValue ?? []
            return (list.compactMap(ProviderModel.init(googleEntry:)), object["nextPageToken"]?.stringValue?.nilIfEmpty)
        case .openAI, .xAI, .openRouter, .compatible:
            return (try parseModels(data), nil)
        }
    }

    /// Sorted by id, keeping the first of each id.
    static func sortedUnique(_ models: [ProviderModel]) -> [ProviderModel] {
        var seen = Set<String>()
        return models.filter { seen.insert($0.id).inserted }
            .sorted { $0.id.localizedStandardCompare($1.id) == .orderedAscending }
    }

    /// Throws the error a non-2xx reply stands for.
    static func checkStatus(_ data: Data, _ response: HTTPURLResponse) throws {
        let status = response.statusCode
        guard !(200..<300).contains(status) else { return }
        switch status {
        case 401, 403: throw IntelligenceError.unauthorized
        // Google answers a bad key with 400 `API_KEY_INVALID`.
        case 400 where String(decoding: data, as: UTF8.self).contains("API_KEY_INVALID"):
            throw IntelligenceError.unauthorized
        case 404: throw IntelligenceError.notFound
        default: throw IntelligenceError.http(status, errorMessage(data))
        }
    }

    /// The message in an error body: `error.message`, `error` as a string, or `message`. Gemini's
    /// OpenAI-compatible endpoint can wrap the body in an array.
    static func errorMessage(_ data: Data) -> String? {
        let parsed = try? JSONValue.decode(data)
        guard let object = parsed?.objectValue ?? parsed?.arrayValue?.first?.objectValue else { return nil }
        let message = object["error"]?["message"]?.stringValue
            ?? object["error"]?.stringValue
            ?? object["message"]?.stringValue
        guard let message = message?.trimmingCharacters(in: .whitespacesAndNewlines), !message.isEmpty else { return nil }
        return message
    }

    // MARK: - Calls

    static func listModels(
        for provider: IntelligenceProvider,
        apiKey: String?,
        transport: Transport
    ) async throws -> [ProviderModel] {
        var models: [ProviderModel] = []
        var pageToken: String?
        for _ in 0..<maximumModelPages {
            let request = try modelsRequest(for: provider, apiKey: apiKey, pageToken: pageToken)
            let (data, response) = try await transport(request)
            try checkStatus(data, response)
            let page = try parseModelPage(data, for: provider.kind)
            models += page.models
            guard let next = page.next, next != pageToken else { break }
            pageToken = next
        }
        return sortedUnique(models)
    }
}

private extension String {
    nonisolated var nilIfEmpty: String? { isEmpty ? nil : self }
}

private extension URL {
    /// The URL with these query items added, leaving out those without a value.
    nonisolated func appendingQuery(_ items: [(String, String?)]) -> URL {
        let present = items.compactMap { name, value in value.map { URLQueryItem(name: name, value: $0) } }
        guard !present.isEmpty else { return self }
        return appending(queryItems: present)
    }
}
