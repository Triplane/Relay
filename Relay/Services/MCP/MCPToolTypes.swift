import Foundation

/// A tool as advertised by `tools/list`.
nonisolated struct MCPToolDefinition: Sendable {
    var name: String
    var title: String
    var description: String
    var inputSchema: JSONValue
    /// The shape of a successful result's `structuredContent` (`MCPToolOutputSchemas`).
    var outputSchema: JSONValue?
    var annotations: JSONValue?

    init(name: String, title: String, description: String, inputSchema: JSONValue, outputSchema: JSONValue? = nil, annotations: JSONValue? = nil) {
        self.name = name
        self.title = title
        self.description = description
        self.inputSchema = inputSchema
        self.outputSchema = outputSchema
        self.annotations = annotations
    }

    var jsonValue: JSONValue {
        var object: [String: JSONValue] = [
            "name": .string(name),
            "title": .string(title),
            "description": .string(description),
            "inputSchema": inputSchema
        ]
        if let outputSchema { object["outputSchema"] = outputSchema }
        if let annotations { object["annotations"] = annotations }
        return .object(object)
    }
}

/// The result of a `tools/call`.
///
/// Failures the model can act on (bad arguments, unknown ids, script errors) are results with
/// `isError` set rather than JSON-RPC errors, so the model sees the message and can correct itself.
nonisolated struct MCPToolResult: Hashable, Sendable {
    var text: String
    var structuredContent: JSONValue?
    var isError: Bool

    /// A successful result. The text defaults to the structured content, pretty-printed, for
    /// clients that don't read `structuredContent`.
    static func success(_ structured: JSONValue, text: String? = nil) -> MCPToolResult {
        MCPToolResult(
            text: text ?? structured.encodedString(pretty: true),
            structuredContent: structured,
            isError: false
        )
    }

    static func failure(_ message: String) -> MCPToolResult {
        MCPToolResult(text: message, structuredContent: nil, isError: true)
    }

    var jsonValue: JSONValue {
        var object: [String: JSONValue] = [
            "content": [["type": "text", "text": .string(text)]],
            "isError": .bool(isError)
        ]
        if let structuredContent { object["structuredContent"] = structuredContent }
        return .object(object)
    }
}

nonisolated enum MCPToolCallOutcome: Hashable, Sendable {
    case result(MCPToolResult)
    case unknownTool
}

/// A problem with a tool's arguments; reported back to the model as an `isError` result.
nonisolated struct MCPToolInputError: Error, Hashable, Sendable {
    var message: String

    init(_ message: String) {
        self.message = message
    }
}

/// Typed access to a tool call's `arguments` object. Unknown keys are ignored.
nonisolated struct MCPArguments: Sendable {
    let raw: [String: JSONValue]

    init(_ raw: [String: JSONValue] = [:]) {
        self.raw = raw
    }

    private func present(_ key: String) -> JSONValue? {
        guard let value = raw[key], value != .null else { return nil }
        return value
    }

    func string(_ key: String) throws -> String {
        guard let value = try optionalString(key) else {
            throw MCPToolInputError("Missing required argument “\(key)”.")
        }
        return value
    }

    func optionalString(_ key: String) throws -> String? {
        guard let value = present(key) else { return nil }
        guard let string = value.stringValue else {
            throw MCPToolInputError("Argument “\(key)” must be a string.")
        }
        return string
    }

    func bool(_ key: String, default defaultValue: Bool) throws -> Bool {
        guard let value = present(key) else { return defaultValue }
        guard let bool = value.boolValue else {
            throw MCPToolInputError("Argument “\(key)” must be a boolean.")
        }
        return bool
    }

    func uuid(_ key: String) throws -> UUID? {
        guard let string = try optionalString(key) else { return nil }
        guard let uuid = UUID(uuidString: string) else {
            throw MCPToolInputError("Argument “\(key)” must be a UUID, got “\(string)”.")
        }
        return uuid
    }

    func requiredUUID(_ key: String) throws -> UUID {
        guard let uuid = try uuid(key) else {
            throw MCPToolInputError("Missing required argument “\(key)”.")
        }
        return uuid
    }

    func array(_ key: String) throws -> [JSONValue]? {
        guard let value = present(key) else { return nil }
        guard let array = value.arrayValue else {
            throw MCPToolInputError("Argument “\(key)” must be an array.")
        }
        return array
    }

    func object(_ key: String) throws -> [String: JSONValue]? {
        guard let value = present(key) else { return nil }
        guard let object = value.objectValue else {
            throw MCPToolInputError("Argument “\(key)” must be an object.")
        }
        return object
    }

    func value(_ key: String) -> JSONValue? {
        present(key)
    }
}
