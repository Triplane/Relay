import Foundation

extension MCPToolHost {
    /// `import_openapi`: OpenAPI only, with the spec text in `spec`.
    func importOpenAPI(_ arguments: MCPArguments) async throws -> MCPToolResult {
        try await importDocument(arguments, textKey: "spec", expecting: .openAPI)
    }

    /// `import_collection`: an OpenAPI spec, Postman collection or bundled OpenCollection in
    /// `content`, detected automatically unless `format` says otherwise.
    func importCollection(_ arguments: MCPArguments) async throws -> MCPToolResult {
        let expecting: ImportFormat?
        switch try arguments.optionalString("format") ?? "auto" {
        case "auto": expecting = nil
        case "openapi": expecting = .openAPI
        case "postman": expecting = .postman
        case "opencollection": expecting = .openCollection
        default: throw MCPToolInputError("Argument “format” must be auto, openapi, postman or opencollection.")
        }
        return try await importDocument(arguments, textKey: "content", expecting: expecting)
    }

    private func importDocument(_ arguments: MCPArguments, textKey: String, expecting: ImportFormat?) async throws -> MCPToolResult {
        let source: ImportSource
        switch (try arguments.optionalString(textKey), try arguments.optionalString("url")) {
        case (let text?, nil):
            source = .text(text)
        case (nil, let urlString?):
            guard let url = URL(string: urlString), ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
                throw MCPToolInputError("Argument “url” must be an http or https URL.")
            }
            source = .remote(url)
        default:
            throw MCPToolInputError("Give exactly one of “\(textKey)” or “url”.")
        }

        let workspaceId = try arguments.uuid("workspaceId") ?? context.scopedWorkspaceId
        let requestedDestination = context.scopedWorkspaceId == nil ? try arguments.optionalString("destination") : "existingWorkspace"
        let destination = requestedDestination ?? (workspaceId == nil ? "newWorkspace" : "existingWorkspace")
        guard destination == "newWorkspace" || destination == "existingWorkspace" else {
            throw MCPToolInputError("Argument “destination” must be newWorkspace or existingWorkspace.")
        }
        if destination == "newWorkspace", workspaceId != nil {
            throw MCPToolInputError("“workspaceId” only applies when destination is existingWorkspace.")
        }
        let name = try arguments.optionalString("name")?.trimmingCharacters(in: .whitespacesAndNewlines)
        let customName = name?.isEmpty == false ? name : nil

        // Check the target before the (possibly slow) download and parse.
        if destination == "existingWorkspace" {
            try requireWritable(try requireWorkspace(workspaceId).id)
        }

        let result: ImportResult
        do {
            switch try await ImportLoader.importDocument(source, expecting: expecting) {
            case .collection(let collection):
                result = collection
            case .environment(let environmentImport):
                guard requestedDestination != "newWorkspace" else {
                    throw MCPToolInputError("A Postman environment is added to an existing workspace; leave out destination or use existingWorkspace.")
                }
                return try importEnvironment(environmentImport, into: workspaceId, name: customName)
            }
        } catch let error as ImportError {
            if case .formatMismatch = error {
                throw MCPToolInputError(error.localizedDescription + " Use import_collection with format “auto” to import it.")
            }
            throw MCPToolInputError(error.localizedDescription)
        }

        let plan: ImportPlan
        let targetWorkspaceId: UUID
        let collectionId: UUID
        if destination == "existingWorkspace" {
            let workspace = try requireWorkspace(workspaceId)
            try requireWritable(workspace.id)
            plan = .existingWorkspace(result, workspace: workspace, collectionName: customName)
            guard let insertedId = appState.importCollection(
                plan.collection,
                requests: plan.requests,
                environments: plan.environments,
                activatingEnvironment: plan.activeEnvironmentId,
                into: workspace.id,
                actionName: result.actionName,
                undoWith: context.undo
            ) else {
                throw MCPToolInputError("The collection could not be added to the workspace.")
            }
            targetWorkspaceId = workspace.id
            collectionId = insertedId
        } else {
            plan = .newWorkspace(result, collectionName: customName)
            let workspace = Workspace(
                name: customName ?? result.title,
                collections: [plan.collection],
                variables: plan.variables,
                environments: plan.environments,
                auth: plan.workspaceAuth
            )
            // Don't switch the user's view to the new workspace from outside the app.
            targetWorkspaceId = appState.importWorkspace(
                workspace,
                requests: plan.requests,
                activatingEnvironment: plan.activeEnvironmentId,
                selectingIn: nil,
                actionName: result.actionName,
                undoWith: context.undo
            )
            collectionId = appState.workspaces.first { $0.id == targetWorkspaceId }?.collections.first?.id ?? plan.collection.id
        }

