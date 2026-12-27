import Foundation

/// A tool's result as the model reads it. Pure.
nonisolated enum AgentToolResultRenderer {
    /// The most of one result a model is given. Tools cap their own output sensibly; this is the
    /// backstop for the ones that can't, such as an export.
    static let maximumCharacters = 32_000

    /// One copy of the result: `MCPToolResult` carries the same content as text and as structure.
    static func content(of result: MCPToolResult) -> String {
        guard !result.isError else { return "Error: \(result.text)" }
        let text = result.structuredContent?.encodedString() ?? result.text
        return truncate(text, to: maximumCharacters)
    }

    /// `text` kept to `limit` characters: its start and end, with a note of what's missing.
    static func truncate(_ text: String, to limit: Int) -> String {
        guard text.count > limit else { return text }
        let head = limit * 3 / 4
        let tail = limit - head
        let removed = text.count - limit
        return "\(text.prefix(head))\n[… \(removed) characters removed. Ask for less, such as with query or limit.]\n\(text.suffix(tail))"
    }
}

/// Runs the agent's tools through the same host MCP clients use, adding what the sidebar needs: an
/// approval for anything irreversible, and rows showing what happened.
final class AgentToolExecutor: AgentToolExecuting {
    private static let workspaceTools: [AgentToolSpec] = MCPToolCatalog.agentTools.map(AgentToolSpec.init)

    var tools: [AgentToolSpec] {
        docSearch?.isEnabled() == true ? Self.workspaceTools + DocSearchTools.specs : Self.workspaceTools
    }

    let host: MCPToolHost
    let appState: AppState
    private let docSearch: AgentDocSearch?
    /// Docs searches sent this turn: an executor lasts one turn.
    private var docSearchCalls = 0
    unowned let session: AgentSession

    init(host: MCPToolHost, appState: AppState, session: AgentSession, docSearch: AgentDocSearch? = nil) {
        self.host = host
        self.appState = appState
        self.session = session
        self.docSearch = docSearch
    }

    func execute(_ call: AgentToolCall, arguments: [String: JSONValue]) async -> AgentToolOutput {
        let agent = MCPToolCatalog.tool(named: call.name)?.agent
        let target = targetName(tool: call.name, arguments: arguments)

        // A save that would fail is reported without asking the user to approve it first.
        var generatorCheck: MCPToolHost.GeneratorCheck?
        if let preflight = agent?.approval?.preflight {
            switch await runPreflight(preflight, arguments) {
            case .success(let check):
                generatorCheck = check
            case .failure(let failure):
                var step = AgentToolPresentation.step(id: call.id, tool: call.name, arguments: arguments, target: target)
                step = AgentToolPresentation.finished(step, tool: call.name, result: failure)
                _ = session.beginStep(step)
                return AgentToolOutput(content: AgentToolResultRenderer.content(of: failure), isError: true)
            }
        }

        if let refusal = await passGate(for: call, arguments: arguments, target: target, generatorCheck: generatorCheck) {
            return refusal
        }

        let stepId = session.beginStep(AgentToolPresentation.step(id: call.id, tool: call.name, arguments: arguments, target: target))
        let before = await agent?.changes?.snapshot(self, arguments)

        let result = await run(call, arguments: arguments)

        let wasStopped = Task.isCancelled
        session.finishStep(id: stepId) { step in
            var finished = AgentToolPresentation.finished(step, tool: call.name, result: result)
            if wasStopped, result.isError { finished.status = .cancelled }
            return finished
        }
        if !result.isError, let changes = agent?.changes {
            changes.record(self, arguments, before, result.structuredContent?.objectValue ?? [:])
        }
        return AgentToolOutput(content: AgentToolResultRenderer.content(of: result), isError: result.isError)
    }

    private enum GeneratorCheckOutcome {
        case success(MCPToolHost.GeneratorCheck)
        case failure(MCPToolResult)
    }

    private func runPreflight(
        _ preflight: @MainActor @Sendable (MCPToolHost, [String: JSONValue]) async throws -> MCPToolHost.GeneratorCheck,
        _ arguments: [String: JSONValue]
    ) async -> GeneratorCheckOutcome {
        do {
            return .success(try await preflight(host, arguments))
        } catch let error as MCPToolInputError {
            return .failure(.failure(error.message))
        } catch let error as CodeGeneratorError {
            return .failure(.failure(error.message))
        } catch {
            return .failure(.failure(error.localizedDescription))
        }
    }

