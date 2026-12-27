import Foundation

// The sidebar Agent's per-tool behaviour, which a tool opts into from its `MCPTool.Agent`: when a
// call needs the user's say-so and the card that asks, what it changes, and what it acts on. The
// work is done by `AgentToolExecutor`, from `AppState`, never from what the model says.

/// When a tool's calls need the user's say-so (`AgentToolPolicy`), and the card that asks.
nonisolated struct AgentToolApproval: Sendable {
    typealias Arguments = [String: JSONValue]

    /// Runs before the gate, so a save that would fail is reported without asking first. Its
    /// result goes to `prompt`.
    var preflight: (@MainActor @Sendable (MCPToolHost, Arguments) async throws -> MCPToolHost.GeneratorCheck)?
    /// What the executor works out about the call for `gate`. Nil finds nothing.
    var findings: (@MainActor @Sendable (AgentToolExecutor, Arguments) -> AgentToolPolicy.Findings)?
    /// The gate a call has to pass, if any. Pure.
    var gate: @Sendable (Arguments, AgentToolPolicy.Findings) -> AgentToolPolicy.Gate?
    /// The card for `gate`, or nil when the call needs none after all, such as for an id the tool
    /// will reject with its own message.
    var prompt: @MainActor @Sendable (AgentToolExecutor, AgentToolPolicy.Gate, Arguments, MCPToolHost.GeneratorCheck?) -> AgentToolExecutor.Prompt?

    init(
        preflight: (@MainActor @Sendable (MCPToolHost, Arguments) async throws -> MCPToolHost.GeneratorCheck)? = nil,
        findings: (@MainActor @Sendable (AgentToolExecutor, Arguments) -> AgentToolPolicy.Findings)? = nil,
        gate: @escaping @Sendable (Arguments, AgentToolPolicy.Findings) -> AgentToolPolicy.Gate?,
        prompt: @escaping @MainActor @Sendable (AgentToolExecutor, AgentToolPolicy.Gate, Arguments, MCPToolHost.GeneratorCheck?) -> AgentToolExecutor.Prompt?
    ) {
        self.preflight = preflight
        self.findings = findings
        self.gate = gate
        self.prompt = prompt
    }
}

nonisolated extension AgentToolApproval {
    /// Every send goes out over the network.
    static let send = AgentToolApproval(
        gate: { _, _ in .send },
        prompt: { executor, _, arguments, _ in executor.sendPrompt(arguments: arguments) }
    )

    /// A download from a URL goes out over the network; imported text doesn't.
    static let importFromURL = AgentToolApproval(
        gate: { arguments, _ in arguments["url"]?.stringValue != nil ? .importFromURL : nil },
        prompt: { _, gate, arguments, _ in
            let url = arguments["url"]?.stringValue ?? ""
            return AgentToolExecutor.Prompt(gate: gate, title: "Import from URL", target: url, origin: AgentToolPolicy.origin(of: url), notes: [], fingerprint: url)
        }
    )

    /// An import downloads from a URL; an update from a spec can give requests credential rows
    /// from its security schemes (checked against a dry run of the update, for spec text; a URL is
    /// asked about anyway).
    static let importCollection = AgentToolApproval(
        findings: { executor, arguments in
            AgentToolPolicy.Findings(changesCredentials: executor.specUpdateAddsCredentials(arguments) != nil)
        },
        gate: { arguments, findings in
            if arguments["url"]?.stringValue != nil { return .importFromURL }
            return findings.changesCredentials ? .changeCredentials : nil
        },
        prompt: { executor, gate, arguments, _ in
            if gate == .importFromURL {
                let url = arguments["url"]?.stringValue ?? ""
                let title = arguments["collectionId"] == nil ? "Import from URL" : "Update from URL"
                return AgentToolExecutor.Prompt(gate: gate, title: title, target: url, origin: AgentToolPolicy.origin(of: url), notes: [], fingerprint: url)
            }
            return executor.specUpdateCredentialsPrompt(arguments: arguments)
        }
    )

    /// A generator can overwrite another, with no undo.
    static let createGenerator = AgentToolApproval(
        preflight: { host, arguments in try await host.checkGenerator(MCPArguments(arguments)) },
        gate: { _, _ in .createGenerator },
        prompt: { executor, _, arguments, check in executor.generatorPrompt(arguments: arguments, check: check) }
    )

    /// A new URL can take a request's credentials to another host, and new headers, parameters or
    /// secret variables can give it credentials it didn't carry.
    static let updateRequest = AgentToolApproval(
        findings: { executor, arguments in
            AgentToolPolicy.Findings(
                movesCredentials: executor.requestEditMovesCredentials(arguments),
                changesCredentials: executor.requestEditAddsCredentials(arguments)
            )
        },
        gate: { _, findings in
            findings.movesCredentials ? .moveCredentials : findings.changesCredentials ? .changeCredentials : nil
        },
        prompt: { executor, gate, arguments, _ in
            gate == .moveCredentials ? executor.hostChangePrompt(arguments: arguments) : executor.addedCredentialsPrompt(arguments: arguments)
        }
    )

    /// A variable a request's URL uses can take its credentials to another host.
    static let setVariables = AgentToolApproval(
        findings: { executor, arguments in
            AgentToolPolicy.Findings(movesCredentials: executor.variableEditMovesCredentials(arguments))
        },
        gate: { _, findings in findings.movesCredentials ? .moveCredentials : nil },
        prompt: { executor, _, arguments, _ in executor.variablesPrompt(arguments: arguments) }
    )

    /// Auth with a credential gives every request that uses it that credential.
    static let setAuth = AgentToolApproval(
        findings: { executor, arguments in
            AgentToolPolicy.Findings(changesCredentials: executor.authEditAddsCredentials(arguments))
        },
        gate: { _, findings in findings.changesCredentials ? .changeCredentials : nil },
        prompt: { executor, _, arguments, _ in executor.authPrompt(arguments: arguments) }
    )
}

