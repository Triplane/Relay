import Foundation

/// Works out whether a document is an OpenAPI spec, a Postman collection, a Postman environment or
/// an OpenCollection and hands it to the matching importer. Pure and synchronous; parsing blocks the caller, so run it off the main actor.
nonisolated enum ImportFormatDetector {
    static let unrecognisedMessage = "Relay couldn't recognise this file. Import an OpenAPI 3 spec (JSON or YAML), a Postman Collection v2.0 or v2.1 (JSON) or an OpenCollection (YAML)."

    /// The message for a document that is neither format, naming only the one the caller expects.
    static func unrecognisedMessage(expecting: ImportFormat?) -> String {
        switch expecting {
        case nil: unrecognisedMessage
        case .openAPI: "Relay couldn't recognise this as an OpenAPI spec. Import an OpenAPI 3.0 or 3.1 spec (JSON or YAML)."
        case .postman: "Relay couldn't recognise this as a Postman collection. Import a Postman Collection v2.0 or v2.1 (JSON)."
        case .openCollection: "Relay couldn't recognise this as an OpenCollection. Import a Bruno collection folder or an OpenCollection YAML file."
        }
    }

    /// Imports a collection; a Postman environment is rejected. Use `importDocument` to accept both.
    static func importText(
        _ text: String,
        sourceURL: URL? = nil,
        expecting: ImportFormat? = nil,
        workspaceId: UUID = UUID()
    ) throws -> ImportResult {
        switch try importDocument(text, sourceURL: sourceURL, expecting: expecting, workspaceId: workspaceId) {
        case .collection(let result):
            return result
        case .environment:
            throw ImportError.invalid(environmentMessage)
        }
    }

    /// Imports a collection, or a Postman environment.
    static func importDocument(
        _ text: String,
        sourceURL: URL? = nil,
        expecting: ImportFormat? = nil,
        workspaceId: UUID = UUID()
    ) throws -> ImportedDocument {
        let parsed: (value: DocumentValue, warnings: [ConversionWarning])
        do {
            parsed = try DocumentValue.parse(text)
        } catch {
            throw ImportError.invalid(error.localizedDescription)
        }

        if PostmanEnvironmentImporter.isEnvironment(parsed.value) {
            if let expecting, expecting != .postman {
                throw ImportError.formatMismatch(found: .postman, expected: expecting)
            }
            return .environment(try PostmanEnvironmentImporter.importEnvironment(root: parsed.value))
        }

        let (format, root) = try detect(parsed.value, expecting: expecting)
        if let expecting, expecting != format {
            throw ImportError.formatMismatch(found: format, expected: expecting)
        }

        switch format {
        case .openAPI:
            var result = try OpenAPIImporter.importSpec(
                root: root,
                parseWarnings: parsed.warnings,
                sourceURL: sourceURL,
                workspaceId: workspaceId
            )
            result.specDigest = SpecSource.digest(ofSpecText: text)
            return .collection(result)
        case .postman:
            return .collection(try PostmanImporter.importCollection(
                root: root,
                parseWarnings: parsed.warnings,
                workspaceId: workspaceId
            ))
        case .openCollection:
            return .collection(try OpenCollectionImporter.importCollection(
                root: root,
                parseWarnings: parsed.warnings,
                workspaceId: workspaceId
            ))
        }
    }

    /// Identifies the format, unwrapping a Postman API response (`{"collection": {…}}`) to the
    /// collection itself. Throws a specific message for Postman files Relay doesn't import.
    /// `expecting` only tailors the message for an unrecognised document.
    static func detect(_ root: DocumentValue, expecting: ImportFormat? = nil) throws -> (format: ImportFormat, root: DocumentValue) {
        let unrecognised = unrecognisedMessage(expecting: expecting)
        guard let object = root.objectValue else {
            throw ImportError.invalid(unrecognised)
        }

        if object["opencollection"] != nil {
            return (.openCollection, root)
        }
        if object["openapi"] != nil || object["swagger"] != nil {
            return (.openAPI, root)
        }

        if let wrapped = object["collection"], isPostmanCollection(wrapped) {
            return (.postman, wrapped)
        }
        if isPostmanCollection(root) {
            return (.postman, root)
        }

        if let schema = object["info"]?["schema"]?.stringValue, isPostmanSchema(schema), schema.contains("/v1") {
            throw ImportError.invalid(postmanV1Message)
        }
        if object["requests"]?.arrayValue != nil, object["order"] != nil || object["folders"] != nil {
            throw ImportError.invalid(postmanV1Message)
        }

        switch object["_postman_variable_scope"]?.stringValue {
        case "environment":
            throw ImportError.invalid(environmentMessage)
        case "globals":
            throw ImportError.invalid("This is a Postman globals file, not a collection or environment. Relay doesn't import globals; add these values as global variables in Relay instead.")
        default:
            break
        }
        if object["values"]?.arrayValue != nil, object["name"] != nil, object["item"] == nil {
            throw ImportError.invalid(environmentMessage)
        }
        if object["collections"]?.arrayValue != nil, object["environments"]?.arrayValue != nil {
            throw ImportError.invalid("This is a Postman data export. Export a single collection as v2.1 from Postman and import that instead.")
        }

        // One file from a Bruno collection folder.
        if let type = object["info"]?["type"]?.stringValue,
           ["http", "graphql", "websocket", "grpc", "folder"].contains(type),
           object["http"] != nil || object["graphql"] != nil || object["websocket"] != nil || object["grpc"] != nil || type == "folder" {
            throw ImportError.invalid(collectionPartMessage)
        }
        if object["info"] == nil, object["name"] != nil, object["variables"]?.arrayValue != nil {
            throw ImportError.invalid(collectionPartMessage)
        }

        throw ImportError.invalid(unrecognised)
    }

    /// The Postman schema version ("2.0" or "2.1") named by `info.schema`, defaulting to 2.1.
    static func postmanVersion(_ root: DocumentValue) -> String {
        let schema = root["info"]?["schema"]?.stringValue ?? ""
        return schema.contains("v2.0") ? "2.0" : "2.1"
    }

    /// A quick check of the start of some text (e.g. the clipboard) for a spec or collection.
    static func looksImportable(_ text: String) -> Bool {
        looksImportable(text, as: .openAPI) || looksImportable(text, as: .postman) || looksImportable(text, as: .openCollection)
    }

    /// A quick check of the start of some text for a document of one format.
    static func looksImportable(_ text: String, as format: ImportFormat) -> Bool {
        let head = text.prefix(600)
        switch format {
        case .openAPI:
            return head.contains("openapi") && (head.contains("info") || head.contains("paths"))
        case .postman:
            return looksLikePostman(head)
        case .openCollection:
            return head.contains("opencollection")
        }
    }

    // MARK: Helpers

    private static func looksLikePostman(_ head: Substring) -> Bool {
        guard head.drop(while: { $0.isWhitespace || $0 == "\u{FEFF}" }).first == "{" else { return false }
        return head.contains("schema.getpostman.com")
            || head.contains("schema.postman.com")
            || head.contains("\"_postman_id\"")
            || head.contains("\"_postman_variable_scope\"")
            || (head.contains("\"info\"") && head.contains("\"item\""))
            || (head.contains("\"name\"") && head.contains("\"values\""))
    }

    static let collectionPartMessage = "This is one file from a Bruno collection. Import the collection's folder instead."
    private static let postmanV1Message = "Postman Collection v1 isn't supported. Export the collection from Postman as Collection v2.1."
    private static let environmentMessage = "This is a Postman environment, not a collection. Import it from File → Import → Postman Collection… to add it as an environment."

    private static func isPostmanCollection(_ value: DocumentValue) -> Bool {
        guard let info = value["info"]?.objectValue else { return false }
        if let schema = info["schema"]?.stringValue, isPostmanSchema(schema) {
            return !schema.contains("/v1")
        }
        return info["_postman_id"] != nil || value["item"]?.arrayValue != nil
    }

    private static func isPostmanSchema(_ schema: String) -> Bool {
        schema.contains("schema.getpostman.com") || schema.contains("schema.postman.com")
    }
}