        let workspaceName = appState.workspaces.first { $0.id == targetWorkspaceId }?.name ?? ""
        return .success([
            "format": .string(result.format.rawValue),
            "kind": "collection",
            "formatVersion": .string(result.formatVersion),
            "workspaceId": .string(targetWorkspaceId.uuidString),
            "workspaceName": .string(workspaceName),
            "collectionId": .string(collectionId.uuidString),
            "collectionName": .string(plan.collection.name),
            "requestCount": .integer(Int64(plan.requests.count)),
            "folderCount": .integer(Int64(result.folderCount)),
            "baseUrl": result.baseURL.map { .string($0) } ?? .null,
            "auth": .string(result.rootAuth.displayName),
            "authScope": .string(destination == "existingWorkspace" ? "collection" : "workspace"),
            "variablesAdded": .array(plan.importedVariables.map { .string($0.key) }),
            "variableScope": .string(plan.variables.isEmpty ? "collection" : "workspace"),
            "environmentsAdded": .array(plan.environments.map { .string($0.name) }),
            // Kept for older clients: imported variables now go on the collection instead of
            // being renamed to fit the workspace.
            "renamedVariables": .array([]),
            "warnings": .array(result.warnings.map { .string($0.message) })
        ])
    }

    /// Adds an imported Postman environment to a workspace (the only one when none is named).
    private func importEnvironment(_ environmentImport: EnvironmentImport, into workspaceId: UUID?, name: String?) throws -> MCPToolResult {
        let workspace = try requireWorkspace(workspaceId)
        try requireWritable(workspace.id)
        var environment = environmentImport.environment
        if let name { environment.name = name }
        guard appState.addEnvironment(environment, to: workspace.id, actionName: environmentImport.actionName, undoWith: context.undo) else {
            throw MCPToolInputError("The environment could not be added to the workspace.")
        }
        return .success([
            "format": .string(ImportFormat.postman.rawValue),
            "kind": "environment",
            "workspaceId": .string(workspace.id.uuidString),
            "workspaceName": .string(workspace.name),
            "environmentId": .string(environment.id.uuidString),
            "environmentName": .string(environment.name),
            "isActive": .bool(appState.activeEnvironment(forWorkspace: workspace.id)?.id == environment.id),
            "variablesAdded": .array(environment.variables.map { .string($0.key) }),
            // Secret values stay on this Mac: never written to a workspace folder.
            "secretVariables": .array(environment.variables.filter(\.secret).map { .string($0.key) }),
            "warnings": .array(environmentImport.warnings.map { .string($0.message) })
        ])
    }
}

// MARK: - Registration