    private func run(_ call: AgentToolCall, arguments: [String: JSONValue]) async -> MCPToolResult {
        if DocSearchTools.handles(call.name), let docSearch, docSearch.isEnabled() {
            return await search(docSearch.client, call, arguments: arguments)
        }
        // A tool the Agent isn't given (`get_active_workspace`, `import_openapi`) is one it can't
        // call: without an `MCPTool.Agent` it has no gate, and `get_active_workspace` would name
        // a workspace outside the chat's.
        guard MCPToolCatalog.tool(named: call.name)?.agent != nil else {
            return .failure("There's no tool named “\(call.name)”.")
        }
        switch await host.call(name: call.name, arguments: MCPArguments(arguments)) {
        case .result(let result): return result
        case .unknownTool: return .failure("There's no tool named “\(call.name)”.")
        }
    }

    /// A docs search, unless this turn has used its `DocSearchTools.maximumCallsPerTurn`. A call
    /// the model has to correct doesn't count.
    private func search(_ client: DocSearching, _ call: AgentToolCall, arguments: [String: JSONValue]) async -> MCPToolResult {
        do {
            _ = try DocSearchTools.outgoing(tool: call.name, arguments: arguments)
        } catch let error as MCPToolInputError {
            return .failure(error.message)
        } catch {
            return .failure(error.localizedDescription)
        }
        guard docSearchCalls < DocSearchTools.maximumCallsPerTurn else {
            return .failure(DocSearchTools.callLimitMessage)
        }
        docSearchCalls += 1
        return await client.call(tool: call.name, arguments: arguments)
    }

    // MARK: - Approval

    /// An approval card, built from `AppState` (`AgentToolApproval.prompt`).
    struct Prompt: Equatable {
        var gate: AgentToolPolicy.Gate
        var title: String
        var target: String
        var origin: String?
        var notes: [String]
        var change: AgentToolDiff?
        /// What was shown. If this differs by the time the user answers, they approved something else.
        var fingerprint: String
        /// For a send, the credentials it carries (`credentialFingerprint`), which a chat-wide
        /// grant is limited to.
        var credentials = ""
    }

    /// Waits for the user if this call needs them. Returns the result to give the model if the
    /// call won't run.
    private func passGate(for call: AgentToolCall, arguments: [String: JSONValue], target: String?, generatorCheck: MCPToolHost.GeneratorCheck?) async -> AgentToolOutput? {
        while let prompt = prompt(for: call, arguments: arguments, generatorCheck: generatorCheck) {
            let grantKey = AgentToolPolicy.grantKey(for: prompt.gate, origin: prompt.origin, credentials: prompt.credentials)
            if let grantKey, session.hasGrant(grantKey) { return nil }

            let approval = AgentApproval(callId: call.id, title: prompt.title, target: prompt.target, grantOrigin: grantKey == nil ? nil : prompt.origin, notes: prompt.notes, change: prompt.change)
            let answer = await session.requestApproval(approval)
            switch answer {
            case .allowed:
                break
            case .allowedForChat:
                if let grantKey { session.addGrant(grantKey) }
            case .denied:
                recordRefused(call, arguments: arguments, target: target, status: .denied)
                return AgentToolOutput(content: "Error: The user denied this. Don't try again another way.", isError: true)
            case .cancelled, .interrupted, .pending:
                recordRefused(call, arguments: arguments, target: target, status: .cancelled)
                return AgentToolOutput(content: "Error: The turn was stopped before this ran.", isError: true)
            }

            // The request can change while the card waits, by the user's hand or a script's.
            guard let current = self.prompt(for: call, arguments: arguments, generatorCheck: generatorCheck), current.fingerprint != prompt.fingerprint else {
                return nil
            }
        }
        return nil
    }

    private func recordRefused(_ call: AgentToolCall, arguments: [String: JSONValue], target: String?, status: AgentToolStep.Status) {
        var step = AgentToolPresentation.step(id: call.id, tool: call.name, arguments: arguments, target: target)
        step.status = status
        step.detail = [AgentToolDetailLine(text: status == .denied ? "Denied" : "Stopped")]
        _ = session.beginStep(step)
    }