/// What a tool's calls change, shown as diff chips (and code) once one succeeds. Diffs come from
/// the redacted projection the model sees, so they hold no secrets.
nonisolated struct AgentToolChanges: Sendable {
    typealias Arguments = [String: JSONValue]

    /// What the call is about to change.
    var snapshot: @MainActor @Sendable (AgentToolExecutor, Arguments) async -> AgentToolExecutor.Snapshot?
    /// Adds the chips for a successful call, from `snapshot` and the result's structured content.
    var record: @MainActor @Sendable (AgentToolExecutor, Arguments, AgentToolExecutor.Snapshot?, _ structured: Arguments) -> Void
}

nonisolated extension AgentToolChanges {
    /// An edited request, against what it was.
    static let request = AgentToolChanges(
        snapshot: { executor, arguments in
            executor.requestText(arguments["requestId"]?.stringValue).map(AgentToolExecutor.Snapshot.request)
        },
        record: { executor, arguments, before, structured in
            guard case .request(let old)? = before, let id = arguments["requestId"]?.stringValue, let new = executor.requestText(id) else { return }
            let name = structured["name"]?.stringValue ?? "Request"
            if let diff = AgentToolPresentation.diff(id: id, file: name, before: old, after: new) { executor.session.addDiff(diff) }
        }
    )

    /// A new draft, all added.
    static let newDraft = AgentToolChanges(
        snapshot: { _, _ in nil },
        record: { executor, _, _, structured in
            guard let id = structured["draftId"]?.stringValue, let new = executor.requestText(id) else { return }
            let name = structured["name"]?.stringValue ?? "New Draft"
            if let diff = AgentToolPresentation.diff(id: id, file: name, before: nil, after: new) { executor.session.addDiff(diff) }
        }
    )

    /// A level's scripts, each phase that changed as a chip and a diff in the chat.
    static let scripts = AgentToolChanges(
        snapshot: { executor, arguments in
            var ids: [String: JSONValue] = [:]
            for key in ["requestId", "folderId", "collectionId"] { ids[key] = arguments[key] }
            guard case .result(let result) = await executor.host.call(name: MCPToolCatalog.getScripts, arguments: MCPArguments(ids)),
                  !result.isError, let scripts = result.structuredContent?.objectValue else { return nil }
            return .scripts(preRequest: scripts["preRequest"]?.stringValue ?? "", postResponse: scripts["postResponse"]?.stringValue ?? "")
        },
        record: { executor, _, before, structured in
            guard case .scripts(let oldPre, let oldPost)? = before else { return }
            let name = structured["name"]?.stringValue ?? "Scripts"
            let id = structured["id"]?.stringValue ?? name
            for (phase, old, new) in [
                ("Pre-request", oldPre, structured["preRequest"]?.stringValue ?? ""),
                ("Post-response", oldPost, structured["postResponse"]?.stringValue ?? "")
            ] where old != new {
                if let diff = AgentToolPresentation.diff(id: "\(id)/\(phase)", file: name, before: old, after: new) { executor.session.addDiff(diff) }
                executor.session.addCode(AgentCodeSnippet(title: "\(name) · \(phase)", content: .diff(before: old, after: new)))
            }
        }
    )

    /// A saved generator, against the one it replaced.
    static let generator = AgentToolChanges(
        snapshot: { executor, arguments in
            guard let id = AgentToolPresentation.generatorId(in: arguments) else { return nil }
            return .generator(executor.appState.codeGenerators[id]?.source)
        },
        record: { executor, _, before, structured in
            guard case .generator(let old)? = before, let id = structured["id"]?.stringValue,
                  let new = executor.appState.codeGenerators[id]?.source else { return }
            if let diff = AgentToolPresentation.diff(id: "generator/\(id)", file: "\(id).js", before: old, after: new) { executor.session.addDiff(diff) }
        }
    )
}

/// What a tool's calls act on, by name, in place of `AgentToolExecutor.targetName`'s reading of
/// their id arguments.
nonisolated struct AgentToolTarget: Sendable {
    var name: @MainActor @Sendable (AgentToolExecutor, [String: JSONValue]) -> String?
}

nonisolated extension AgentToolTarget {
    /// The method and path a send goes to.
    static let sendRequest = AgentToolTarget { executor, arguments in
        guard let id = arguments["requestId"]?.stringValue.flatMap(UUID.init(uuidString:)),
              let request = try? executor.host.request(withId: id) else { return nil }
        let path = URLComponents(string: executor.appState.preparedRequest(for: request).request.url)?.path ?? ""
        return "\(request.method.rawValue) \(path.isEmpty ? request.url : path)"
    }

    /// The chat's workspace.
    static let scopedWorkspace = AgentToolTarget { executor, _ in
        executor.host.context.scopedWorkspaceId.flatMap { executor.appState.workspace(withId: $0)?.name }
    }
}
