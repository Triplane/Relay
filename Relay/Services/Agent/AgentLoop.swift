import Foundation

/// The limits on one turn.
nonisolated struct AgentLimits: Sendable, Equatable {
    var maximumModelCalls = 25
    var maximumToolCallsPerResponse = 16
    var maximumSendsPerTurn = 20
    /// How many times one exact call may run in a turn before it's refused. An edit
    /// (`MCPToolCatalog.editingTools`) starts the count again, so reading or sending a request again
    /// after changing it isn't a repeat.
    var maximumRepeats = 2
}

/// What running a tool gave back, as the model will read it.
nonisolated struct AgentToolOutput: Sendable, Equatable {
    var content: String
    var isError: Bool
}

/// Runs tools for the loop. Protocol-shaped so the loop can be tested on its own.
protocol AgentToolExecuting: AnyObject {
    /// The tools offered to the model.
    var tools: [AgentToolSpec] { get }
    func execute(_ call: AgentToolCall, arguments: [String: JSONValue]) async -> AgentToolOutput
}

/// What the loop reports as it goes, and where the conversation is kept.
protocol AgentLoopHost: AnyObject {
    var transcript: [AgentWireMessage] { get }
    func append(_ message: AgentWireMessage)
    func modelCallWillStart()
    func modelDidProduce(_ delta: AgentModelDelta)
    func modelCallDidFinish(_ reply: AgentModelReply)
}

/// How a turn ended, when it wasn't by an error or cancellation.
nonisolated enum AgentLoopEnd: Equatable, Sendable {
    /// The model answered. `truncated` if it ran out of room doing so.
    case answered(truncated: Bool)
    /// It reached the limit on model calls, and can carry on if the user says so.
    case reachedStepLimit
}

/// The ReAct loop: ask the model, run the tools it asks for, give it the results, and repeat until
/// it answers in words.
///
/// Whatever goes wrong with a call stays between the loop and the model: bad arguments, unknown
/// tools and refused calls become error results it can read and act on. Each call gets exactly one
/// result, in order, because providers reject a conversation that's missing any.
final class AgentLoop {
    private let client: AgentModelClient
    private let executor: AgentToolExecuting
    private let limits: AgentLimits
    private let contextLength: Int?
    private let systemPrompt: () -> String
    private let context: () -> String?
    private let usesWebSearch: () -> Bool

    init(
        client: AgentModelClient,
        executor: AgentToolExecuting,
        limits: AgentLimits = AgentLimits(),
        contextLength: Int?,
        usesWebSearch: @escaping () -> Bool = { false },
        systemPrompt: @escaping () -> String,
        context: @escaping () -> String? = { nil }
    ) {
        self.client = client
        self.executor = executor
        self.limits = limits
        self.contextLength = contextLength
        self.usesWebSearch = usesWebSearch
        self.systemPrompt = systemPrompt
        self.context = context
    }

    /// Runs until the model answers. Throws `CancellationError` when stopped and `AgentModelError`
    /// when a model call fails; either way the host's transcript may need `repaired()`.
    func run(host: AgentLoopHost) async throws -> AgentLoopEnd {
        var repeats: [String: Int] = [:]
        var sends = 0

        for _ in 0..<limits.maximumModelCalls {
            try Task.checkCancellation()
            noteContext(host: host)
            host.modelCallWillStart()
            let reply = try await complete(host: host)
            try Task.checkCancellation()
            host.modelCallDidFinish(reply)

            let calls = reply.toolCalls.map(Self.storable)
            host.append(.assistant(text: reply.text.isEmpty ? nil : reply.text, toolCalls: calls))
            guard !calls.isEmpty else {
                return .answered(truncated: reply.finish == .length)
            }

            for (position, call) in reply.toolCalls.enumerated() {
                let output: AgentToolOutput
                if let refusal = refusal(of: call, position: position, repeats: &repeats, sends: &sends) {
                    output = AgentToolOutput(content: "Error: \(refusal)", isError: true)
                } else {
                    // `refusal` has checked these parse.
                    output = await executor.execute(call, arguments: Self.arguments(of: call) ?? [:])
                    // What the model reads or sends next may differ now. The limits on model calls
                    // and sends still bound a loop of edits.
                    if !output.isError, MCPToolCatalog.editingTools.contains(call.name) {
                        repeats.removeAll()
                    }
                }
                host.append(.tool(callId: call.id, content: output.content))
                try Task.checkCancellation()
            }
        }
        return .reachedStepLimit
    }

