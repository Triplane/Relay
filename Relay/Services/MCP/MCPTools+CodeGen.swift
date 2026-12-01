import Foundation

extension MCPToolHost {
    /// The largest generator source `create_generator` accepts.
    static let maxGeneratorSourceBytes = 512 * 1024

    func listGenerators(_ arguments: MCPArguments) throws -> MCPToolResult {
        let kinds = try arguments.optionalString("kind").map { [try Self.generatorKind($0)] } ?? CodeGenerator.Kind.allCases
        let registry = appState.codeGenerators
        let generators: [JSONValue] = kinds.flatMap { registry.groups(for: $0).flatMap(\.generators) }.map { generator in
            [
                "id": .string(generator.id),
                "name": .string(generator.manifest.name),
                "kind": .string(generator.manifest.kind.rawValue),
                "group": .string(generator.manifest.group),
                "language": .string(generator.manifest.language),
                "fileExtension": .string(generator.manifest.fileExtension),
                "isBuiltIn": .bool(generator.isBuiltIn)
            ]
        }
        return .success(["generators": .array(generators)])
    }

    func generateCode(_ arguments: MCPArguments) async throws -> MCPToolResult {
        let request = try request(withId: arguments.requiredUUID("requestId"))
        let kind = try Self.generatorKind(of: request)
        let generatorId = try arguments.string("generatorId")
        let resolveVariables = try arguments.bool("resolveVariables", default: true)

        let registry = appState.codeGenerators
        let available = registry.generators(for: kind).map(\.id).joined(separator: ", ")
        guard let generator = registry[generatorId] else {
            throw MCPToolInputError("No generator with id “\(generatorId)”. Available for \(kind.displayName) requests: \(available).")
        }
        guard generator.manifest.kind == kind else {
            throw MCPToolInputError("“\(generatorId)” is a \(generator.manifest.kind.rawValue) generator and this is a \(kind.rawValue) request. Available: \(available).")
        }
        guard let (export, hidden) = exportForGeneration(request, resolvingVariables: resolveVariables) else {
            throw CodeGeneratorError.invalidRequest
        }

        // Scripts block their caller for up to the runtime's timeout, so keep them off the main actor.
        let runtime = registry.runtime
        let output = try await Task.detached {
            try runtime.generate(generator, request: export)
        }.value

        let code = scrubbedForCaller(output.code, of: request)
        var result: [String: JSONValue] = [
            "code": .string(code),
            "kind": .string(kind.rawValue),
            "language": .string(generator.manifest.language),
            "fileExtension": .string(generator.manifest.fileExtension),
            "generatorId": .string(generator.id),
            "variablesResolved": .bool(export.meta.variablesResolved),
            "missingVariables": .array(export.meta.missingVariables.map { .string($0) }),
            "logs": .array(output.logs.map { .string(scrubbedForCaller($0, of: request)) }),
            "warnings": .array(GeneratorOutputCheck.warnings(code: output.code, request: export, language: generator.manifest.language).map { .string($0) })
        ]
        Self.addHiddenValues(hidden, to: &result)
        return .success(.object(result), text: code)
    }

    /// Returns a generator's manifest and JavaScript source, built-in or not.
    func getGenerator(_ arguments: MCPArguments) throws -> MCPToolResult {
        let id = try arguments.string("id")
        let registry = appState.codeGenerators
        guard let generator = registry[id] else {
            let available = registry.generators(for: .http).map(\.id) + registry.generators(for: .webSocket).map(\.id)
            throw MCPToolInputError("No generator with id “\(id)”. Available: \(available.joined(separator: ", ")).")
        }
        return .success([
            "id": .string(generator.id),
            "name": .string(generator.manifest.name),
            "kind": .string(generator.manifest.kind.rawValue),
            "group": .string(generator.manifest.group),
            "language": .string(generator.manifest.language),
            "fileExtension": .string(generator.manifest.fileExtension),
            "isBuiltIn": .bool(generator.isBuiltIn),
            "shadowsBuiltIn": .bool(!generator.isBuiltIn && CodeGeneratorRegistry.bundledSources().contains { $0.id == generator.id }),
            "source": .string(generator.source)
        ])
    }

