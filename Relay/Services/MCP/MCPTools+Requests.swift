import Foundation

extension MCPToolHost {
    func listRequests(_ arguments: MCPArguments) throws -> MCPToolResult {
        let workspaceFilter = try arguments.uuid("workspaceId") ?? context.scopedWorkspaceId
        let includeDrafts = try arguments.bool("includeDrafts", default: true)
        if let workspaceFilter {
            _ = try workspace(withId: workspaceFilter)
        }

        let workspaces = appState.workspaces.filter { workspaceFilter == nil || $0.id == workspaceFilter }
        var entries: [JSONValue] = []
        var collections: [JSONValue] = []

        for workspace in workspaces {
            for collection in workspace.collections {
                appendRequests(
                    in: collection.items,
                    path: [collection.name],
                    folderId: nil,
                    workspace: workspace,
                    collection: collection,
                    to: &entries
                )
                var folders: [JSONValue] = []
                appendFolders(in: collection.items, path: [collection.name], to: &folders)
                collections.append([
                    "id": .string(collection.id.uuidString),
                    "name": .string(collection.name),
                    "workspaceId": .string(workspace.id.uuidString),
                    "folders": .array(folders)
                ])
            }
        }

        if includeDrafts {
            let workspaceNames = Dictionary(appState.workspaces.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
            for draftId in appState.draftIds {
                // Without a filter every draft is listed, including those tied to no workspace.
                guard let draft = appState.requests[draftId],
                      workspaceFilter == nil || draft.workspaceId == workspaceFilter
                        || (context.scopedWorkspaceId != nil && !appState.hasWorkspace(draft.workspaceId)) else { continue }
                let workspaceName = workspaceNames[draft.workspaceId]
                entries.append([
                    "id": .string(draft.id.uuidString),
                    "name": .string(draft.sidebarTitle(isDraft: true)),
                    "method": .string(draft.method.rawValue),
                    "kind": .string(draft.mcpKind),
                    "url": .string(draft.url),
                    "workspaceId": workspaceName == nil ? .null : .string(draft.workspaceId.uuidString),
                    "workspaceName": .optionalString(workspaceName),
                    "isDraft": true,
                    "hasScripts": .bool(!draft.scripts.isEmpty)
                ])
            }
        }

        let words = (try arguments.optionalString("query") ?? "").lowercased().split(whereSeparator: \.isWhitespace)
        let matched = words.isEmpty ? entries : entries.filter { Self.entry($0, matches: words) }
        let limit = try Self.listLimit(arguments, default: context.scopedWorkspaceId == nil ? nil : Self.scopedListLimit)

        let workspaceList: [JSONValue] = appState.workspaces.filter { isInScope($0.id) }.map { workspace in
            let active = appState.activeEnvironment(in: workspace)
            var entry: [String: JSONValue] = [
                "id": .string(workspace.id.uuidString),
                "name": .string(workspace.name),
                "isCurrent": .bool(workspace.id == appState.activeWorkspaceId),
                "environments": .array(workspace.environments.map { environment in
                    [
                        "id": .string(environment.id.uuidString),
                        "name": .string(environment.name),
                        "isActive": .bool(environment.id == active?.id)
                    ]
                }),
                "activeEnvironment": .optionalString(active?.name)
            ]
            entry.merge(workspaceStatus(workspace.id)) { _, status in status }
            return .object(entry)
        }

        return .success([
            "workspaces": .array(workspaceList),
            "collections": .array(collections),
            "requests": .array(limit.map { Array(matched.prefix($0)) } ?? matched),
            "totalCount": .integer(Int64(matched.count))
        ])
    }

    /// How many requests a scoped caller gets unless it asks: enough for a model to find its way,
    /// without a large workspace filling its context.
    private static let scopedListLimit = 200

    private static func listLimit(_ arguments: MCPArguments, default defaultLimit: Int?) throws -> Int? {
        guard let value = arguments.value("limit") else { return defaultLimit }
        guard let limit = value.intValue, limit > 0 else {
            throw MCPToolInputError("Argument “limit” must be a whole number of at least 1.")
        }
        return limit
    }

    private static func entry(_ entry: JSONValue, matches words: [Substring]) -> Bool {
        guard let object = entry.objectValue else { return false }
        let path = object["path"]?.arrayValue?.compactMap(\.stringValue) ?? []
        let text = ([object["name"]?.stringValue, object["url"]?.stringValue].compactMap { $0 } + path)
            .joined(separator: " ")
            .lowercased()
        return words.allSatisfy { text.contains($0) }
    }

    private func appendRequests(
        in items: [CollectionItem],
        path: [String],
        folderId: UUID?,
        workspace: Workspace,
        collection: Collection,
        to entries: inout [JSONValue]
    ) {
        for item in items {
            switch item {
            case .request(let id):
                guard let request = appState.requests[id] else { continue }
                var entry: [String: JSONValue] = [
                    "id": .string(id.uuidString),
                    "name": .string(request.sidebarTitle(isDraft: false)),
                    "method": .string(request.method.rawValue),
                    "kind": .string(request.mcpKind),
                    "url": .string(request.url),
                    "workspaceId": .string(workspace.id.uuidString),
                    "workspaceName": .string(workspace.name),
                    "collectionId": .string(collection.id.uuidString),
                    "path": .array(path.map { .string($0) }),
                    "isDraft": false,
                    "hasScripts": .bool(!request.scripts.isEmpty)
                ]
                if let folderId { entry["folderId"] = .string(folderId.uuidString) }
                entries.append(.object(entry))
            case .folder(let folder):
                appendRequests(in: folder.children, path: path + [folder.name], folderId: folder.id, workspace: workspace, collection: collection, to: &entries)
            }
        }
    }

    /// Every folder in `items`, outermost first, with its path from the collection's name down.
    /// Listed apart from the requests so an empty folder can be found too.
    private func appendFolders(in items: [CollectionItem], path: [String], to folders: inout [JSONValue]) {
        for case .folder(let folder) in items {
            let folderPath = path + [folder.name]
            folders.append([
                "id": .string(folder.id.uuidString),
                "name": .string(folder.name),
                "path": .array(folderPath.map { .string($0) })
            ])
            appendFolders(in: folder.children, path: folderPath, to: &folders)
        }
    }

    /// The active workspace (the one the user was in last), for clients to pass as workspaceId.
    func getActiveWorkspace() -> MCPToolResult {
        guard let workspace = appState.workspace(withId: appState.activeWorkspaceId) else {
            return .failure("Relay has no workspaces.")
        }
        let environment = appState.activeEnvironment(in: workspace)
        var result: [String: JSONValue] = [
            "workspaceId": .string(workspace.id.uuidString),
            "name": .string(workspace.name),
            "activeEnvironmentId": .optionalString(environment?.id.uuidString),
            "activeEnvironment": .optionalString(environment?.name),
            "workspaceCount": .integer(Int64(appState.workspaces.count)),
            "isFallback": .bool(appState.lastActiveWorkspaceId != workspace.id)
        ]
        result.merge(workspaceStatus(workspace.id)) { _, status in status }
        return .success(.object(result))
    }

    /// The workspace a new draft goes in: the one named, or none.
    private func draftWorkspaceId(_ arguments: MCPArguments) throws -> UUID {
        guard let id = try arguments.uuid("workspaceId") ?? context.scopedWorkspaceId else {
            return HTTPRequestModel.unassignedWorkspaceId
        }
        return try workspace(withId: id).id
    }

    func addDraft(_ arguments: MCPArguments) throws -> MCPToolResult {
        let built = try MCPDraftBuilder.makeRequest(arguments, workspaceId: draftWorkspaceId(arguments))
        return try insertDraft(built.request, actionName: "Add Draft", warnings: built.warnings)
    }

    func addDraftFromCurl(_ arguments: MCPArguments) throws -> MCPToolResult {
        let command = try arguments.string("command")
        let workspaceId = try draftWorkspaceId(arguments)
        let parsed: CurlImportResult
        do {
            parsed = try CurlCommandParser.parse(command, workspaceId: workspaceId)
        } catch let error as ImportError {
            throw MCPToolInputError(error.localizedDescription)
        }

        var request = parsed.request
        if let name = try arguments.optionalString("name") {
            request.name = name
        }
        return try insertDraft(request, actionName: "Import cURL Request", warnings: parsed.warnings.map(\.message))
    }

    /// An external client is outside any window, so has no undo manager to register with; the user
    /// removes an unwanted draft like any other.
    private func insertDraft(_ request: HTTPRequestModel, actionName: String, warnings: [String]) throws -> MCPToolResult {
        guard let draftId = appState.insertDraft(request, actionName: actionName, undoWith: context.undo),
              let draft = appState.requests[draftId] else {
            throw MCPToolInputError("The draft could not be added to the workspace.")
        }

        return .success([
            "draftId": .string(draftId.uuidString),
            "name": .string(draft.sidebarTitle(isDraft: true)),
            "method": .string(draft.method.rawValue),
            "kind": .string(draft.mcpKind),
            "url": .string(draft.url),
            "workspaceId": appState.hasWorkspace(draft.workspaceId) ? .string(draft.workspaceId.uuidString) : .null,
            "workspaceName": .optionalString(appState.workspace(withId: draft.workspaceId)?.name),
            "warnings": .array(warnings.map { .string($0) })
        ])
    }
}

extension HTTPRequestModel {
    /// The request's kind as MCP tools report it: http, websocket, or for a connection type this
    /// build doesn't know, its type name.
    nonisolated var mcpKind: String {
        switch connection {
        case nil: "http"
        case .webSocket: "websocket"
        case .unsupported(let connection): connection.type
        }
    }
}

// MARK: - Registration

nonisolated extension MCPToolCatalog {
    static let requestTools: [MCPTool] = [
        MCPTool(
            name: listRequests,
            title: "List Requests",
            description: """
            Lists the requests saved in Relay's collections, with their folder path and the id of the \
            folder holding them (folderId, absent at a collection's top level), plus the user's \
            drafts. Returns the workspaces too, with their environments and which one is active, and \
            the collections with every folder's id and path, including empty ones. \
            isCurrent marks the workspace of the Relay window the user was in last. A draft that \
            isn't tied to a workspace has a null workspaceId. kind is http or websocket. Each \
            workspace's location is "relay" (kept in Relay's own storage) or the path of the folder \
            it lives in, such as a git repository. readOnly is true while files in its folder can't \
            be read (a merge in progress, say); tools can't change it until the user fixes them. \
            unavailable, when present, says why a workspace can't be shown at all.
            """,
            input: objectSchema([
                "workspaceId": uuidProperty("Only list requests (and drafts) in this workspace. Defaults to every workspace, and every draft."),
                "includeDrafts": ["type": "boolean", "description": "Include drafts. Defaults to true."],
                "query": ["type": "string", "description": "Only list requests whose name, URL or folder path holds every word of this."],
                "limit": ["type": "integer", "description": "The most requests to return. totalCount says how many matched."]
            ]),
            output: MCPToolOutputSchemas.listRequests,
            kind: .read,
            agent: MCPTool.Agent(
                description: """
                Lists the requests saved in this workspace's collections, with their folder path and the id \
                of the folder holding them (folderId, absent at a collection's top level), plus the \
                workspace's drafts. Also returns the workspace with its environments and which one is \
                active, and its collections with every folder's id and path, including empty ones. kind is \
                http or websocket. readOnly is true while files in the workspace's folder can't be read (a \
                merge in progress, say); tools can't change it until the user fixes them.
                """,
                presentation: .init(.read, "List Requests", detail: AgentToolPresentation.counting("totalCount", "request")),
                target: .scopedWorkspace
            ),
            handler: { host, arguments in try host.listRequests(arguments) }
        ),
        MCPTool(
            name: getActiveWorkspace,
            title: "Get Active Workspace",
            description: """
            Returns the workspace of the Relay window the user was in last, with its active \
            environment. Each Relay window shows its own workspace; use this to pick a workspaceId \
            when the user means "the workspace I'm in". isFallback is true when no window has been \
            active yet (or its workspace is gone) and the first workspace is returned instead. \
            location, readOnly and unavailable are as in list_requests.
            """,
            input: objectSchema([:]),
            output: MCPToolOutputSchemas.getActiveWorkspace,
            kind: .read,
            agent: nil,
            handler: { host, _ in host.getActiveWorkspace() }
        ),
        MCPTool(
            name: addDraft,
            title: "Add Draft",
            description: """
            Creates a new draft request in Relay's sidebar. A query string in the url is split into \
            query parameters. Auth is inherited from the workspace (and global settings) unless headers set it. \
            With kind "websocket" it's a WebSocket request instead: it has no method or body, and takes \
            subprotocols and saved messages. Relay doesn't connect it; the user does.
            """,
            input: objectSchema([
                "url": ["type": "string", "description": "The request URL. May contain {{variable}} tokens. For a WebSocket, ws:// or wss:// (http and https become them)."],
                "kind": ["type": "string", "enum": ["http", "websocket"], "description": "The kind of request. Defaults to http."],
                "subprotocols": [
                    "type": "array",
                    "description": "WebSocket only: subprotocols offered in Sec-WebSocket-Protocol, in order.",
                    "items": ["type": "string"]
                ],
                "messages": [
                    "type": "array",
                    "description": "WebSocket only: messages saved on the request for the user to send once connected. Text and JSON bodies may hold {{variable}} tokens, resolved as each is sent.",
                    "items": [
                        "type": "object",
                        "properties": [
                            "name": ["type": "string"],
                            "format": ["type": "string", "enum": ["text", "json", "binary"], "description": "Defaults to text."],
                            "body": ["type": "string", "description": "The message: text, JSON text, or base64 for binary."]
                        ],
                        "required": ["body"]
                    ]
                ],
                "name": ["type": "string", "description": "Display name. Defaults to one derived from the URL."],
                "method": [
                    "type": "string",
                    "description": .string("""
                    HTTP method: \(HTTPMethod.standard.map(\.rawValue).joined(separator: ", ")), or any \
                    custom token such as PROPFIND. Uppercased. Defaults to GET, or POST when a body is given.
                    """)
                ],
                "headers": keyValueArray("Request headers."),
                "queryParams": keyValueArray("Query parameters, added after any in the url."),
                "body": bodySchema("The request body."),
                "settings": settingsSchema("""
                    How the draft is sent. Each field overrides Relay's default from Settings → Network; \
                    leave a field out to inherit it. A WebSocket uses timeout for its handshake and ignores redirects.
                    """),
                "workspaceId": uuidProperty(Self.draftWorkspaceDescription)
            ], required: ["url"]),
            output: MCPToolOutputSchemas.addDraft,
            kind: .edit,
            annotations: ["readOnlyHint": false, "destructiveHint": false, "idempotentHint": false],
            agent: MCPTool.Agent(presentation: .init(.write, "Add Draft", chip: .argument(["name", "url"], or: "New Draft")), changes: .newDraft),
            handler: { host, arguments in try host.addDraft(arguments) }
        ),
        MCPTool(
            name: addDraftFromCurl,
            title: "Add Draft from cURL",
            description: """
            Parses a curl command and creates a draft request from it in Relay's sidebar. The command \
            is parsed, never executed. Returns warnings for any options Relay couldn't represent.
            """,
            input: objectSchema([
                "command": ["type": "string", "description": "The full curl command, e.g. curl -X POST https://… -d '…'"],
                "name": ["type": "string", "description": "Display name for the draft."],
                "workspaceId": uuidProperty(Self.draftWorkspaceDescription)
            ], required: ["command"]),
            output: MCPToolOutputSchemas.addDraftFromCurl,
            kind: .edit,
            annotations: ["readOnlyHint": false, "destructiveHint": false, "idempotentHint": false],
            agent: MCPTool.Agent(presentation: .init(.write, "Add Draft", chip: .argument(["name", "url"], or: "New Draft")), changes: .newDraft),
            handler: { host, arguments in try host.addDraftFromCurl(arguments) }
        )
    ]
}

nonisolated extension MCPToolOutputSchemas {
    static let listRequests = object([
        "workspaces": array(workspace),
        "collections": array(object([
            "id": string,
            "name": string,
            "workspaceId": string,
            "folders": array(object(["id": string, "name": string, "path": strings], required: ["id", "name", "path"]))
        ], required: ["id", "name", "workspaceId", "folders"])),
        "requests": array(object([
            "id": string, "name": string, "method": string, "kind": string, "url": string,
            "workspaceId": nullableString, "workspaceName": nullableString,
            "collectionId": string, "folderId": string, "path": strings,
            "isDraft": boolean, "hasScripts": boolean
        ], required: ["id", "name", "method", "kind", "url", "workspaceId", "workspaceName", "isDraft", "hasScripts"])),
        "totalCount": integer
    ], required: ["workspaces", "collections", "requests", "totalCount"])
    static let getActiveWorkspace = object(workspaceStatus.merging([
        "workspaceId": string, "name": string, "activeEnvironmentId": nullableString,
        "activeEnvironment": nullableString, "workspaceCount": integer, "isFallback": boolean
    ]) { $1 }, required: ["workspaceId", "name", "activeEnvironmentId", "activeEnvironment", "workspaceCount", "isFallback", "location", "readOnly"])
    static let addDraft = draft
    static let addDraftFromCurl = draft
}
