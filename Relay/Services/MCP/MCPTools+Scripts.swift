import Foundation

extension MCPToolHost {
    func getScripts(_ arguments: MCPArguments) throws -> MCPToolResult {
        let target = try scriptTarget(arguments)
        var result = scriptDescription(of: target.owner, name: target.name)
        if case .request = target.owner {
            result["inherited"] = .array(appState.inheritedScriptLevels(for: target.owner).map { level in
                .object(scriptDescription(of: level.owner, name: level.name))
            })
        }
        return .success(.object(result))
    }

    func setScripts(_ arguments: MCPArguments) throws -> MCPToolResult {
        let target = try scriptTarget(arguments)
        if let workspaceId = workspaceId(of: target.owner) {
            try requireWritable(workspaceId)
        }
        let preRequest = try arguments.optionalString("preRequest")
        let postResponse = try arguments.optionalString("postResponse")
        guard preRequest != nil || postResponse != nil else {
            throw MCPToolInputError("Give preRequest, postResponse or both.")
        }

        if try arguments.bool("validate", default: true) {
            for (label, source) in [("preRequest", preRequest), ("postResponse", postResponse)] {
                guard let source, let error = appState.environment.scriptRunner.validate(source) else { continue }
                let line = error.line.map { " on line \($0)" } ?? ""
                throw MCPToolInputError("The \(label) script has a syntax error\(line): \(error.message)")
            }
        }

        let previous = appState.scripts(of: target.owner) ?? ScriptSet()
        var scripts = previous
        if let preRequest { scripts.preRequest = preRequest }
        if let postResponse { scripts.postResponse = postResponse }
        // Scripts an agent writes aren't approved, so they don't run until the user reviews them
        // and clicks Allow in the Scripts tab.
        appState.setScripts(of: target.owner, to: scripts, actionName: "Edit Scripts", undoWith: context.undo)

        var result = scriptDescription(of: target.owner, name: target.name)
        if !appState.unapprovedPhases(of: target.owner).isEmpty {
            result["note"] = "These scripts won't run until the user reviews them and clicks Allow in Relay's Scripts tab."
        }
        return .success(.object(result))
    }

    // MARK: - Helpers

    /// The workspace whose collections hold a script's owner; nil for a draft.
    private func workspaceId(of owner: ScriptOwner) -> UUID? {
        switch owner {
        case .request(let id), .folder(let id):
            appState.locateItem(id)?.workspaceId
        case .collection(let id):
            appState.workspaces.first { $0.collections.contains { $0.id == id } }?.id
        }
    }

    private func scriptTarget(_ arguments: MCPArguments) throws -> (owner: ScriptOwner, name: String) {
        let ids = [
            try arguments.uuid("requestId").map { ScriptOwner.request($0) },
            try arguments.uuid("folderId").map { ScriptOwner.folder($0) },
            try arguments.uuid("collectionId").map { ScriptOwner.collection($0) }
        ].compactMap { $0 }
        guard ids.count == 1, let owner = ids.first else {
            throw MCPToolInputError("Give exactly one of requestId, folderId or collectionId.")
        }
        switch owner {
        case .request(let id):
            return (owner, try request(withId: id).name)
        case .folder(let id):
            guard let folder = appState.collectionItem(withId: id)?.folder, isInScope(workspaceId(of: owner)) else {
                throw MCPToolInputError("No folder with id \(id.uuidString).")
            }
            return (owner, folder.name)
        case .collection(let id):
            guard let collection = appState.collection(withId: id), isInScope(workspaceId(of: owner)) else {
                throw MCPToolInputError("No collection with id \(id.uuidString). Call list_requests to find collection ids.")
            }
            return (owner, collection.name)
        }
    }

