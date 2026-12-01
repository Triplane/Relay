import Foundation

/// A JSON-RPC 2.0 error object.
nonisolated struct JSONRPCError: Error, Hashable, Sendable {
    static let parseError = -32700
    static let invalidRequest = -32600
    static let methodNotFound = -32601
    static let invalidParams = -32602
    static let internalError = -32603

    var code: Int
    var message: String
    var data: JSONValue?

    init(code: Int, message: String, data: JSONValue? = nil) {
        self.code = code
        self.message = message
        self.data = data
    }

    var jsonValue: JSONValue {
        var object: [String: JSONValue] = [
            "code": .integer(Int64(code)),
            "message": .string(message)
        ]
        if let data { object["data"] = data }
        return .object(object)
    }
}

nonisolated enum JSONRPC {
    static let version = "2.0"

    static func response(id: JSONValue, result: JSONValue) -> JSONValue {
        ["jsonrpc": .string(version), "id": id, "result": result]
    }

    static func errorResponse(id: JSONValue, error: JSONRPCError) -> JSONValue {
        ["jsonrpc": .string(version), "id": id, "error": error.jsonValue]
    }
}
