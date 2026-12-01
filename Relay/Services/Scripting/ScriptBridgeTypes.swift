import Foundation

/// A request as scripts see it, passed to and from JavaScript as JSON. Rows keep their ids so an
/// edited request can be mapped back onto the model without losing descriptions or file bookmarks.
nonisolated struct ScriptRequestData: Codable, Equatable, Sendable {
    struct Row: Codable, Equatable, Sendable {
        var id: String?
        var key: String
        var value: String
        var enabled: Bool

        init(id: String? = nil, key: String, value: String, enabled: Bool = true) {
            self.id = id
            self.key = key
            self.value = value
            self.enabled = enabled
        }

        private enum CodingKeys: String, CodingKey {
            case id, key, value, enabled
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            id = try container.decodeIfPresent(String.self, forKey: .id)
            key = (try? container.decodeIfPresent(String.self, forKey: .key)) ?? ""
            value = Self.decodeLooseString(container, .value)
            enabled = (try? container.decodeIfPresent(Bool.self, forKey: .enabled)) ?? true
        }

        private static func decodeLooseString(_ container: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys) -> String {
            if let string = try? container.decodeIfPresent(String.self, forKey: key) { return string }
            if let number = try? container.decodeIfPresent(Double.self, forKey: key) {
                return number.rounded() == number && abs(number) < 1e15 ? String(Int64(number)) : String(number)
            }
            if let bool = try? container.decodeIfPresent(Bool.self, forKey: key) { return String(bool) }
            return ""
        }
    }

    struct FormRow: Codable, Equatable, Sendable {
        var id: String?
        var key: String
        var value: String
        /// "text" or "file".
        var type: String
        var enabled: Bool
        var fileName: String?
        var contentType: String?

        init(id: String? = nil, key: String, value: String, type: String = "text", enabled: Bool = true, fileName: String? = nil, contentType: String? = nil) {
            self.id = id
            self.key = key
            self.value = value
            self.type = type
            self.enabled = enabled
            self.fileName = fileName
            self.contentType = contentType
        }

        private enum CodingKeys: String, CodingKey {
            case id, key, value, type, enabled, fileName, contentType
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            id = try container.decodeIfPresent(String.self, forKey: .id)
            key = (try? container.decodeIfPresent(String.self, forKey: .key)) ?? ""
            value = (try? container.decodeIfPresent(String.self, forKey: .value)) ?? ""
            type = (try? container.decodeIfPresent(String.self, forKey: .type)) ?? "text"
            enabled = (try? container.decodeIfPresent(Bool.self, forKey: .enabled)) ?? true
            fileName = try? container.decodeIfPresent(String.self, forKey: .fileName)
            contentType = try? container.decodeIfPresent(String.self, forKey: .contentType)
        }
    }

    /// Postman's `graphql` body: the query and the variables' JSON text, plus Relay's operation name.
    struct GraphQL: Codable, Equatable, Sendable {
        var query: String
        var variables: String
        var operationName: String?

        init(query: String, variables: String, operationName: String? = nil) {
            self.query = query
            self.variables = variables
            self.operationName = operationName
        }

        private enum CodingKeys: String, CodingKey {
            case query, variables, operationName
        }

        /// A script may set the variables as an object rather than JSON text.
        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            query = (try? container.decodeIfPresent(String.self, forKey: .query)) ?? ""
            variables = switch try? container.decodeIfPresent(JSONValue.self, forKey: .variables) {
            case nil, .null?: ""
            case .string(let text)?: text
            case let value?: value.encodedString(pretty: true)
            }
            operationName = try? container.decodeIfPresent(String.self, forKey: .operationName)
        }
    }

    struct Body: Codable, Equatable, Sendable {
        /// "none", "raw", "urlencoded", "formdata" or "graphql".
        var mode: String
        var raw: String?
        /// For raw bodies: "json", "text", "xml", "html" or "javascript".
        var language: String?
        /// For raw non-JSON bodies, the Content-Type Relay sends.
        var contentType: String?
        var urlencoded: [Row]?
        var formdata: [FormRow]?
        var graphql: GraphQL?

        init(mode: String = "none", raw: String? = nil, language: String? = nil, contentType: String? = nil, urlencoded: [Row]? = nil, formdata: [FormRow]? = nil, graphql: GraphQL? = nil) {
            self.mode = mode
            self.raw = raw
            self.language = language
            self.contentType = contentType
            self.urlencoded = urlencoded
            self.formdata = formdata
            self.graphql = graphql
        }
    }

    var id: String
    var name: String
    var method: String
    var url: String
    var headers: [Row]
    var query: [Row]
    var body: Body
}

/// A response as post-response scripts see it.
nonisolated struct ScriptResponseData: Codable, Equatable, Sendable {
    struct Header: Codable, Equatable, Sendable {
        var key: String
        var value: String
    }

    struct Cookie: Codable, Equatable, Sendable {
        var name: String
        var value: String
        var domain: String?
        var path: String?
        var expires: Double?
        var httpOnly: Bool
        var secure: Bool
    }

    var code: Int
    var status: String
    var headers: [Header]
    var body: String
    /// True when the body was too large to hand to scripts; `text()` and `json()` then throw.
    var bodyTooLarge: Bool
    /// Milliseconds.
    var responseTime: Double
    var responseSize: Int64
    var mimeType: String?
    var cookies: [Cookie]
    /// A streamed response's server-sent events, for `response.events()`. Nil when it didn't stream.
    var events: [Event]?
    /// True when the events were too large to hand to scripts; `events()` then throws.
    var eventsTooLarge: Bool?

    /// One event as `response.events()` returns it.
    struct Event: Codable, Equatable, Sendable {
        var event: String
        var data: String
        var id: String?
        var retry: Int?
        /// Milliseconds since the stream opened.
        var time: Double
    }
}

/// `pm.info`.
nonisolated struct ScriptInfo: Codable, Equatable, Sendable {
    var requestName: String
    var requestId: String
    var collectionName: String?
    var iteration: Int = 0
    var iterationCount: Int = 1
}

/// One level of a phase as JavaScript sees it.
nonisolated struct ScriptLevelDescriptor: Codable, Equatable, Sendable {
    var index: Int
    var kind: String
    var ownerId: String
    var ownerName: String
    var url: String
    var source: String
}

/// Limits that keep a script from flooding the app.
nonisolated enum ScriptLimits {
    /// Bodies larger than this aren't handed to scripts.
    static let maximumBodyBytes = 50 * 1024 * 1024
    /// `sendRequest` calls allowed per phase.
    static let maximumSendsPerPhase = 50
    /// Runaway threads abandoned before an engine stops running scripts until relaunch. Request
    /// scripts and code generators count theirs separately.
    static let maximumAbandonedSessions = 4
    /// How long a script still running at its deadline gets before it's taken for a runaway: it
    /// might only be slow (a big `JSON.parse` at the deadline).
    static let runawayGracePeriod: TimeInterval = 1

    static let scriptsDisabledByRunawaysMessage = "Scripts are turned off until Relay restarts, because several scripts didn't finish and are still running in the background."
    static let generatorsDisabledByRunawaysMessage = "Generators are turned off until Relay restarts, because several generators didn't finish and are still running in the background."
}