nonisolated extension MCPToolCatalog {
    static let importTools: [MCPTool] = [
        MCPTool(
            name: importOpenAPI,
            title: "Import OpenAPI Spec",
            description: """
            Imports an OpenAPI 3.0/3.1 spec (JSON or YAML) as a collection of requests, with one \
            folder per tag. Pass the spec text as spec, or an http(s) url to download it from; use \
            url for specs over a few megabytes. By default a new workspace is created, holding the \
            collection, a baseUrl variable, empty credential variables and the spec's auth. With \
            destination existingWorkspace, the collection is added to workspaceId and the variables \
            and auth go on the collection, where they apply to its requests only. Returns ids, counts \
            and warnings.
            """,
            input: objectSchema([
                "spec": ["type": "string", "description": "The spec's JSON or YAML text. Give this or url."],
                "url": ["type": "string", "description": "An http(s) URL to download the spec from. Give this or spec."],
                "destination": [
                    "type": "string",
                    "enum": ["newWorkspace", "existingWorkspace"],
                    "description": "Where to import. Defaults to existingWorkspace when workspaceId is given, otherwise newWorkspace."
                ],
                "workspaceId": uuidProperty(Self.importWorkspaceDescription),
                "name": ["type": "string", "description": "Name for the new workspace and collection. Defaults to the spec's title."]
            ]),
            output: MCPToolOutputSchemas.importOpenAPI,
            kind: .edit,
            annotations: ["readOnlyHint": false, "destructiveHint": false, "idempotentHint": false, "openWorldHint": true],
            agent: nil,
            handler: { host, arguments in try await host.importOpenAPI(arguments) }
        ),
        MCPTool(
            name: importCollection,
            title: "Import Collection",
            description: """
            Imports an OpenAPI 3.0/3.1 spec (JSON or YAML), a Postman Collection v2.0/v2.1 (JSON) or \
            a single-file (bundled) OpenCollection (Bruno's YAML format) as a collection of requests, \
            or a Postman environment as an environment; the format is detected automatically. A \
            Bruno collection kept as a folder can only be imported in Relay itself. An \
            OpenCollection's environments are added with it (environmentsAdded), and its \
            assertions, request variables and post-response variables become scripts. Pass the \
            text as content, or an http(s) url to download it from. \
            Postman folders, folder and collection variables, auth, request settings, and \
            pre-request and test scripts are kept; imported scripts don't run until the user \
            clicks Allow in Relay. File fields and auth types Relay lacks are left out with \
            warnings. By default a collection \
            gets a new workspace. With destination existingWorkspace, it is added to workspaceId and \
            its variables and auth go on the collection. An environment is always added to \
            workspaceId, and becomes active if it is the workspace's first; Postman secret \
            variables stay secret (secretVariables): their values are kept on this Mac, never in a \
            workspace's folder. A read-only workspace can't be imported into. The result's kind is \
            collection or environment. Returns ids, counts and warnings.
            """,
            input: objectSchema([
                "content": ["type": "string", "description": "The spec's or collection's JSON or YAML text. Give this or url."],
                "url": ["type": "string", "description": "An http(s) URL to download the spec or collection from. Give this or content."],
                "format": [
                    "type": "string",
                    "enum": ["auto", "openapi", "postman", "opencollection"],
                    "description": "The expected format. Defaults to auto; other values reject documents of a different format."
                ],
                "destination": [
                    "type": "string",
                    "enum": ["newWorkspace", "existingWorkspace"],
                    "description": "Where to import. Defaults to existingWorkspace when workspaceId is given, otherwise newWorkspace."
                ],
                "workspaceId": uuidProperty(Self.importWorkspaceDescription + " Also where an environment goes."),
                "name": ["type": "string", "description": "Name for the new workspace and collection, or for an imported environment. Defaults to the document's title."]
            ]),
            output: MCPToolOutputSchemas.importCollection,
            kind: .edit,
            annotations: ["readOnlyHint": false, "destructiveHint": false, "idempotentHint": false, "openWorldHint": true],
            agent: MCPTool.Agent(
                description: """
                Imports an OpenAPI 3.0/3.1 spec (JSON or YAML), a Postman Collection v2.0/v2.1 (JSON) or \
                a single-file (bundled) OpenCollection (Bruno's YAML format) into this workspace as a new \
                collection, or a Postman environment as a new environment; the format is detected \
                automatically. Pass the text as content, or an http(s) url to download it from. The \
                document's variables and auth go on the new collection. An OpenCollection's environments \
                are added with it (environmentsAdded), and its assertions, request variables and \
                post-response variables become scripts. Postman folders, folder and collection variables, \
                auth, request settings, and pre-request and test scripts are kept; imported scripts don't \
                run until the user clicks Allow in Relay. A Bruno collection kept as a folder can only be \
                imported in Relay itself. File fields and auth types Relay lacks are left out with \
                warnings. An environment becomes active if it is the workspace's first; Postman secret \
                variables stay secret (secretVariables): their values are kept on this Mac. A read-only \
                workspace can't be imported into. The result's kind is collection or environment. Returns \
                ids, counts and warnings.
                """,
                propertyDescriptions: [
                    "name": "Name for the new collection or environment. Defaults to the document's title."
                ],
                presentation: .init(.write, "Import", chip: .argument(["name", "url"], or: "Collection"), detail: AgentToolPresentation.counting("requestCount", "request")),
                approval: .importFromURL
            ),
            handler: { host, arguments in try await host.importCollection(arguments) }
        )
    ]
}

nonisolated extension MCPToolOutputSchemas {
    static let importOpenAPI = importResult
    static let importCollection = importResult
}
