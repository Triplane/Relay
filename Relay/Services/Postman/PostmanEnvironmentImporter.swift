import Foundation

/// A Postman environment mapped onto a Relay environment, before it is added to a workspace.
nonisolated struct EnvironmentImport: Hashable, Sendable {
    var environment: WorkspaceEnvironment
    var warnings: [ImportWarning]

    /// The undo action name for importing it.
    var actionName: String { "Import Postman Environment" }
}

/// Converts Postman environment exports (`{"name", "values": [{"key", "value", "enabled"}]}`) into
/// a Relay environment. Pure and synchronous.
nonisolated enum PostmanEnvironmentImporter {
    static let defaultName = "Imported Environment"

    /// Whether a parsed document is a Postman environment export.
    static func isEnvironment(_ root: DocumentValue) -> Bool {
        guard let object = root.objectValue else { return false }
        if let scope = object["_postman_variable_scope"]?.stringValue {
            return scope == "environment"
        }
        return object["values"]?.arrayValue != nil && object["name"] != nil
            && object["item"] == nil && object["info"] == nil
    }

    static func importEnvironment(root: DocumentValue) throws -> EnvironmentImport {
        guard isEnvironment(root) else {
            throw ImportError.invalid("The file isn't a Postman environment.")
        }
        var warnings = ConversionWarnings()
        let name = root["name"]?.scalarText?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty ?? defaultName

        let rows: [KeyValuePair] = (root["values"]?.arrayValue ?? []).compactMap { row in
            guard let key = row["key"]?.scalarText, !key.isEmpty else { return nil }
            let value: String = switch row["value"] {
            case .some(let scalar) where scalar.scalarText != nil: scalar.scalarText ?? ""
            case .some(let structured) where !structured.isNull: structured.jsonString(pretty: false)
            default: ""
            }
            return KeyValuePair(key: key, value: value, enabled: row["enabled"]?.boolValue != false, secret: row["type"]?.stringValue == "secret")
        }
        let (unique, renames, duplicates) = ImportBuilderSupport.uniqueVariables(rows)
        var variables = unique
        let emptySecrets = variables.count { $0.secret && $0.value.isEmpty }

        if !renames.isEmpty {
            variables = ImportPlan.rewrite(variables, renames: renames)
            warnings.warn(.renamedEnvironmentVariables(renames))
        }
        if !duplicates.isEmpty {
            warnings.warn(.duplicateVariables(duplicates))
        }
        if emptySecrets > 0 {
            warnings.warn(.emptySecretValues(count: emptySecrets))
        }
        if variables.isEmpty {
            warnings.warn(.emptyEnvironment)
        }

        return EnvironmentImport(
            environment: WorkspaceEnvironment(name: name, variables: variables),
            warnings: warnings.warnings
        )
    }
}
