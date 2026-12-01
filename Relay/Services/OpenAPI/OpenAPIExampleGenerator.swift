import Foundation

/// Builds example values from OpenAPI schemas, preferring examples written in the spec and
/// falling back to Swagger-UI-style placeholders. Handles 3.0 (`nullable`, `example`) and 3.1
/// (type arrays, `examples`, `const`) schemas.
nonisolated struct OpenAPIExampleGenerator {
    let document: OpenAPIDocument
    var maxDepth = 8

    /// An example for a schema. Returns nil only when the schema is circular at this point, so
    /// callers can leave the value out.
    func example(for schema: DocumentValue?) -> DocumentValue? {
        example(for: schema, depth: 0, references: [])
    }

    /// An example that comes straight from the spec (`example`, `examples`, `const`, `default`,
    /// first `enum` value) without generating placeholders. Used for parameter values, where an
    /// empty value is more useful than "string".
    func declaredExample(for schema: DocumentValue?) -> DocumentValue? {
        guard let schema = document.resolve(schema) else { return nil }
        if let value = Self.declaredValue(in: schema) { return value }
        for key in ["allOf", "oneOf", "anyOf"] {
            for branch in schema[key]?.arrayValue ?? [] {
                if let value = declaredExample(for: branch) { return value }
            }
        }
        if let items = schema["items"], schemaType(of: schema) == "array",
           let value = declaredExample(for: items) {
            return .array([value])
        }
        return nil
    }

    private static func declaredValue(in schema: DocumentValue) -> DocumentValue? {
        if let example = schema["example"] { return example }
        if let first = schema["examples"]?.arrayValue?.first { return first }
        if let constant = schema["const"] { return constant }
        if let defaultValue = schema["default"] { return defaultValue }
        if let first = schema["enum"]?.arrayValue?.first { return first }
        return nil
    }

    private func example(for rawSchema: DocumentValue?, depth: Int, references: Set<String>) -> DocumentValue? {
        guard var schema = rawSchema else { return .object(DocumentObject()) }
        var references = references
        while let reference = schema["$ref"]?.stringValue {
            guard references.insert(reference).inserted else { return nil }
            guard let target = document.lookup(reference) else { return .object(DocumentObject()) }
            schema = target
        }

        if let value = Self.declaredValue(in: schema) { return value }
        guard depth <= maxDepth else { return schemaType(of: schema) == "array" ? .array([]) : nil }

        if let allOf = schema["allOf"]?.arrayValue, !allOf.isEmpty {
            return mergedExample(of: allOf, base: schema, depth: depth, references: references)
        }
        for key in ["oneOf", "anyOf"] {
            if let first = schema[key]?.arrayValue?.first {
                return example(for: first, depth: depth + 1, references: references)
            }
        }

        switch schemaType(of: schema) {
        case "object":
            return objectExample(schema, depth: depth, references: references)
        case "array":
            if let item = example(for: schema["items"], depth: depth + 1, references: references) {
                return .array([item])
            }
            return .array([])
        case "string":
            return .string(Self.stringPlaceholder(format: schema["format"]?.stringValue))
        case "integer", "number":
            return .number(schema["minimum"].flatMap { if case .number(let lexical) = $0 { lexical } else { nil } } ?? "0")
        case "boolean":
            return .bool(true)
        case "null":
            return .null
        default:
            return .object(DocumentObject())
        }
    }

    private func mergedExample(of branches: [DocumentValue], base: DocumentValue, depth: Int, references: Set<String>) -> DocumentValue? {
        var merged = DocumentObject()
        var fallback: DocumentValue?
        var sawObject = false

        var parts = branches
        if base["properties"] != nil {
            var own = base.objectValue ?? DocumentObject()
            own["allOf"] = nil
            parts.append(.object(own))
        }

        for branch in parts {
            guard let value = example(for: branch, depth: depth + 1, references: references) else { continue }
            if case .object(let object) = value {
                sawObject = true
                for entry in object.entries {
                    merged[entry.key] = entry.value
                }
            } else if fallback == nil {
                fallback = value
            }
        }

        return sawObject ? .object(merged) : fallback
    }

    private func objectExample(_ schema: DocumentValue, depth: Int, references: Set<String>) -> DocumentValue {
        var object = DocumentObject()
        for entry in schema["properties"]?.objectValue?.entries ?? [] {
            if document.resolve(entry.value)?["readOnly"]?.boolValue == true { continue }
            if let value = example(for: entry.value, depth: depth + 1, references: references) {
                object[entry.key] = value
            }
        }
        if object.isEmpty, let additional = schema["additionalProperties"], additional.objectValue != nil,
           let value = example(for: additional, depth: depth + 1, references: references) {
            object["additionalProp1"] = value
        }
        return .object(object)
    }

    /// The schema's type, taking the first non-null entry of a 3.1 type array and inferring object
    /// or array from `properties` / `items` when `type` is missing.
    func schemaType(of schema: DocumentValue) -> String? {
        switch schema["type"] {
        case .string(let type):
            return type
        case .array(let types):
            let names = types.compactMap(\.stringValue)
            return names.first { $0 != "null" } ?? names.first
        default:
            if schema["properties"] != nil || schema["additionalProperties"] != nil { return "object" }
            if schema["items"] != nil { return "array" }
            return nil
        }
    }

    /// Whether a schema describes a file upload (`format: binary`, or 3.1 `contentMediaType`).
    func isBinary(_ rawSchema: DocumentValue?) -> Bool {
        guard let schema = document.resolve(rawSchema) else { return false }
        if schema["format"]?.stringValue == "binary" { return true }
        if schemaType(of: schema) == "string", schema["contentMediaType"] != nil, schema["contentEncoding"] == nil {
            return true
        }
        if schemaType(of: schema) == "array" { return isBinary(schema["items"]) }
        return false
    }

    private static func stringPlaceholder(format: String?) -> String {
        switch format {
        case "date-time": "2024-01-01T00:00:00Z"
        case "date": "2024-01-01"
        case "time": "12:00:00"
        case "uuid": "3fa85f64-5717-4562-b3fc-2c963f66afa6"
        case "email": "user@example.com"
        case "uri", "url", "iri": "https://example.com"
        case "hostname": "example.com"
        case "ipv4": "192.168.0.1"
        case "ipv6": "::1"
        case "byte": "U3dhZ2dlciByb2Nrcw=="
        case "password": "password"
        case "binary": ""
        default: "string"
        }
    }
}
