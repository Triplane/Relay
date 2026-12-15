import Foundation

nonisolated enum RequestBody: Codable, Hashable, Sendable {
    case none
    case json(String)
    case formURLEncoded([KeyValuePair])
    case multipartFormData([MultipartPart])
    case raw(String, contentType: String)
    /// Sent as a JSON payload of `{query, operationName, variables}`. `HTTPRequestModel` writes it
    /// to disk as that JSON body plus a sibling `graphQL` key, so older builds still load it.
    case graphQL(GraphQLBody)

    var displayName: String {
        switch self {
        case .none: "None"
        case .json: "JSON"
        case .formURLEncoded: "Form URL-Encoded"
        case .multipartFormData: "Multipart Form"
        case .raw: "Text"
        case .graphQL: "GraphQL"
        }
    }

    var hasRequestBody: Bool {
        switch self {
        case .none: false
        case .json, .formURLEncoded, .multipartFormData, .raw, .graphQL: true
        }
    }

    enum BodyType: String, CaseIterable, Identifiable {
        case none = "None"
        case raw = "Text"
        case json = "JSON"
        case graphQL = "GraphQL"
        case formURLEncoded = "Form URL-Encoded"
        case multipartFormData = "Multipart Form"

        var id: String { rawValue }
    }

    /// True when there's nothing worth keeping: no text, no named or filled rows, and the
    /// default content type.
    var isEmpty: Bool {
        switch self {
        case .none:
            true
        case .json(let text):
            text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .raw(let text, let contentType):
            text.isEmpty && [Self.defaultRawContentType, ""].contains(contentType.trimmingCharacters(in: .whitespaces))
        case .formURLEncoded(let pairs):
            pairs.allSatisfy { $0.key.isEmpty && $0.value.isEmpty && $0.description.isEmpty }
        case .multipartFormData(let parts):
            parts.allSatisfy { !$0.isFile && $0.name.isEmpty && $0.value.isEmpty }
        case .graphQL(let graphQL):
            [graphQL.query, graphQL.variables, graphQL.operationName]
                .allSatisfy { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        }
    }

    static let defaultRawContentType = "text/plain"

    /// A body of `type` carrying over what `body` can give it: GraphQL's payload as JSON, or a
    /// JSON GraphQL payload lifted into its parts. Anything else starts empty.
    static func converting(_ body: RequestBody, to type: BodyType) -> RequestBody {
        switch type {
        case .none:
            return .none
        case .json:
            if case .graphQL(let graphQL) = body { return .json(graphQL.formattedPayload) }
            return .json("")
        case .graphQL:
            if case .json(let text) = body, let lifted = GraphQLBody(payload: text) { return .graphQL(lifted) }
            return .graphQL(GraphQLBody())
        case .formURLEncoded:
            return .formURLEncoded([])
        case .multipartFormData:
            return .multipartFormData([])
        case .raw:
            return .raw("", contentType: defaultRawContentType)
        }
    }

    /// The same body with every text it sends transformed, for sealing history. Content types,
    /// part names and file bookmarks stay as they are.
    func mapTexts(_ transform: (String) -> String) -> RequestBody {
        switch self {
        case .none:
            return .none
        case .json(let text):
            return .json(transform(text))
        case .raw(let text, let contentType):
            return .raw(transform(text), contentType: contentType)
        case .formURLEncoded(let pairs):
            return .formURLEncoded(pairs.map { pair in
                var pair = pair
                pair.value = transform(pair.value)
                return pair
            })
        case .multipartFormData(let parts):
            return .multipartFormData(parts.map { part in
                var part = part
                part.value = transform(part.value)
                return part
            })
        case .graphQL(var graphQL):
            graphQL.query = transform(graphQL.query)
            graphQL.variables = transform(graphQL.variables)
            return .graphQL(graphQL)
        }
    }

    var bodyType: BodyType {
        switch self {
        case .none: .none
        case .json: .json
        case .formURLEncoded: .formURLEncoded
        case .multipartFormData: .multipartFormData
        case .raw: .raw
        case .graphQL: .graphQL
        }
    }
}

/// A GraphQL operation sent over HTTP: the document, its variables and which operation to run.
nonisolated struct GraphQLBody: Codable, Hashable, Sendable {
    var query: String
    /// JSON text, kept verbatim: it may hold unquoted `{{tokens}}` that only become valid JSON once
    /// substituted.
    var variables: String
    /// Empty means "let the server pick", which works when the document has one operation.
    var operationName: String

    init(query: String = "", variables: String = "", operationName: String = "") {
        self.query = query
        self.variables = variables
        self.operationName = operationName
    }

    private enum CodingKeys: String, CodingKey {
        case query, variables, operationName
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        query = try container.decodeIfPresent(String.self, forKey: .query) ?? ""
        variables = try container.decodeIfPresent(String.self, forKey: .variables) ?? ""
        operationName = try container.decodeIfPresent(String.self, forKey: .operationName) ?? ""
    }

    /// Why the variables can't be sent.
    struct VariablesError: Error, Equatable, LocalizedError {
        var message: String
        var errorDescription: String? { message }
    }

    var hasVariables: Bool {
        !variables.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// The JSON payload, with `operationName` left out while empty and `variables` while blank.
    /// The variables are spliced in as written, so unresolved `{{tokens}}` survive for export and
    /// for older builds reading the JSON fallback.
    var payload: String {
        var members = [#""query":"# + Self.jsonString(query)]
        if !operationName.isEmpty {
            members.append(#""operationName":"# + Self.jsonString(operationName))
        }
        if hasVariables {
            members.append(#""variables":"# + variables.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return "{" + members.joined(separator: ",") + "}"
    }

    /// The payload laid out for reading, as a JSON body takes it when the body type changes. The
    /// variables are copied as written, indented to sit inside the object.
    var formattedPayload: String {
        var members = [#"  "query": "# + Self.jsonString(query)]
        if !operationName.isEmpty {
            members.append(#"  "operationName": "# + Self.jsonString(operationName))
        }
        if hasVariables {
            let lines = variables.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "\n")
            let indented = ([lines[0]] + lines.dropFirst().map { "  " + $0 }).joined(separator: "\n")
            members.append(#"  "variables": "# + indented)
        }
        return "{\n" + members.joined(separator: ",\n") + "\n}"
    }

    /// The payload for sending, once variables have been resolved; throws when the variables
    /// aren't a JSON object.
    func validatedPayload() throws(VariablesError) -> String {
        if hasVariables {
            let object = try? JSONSerialization.jsonObject(with: Data(variables.utf8), options: [.fragmentsAllowed])
            guard object is [String: Any] else {
                throw VariablesError(message: object == nil
                    ? "The GraphQL variables aren't valid JSON."
                    : "The GraphQL variables must be a JSON object.")
            }
        }
        return payload
    }

    /// Lifts a GraphQL body out of JSON text such as `{"query": "…", "variables": {…}}`: an object
    /// whose keys are among query, variables, operationName and an empty extensions, with query a
    /// string. Nil for anything else. The variables' text is kept as written.
    init?(payload text: String) {
        guard let members = JSONObjectScanner.members(of: text), !members.isEmpty else { return nil }
        var query: String?
        var variables = ""
        var operationName = ""
        for (key, raw) in members {
            switch key {
            case "query":
                guard let value = Self.decodeString(raw) else { return nil }
                query = value
            case "operationName":
                if raw == "null" { continue }
                guard let value = Self.decodeString(raw) else { return nil }
                operationName = value
            case "variables":
                if raw == "null" { continue }
                guard raw.hasPrefix("{") else { return nil }
                variables = raw
            case "extensions":
                // Extensions such as persisted-query hashes would be lost, so only empty ones lift.
                let compact = raw.filter { !$0.isWhitespace }
                guard compact == "null" || compact == "{}" else { return nil }
            default:
                return nil
            }
        }
        guard let query else { return nil }
        self.init(query: query, variables: variables, operationName: operationName)
    }

    static func jsonString(_ value: String) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .withoutEscapingSlashes]) else {
            return "\"\""
        }
        return String(decoding: data, as: UTF8.self)
    }

    private static func decodeString(_ raw: String) -> String? {
        try? JSONSerialization.jsonObject(with: Data(raw.utf8), options: [.fragmentsAllowed]) as? String
    }
}

/// Splits the text of a JSON object into its top-level keys and the raw text of each value,
/// without parsing the values, so a value holding unquoted `{{tokens}}` is kept as written.
nonisolated enum JSONObjectScanner {
    static func members(of text: String) -> [(key: String, raw: String)]? {
        let units = Array(text.utf16)
        var index = 0
        func skipWhitespace() {
            while index < units.count, [0x20, 0x09, 0x0A, 0x0D].contains(units[index]) { index += 1 }
        }
        /// The end of the string starting at `index` (just past its closing quote).
        func stringEnd(from start: Int) -> Int? {
            var i = start + 1
            while i < units.count {
                if units[i] == 0x5C { i += 2; continue }
                if units[i] == 0x22 { return i + 1 }
                i += 1
            }
            return nil
        }
        func substring(_ range: Range<Int>) -> String {
            String(utf16CodeUnits: Array(units[range]), count: range.count)
        }

        skipWhitespace()
        guard index < units.count, units[index] == 0x7B else { return nil }
        index += 1
        var members: [(key: String, raw: String)] = []
        skipWhitespace()
        if index < units.count, units[index] == 0x7D {
            index += 1
            skipWhitespace()
            return index == units.count ? [] : nil
        }
        while true {
            skipWhitespace()
            guard index < units.count, units[index] == 0x22, let keyEnd = stringEnd(from: index),
                  let key = try? JSONSerialization.jsonObject(with: Data(substring(index..<keyEnd).utf8), options: [.fragmentsAllowed]) as? String
            else { return nil }
            index = keyEnd
            skipWhitespace()
            guard index < units.count, units[index] == 0x3A else { return nil }
            index += 1
            skipWhitespace()
            let valueStart = index
            var depth = 0
            while index < units.count {
                let unit = units[index]
                if unit == 0x22 {
                    guard let end = stringEnd(from: index) else { return nil }
                    index = end
                    continue
                }
                if unit == 0x7B || unit == 0x5B {
                    depth += 1
                } else if unit == 0x7D || unit == 0x5D {
                    if depth == 0 { break }
                    depth -= 1
                } else if unit == 0x2C, depth == 0 {
                    break
                }
                index += 1
            }
            guard index < units.count, depth == 0 else { return nil }
            let raw = substring(valueStart..<index).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !raw.isEmpty else { return nil }
            members.append((key, raw))
            if units[index] == 0x2C {
                index += 1
                continue
            }
            index += 1
            skipWhitespace()
            return index == units.count ? members : nil
        }
    }
}