    private func prompt(for call: AgentToolCall, arguments: [String: JSONValue], generatorCheck: MCPToolHost.GeneratorCheck? = nil) -> Prompt? {
        guard let approval = MCPToolCatalog.tool(named: call.name)?.agent?.approval else { return nil }
        let findings = approval.findings?(self, arguments) ?? AgentToolPolicy.Findings()
        guard let gate = approval.gate(arguments, findings) else { return nil }
        return approval.prompt(self, gate, arguments, generatorCheck)
    }

    /// The card for an `update_request` that would take a request's credentials to another host.
    func hostChangePrompt(arguments: [String: JSONValue]) -> Prompt {
        let url = arguments["url"]?.stringValue ?? ""
        let name = targetName(tool: MCPToolCatalog.updateRequest, arguments: arguments) ?? "this request"
        return Prompt(gate: .moveCredentials, title: "Change Host", target: url, origin: nil, notes: ["\(name) carries credentials that would go to this host when sent."], fingerprint: url)
    }

    /// The card for a `set_auth` that gives requests a credential, from the auth as it would be
    /// stored rather than what the model says about it.
    func authPrompt(arguments: [String: JSONValue]) -> Prompt? {
        guard let patch = try? host.authPatch(MCPArguments(arguments)), case .custom(let config) = patch.policy else { return nil }
        var notes = ["Requests that use this auth would send \(config.displayName) credentials."]
        let names = variableNames(inSecretsOf: patch.policy)
        if !names.isEmpty { notes.append("Uses \(names.map { "{{\($0)}}" }.joined(separator: ", "))") }
        let fingerprint = (try? JSONEncoder().encode(config)).map { String(decoding: $0, as: UTF8.self) } ?? ""
        return Prompt(gate: .changeCredentials, title: "Change Auth", target: patch.name, origin: nil, notes: notes, fingerprint: fingerprint)
    }

    /// The card for an `update_request` that adds a secret variable, or a header or parameter that
    /// holds a credential, naming what it adds and where it would go.
    func addedCredentialsPrompt(arguments: [String: JSONValue]) -> Prompt? {
        guard let preview = try? host.requestUpdate(MCPArguments(arguments)) else { return nil }
        let added = credentialNames(of: preview.updated).subtracting(credentialNames(of: preview.original)).sorted()
        guard !added.isEmpty else { return nil }
        let name = preview.original.sidebarTitle(isDraft: appState.isDraft(preview.original.id))
        let resolved = VariableResolver(layers: appState.variableLayers(for: preview.updated)).resolve(preview.updated.url).output
        let destination = AgentToolPolicy.origin(of: resolved) ?? "its host"
        return Prompt(
            gate: .changeCredentials,
            title: "Add Credentials",
            target: name,
            origin: nil,
            notes: ["\(name) would send \(added.joined(separator: ", ")) to \(destination) when sent."],
            fingerprint: added.joined(separator: "\n") + "\u{0}" + destination
        )
    }

    /// What an `import_collection` update from spec text would add that carries credentials: the
    /// collection's name and the credential names its requests would gain. Nil when it adds none,
    /// or isn't an update the tool would run.
    func specUpdateAddsCredentials(_ arguments: [String: JSONValue]) -> (collection: String, added: [String])? {
        guard let id = arguments["collectionId"]?.stringValue.flatMap(UUID.init(uuidString:)),
              let text = arguments["content"]?.stringValue ?? arguments["spec"]?.stringValue,
              let (collection, _) = try? host.collection(withId: id),
              let spec = try? OpenAPIImporter.importSpec(text),
              let changes = appState.previewCollectionUpdate(id, from: spec) else { return nil }
        var added: Set<String> = []
        for change in changes {
            let before = change.before.map(credentialNames(of:)) ?? []
            added.formUnion(credentialNames(of: change.after).subtracting(before))
        }
        return added.isEmpty ? nil : (collection.name, added.sorted())
    }

    /// The card for an update from a spec that gives requests credentials they didn't carry.
    func specUpdateCredentialsPrompt(arguments: [String: JSONValue]) -> Prompt? {
        guard let found = specUpdateAddsCredentials(arguments) else { return nil }
        return Prompt(
            gate: .changeCredentials,
            title: "Add Credentials",
            target: found.collection,
            origin: nil,
            notes: ["Requests in \(found.collection) would send \(found.added.joined(separator: ", ")) when sent."],
            fingerprint: found.added.joined(separator: "\n") + "\u{0}" + found.collection
        )
    }

