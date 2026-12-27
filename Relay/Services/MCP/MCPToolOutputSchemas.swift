import Foundation

/// The JSON Schema of each tool's `structuredContent`, advertised as its `outputSchema`.
///
/// MCP requires a tool with an output schema to return structured content that conforms, and a
/// client may check. So each schema requires only fields every successful result has, and
/// leaves `additionalProperties` open: a field added later doesn't break a client, but a field
/// that's documented as always present must be. Error results carry no structured content and
/// aren't checked. `MCPOutputSchemaTests` runs every tool and checks its result against these.
///
/// Each tool's schema is a static named after it, beside its registration in `MCPTools+*.swift`;
/// this file holds the shapes they share.
nonisolated enum MCPToolOutputSchemas {
    // MARK: - Shared Shapes

    static let importResult = object([
        "format": string,
        "kind": ["type": "string", "enum": ["collection", "environment", "update"]],
        "formatVersion": string,
        "workspaceId": string,
        "workspaceName": string,
        "collectionId": string,
        "collectionName": string,
        "environmentId": string,
        "environmentName": string,
        "isActive": boolean,
        "requestCount": integer,
        "folderCount": integer,
        "baseUrl": nullableString,
        "auth": string,
        "authScope": string,
        "variablesAdded": strings,
        "variableScope": string,
        "environmentsAdded": strings,
        "secretVariables": strings,
        "renamedVariables": strings,
        "upToDate": boolean,
        "summary": string,
        "added": syncItems,
        "updated": syncItems,
        "deleted": syncItems,
        "keptEdited": syncItems,
        "keptRemoved": syncItems,
        "specUrl": nullableString,
        "warnings": strings
    ], required: ["format", "kind", "workspaceId", "workspaceName", "warnings"])

    /// Requests an OpenAPI update added, changed, deleted or kept.
    static let syncItems = array(object([
        "requestId": string, "name": string, "method": string, "operation": string
    ], required: ["requestId", "name", "method", "operation"]))

    static let draft = object([
        "draftId": string, "name": string, "method": string, "kind": string, "url": string,
        "workspaceId": nullableString, "workspaceName": nullableString, "warnings": strings
    ], required: ["draftId", "name", "method", "kind", "url", "workspaceId", "workspaceName", "warnings"])

    static let generator = object([
        "id": string, "name": string, "kind": string, "group": string, "language": string,
        "fileExtension": string, "isBuiltIn": boolean
    ], required: ["id", "name", "kind", "group", "language", "fileExtension", "isBuiltIn"])

    static let workspaceStatus: [String: JSONValue] = [
        "location": string,
        "readOnly": boolean,
        "unavailable": string
    ]

    static let workspace = object(workspaceStatus.merging([
        "id": string,
        "name": string,
        "isCurrent": boolean,
        "environments": array(object(["id": string, "name": string, "isActive": boolean], required: ["id", "name", "isActive"])),
        "activeEnvironment": nullableString
    ]) { $1 }, required: ["id", "name", "isCurrent", "environments", "activeEnvironment", "location", "readOnly"])

    static let row = object([
        "key": string, "value": string, "enabled": boolean, "description": string
    ], required: ["key", "value"])

    static let requestProperties: [String: JSONValue] = [
        "id": string,
        "name": string,
        "kind": string,
        "method": string,
        "url": string,
        "headers": array(row),
        "queryParams": array(row),
        "body": object(["type": string], required: ["type"]),
        "auth": object(["mode": ["type": "string", "enum": ["inherit", "none", "custom"]], "effective": string, "fields": anyObject], required: ["mode", "effective"]),
        "isDraft": boolean,
        "hasScripts": boolean,
        "workspaceId": nullableString,
        "settings": anyObject
    ]
    static let requestRequired = ["id", "name", "kind", "method", "url", "headers", "queryParams", "body", "auth", "isDraft", "hasScripts", "workspaceId"]

    static let responseProperties: [String: JSONValue] = [
        "status": integer,
        "statusText": string,
        "timeMs": integer,
        "size": integer,
        "contentType": nullableString,
        "headers": array(row),
        "url": string,
        "redirectCount": integer,
        "body": string,
        "bodyTruncated": boolean,
        "bodyOmitted": string,
        "stream": object([
            "ended": nullableString, "eventCount": integer, "lastEvents": strings
        ], required: ["ended", "eventCount", "lastEvents"]),
        "scripts": object([
            "passed": integer, "failed": integer, "skipped": integer,
            "failures": array(object(["name": string, "message": string], required: ["name", "message"])),
            "logs": strings, "errors": strings, "notices": strings
        ], required: ["passed", "failed", "skipped", "failures", "logs", "errors", "notices"])
    ]
    static let responseRequired = ["status", "statusText", "timeMs", "size", "contentType", "headers"]

    static let scriptsProperties: [String: JSONValue] = [
        "kind": ["type": "string", "enum": ["request", "folder", "collection"]],
        "id": string, "name": string, "preRequest": string, "postResponse": string, "enabled": boolean, "approved": boolean
    ]
    static let scriptsRequired = ["kind", "id", "name", "preRequest", "postResponse", "enabled", "approved"]
    static let scripts = object(scriptsProperties, required: scriptsRequired)

    static let variableScopeProperties: [String: JSONValue] = [
        "scope": ["type": "string", "enum": ["folder", "environment", "collection", "workspace", "global"]],
        "id": string,
        "name": nullableString,
        "isActive": boolean,
        "variables": array(object([
            "key": string, "value": string, "secret": boolean, "missing": boolean, "enabled": boolean, "description": string
        ], required: ["key", "value"]))
    ]
    static let variableScope = object(variableScopeProperties, required: ["scope", "variables"])

    static let authProperties: [String: JSONValue] = [
        "level": ["type": "string", "enum": ["request", "folder", "collection", "workspace", "global"]],
        "id": string,
        "name": string,
        "auth": ["type": ["string", "object"], "description": "\"inherit\", \"none\", or a config keyed by its type."],
        "effective": string,
        "effectiveFrom": string
    ]
    static let authRequired = ["level", "name", "auth", "effective"]

    // MARK: - Builders

    static let string: JSONValue = ["type": "string"]
    static let nullableString: JSONValue = ["type": ["string", "null"]]
    static let integer: JSONValue = ["type": "integer"]
    static let boolean: JSONValue = ["type": "boolean"]
    static let anyObject: JSONValue = ["type": "object"]
    static let strings = array(string)

    static func array(_ items: JSONValue) -> JSONValue {
        ["type": "array", "items": items]
    }

    static func object(_ properties: [String: JSONValue], required: [String] = []) -> JSONValue {
        var schema: [String: JSONValue] = ["type": "object", "properties": .object(properties)]
        if !required.isEmpty {
            schema["required"] = .array(required.sorted().map { .string($0) })
        }
        return .object(schema)
    }
}