    /// Runs generator source against the sample requests, or one request, without saving it.
    func testGenerator(_ arguments: MCPArguments) async throws -> MCPToolResult {
        let source = try Self.generatorSource(arguments)
        let testRequestId = try arguments.uuid("testRequestId")
        let manifest = try await Self.manifest(of: source, fallbackId: "untitled-generator", runtime: appState.codeGenerators.runtime)
        let test = try await testRun(source: source, manifest: manifest, requestId: testRequestId, failure: "The test run failed")

        // Several whole programs could pass the result's limit, so each is cut short; one request
        // shows a run in full.
        let codeLimit = test.runs.count > 1 ? Self.maximumSampleCodeCharacters : Int.max
        let runs: [JSONValue] = test.runs.map { run in
            var object: [String: JSONValue] = [
                "request": .string(run.requestName),
                "code": .string(String(run.code.prefix(codeLimit))),
                "logs": .array(run.logs.map { .string($0) }),
                "warnings": .array(run.warnings.map { .string($0) })
            ]
            if run.code.count > codeLimit { object["codeTruncated"] = .bool(true) }
            return .object(object)
        }
        var result: [String: JSONValue] = [
            "id": .string(manifest.id),
            "name": .string(manifest.name),
            "kind": .string(manifest.kind.rawValue),
            "language": .string(manifest.language),
            "fileExtension": .string(manifest.fileExtension),
            "testedWith": .array(test.runs.map { .string($0.requestName) }),
            "runs": .array(runs),
            "warnings": .array((GeneratorOutputCheck.sourceWarnings(source) + test.warnings).map { .string($0) }),
            "verificationNote": .string(Self.verificationNote)
        ]
        Self.addHiddenValues(test.hiddenValues, to: &result)
        return .success(.object(result))
    }

    /// The most of each sample's output `test_generator` returns when it ran several.
    static let maximumSampleCodeCharacters = 6_000

    /// What a passing test does and doesn't show, for the model to pass on rather than overstate.
    static let verificationNote = """
    Relay ran the generator and checked the text of its output. It didn't compile or run the \
    generated code, so it may still have errors in its language. Read it as its compiler would, \
    and don't tell the user it compiles or works: say it hasn't been compiled or run.
    """

    /// What `create_generator` would save, checked as it checks it: the manifest, the id, and a
    /// test run unless `testGenerate` is false. The sidebar agent runs this before asking the user
    /// to approve a save, so a card is never shown for one that would fail.
    struct GeneratorCheck {
        var manifest: CodeGenerator.Manifest
        /// The generator the id names now, which a save would replace.
        var existing: CodeGenerator?
        var test: GeneratorTestRun?
    }