    /// The card for saving a generator, from what the check found rather than what the model says:
    /// the manifest's id, the generator it replaces and the test run's warnings, with the source
    /// as a chip that opens it, against the one it replaces, in the diff window.
    func generatorPrompt(arguments: [String: JSONValue], check: MCPToolHost.GeneratorCheck?) -> Prompt {
        let source = arguments["source"]?.stringValue ?? ""
        let id = check?.manifest.id ?? AgentToolPresentation.generatorId(in: arguments) ?? "a new generator"
        let existing = check?.existing
        var notes: [String] = []
        if let existing {
            notes.append(existing.isBuiltIn ? "Replaces the built-in generator. This can't be undone." : "Replaces the existing generator. This can't be undone.")
        } else {
            notes.append("This can't be undone.")
        }
        if let warnings = check?.test?.warnings, !warnings.isEmpty {
            notes.append("The test run reported \(warnings.count == 1 ? "a warning" : "\(warnings.count) warnings").")
        }
        let change = AgentToolPresentation.diff(id: "generator/\(id)", file: "\(id).js", before: existing?.source, after: source)
        return Prompt(gate: .createGenerator, title: existing == nil ? "Save Generator" : "Replace Generator", target: id, origin: nil, notes: notes, change: change, fingerprint: source)
    }

    func sendPrompt(arguments: [String: JSONValue]) -> Prompt? {
        // An id the tool will reject doesn't need approving: it fails with its own message.
        guard let id = arguments["requestId"]?.stringValue.flatMap(UUID.init(uuidString:)),
              let request = try? host.request(withId: id) else { return nil }

        let prepared = appState.preparedRequest(for: request).request
        let redaction = host.redaction(for: request)
        let components = URLComponents(string: prepared.url)
        let origin = AgentToolPolicy.origin(of: prepared.url)
        let path = components?.percentEncodedPath ?? ""
        let shown = origin.map { $0 + path } ?? prepared.url

        var notes: [String] = []
        let secrets = secretVariablesUsed(by: request)
        if !secrets.isEmpty { notes.append("Uses \(secrets.joined(separator: ", "))") }
        let credentials = credentialFingerprint(for: request)
        let auth = appState.appliedAuth(for: request)
        if auth != .none { notes.append("Sends \(auth.displayName) credentials") }
        let chain = appState.scriptChain(for: request)
        let scripts = chain.preRequest.count + chain.postResponse.count
        if scripts > 0 { notes.append("Runs \(scripts) \(scripts == 1 ? "script" : "scripts")") }
        if case .multipartFormData(let parts) = prepared.body, parts.contains(where: { $0.isFile && $0.enabled }) {
            notes.append("Uploads files")
        }

        let fingerprint = [
            prepared.method.rawValue, prepared.url,
            prepared.headers.map { "\($0.key)=\($0.value)" }.joined(separator: "\n"),
            prepared.queryParams.map { "\($0.key)=\($0.value)" }.joined(separator: "\n"),
            (try? JSONEncoder().encode(prepared.body)).map { String(decoding: $0, as: UTF8.self) } ?? "",
            // Auth stays out of the prepared request's headers, so it's compared on its own.
            credentials,
        ].joined(separator: "\u{0}")

        return Prompt(
            gate: .send,
            title: "Send Request",
            target: "\(request.method.rawValue) \(redaction.scrub(shown))",
            origin: origin,
            notes: notes,
            fingerprint: fingerprint,
            credentials: credentials
        )
    }

    /// The credentials sending `request` would carry, as a string a grant can be keyed on: the
    /// auth's type and the variables its credentials use, the secret variables the request uses,
    /// and the headers and parameters that usually hold a credential. A change to any of them
    /// means a grant made before doesn't cover it.
    private func credentialFingerprint(for request: HTTPRequestModel) -> String {
        let auth = appState.appliedAuth(for: request)
        let authKind = if case .custom(let config) = auth { config.displayName } else { "none" }
        return [
            "auth=\(authKind)",
            "authVariables=\(variableNames(inSecretsOf: auth).sorted().joined(separator: ","))",
            "credentials=\(credentialNames(of: request).sorted().joined(separator: ","))",
        ].joined(separator: ";")
    }

