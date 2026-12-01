import Foundation
@testable import Relay

/// User generators kept in memory, so MCP tests never touch the real generators folder.
actor InMemoryGeneratorStore {
    private(set) var sources: [String: String] = [:]

    func load() -> [CodeGeneratorRegistry.UserSource] {
        sources.sorted { $0.key < $1.key }.map { (id: $0.key, source: $0.value, url: nil) }
    }

    func save(id: String, source: String) {
        sources[id] = source
    }

    func remove(id: String) {
        sources[id] = nil
    }
}

/// An AppState that never writes to disk, with one workspace holding a collection, a nested
/// folder and a draft.
@MainActor
struct MCPFixture {
    let appState: AppState
    let host: MCPToolHost
    let generatorStore: InMemoryGeneratorStore
    let workspace: Workspace
    let otherWorkspace: Workspace
    let topLevelRequest: HTTPRequestModel
    let nestedRequest: HTTPRequestModel
    let draft: HTTPRequestModel

    init(sender: AppState.RequestSender? = nil) async {
        let store = InMemoryGeneratorStore()
        let registry = CodeGeneratorRegistry(
            runtime: ScriptRuntime(timeout: 0.5),
            loadUserSources: { await store.load() },
            persistUserSource: { id, source in await store.save(id: id, source: source) },
            removeUserSource: { id in await store.remove(id: id) }
        )
        await registry.load()

        let workspaceId = UUID()
        let topLevel = HTTPRequestModel(
            name: "List Users",
            method: .get,
            url: "https://api.example.com/users",
            headers: [KeyValuePair(key: "X-Api-Key", value: "{{apiKey}}")],
            workspaceId: workspaceId
        )
        let nested = HTTPRequestModel(
            name: "Create User",
            method: .post,
            url: "https://api.example.com/users",
            body: .json("{\"name\":\"Ada\"}"),
            workspaceId: workspaceId
        )
        let draft = HTTPRequestModel(url: "https://example.com/draft", workspaceId: workspaceId)
        let collection = Collection(name: "API", items: [
            .request(id: topLevel.id),
            .folder(id: UUID(), name: "Admin", children: [.request(id: nested.id)])
        ])
        let workspace = Workspace(
            id: workspaceId,
            name: "Main",
            collections: [collection],
            variables: [KeyValuePair(key: "apiKey", value: "secret-key")]
        )
        let other = Workspace(name: "Other")

        let appState = AppState(persistsChanges: false, codeGenerators: registry, environment: .test(sender: sender))
        appState.workspaces = [workspace, other]
        appState.lastActiveWorkspaceId = workspace.id
        appState.requests = [topLevel.id: topLevel, nested.id: nested, draft.id: draft]
        appState.draftIds = [draft.id]
        appState.hasLoadedFromDisk = true

        self.appState = appState
        self.host = MCPToolHost(appState: appState)
        self.generatorStore = store
        self.workspace = workspace
        self.otherWorkspace = other
        self.topLevelRequest = topLevel
        self.nestedRequest = nested
        self.draft = draft
    }

    func call(_ name: String, _ arguments: [String: JSONValue] = [:]) async -> MCPToolResult {
        guard case .result(let result) = await host.call(name: name, arguments: MCPArguments(arguments)) else {
            return .failure("unknown tool \(name)")
        }
        return result
    }
}

extension MCPToolResult {
    var structured: JSONValue { structuredContent ?? .null }
}
