import Foundation

extension MCPToolHost {
    /// Exports a collection or folder and returns the document. Secrets are never included: an
    /// MCP client gets nothing it couldn't read in a shared file.
    func exportCollection(_ arguments: MCPArguments) async throws -> MCPToolResult {
        let collectionId = try arguments.uuid("collectionId")
        let folderId = try arguments.uuid("folderId")
        let target: ExportTarget
        switch (collectionId, folderId) {
        case (let id?, nil): target = .collection(id)
        case (nil, let id?): target = .folder(id)
        default: throw MCPToolInputError("Give exactly one of collectionId or folderId.")
        }

        let formatName = try arguments.string("format").lowercased()
        guard let format = ExportFormat(rawValue: formatName) else {
            throw MCPToolInputError("Argument “format” must be postman or opencollection, got “\(formatName)”.")
        }
        let workspaceId: UUID? = switch target {
        case .collection(let id): appState.workspaces.first { $0.collections.contains { $0.id == id } }?.id
        case .folder(let id): appState.locateItem(id)?.workspaceId
        }
        guard isInScope(workspaceId), let source = appState.exportSource(for: target) else {
            switch target {
            case .collection(let id): throw MCPToolInputError("No collection with id \(id.uuidString).")
            case .folder(let id): throw MCPToolInputError("No folder with id \(id.uuidString).")
            }
        }

        var options = ExportOptions(includesSecrets: false, environmentId: source.activeEnvironmentId)
        if let environment = try arguments.optionalString("environmentId") {
            if environment.lowercased() == "none" {
                options.environmentId = nil
            } else {
                guard let id = UUID(uuidString: environment), source.environments.contains(where: { $0.id == id }) else {
                    throw MCPToolInputError("The workspace has no environment with id “\(environment)”.")
                }
                options.environmentId = id
            }
        }

        let result = try await Task.detached {
            try CollectionExporter.export(source, format: format, options: options)
        }.value

        return .success([
            "format": .string(format.rawValue),
            "fileName": .string(result.fileName),
            "requestCount": .integer(Int64(result.requestCount)),
            "folderCount": .integer(Int64(result.folderCount)),
            "skippedCount": .integer(Int64(result.skippedCount)),
            "warnings": .array(result.warnings.map { .string($0.message) }),
            "document": .string(result.text),
        ], text: result.text)
    }
}

// MARK: - Registration

nonisolated extension MCPToolCatalog {
    static let exportTools: [MCPTool] = [
        MCPTool(
            name: exportCollection,
            title: "Export Collection",
            description: """
            Exports a collection, or a folder with what it inherits, as a Postman Collection v2.1 \
            (JSON) or a single-file OpenCollection (Bruno's YAML format), and returns the document \
            text; nothing is written to disk. Give exactly one of collectionId (from list_requests) \
            or folderId (both from list_requests). The workspace's variables and the auth the collection \
            or folder inherits are folded in so the document stands alone. A Postman collection \
            carries one environment's variables (environmentId, defaulting to the workspace's \
            active environment; "none" for none); an OpenCollection carries every environment. \
            Secret values are always left empty. What the format can't hold, such as WebSocket \
            requests in Postman, is left out and listed in warnings.
            """,
            input: objectSchema([
                "collectionId": uuidProperty("A collection, from list_requests. Give this or folderId."),
                "folderId": uuidProperty("A folder, from list_requests. Give this or collectionId."),
                "format": ["type": "string", "enum": ["postman", "opencollection"], "description": "The format to export."],
                "environmentId": [
                    "type": "string",
                    "description": "Postman only: the environment whose variables to include, or \"none\". Defaults to the active environment."
                ]
            ], required: ["format"]),
            output: MCPToolOutputSchemas.exportCollection,
            kind: .read,
            agent: MCPTool.Agent(presentation: .init(.read, "Export", detail: AgentToolPresentation.counting("requestCount", "request"))),
            handler: { host, arguments in try await host.exportCollection(arguments) }
        )
    ]
}

nonisolated extension MCPToolOutputSchemas {
    static let exportCollection = object([
        "format": string, "fileName": string, "requestCount": integer, "folderCount": integer,
        "skippedCount": integer, "warnings": strings, "document": string
    ], required: ["format", "fileName", "requestCount", "folderCount", "skippedCount", "warnings", "document"])
}