    func checkGenerator(_ arguments: MCPArguments) async throws -> GeneratorCheck {
        let source = try Self.generatorSource(arguments)
        let expectedId = try arguments.optionalString("id")
        let overwrite = try arguments.bool("overwrite", default: false)
        let testGenerate = try arguments.bool("testGenerate", default: true)
        let testRequestId = try arguments.uuid("testRequestId")

        if let placeholder = GeneratorOutputCheck.placeholders.first(where: { source.contains($0) }) {
            throw MCPToolInputError("The source mentions “\(placeholder)”, which stands in for a value you aren't shown. The user's export gets the real value, so code that tests for it never runs. Handle every value the same way, whatever it holds.")
        }

        let registry = appState.codeGenerators
        // The runtime falls back to the id it's given when the manifest has none; a value no real
        // id can take reveals that case.
        let missingIdSentinel = "\u{1}missing-id"
        let manifest = try await Self.manifest(of: source, fallbackId: missingIdSentinel, runtime: registry.runtime)
        guard manifest.id != missingIdSentinel else {
            throw MCPToolInputError("The manifest must declare an id, e.g. var manifest = { id: 'my-generator', name: 'My Generator' }.")
        }
        let id = manifest.id
        guard CodeGeneratorRegistry.isValidId(id) else {
            throw MCPToolInputError("Invalid id “\(id)”. Ids start with a letter or digit and use only letters, digits, “.”, “_” and “-” (64 characters at most).")
        }
        if let expectedId, expectedId != id {
            throw MCPToolInputError("The id argument “\(expectedId)” doesn't match the manifest's id “\(id)”.")
        }

        let existing = registry[id]
        if let existing, !overwrite {
            let kind = existing.isBuiltIn ? "built-in" : "user"
            let suggestion = registry.uniqueId(startingFrom: id)
            throw MCPToolInputError("A \(kind) generator with id “\(id)” already exists. Pass overwrite: true to replace it, or use an unused id such as “\(suggestion)”.")
        }

        let test = testGenerate
            ? try await testRun(source: source, manifest: manifest, requestId: testRequestId, failure: "The test run failed, so the generator was not saved")
            : nil
        return GeneratorCheck(manifest: manifest, existing: existing, test: test)
    }

    func createGenerator(_ arguments: MCPArguments) async throws -> MCPToolResult {
        let check = try await checkGenerator(arguments)
        let source = try Self.generatorSource(arguments)
        let id = check.manifest.id
        let existing = check.existing
        let registry = appState.codeGenerators

        // Overwriting replaces the user file that holds the id, whatever it's named.
        let replacing = existing?.isBuiltIn == false ? existing?.storageId : nil
        let savedId: String
        do {
            savedId = try await registry.save(source: source, fallbackId: id, replacing: replacing)
        } catch let error as CodeGeneratorRegistry.SaveError {
            throw MCPToolInputError(error.localizedDescription)
        }
        guard let saved = registry[savedId], !saved.isBuiltIn, saved.storageId == savedId else {
            let issue = registry.loadIssues.first { $0.storageId == savedId }
            throw MCPToolInputError(issue.map { "“\($0.fileName)” was saved but could not be loaded: \($0.message)" }
                ?? "The generator was saved but could not be loaded.")
        }

        var result: [String: JSONValue] = [
            "id": .string(saved.id),
            "name": .string(saved.manifest.name),
            "kind": .string(saved.manifest.kind.rawValue),
            "group": .string(saved.manifest.group),
            "language": .string(saved.manifest.language),
            "fileExtension": .string(saved.manifest.fileExtension),
            "replaced": .bool(existing != nil),
            "shadowsBuiltIn": .bool(CodeGeneratorRegistry.bundledSources().contains { $0.id == id })
        ]
        if let test = check.test {
            result["testOutputPreview"] = .string(String((test.runs.first?.code ?? "").prefix(2000)))
            result["testedWith"] = .array(test.runs.map { .string($0.requestName) })
            result["warnings"] = .array(test.warnings.map { .string($0) })
            result["verificationNote"] = .string(Self.verificationNote)
            Self.addHiddenValues(test.hiddenValues, to: &result)
        }
        return .success(.object(result))
    }

    /// Unsaved generator source, run once against each test request.
    struct GeneratorTestRun {
        struct Run {
            /// The sample's name, or the test request's.
            var requestName: String
            var code: String
            var logs: [String]
            /// From `GeneratorOutputCheck`.
            var warnings: [String]
        }

        var runs: [Run]
        /// What the caller wasn't shown in the request the generator was given.
        var hiddenValues: [String]

        /// Every run's warnings, each named after its request when there are several.
        var warnings: [String] {
            runs.flatMap { run in runs.count > 1 ? run.warnings.map { "\(run.requestName): \($0)" } : run.warnings }
        }
    }

