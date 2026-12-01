import Foundation

/// One tool Relay offers: what `tools/list` advertises, how `MCPToolHost` runs it, and how the
/// sidebar Agent offers, gates and shows it.
///
/// Each group of tools is registered in its `MCPTools+*.swift` file and listed in
/// `MCPToolCatalog.tools`; the host, the catalog, `AgentToolPolicy`, `AgentToolPresentation` and
/// `AgentToolExecutor` all read from here, so a tool can't be added without its schemas, kind and
/// presentation.
nonisolated struct MCPTool: Sendable {
    /// What a call does. `.edit` tools change the workspace or Relay's generators, and a
    /// successful one starts the Agent's count of repeated calls again
    /// (`MCPToolCatalog.editingTools`). `.read` tools are annotated read-only.
    enum Kind: Hashable, Sendable {
        case read
        case edit
        case send
    }

    typealias Handler = @MainActor @Sendable (MCPToolHost, MCPArguments) async throws -> MCPToolResult

    /// How the sidebar Agent gets a tool. Its gate and hooks are in `AgentToolHooks.swift`.
    struct Agent: Sendable {
        /// Replaces the description, where the shared text would name what the Agent doesn't get.
        var description: String?
        /// Replaces properties' descriptions, for the same reason.
        var propertyDescriptions: [String: String]
        /// The row the sidebar shows for a call.
        var presentation: AgentToolPresentation.Spec
        /// When a call needs the user's say-so. Nil runs freely.
        var approval: AgentToolApproval?
        /// What a call changes, shown as diff chips once it succeeds.
        var changes: AgentToolChanges?
        /// What a call acts on, by name, where `AgentToolExecutor.targetName`'s reading of its id
        /// arguments isn't enough.
        var target: AgentToolTarget?

        init(
            description: String? = nil,
            propertyDescriptions: [String: String] = [:],
            presentation: AgentToolPresentation.Spec,
            approval: AgentToolApproval? = nil,
            changes: AgentToolChanges? = nil,
            target: AgentToolTarget? = nil
        ) {
            self.description = description
            self.propertyDescriptions = propertyDescriptions
            self.presentation = presentation
            self.approval = approval
            self.changes = changes
            self.target = target
        }
    }

    var definition: MCPToolDefinition
    var kind: Kind
    /// Nil leaves the tool out of the Agent's list, and the Agent can't call it.
    var agent: Agent?
    var handler: Handler

    var name: String { definition.name }

    /// `annotations` defaults to read-only for a `.read` tool and must be given for the others.
    init(
        name: String,
        title: String,
        description: String,
        input: JSONValue,
        output: JSONValue,
        kind: Kind,
        annotations: JSONValue? = nil,
        agent: Agent?,
        handler: @escaping Handler
    ) {
        precondition((kind == .read) == (annotations == nil), "\(name): a read tool takes the read-only annotations, and others give their own")
        self.definition = MCPToolDefinition(
            name: name,
            title: title,
            description: description,
            inputSchema: input,
            outputSchema: output,
            annotations: annotations ?? MCPToolCatalog.readOnly
        )
        self.kind = kind
        self.agent = agent
        self.handler = handler
    }
}