    private func scriptDescription(of owner: ScriptOwner, name: String) -> [String: JSONValue] {
        let scripts = appState.scripts(of: owner) ?? ScriptSet()
        return [
            "kind": .string(owner.kindLabel.lowercased()),
            "id": .string(owner.id.uuidString),
            "name": .string(name),
            "preRequest": .string(scripts.preRequest),
            "postResponse": .string(scripts.postResponse),
            "enabled": .bool(scripts.isEnabled),
            "approved": .bool(appState.unapprovedPhases(of: owner).isEmpty)
        ]
    }
}

// MARK: - Registration

nonisolated extension MCPToolCatalog {
    static let scriptTools: [MCPTool] = [
        MCPTool(
            name: getScripts,
            title: "Get Scripts",
            description: """
            Reads the JavaScript a request, folder or collection runs before its request is sent \
            (preRequest) and after the response arrives (postResponse). Give exactly one of \
            requestId, folderId or collectionId. For a request, also returns the collection and \
            folder scripts that run around it (outermost first). enabled is false for scripts the \
            user has turned off. approved is false for scripts that arrived from outside Relay \
            (written here, imported, or changed in the workspace's folder) and haven't been allowed \
            on this Mac yet; those don't run until the user clicks Allow.
            """,
            input: objectSchema([
                "requestId": uuidProperty("A request or draft, from list_requests."),
                "folderId": uuidProperty("A folder, from list_requests."),
                "collectionId": uuidProperty("A collection, from list_requests.")
            ]),
            output: MCPToolOutputSchemas.getScripts,
            kind: .read,
            agent: MCPTool.Agent(presentation: .init(.read, "Read Scripts")),
            handler: { host, arguments in try host.getScripts(arguments) }
        ),
        MCPTool(
            name: setScripts,
            title: "Set Scripts",
            description: """
            Replaces the pre-request and/or post-response script of a request, folder or collection \
            (exactly one of requestId, folderId or collectionId). Only the scripts given change; an \
            empty string clears one. Scripts are JavaScript with Postman's `pm` API (also available \
            as `relay`), Bruno-style `test(name, fn)`, `expect` (chai plus Jest matchers such as \
            toBe and toEqual), `assert` (chai; outside a test each call is recorded as an assertion), \
            `res`/`req`, console, setTimeout, top-level await, pm.sendRequest, and the libraries \
            lodash (_), CryptoJS, moment, uuid, ajv, xml2js and cheerio through require(). \
            pm.environment/collectionVariables/globals.set persist; pm.variables.set lasts for one \
            send. The scripts are checked for syntax errors unless validate is false. Scripts \
            written here don't run (approved: false) until the user reviews them and clicks Allow \
            in Relay's Scripts tab. A read-only workspace's scripts can't be changed.
            """,
            input: objectSchema([
                "requestId": uuidProperty("A request or draft, from list_requests."),
                "folderId": uuidProperty("A folder, from list_requests."),
                "collectionId": uuidProperty("A collection, from list_requests."),
                "preRequest": ["type": "string", "description": "The script run before the request is sent."],
                "postResponse": ["type": "string", "description": "The script run after the response arrives."],
                "validate": ["type": "boolean", "description": "Reject scripts with syntax errors. Defaults to true."]
            ]),
            output: MCPToolOutputSchemas.setScripts,
            kind: .edit,
            annotations: ["readOnlyHint": false, "destructiveHint": true, "idempotentHint": true, "openWorldHint": false],
            agent: MCPTool.Agent(
                presentation: .init(.write, label: AgentToolPresentation.scriptLinesLabel, detail: { structured, _ in structured["note"] != nil ? ["Waiting for Allow"] : [] }),
                changes: .scripts
            ),
            handler: { host, arguments in try host.setScripts(arguments) }
        )
    ]
}

nonisolated extension MCPToolOutputSchemas {
    static let getScripts = object(scriptsProperties.merging(["inherited": array(scripts)]) { $1 }, required: scriptsRequired)
    static let setScripts = object(scriptsProperties.merging(["note": string]) { $1 }, required: scriptsRequired)
}