    private static func generatorSource(_ arguments: MCPArguments) throws -> String {
        let source = try arguments.string("source")
        guard !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw MCPToolInputError("Argument “source” must not be empty.")
        }
        guard source.utf8.count <= maxGeneratorSourceBytes else {
            throw MCPToolInputError("The source is larger than \(maxGeneratorSourceBytes / 1024) KB.")
        }
        return source
    }

    private static func manifest(of source: String, fallbackId: String, runtime: ScriptRuntime) async throws -> CodeGenerator.Manifest {
        try await Task.detached {
            try runtime.manifest(for: source, id: fallbackId)
        }.value
    }

    /// Tells the model which values it wasn't shown, so it doesn't write a generator around the
    /// placeholders.
    private static func addHiddenValues(_ hidden: [String], to result: inout [String: JSONValue]) {
        guard !hidden.isEmpty else { return }
        result["hiddenValues"] = .array(hidden.map { .string($0) })
        result["hiddenValuesNote"] = .string(hiddenValuesNote)
    }

    static let hiddenValuesNote = """
    These values were replaced with placeholders ([redacted], ••••••••) in what you were shown. \
    When the user exports code, the generator gets the real values, so treat a placeholder as any \
    other value and never test for one.
    """

    /// Runs generator source without saving it: against `requestId`, or each of
    /// `GeneratorSamples` so every body and auth branch runs. Each run gets a throwaway id, so a
    /// failure can't disturb the runtime's cached state for a generator that already uses the real
    /// one. Any failure fails the test, naming the requests it failed on.
    private func testRun(source: String, manifest: CodeGenerator.Manifest, requestId: UUID?, failure: String) async throws -> GeneratorTestRun {
        var requests: [(name: String, export: ExportRequest)] = []
        var hidden: [String] = []
        var testRequest: HTTPRequestModel?
        if let requestId {
            let request = try request(withId: requestId)
            let kind = try Self.generatorKind(of: request)
            guard kind == manifest.kind else {
                throw MCPToolInputError("The test request is a \(kind.rawValue) request, but the generator's manifest declares kind “\(manifest.kind.rawValue)”. Pass a \(manifest.kind.rawValue) request as testRequestId, or omit it.")
            }
            guard let prepared = exportForGeneration(request, resolvingVariables: true) else { throw CodeGeneratorError.invalidRequest }
            requests = [(request.name.isEmpty ? request.url : request.name, prepared.export)]
            hidden = prepared.hidden
            testRequest = request
        } else {
            requests = GeneratorSamples.samples(for: manifest.kind).compactMap { sample in
                sample.export.map { (sample.name, $0) }
            }
        }

        let runtime = appState.codeGenerators.runtime
        let scrub = { (text: String) in testRequest.map { self.scrubbedForCaller(text, of: $0) } ?? text }
        var runs: [GeneratorTestRun.Run] = []
        var failures: [(name: String, message: String)] = []
        for (name, export) in requests {
            var testManifest = manifest
            testManifest.id = "mcp-test-\(UUID().uuidString)"
            let generator = CodeGenerator(manifest: testManifest, source: source, isBuiltIn: false, fileURL: nil)
            do {
                let output = try await Task.detached {
                    try runtime.generate(generator, request: export)
                }.value
                runtime.invalidate(id: testManifest.id)
                runs.append(GeneratorTestRun.Run(
                    requestName: name,
                    code: scrub(output.code),
                    logs: output.logs.map(scrub),
                    warnings: GeneratorOutputCheck.warnings(code: output.code, request: export, language: manifest.language)
                ))
            } catch let error as CodeGeneratorError {
                runtime.invalidate(id: testManifest.id)
                failures.append((name, scrub(error.message)))
                // A runaway script holds a thread until it ends; don't start another.
                if error == .timedOut { break }
            }
        }

        guard failures.isEmpty else {
            let messages = Set(failures.map(\.message))
            if failures.count == requests.count, messages.count == 1, let message = messages.first {
                throw MCPToolInputError("\(failure): \(message)")
            }
            let lines = failures.map { "- \($0.name): \($0.message)" }.joined(separator: "\n")
            throw MCPToolInputError("\(failure) on \(failures.count) of \(requests.count) requests:\n\(lines)")
        }
        return GeneratorTestRun(runs: runs, hiddenValues: hidden)
    }

    /// The request a generator is given. Unless the caller reveals credentials in code (an external
    /// client with Settings → MCP's Reveal Credentials in Generated Code on, which gets it as the
    /// user would), it keeps its `{{variables}}` and has no credentials or cookies, which
    /// `revealingCredentials: false` alone would leave in.
    /// `hidden` names what was replaced with a placeholder, such as "header Authorization".
    private func exportForGeneration(_ request: HTTPRequestModel, resolvingVariables: Bool) -> (export: ExportRequest, hidden: [String])? {
        guard !context.revealsCredentialsInCode else {
            return appState.exportRequest(for: request, resolvingVariables: resolvingVariables).map { ($0, []) }
        }
        guard var export = appState.exportRequest(for: request, resolvingVariables: false, revealingCredentials: false) else {
            return nil
        }
        let redaction = redaction(for: request)
        var hidden: [String] = []
        if export.auth.redacted == true { hidden.append("\(export.auth.type) auth credentials") }
        if !export.cookies.isEmpty { hidden.append("cookies") }
        export.cookies = []
        func redacted(_ rows: [ExportRequest.Header], _ label: String) -> [ExportRequest.Header] {
            rows.map { row in
                let value = redaction.value(of: row.name, row.value)
                if value != row.value { hidden.append("\(label) \(row.name)") }
                return .init(name: row.name, value: value)
            }
        }
        export.headers = redacted(export.headers, "header")
        export.queryParams = redacted(export.queryParams, "query parameter")
        return (export, hidden)
    }

    private func scrubbedForCaller(_ text: String, of request: HTTPRequestModel) -> String {
        context.revealsCredentialsInCode ? text : redaction(for: request).scrub(text)
    }

    /// The kind `kind` names, as list_generators takes it.
    private static func generatorKind(_ name: String) throws -> CodeGenerator.Kind {
        guard let kind = CodeGenerator.Kind(rawValue: name.lowercased()) else {
            throw MCPToolInputError("“\(name)” isn't a generator kind. Use http or websocket.")
        }
        return kind
    }

    /// The kind of generator `request` needs.
    private static func generatorKind(of request: HTTPRequestModel) throws -> CodeGenerator.Kind {
        guard let kind = CodeGenerator.Kind(request) else {
            throw MCPToolInputError("Code export isn't available for this connection type.")
        }
        return kind
    }
}