    /// Adds a context note unless the turn already has one saying the same. The note goes on the
    /// end of the transcript rather than into the system prompt, so what's changed (the open
    /// request, the date) never alters the prefix a provider has cached.
    private func noteContext(host: AgentLoopHost) {
        guard let note = context() else { return }
        for message in host.transcript.reversed() {
            if case .context(let latest) = message {
                if latest == note { return }
                break
            }
            if case .user = message { break }
        }
        host.append(.context(note))
    }

    private func complete(host: AgentLoopHost) async throws -> AgentModelReply {
        var budgetDivisor = 1
        while true {
            let system = systemPrompt()
            let tools = executor.tools
            let budget = AgentContextBudget.budget(contextLength: contextLength, system: system, tools: tools) / budgetDivisor
            let request = AgentModelRequest(
                system: system,
                messages: AgentContextBudget.fit(host.transcript, budget: budget),
                tools: tools,
                webSearch: usesWebSearch()
            )
            do {
                let observer = DeltaForwarder(host: host)
                return try await client.complete(request) { delta in
                    await observer.forward(delta)
                }
            } catch AgentModelError.contextExceeded where budgetDivisor == 1 {
                // The estimate was too generous for this model; once more with far less.
                budgetDivisor = 2
            }
        }
    }

    /// Why a call won't run, or nil if it may.
    private func refusal(
        of call: AgentToolCall,
        position: Int,
        repeats: inout [String: Int],
        sends: inout Int
    ) -> String? {
        guard position < limits.maximumToolCallsPerResponse else {
            return "Too many tool calls in one response (the limit is \(limits.maximumToolCallsPerResponse)). Make the rest in your next response."
        }
        guard executor.tools.contains(where: { $0.name == call.name }) else {
            return "There's no tool named “\(call.name)”."
        }
        guard let arguments = Self.arguments(of: call) else {
            return "The arguments weren't a valid JSON object, so the tool didn't run. Call it again with valid arguments."
        }
        // Canonical JSON (sorted keys, no whitespace), so reordering or respacing the same
        // arguments is still a repeat.
        let key = call.name + "\u{0}" + JSONValue.object(arguments).encodedString()
        repeats[key, default: 0] += 1
        guard repeats[key, default: 0] <= limits.maximumRepeats else {
            return "You've already made this exact call \(limits.maximumRepeats) times this turn. Try something else, or tell the user what's wrong."
        }
        if call.name == MCPToolCatalog.sendRequest {
            sends += 1
            guard sends <= limits.maximumSendsPerTurn else {
                return "You've sent \(limits.maximumSendsPerTurn) requests this turn, which is the limit."
            }
        }
        return nil
    }

    private static func arguments(of call: AgentToolCall) -> [String: JSONValue]? {
        (try? JSONValue.decode(Data(call.arguments.utf8)))?.objectValue
    }

    /// `call` as it's kept in the transcript. Some routes reject a conversation holding arguments
    /// that don't parse, even though the model wrote them.
    private static func storable(_ call: AgentToolCall) -> AgentToolCall {
        guard arguments(of: call) == nil else { return call }
        var call = call
        call.arguments = "{}"
        return call
    }
}

/// Hands deltas from the client's task to the host on the main actor. Awaited, so a fast stream
/// waits for the display rather than queueing up behind it.
private final class DeltaForwarder {
    private let host: AgentLoopHost

    init(host: AgentLoopHost) {
        self.host = host
    }

    func forward(_ delta: AgentModelDelta) {
        host.modelDidProduce(delta)
    }
}

nonisolated extension Array where Element == AgentWireMessage {
    /// This transcript in a state a provider will accept, after a turn was cut off: every tool
    /// call has a result straight after its assistant message, and no result is left without one.
    func repaired(reason: String = "Error: The call was interrupted before it finished.") -> [AgentWireMessage] {
        var results: [String: AgentWireMessage] = [:]
        for case .tool(let callId, let content) in self {
            results[callId] = .tool(callId: callId, content: content)
        }

        var output: [AgentWireMessage] = []
        for message in self {
            switch message {
            case .tool:
                continue
            case .assistant(_, let calls):
                output.append(message)
                for call in calls {
                    output.append(results[call.id] ?? .tool(callId: call.id, content: reason))
                }
            case .user, .context:
                output.append(message)
            }
        }
        return output
    }
}
