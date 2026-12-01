import Foundation

/// What a request is for and how to use it, shown in the request editor's Docs tab. The fields are
/// those of an OpenAPI operation, so a spec imports into them one to one; a Postman request's
/// description is `description`. None of them affect what is sent.
nonisolated struct RequestDocumentation: Codable, Hashable, Sendable {
    /// A one-line summary. The request's name is a separate, editable field.
    var summary: String
    /// Markdown (CommonMark, as OpenAPI and Postman write it).
    var description: String
    /// The operation's unique id in the API it came from.
    var operationId: String
    var tags: [String]
    var isDeprecated: Bool
    var externalDocs: ExternalDocumentation

    init(
        summary: String = "",
        description: String = "",
        operationId: String = "",
        tags: [String] = [],
        isDeprecated: Bool = false,
        externalDocs: ExternalDocumentation = ExternalDocumentation()
    ) {
        self.summary = summary
        self.description = description
        self.operationId = operationId
        self.tags = tags
        self.isDeprecated = isDeprecated
        self.externalDocs = externalDocs
    }

    var isEmpty: Bool {
        self == RequestDocumentation()
    }

    // Empty fields are left out of the JSON, and missing ones decode as empty.

    private enum CodingKeys: String, CodingKey {
        case summary, description, operationId, tags, deprecated, externalDocs
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        summary = try container.decodeIfPresent(String.self, forKey: .summary) ?? ""
        description = try container.decodeIfPresent(String.self, forKey: .description) ?? ""
        operationId = try container.decodeIfPresent(String.self, forKey: .operationId) ?? ""
        tags = try container.decodeIfPresent([String].self, forKey: .tags) ?? []
        isDeprecated = try container.decodeIfPresent(Bool.self, forKey: .deprecated) ?? false
        externalDocs = try container.decodeIfPresent(ExternalDocumentation.self, forKey: .externalDocs) ?? ExternalDocumentation()
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        if !summary.isEmpty { try container.encode(summary, forKey: .summary) }
        if !description.isEmpty { try container.encode(description, forKey: .description) }
        if !operationId.isEmpty { try container.encode(operationId, forKey: .operationId) }
        if !tags.isEmpty { try container.encode(tags, forKey: .tags) }
        if isDeprecated { try container.encode(true, forKey: .deprecated) }
        if !externalDocs.isEmpty { try container.encode(externalDocs, forKey: .externalDocs) }
    }
}

/// A link to documentation kept elsewhere, as OpenAPI's External Documentation Object.
nonisolated struct ExternalDocumentation: Codable, Hashable, Sendable {
    var url: String
    var description: String

    init(url: String = "", description: String = "") {
        self.url = url
        self.description = description
    }

    var isEmpty: Bool {
        url.isEmpty && description.isEmpty
    }

    private enum CodingKeys: String, CodingKey {
        case url, description
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        url = try container.decodeIfPresent(String.self, forKey: .url) ?? ""
        description = try container.decodeIfPresent(String.self, forKey: .description) ?? ""
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(url, forKey: .url)
        if !description.isEmpty { try container.encode(description, forKey: .description) }
    }
}