// MARK: - Registration

nonisolated extension MCPToolCatalog {
    private static let generateCodeDescription = """
        Generates code for a request (collection request or draft) using a code generator, such \
        as curl, fetch or python-requests. Inherited auth (from folders, the collection, the \
        workspace or global settings) and cookies are applied. A draft that isn't tied to a \
        workspace uses only global variables and auth. A WebSocket request needs a websocket \
        generator (such as ws-raw, ws-node-ws or ws-python-websockets), whose code connects \
        with the request's handshake and prints the messages it receives.
        """

    static let codeGenTools: [MCPTool] = [
        MCPTool(
            name: listGenerators,
            title: "List Code Generators",
            description: """
            Lists the code generators (built-in and user-created) that generate_code can use. Each \
            has a kind: http generators export HTTP requests and websocket generators export \
            WebSocket requests; a request can only use generators of its own kind.
            """,
            input: objectSchema([
                "kind": ["type": "string", "enum": ["http", "websocket"], "description": "Only list generators of this kind. Defaults to both."]
            ]),
            output: MCPToolOutputSchemas.listGenerators,
            kind: .read,
            agent: MCPTool.Agent(presentation: .init(.read, "List Generators", chip: .fixed("Code Generators"), detail: AgentToolPresentation.counting(items: "generators", "generator"))),
            handler: { host, arguments in try host.listGenerators(arguments) }
        ),
        MCPTool(
            name: getGenerator,
            title: "Get Code Generator",
            description: """
            Returns a code generator's manifest and JavaScript source, built-in or user-created. \
            Reading a built-in is the quickest way to learn how a generator uses req and r: start a \
            new generator from the one closest to it.
            """,
            input: objectSchema([
                "id": ["type": "string", "description": "The generator's id, from list_generators."]
            ], required: ["id"]),
            output: MCPToolOutputSchemas.getGenerator,
            kind: .read,
            agent: MCPTool.Agent(presentation: .init(.read, "Read Generator", chip: .argument("id"), monospaced: true)),
            handler: { host, arguments in try host.getGenerator(arguments) }
        ),
        MCPTool(
            name: generateCode,
            title: "Generate Code",
            description: generateCodeDescription + """
             Credentials and cookies are replaced with placeholders, which hiddenValues lists, and \
            {{variables}} stay as written, unless the user has turned on Reveal Credentials in \
            Generated Code in Relay's Settings → MCP: then the code holds real credentials and \
            resolveVariables applies.
            """,
            input: objectSchema([
                "requestId": uuidProperty("The request's id, from list_requests."),
                "generatorId": ["type": "string", "description": "The generator's id, from list_generators."],
                "resolveVariables": [
                    "type": "boolean",
                    "description": "Substitute {{variable}} values, when the user lets generated code hold credentials. Defaults to true; false keeps the tokens as written."
                ]
            ], required: ["requestId", "generatorId"]),
            output: MCPToolOutputSchemas.generateCode,
            kind: .read,
            agent: MCPTool.Agent(
                description: generateCodeDescription + """
                 Credentials and cookies are replaced with placeholders, which hiddenValues lists, \
                and {{variables}} stay as written; the user's own export gets the real values.
                """,
                presentation: .init(.read, "Generate Code", chip: .argument("generatorId"), monospaced: true, detail: AgentToolPresentation.missingVariablesDetail)
            ),
            handler: { host, arguments in try await host.generateCode(arguments) }
        ),
        MCPTool(
            name: testGenerator,
            title: "Test Code Generator",
            description: """
            Runs JavaScript code generator source and returns its output, without saving it. Use it \
            to try a generator as often as you need, then save the finished one with \
            create_generator. The source is written as create_generator describes; the manifest's id \
            may be left out here. Without testRequestId it runs once for each of several sample \
            requests (a JSON POST, a GET with bearer auth, a form with Basic auth and settings, \
            multipart with a file part and cookies, a custom method with a raw body; for WebSocket, \
            secure with bearer auth and messages, and local with Basic auth), so every branch of the \
            generator runs; runs holds each one's output (cut short past 6,000 characters), logs and \
            warnings. warnings lists likely mistakes spotted in the output, such as "undefined" \
            where a value was expected, a body that never appears, or lines joined with an escaped \
            '\\\\n'. A script error on any request is returned as an error naming the request and \
            the line. Relay doesn't compile or run the generated code (see verificationNote), so \
            read each output as its compiler would. hiddenValues, when present, names values in \
            the test request that were replaced with placeholders for you; the user's export gets \
            the real ones.
            """,
            input: objectSchema([
                "source": ["type": "string", "description": "The generator's JavaScript source."],
                "testRequestId": uuidProperty("A request to test against instead of the samples, of the generator's kind. Its output is returned in full.")
            ], required: ["source"]),
            output: MCPToolOutputSchemas.testGenerator,
            kind: .read,
            agent: MCPTool.Agent(presentation: .init(.run, "Test Generator", chip: .generatorId, monospaced: true, detail: AgentToolPresentation.generatorTestDetail)),
            handler: { host, arguments in try await host.testGenerator(arguments) }
        ),
        MCPTool(
            name: createGenerator,
            title: "Create Code Generator",
            description: """
            Saves a JavaScript code generator, which then appears in Relay's code preview. Write \
            and fix it with test_generator first, which doesn't save anything, and call this once \
            it's done. The quickest start is the source of the closest built-in, from \
            get_generator. An id that is already in use is rejected unless overwrite is true. The \
            generator is tested against the sample requests test_generator uses before it's saved \
            (testGenerate), and rejected if it fails on any; warnings lists likely mistakes in the \
            output. Passing the test doesn't mean the generated code compiles: Relay doesn't compile \
            or run it, so don't tell the user it works. Write code that compiles as written: follow \
            the library's documented API and avoid expressions whose type the compiler can only \
            infer from context. Relay's built-in WebSocket generators connect and print what they \
            receive without sending messages.

            """ + generatorContract,
            input: objectSchema([
                "source": ["type": "string", "description": "The generator's JavaScript source."],
                "id": ["type": "string", "description": "Expected id; must match manifest.id when given."],
                "overwrite": [
                    "type": "boolean",
                    "description": "Replace an existing generator with the same id. Replacing a built-in shadows it. Defaults to false."
                ],
                "testGenerate": [
                    "type": "boolean",
                    "description": "Run the generator once before saving and reject it if it fails. Defaults to true."
                ],
                "testRequestId": uuidProperty("A request to test against instead of the samples, of the generator's kind.")
            ], required: ["source"]),
            output: MCPToolOutputSchemas.createGenerator,
            kind: .edit,
            annotations: ["readOnlyHint": false, "destructiveHint": true, "idempotentHint": false],
            agent: MCPTool.Agent(
                presentation: .init(.write, "Save Generator", chip: .generatorId, monospaced: true, detail: AgentToolPresentation.generatorTestDetail),
                approval: .createGenerator,
                changes: .generator
            ),
            handler: { host, arguments in try await host.createGenerator(arguments) }
        )
    ]
}

