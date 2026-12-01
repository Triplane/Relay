import Foundation

/// Who a tool call is for, which decides how far it reaches.
struct MCPToolContext {
    /// The only workspace the caller can reach, besides drafts with none. Nil reaches them all.
    var scopedWorkspaceId: UUID?
    /// Where edits register undo steps. An external client is outside any window, so has none.
    var undo: UndoRegistrar?
    /// Whether generated code holds real credentials and resolved variables. Otherwise it keeps its
    /// `{{variables}}` and gets placeholders for credentials and cookies, like every other tool.
    var revealsCredentialsInCode: Bool

    /// An external MCP client. Settings → MCP's Reveal Credentials in Generated Code
    /// (`MCPServerController.setRevealsCredentialsInCode`) turns `revealsCredentialsInCode` on.
    static let external = MCPToolContext(scopedWorkspaceId: nil, undo: nil, revealsCredentialsInCode: false)
}

/// Runs MCP tool calls against the app's state. Lives on the main actor like `AppState`; the
/// transport reaches it by awaiting `call(name:arguments:)`, and the sidebar agent makes one per
/// turn, with its own context.
final class MCPToolHost {
    let appState: AppState
    /// Fixed for the sidebar Agent's hosts; `MCPServerController` sets the external host's
    /// `revealsCredentialsInCode` from Settings → MCP.
    var context: MCPToolContext

    init(appState: AppState, context: MCPToolContext = .external) {
        self.appState = appState
        self.context = context
    }

    func call(name: String, arguments: MCPArguments) async -> MCPToolCallOutcome {
        guard let tool = MCPToolCatalog.tool(named: name) else {
            return .unknownTool
        }
        // Until the load finishes, a new draft would be overwritten by the drafts read from disk.
        guard appState.hasLoadedFromDisk else {
            return .result(.failure("Relay is still loading its data. Try again in a moment."))
        }

        do {
            try requireScope(of: arguments)
            return .result(try await tool.handler(self, arguments))
        } catch let error as MCPToolInputError {
            return .result(.failure(error.message))
        } catch let error as CodeGeneratorError {
            return .result(.failure(error.message))
        } catch {
            return .result(.failure(error.localizedDescription))
        }
    }

    // MARK: - Scope

    /// The arguments naming something a caller's scope limits, each resolved through its
    /// scope-checked accessor before any tool runs, so a tool can't reach outside the caller's
    /// workspace by forgetting a check. Tools still look up what they act on themselves, and
    /// check more than this where they need to (writability, a draft having no workspace).
    static let scopedArguments: [(key: String, kind: ScopedArgument)] = [
        ("requestId", .request),
        ("testRequestId", .request),
        ("workspaceId", .workspace),
        ("collectionId", .collection),
        ("folderId", .folder)
    ]

    enum ScopedArgument {
        case request, workspace, collection, folder
    }

    /// Throws, with the accessor's message, for an id the caller can't reach.
    func requireScope(of arguments: MCPArguments) throws {
        for (key, kind) in Self.scopedArguments {
            guard let id = try arguments.uuid(key) else { continue }
            switch kind {
            case .request: _ = try request(withId: id)
            case .workspace: _ = try workspace(withId: id)
            case .collection: _ = try collection(withId: id)
            case .folder: _ = try folder(withId: id)
            }
        }
    }

    // MARK: - Shared helpers

    /// The workspace with an id a tool was given.
    func workspace(withId id: UUID) throws -> Workspace {
        guard isInScope(id), let workspace = appState.workspace(withId: id) else {
            throw MCPToolInputError("No workspace with id \(id.uuidString). Available: \(workspaceSummary).")
        }
        return workspace
    }

    /// Whether this caller may reach something in `workspaceId`. A request whose workspace is gone
    /// or was never set belongs to no workspace, so stays in reach.
    func isInScope(_ workspaceId: UUID?) -> Bool {
        guard let scoped = context.scopedWorkspaceId, let workspaceId else { return true }
        return workspaceId == scoped || !appState.hasWorkspace(workspaceId)
    }

    /// The workspace a tool that needs one acts on: the caller's own, the one named, or the only
    /// one. Each Relay window shows its own workspace, so with several there's no "current" one to
    /// assume.
    func requireWorkspace(_ id: UUID?) throws -> Workspace {
        if let scoped = context.scopedWorkspaceId {
            return try workspace(withId: id ?? scoped)
        }
        if let id {
            return try workspace(withId: id)
        }
        guard appState.workspaces.count > 1 else {
            guard let workspace = appState.workspaces.first else {
                throw MCPToolInputError("Relay has no workspaces.")
            }
            return workspace
        }
        throw MCPToolInputError("""
            Relay has several workspaces; pass workspaceId. Available: \(workspaceSummary). \
            Call get_active_workspace for the one the user was in last.
            """)
    }

    /// Where a workspace lives and whether tools may change it, for `list_requests` and
    /// `get_active_workspace`.
    func workspaceStatus(_ id: UUID) -> [String: JSONValue] {
        var status: [String: JSONValue] = [
            "location": {
                switch appState.location(of: id) {
                case .relay: return "relay"
                case .folder(let path): return .string(path)
                }
            }(),
            "readOnly": .bool(appState.isWorkspaceReadOnly(id))
        ]
        if let reason = appState.unavailableWorkspaces[id] {
            status["unavailable"] = .string(reason.message)
        }
        return status
    }

    /// Throws for a workspace tools mustn't change: one that can't be shown, or one with files
    /// Relay can't read, which saving would skip.
    func requireWritable(_ workspaceId: UUID) throws {
        if let reason = appState.unavailableWorkspaces[workspaceId] {
            throw MCPToolInputError("The workspace isn't available: \(reason.message)")
        }
        if let issues = appState.workspaceFileIssues[workspaceId], !issues.isEmpty {
            let name = appState.workspace(withId: workspaceId)?.name ?? workspaceId.uuidString
            throw MCPToolInputError("“\(name)” is read-only: \(issues.count) file\(issues.count == 1 ? "" : "s") in its folder can't be read. The user has to fix them outside Relay first.")
        }
    }

    private var workspaceSummary: String {
        appState.workspaces
            .filter { isInScope($0.id) }
            .map { "\($0.name) (\($0.id.uuidString))" }
            .joined(separator: ", ")
    }

    func request(withId id: UUID) throws -> HTTPRequestModel {
        guard let request = appState.requests[id], isInScope(request.workspaceId) else {
            throw MCPToolInputError("No request with id \(id.uuidString). Call list_requests to find request ids.")
        }
        return request
    }
}
