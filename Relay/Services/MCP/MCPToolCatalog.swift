import Foundation

/// The tools Relay's MCP server offers, with the JSON Schemas clients use to call them.
nonisolated enum MCPToolCatalog {
    static let listRequests = "list_requests"
    static let getActiveWorkspace = "get_active_workspace"
    static let addDraft = "add_draft"
    static let addDraftFromCurl = "add_draft_from_curl"
    static let importOpenAPI = "import_openapi"
    static let importCollection = "import_collection"
    static let exportCollection = "export_collection"
    static let listGenerators = "list_generators"
    static let getGenerator = "get_generator"
    static let generateCode = "generate_code"
    static let testGenerator = "test_generator"
    static let createGenerator = "create_generator"
    static let getScripts = "get_scripts"
    static let setScripts = "set_scripts"
    static let getRequest = "get_request"
    static let updateRequest = "update_request"
    static let sendRequest = "send_request"
    static let listVariables = "list_variables"
    static let setVariables = "set_variables"
    static let getAuth = "get_auth"
    static let setAuth = "set_auth"
    static let createFolder = "create_folder"
    static let moveItem = "move_item"
    static let renameItem = "rename_item"
    static let deleteItem = "delete_item"
    static let getResponse = "get_response"
    static let listHistory = "list_history"

    /// Every tool, in the order `tools/list` gives them. Each group is registered in its
    /// `MCPTools+*.swift` file.
    static let tools: [MCPTool] = requestTools + importTools + exportTools + codeGenTools + scriptTools
        + sendTools + workspaceTools + historyTools

    /// Traps on a name registered twice.
    private static let byName = Dictionary(uniqueKeysWithValues: tools.map { ($0.name, $0) })

    static func tool(named name: String) -> MCPTool? {
        byName[name]
    }

    /// Every tool as `tools/list` advertises it, each with its output schema.
    static let all: [MCPToolDefinition] = tools.map(\.definition)

    /// The tools that change the workspace or Relay's generators (`MCPTool.Kind.edit`). A
    /// successful call starts the agent's count of repeated calls again
    /// (`AgentLimits.maximumRepeats`). Every other tool is either annotated read-only or is
    /// `send_request`.
    static let editingTools: Set<String> = Set(tools.filter { $0.kind == .edit }.map(\.name))

    /// Arguments the sidebar agent doesn't get, because the chat decides them.
    /// `global` too: globals reach every workspace, beyond a chat's.
    static let agentHiddenArguments: Set<String> = ["workspaceId", "destination", "resolveVariables", "global"]

    /// The tools as the sidebar agent gets them: those with an `MCPTool.Agent`. A chat acts on its
    /// own workspace, so it has no choice of workspace to make, and generated code always keeps its
    /// `{{variables}}`. `get_active_workspace` and `import_openapi` (which `import_collection`
    /// covers) are left out. Tools whose text would mention a hidden argument have their own
    /// descriptions in their `MCPTool.Agent`.
    static let agentTools: [MCPToolDefinition] = tools.compactMap { tool in
        guard let agent = tool.agent else { return nil }
        var definition = tool.definition
        if let description = agent.description {
            definition.description = description
        }
        guard var schema = definition.inputSchema.objectValue, var properties = schema["properties"]?.objectValue else { return definition }
        properties = properties.filter { !agentHiddenArguments.contains($0.key) }
        for (key, description) in agent.propertyDescriptions {
            guard var property = properties[key]?.objectValue else { continue }
            property["description"] = .string(description)
            properties[key] = .object(property)
        }
        schema["properties"] = .object(properties)
        if let required = schema["required"]?.arrayValue {
            schema["required"] = .array(required.filter { !agentHiddenArguments.contains($0.stringValue ?? "") })
        }
        definition.inputSchema = .object(schema)
        return definition
    }

    /// The source format and `req` / `r` contract a generator is written against, from
    /// `ExportRequest` and `relay-prelude.js`. Keep it in step with both.
    static let generatorContract = """
    SOURCE FORMAT
    var manifest = { id: 'rust-ureq', name: 'ureq', group: 'Rust', language: 'rust', fileExtension: 'rs', order: 0, kind: 'http' };
    function generate(req, r) { return '...'; }  // returns the code as a string
    id and name are required; kind is 'http' (default) or 'websocket'. Plain JavaScript (ES2020) with no require, fetch or timers. console.log output is returned as logs.

    req (the request, with its auth and settings applied):
      kind: 'http' | 'websocket'
      name: string
      method: string                 // uppercase, e.g. 'POST'
      url: string                    // absolute, query included; {{tokens}} may remain as written
      urlWithoutQuery: string
      urlParts: { scheme, host, port?: number, path, query?: string }
      headers: [{ name, value }]     // the user's headers; NOT the Authorization or Cookie that auth and cookies add
      queryParams: [{ name, value }] // decoded; already in url
      body: {
        type: 'none' | 'json' | 'form' | 'multipart' | 'raw',
        text?: string,               // serialized body for json, form and raw; absent for none and multipart
        contentType?: string,        // implied Content-Type, also in headers when sent
        params?: [{ name, value }],  // form only
        parts?: [{ name, value, isFile, fileName?, contentType? }],  // multipart only; for a file part, value is its path
        boundary?: string,           // multipart only
        graphQL?: { query, variables?: string, operationName? }  // GraphQL bodies, whose type is 'json'
      }
      auth: { type: 'none' | 'bearer' | 'basic' | 'digest' | 'ntlm' | 'awsv4' | 'oauth1' | 'hawk',
              token?, username?, password?, accessKeyId?, secretAccessKey?, sessionToken?, region?, service?,
              headers?: [{ name, value }] }   // signed auth's computed headers; API key, JWT and OAuth 2 arrive in headers or url instead
      cookies: [{ name, value }]
      settings?: { timeout: number (seconds), followsRedirects: boolean, maximumRedirects: number, verifiesCertificates: boolean }
      webSocket?: { subprotocols: [string], messages: [{ name, format: 'text' | 'json' | 'binary', text }], selectedMessageIndex?, pingInterval?, maximumMessageSize }  // websocket only; binary text is base64
      meta: { missingVariables: [string], variablesResolved: boolean }

    r (helpers):
      r.allHeaders(req)              // every header sent: req.headers plus auth, Sec-WebSocket-Protocol and Cookie headers
      r.authHeaders(req.auth), r.authHeader(req.auth), r.authNote(req.auth, req)  // a note for auth the target can't express, or null
      r.headersWithout(headers, ['Content-Type']), r.hasHeader(headers, name), r.cookieHeader(req.cookies), r.hostHeader(req), r.subprotocolHeader(req)
      r.q.js | go | java | kotlin | csharp | swift | python | rust | c | shell | shellDouble | powershell | php | ruby (text)  // quoted string literals
      r.json(value, spaces), r.parseJSON(text) (null when invalid), r.base64(text), r.percentEncode(text), r.formEncode(pairs), r.byteLength(text)
      r.multipartParam(text)  // a multipart part's name or fileName, escaped to go between double quotes; r.headerValue(text) drops CR and LF
      r.builder(joiner) with add(text), addIf(cond, text), addAll(items), isEmpty(), join(); r.indent(text, spaces); r.lines(...items)  // skips null, undefined and false
    """

    // MARK: - Input Schema Helpers

    static let draftWorkspaceDescription = """
        Workspace for the draft. Optional: without it the draft isn't tied to a workspace. It then \
        uses the variables, environment and auth of the Relay window that shows it, and joins that \
        window's workspace when the user edits or sends it.
        """

    static let importWorkspaceDescription = """
        Workspace for an existingWorkspace import. Required when Relay has more than one \
        workspace; get_active_workspace gives the one the user was in last.
        """

    static let readOnly: JSONValue = ["readOnlyHint": true, "openWorldHint": false]

    static func objectSchema(_ properties: [String: JSONValue], required: [String] = []) -> JSONValue {
        var schema: [String: JSONValue] = ["type": "object", "properties": .object(properties)]
        if !required.isEmpty {
            schema["required"] = .array(required.map { .string($0) })
        }
        return .object(schema)
    }

    static func uuidProperty(_ description: String) -> JSONValue {
        ["type": "string", "format": "uuid", "description": .string(description)]
    }

    static func stringArray(_ description: String) -> JSONValue {
        ["type": "array", "description": .string(description), "items": ["type": "string"]]
    }

    /// A request body, as `add_draft` and `update_request` take it.
    static func bodySchema(_ description: String) -> JSONValue {
        [
            "type": "object",
            "description": .string(description + """
             json takes content (a string or any JSON value); raw takes content and contentType; \
            formUrlEncoded takes fields; multipart takes parts; graphql takes query, variables and \
            operationName and is sent as a JSON POST.
            """),
            "properties": [
                "type": ["type": "string", "enum": ["none", "json", "formUrlEncoded", "multipart", "raw", "graphql"]],
                "content": ["description": "Body text for raw, or the JSON body (string or value) for json."],
                "contentType": ["type": "string", "description": "Content-Type for raw bodies. Defaults to text/plain."],
                "query": ["type": "string", "description": "The GraphQL document, for graphql bodies."],
                "variables": ["description": "GraphQL variables: a JSON object, or its text (which may hold {{variable}} tokens)."],
                "operationName": ["type": "string", "description": "Which operation in the document to run, for graphql bodies with several."],
                "fields": keyValueArray("Fields for formUrlEncoded bodies."),
                "parts": [
                    "type": "array",
                    "description": "Parts for multipart bodies.",
                    "items": [
                        "type": "object",
                        "properties": [
                            "name": ["type": "string"],
                            "value": ["type": "string", "description": "The text value, or a file path when isFile is true."],
                            "isFile": ["type": "boolean"],
                            "enabled": ["type": "boolean", "description": "Disabled parts are kept but not sent. Defaults to true."],
                            "fileName": ["type": "string"],
                            "contentType": ["type": "string"]
                        ],
                        "required": ["name"]
                    ]
                ]
            ],
            "required": ["type"]
        ]
    }

    /// Request settings, as `add_draft` and `update_request` take them (`MCPDraftBuilder.makeSettings`).
    /// Each field overrides the level above; one left out is left alone.
    static func settingsSchema(_ description: String) -> JSONValue {
        let timeouts = RequestPreferences.validTimeouts
        let redirects = RequestSettings.validMaximumRedirects
        return [
            "type": "object",
            "description": .string(description),
            "properties": [
                "timeout": [
                    "type": "number",
                    "minimum": .integer(Int64(timeouts.lowerBound)),
                    "maximum": .integer(Int64(timeouts.upperBound)),
                    "description": .string("Seconds to wait for the server, from \(Int(timeouts.lowerBound)) to \(Int(timeouts.upperBound)).")
                ],
                "followsRedirects": ["type": "boolean", "description": "Follow redirects. False returns the 3xx response."],
                "maximumRedirects": [
                    "type": "integer",
                    "minimum": .integer(Int64(redirects.lowerBound)),
                    "maximum": .integer(Int64(redirects.upperBound)),
                    "description": .string("The most redirects followed, up to \(redirects.upperBound).")
                ],
                "followsOriginalMethod": ["type": "boolean", "description": "Repeat the method and body after a 301 or 302 instead of switching to GET."],
                "keepsAuthorizationAcrossOrigins": ["type": "boolean", "description": "Keep the Authorization header on a redirect to another origin."],
                "verifiesCertificates": ["type": "boolean", "description": "False accepts untrusted TLS certificates, like curl --insecure."],
                "usesProxy": ["type": "boolean", "description": "False connects directly, without the proxy set in Settings → Network."]
            ],
            "additionalProperties": false
        ]
    }

    static func keyValueArray(_ description: String) -> JSONValue {
        [
            "type": "array",
            "description": .string(description),
            "items": [
                "type": "object",
                "properties": [
                    "key": ["type": "string"],
                    "value": ["type": "string"],
                    "enabled": ["type": "boolean", "description": "Defaults to true."],
                    "description": ["type": "string"]
                ],
                "required": ["key"]
            ]
        ]
    }
}