    /// What in a request carries a credential, by name: its secret variables (`{{name}}`) and its
    /// headers and parameters that usually hold one.
    private func credentialNames(of request: HTTPRequestModel) -> Set<String> {
        let rows = (request.headers + request.queryParams)
            .filter { $0.enabled && !$0.value.isEmpty && MCPRedaction.isSensitiveName($0.key) }
            .map { $0.key.lowercased() }
        return Set(secretVariablesUsed(by: request).map { "{{\($0)}}" } + rows)
    }

    /// The variables referred to by an auth's credentials.
    private func variableNames(inSecretsOf auth: AuthPolicy) -> [String] {
        var names: [String] = []
        _ = auth.mapSecrets { value in
            let text = value as NSString
            for match in VariableResolver.pattern.matches(in: value, range: NSRange(location: 0, length: text.length)) {
                let name = text.substring(with: match.range(at: 1))
                if !names.contains(name) { names.append(name) }
            }
            return value
        }
        return names
    }

    /// The card for a `set_variables` that would send requests carrying credentials to new hosts.
    func variablesPrompt(arguments: [String: JSONValue]) -> Prompt? {
        guard let patch = try? host.variablePatch(MCPArguments(arguments)) else { return nil }
        let moved = requestsMoved(by: patch)
        guard !moved.isEmpty else { return nil }
        let origins = Array(Set(moved.map(\.origin))).sorted()
        let names = moved.prefix(3).map(\.name).joined(separator: ", ") + (moved.count > 3 ? " and \(moved.count - 3) more" : "")
        let changed = patch.rows.filter { row in !patch.previous.contains(row) }.map(\.key)
            + patch.previous.filter { old in !patch.rows.contains { $0.key == old.key } }.map(\.key)
        let fingerprint = patch.rows.map { "\($0.key)=\($0.value)" }.joined(separator: "\n")
        return Prompt(
            gate: .moveCredentials,
            title: "Change Variables",
            target: changed.map { "{{\($0)}}" }.joined(separator: ", "),
            origin: nil,
            notes: ["\(names) \(moved.count == 1 ? "carries" : "carry") credentials that would go to \(origins.joined(separator: ", ")) when sent."],
            fingerprint: fingerprint
        )
    }

    /// The requests carrying credentials whose host `patch` would change, with their new origins.
    private func requestsMoved(by patch: MCPToolHost.VariablePatch) -> [(name: String, origin: String)] {
        appState.requests.values
            .filter { $0.workspaceId == patch.target.workspaceId || (patch.target.workspaceId == nil && host.isInScope($0.workspaceId)) }
            .sorted { $0.name < $1.name }
            .compactMap { request in
                let layers = appState.variableLayers(for: request)
                guard layers.contains(where: { $0.location == patch.target.location }) else { return nil }
                let changed = layers.map { layer in
                    var layer = layer
                    if layer.location == patch.target.location { layer.variables = patch.rows }
                    return layer
                }
                let oldOrigin = AgentToolPolicy.origin(of: VariableResolver(layers: layers).resolve(request.url).output)
                guard let newOrigin = AgentToolPolicy.origin(of: VariableResolver(layers: changed).resolve(request.url).output),
                      newOrigin != oldOrigin, carriesCredentials(request) else { return nil }
                let name = request.sidebarTitle(isDraft: appState.isDraft(request.id))
                return (name, newOrigin)
            }
    }

    /// Whether sending `request` would send credentials: its auth, a header or parameter that
    /// usually holds one, or a secret variable.
    private func carriesCredentials(_ request: HTTPRequestModel) -> Bool {
        let hasSensitiveRow = (request.headers + request.queryParams).contains {
            $0.enabled && !$0.value.isEmpty && MCPRedaction.isSensitiveName($0.key)
        }
        return appState.appliedAuth(for: request) != .none || hasSensitiveRow || !secretVariablesUsed(by: request).isEmpty
    }

    /// Secret variables the request refers to, by name, its auth's credentials included. Read from
    /// the request itself, so the card can't be talked out of mentioning one.
    private func secretVariablesUsed(by request: HTTPRequestModel) -> [String] {
        let resolver = VariableResolver(layers: appState.variableLayers(for: request))
        var texts = host.requestTexts(request)
        _ = appState.appliedAuth(for: request).mapSecrets { value in
            texts.append(value)
            return value
        }
        var names: [String] = []
        for match in texts.flatMap({ resolver.matches(in: $0) }) where match.isSecret && !names.contains(match.name) {
            names.append(match.name)
        }
        return names
    }