nonisolated extension MCPToolOutputSchemas {
    static let listGenerators = object(["generators": array(generator)], required: ["generators"])
    static let getGenerator = object([
        "id": string, "name": string, "kind": string, "group": string, "language": string,
        "fileExtension": string, "isBuiltIn": boolean, "shadowsBuiltIn": boolean, "source": string
    ], required: ["id", "name", "kind", "group", "language", "fileExtension", "isBuiltIn", "shadowsBuiltIn", "source"])
    static let generateCode = object([
        "code": string, "kind": string, "language": string, "fileExtension": string, "generatorId": string,
        "variablesResolved": boolean, "missingVariables": strings, "logs": strings, "warnings": strings,
        "hiddenValues": strings, "hiddenValuesNote": string
    ], required: ["code", "kind", "language", "fileExtension", "generatorId", "variablesResolved", "missingVariables", "logs", "warnings"])
    static let testGenerator = object([
        "id": string, "name": string, "kind": string, "language": string, "fileExtension": string,
        "testedWith": strings,
        "runs": array(object([
            "request": string, "code": string, "codeTruncated": boolean, "logs": strings, "warnings": strings
        ], required: ["request", "code", "logs", "warnings"])),
        "warnings": strings, "verificationNote": string, "hiddenValues": strings, "hiddenValuesNote": string
    ], required: ["id", "name", "kind", "language", "fileExtension", "testedWith", "runs", "warnings", "verificationNote"])
    static let createGenerator = object([
        "id": string, "name": string, "kind": string, "group": string, "language": string, "fileExtension": string,
        "replaced": boolean, "shadowsBuiltIn": boolean, "testOutputPreview": string, "testedWith": strings,
        "warnings": strings, "verificationNote": string, "hiddenValues": strings, "hiddenValuesNote": string
    ], required: ["id", "name", "kind", "group", "language", "fileExtension", "replaced", "shadowsBuiltIn"])
}
