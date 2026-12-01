import Foundation

/// Exports a collection or folder (`ExportSource`) as a Postman collection or an OpenCollection.
/// Pure and synchronous; writing YAML blocks the caller, so run it off the main actor.
nonisolated enum CollectionExporter {
    static func export(_ source: ExportSource, format: ExportFormat, options: ExportOptions = ExportOptions()) throws -> ExportResult {
        switch format {
        case .postman: PostmanExporter.export(source, options: options)
        case .openCollection: try OpenCollectionExporter.export(source, options: options)
        }
    }
}

nonisolated enum ExportError: Error, Equatable, LocalizedError, Sendable {
    case notFound
    case writeFailed(String)

    var errorDescription: String? {
        switch self {
        case .notFound: "The collection or folder no longer exists."
        case .writeFailed(let message): message
        }
    }
}

// MARK: - Building documents

nonisolated extension DocumentValue {
    /// An object of the pairs whose values aren't nil, in order.
    static func fields(_ pairs: [(String, DocumentValue?)]) -> DocumentValue {
        .object(DocumentObject(pairs.compactMap { key, value in value.map { (key, $0) } }))
    }

    /// The string, or nil when it's empty, for keys written only when set.
    static func text(_ string: String) -> DocumentValue? {
        string.isEmpty ? nil : .string(string)
    }

    /// `true`, or nil, for flags written only when set.
    static func flag(_ bool: Bool) -> DocumentValue? {
        bool ? .bool(true) : nil
    }

    /// The array, or nil when it's empty.
    static func list(_ values: [DocumentValue]) -> DocumentValue? {
        values.isEmpty ? nil : .array(values)
    }

    static func integer(_ value: Int) -> DocumentValue {
        .number(String(value))
    }

    /// A number written without a fraction when it's whole: `30000`, `1.5`.
    static func decimal(_ value: Double) -> DocumentValue {
        if value == value.rounded(), abs(value) < 1e15 { return .number(String(Int64(value))) }
        return .number(String(value))
    }
}

nonisolated extension HTTPRequestModel {
    /// The name an export gives the request: its own, else what the sidebar shows.
    var exportName: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? sidebarTitle(isDraft: false) : name
    }
}

nonisolated enum ExportText {
    /// "1 request" or "3 requests".
    static func counted(_ count: Int, _ singular: String, _ plural: String) -> String {
        "\(count) \(count == 1 ? singular : plural)"
    }

    /// The `Content-Type` a request's own headers set, if any.
    static func contentTypeHeader(in headers: [KeyValuePair]) -> String? {
        headers.last { $0.enabled && $0.key.caseInsensitiveCompare("Content-Type") == .orderedSame }?.value
    }

    /// The scripts' languages a format's app may not run: Relay's own `relay.` API, and the other
    /// app's object (`bru.` in Postman, `pm.` in Bruno, which reads only part of it).
    static func usesForeignScriptAPI(_ scripts: ScriptSet, foreign: [String]) -> Bool {
        let source = scripts.preRequest + "\n" + scripts.postResponse
        return (["relay."] + foreign).contains { prefix in
            source.range(of: "(^|[^A-Za-z0-9_$.])" + NSRegularExpression.escapedPattern(for: prefix), options: .regularExpression) != nil
        }
    }
}