    /// Whether this `set_auth` gives requests a credential they didn't carry.
    func authEditAddsCredentials(_ arguments: [String: JSONValue]) -> Bool {
        guard let patch = try? host.authPatch(MCPArguments(arguments)), patch.policy != patch.previous else { return false }
        var hasCredential = false
        _ = patch.policy.mapSecrets { value in
            if !value.trimmingCharacters(in: .whitespaces).isEmpty { hasCredential = true }
            return value
        }
        return hasCredential
    }

    /// Whether this `update_request` gives the request a credential it didn't carry.
    func requestEditAddsCredentials(_ arguments: [String: JSONValue]) -> Bool {
        guard let preview = try? host.requestUpdate(MCPArguments(arguments)), host.isInScope(preview.original.workspaceId) else { return false }
        return !credentialNames(of: preview.updated).isSubset(of: credentialNames(of: preview.original))
    }

    /// Whether this `set_variables` moves a request carrying credentials to another host.
    func variableEditMovesCredentials(_ arguments: [String: JSONValue]) -> Bool {
        guard let patch = try? host.variablePatch(MCPArguments(arguments)) else { return false }
        return !requestsMoved(by: patch).isEmpty
    }

    /// Whether this `update_request` moves a request carrying credentials to another host.
    func requestEditMovesCredentials(_ arguments: [String: JSONValue]) -> Bool {
        guard let newURL = arguments["url"]?.stringValue,
              let id = arguments["requestId"]?.stringValue.flatMap(UUID.init(uuidString:)),
              let request = try? host.request(withId: id) else { return false }

        let resolver = VariableResolver(layers: appState.variableLayers(for: request))
        let oldOrigin = AgentToolPolicy.origin(of: resolver.resolve(request.url).output)
        guard oldOrigin != AgentToolPolicy.origin(of: resolver.resolve(newURL).output) else { return false }
        return carriesCredentials(request)
    }

    // MARK: - Showing Results

    /// What a call acts on, by name: its tool's `AgentToolTarget`, else whatever its id arguments
    /// name, each looked up through the host's scope-checked accessors.
    func targetName(tool: String, arguments: [String: JSONValue]) -> String? {
        if let target = MCPToolCatalog.tool(named: tool)?.agent?.target {
            return target.name(self, arguments)
        }
        func uuid(_ key: String) -> UUID? { arguments[key]?.stringValue.flatMap(UUID.init(uuidString:)) }

        if let id = uuid("requestId") ?? uuid("testRequestId"), let request = try? host.request(withId: id) {
            return request.sidebarTitle(isDraft: appState.isDraft(id))
        }
        if let id = uuid("id") {
            if let request = try? host.request(withId: id) {
                return request.sidebarTitle(isDraft: appState.isDraft(id))
            }
            if let folder = try? host.folder(withId: id) { return folder.0.name }
            if let collection = try? host.collection(withId: id) { return collection.0.name }
        }
        if let id = uuid("historyId"), let entry = appState.history.first(where: { $0.id == id }), host.isInScope(entry.request.workspaceId) {
            return entry.request.name.isEmpty ? entry.request.url : entry.request.name
        }
        if uuid("environmentId") != nil, let target = try? host.variableTarget(MCPArguments(arguments)) { return target.name }
        if let id = uuid("collectionId"), let collection = try? host.collection(withId: id) { return collection.0.name }
        if let id = uuid("folderId"), let folder = try? host.folder(withId: id) { return folder.0.name }
        return nil
    }

    // MARK: - Changes

    /// What a call is about to change (`AgentToolChanges.snapshot`).
    enum Snapshot {
        case request(String)
        case scripts(preRequest: String, postResponse: String)
        /// The source a generator's id held before a save, or nil for a new one.
        case generator(String?)
    }

    /// A request in the redacted form the model sees, so a diff of it holds no secrets.
    func requestText(_ id: String?) -> String? {
        guard let id = id.flatMap(UUID.init(uuidString:)), let request = try? host.request(withId: id) else { return nil }
        return JSONValue.object(host.requestProjection(of: request, redaction: host.redaction(for: request))).encodedString(pretty: true)
    }
}
