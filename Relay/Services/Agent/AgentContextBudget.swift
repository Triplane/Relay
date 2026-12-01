import Foundation

/// Cuts a conversation down to what fits a model's context. Pure: it returns a copy, so the saved
/// transcript keeps everything.
///
/// What it cuts changes as rarely as it can, because providers cache a prompt by its prefix: the
/// same transcript and budget always give the same messages, and a longer transcript keeps
/// everything a shorter one cut, so consecutive calls share their prefix until another chunk of
/// results is stubbed.
///
/// Sizes are estimated at four characters a token, which is close enough given the margin kept.
nonisolated enum AgentContextBudget {
    static let defaultContextLength = 128_000
    /// Room left for the reply and for the estimate being off.
    static let usableFraction = 0.75
    static let stubbedResult = "[Result removed to save space. Call the tool again if you need it.]"
    /// Tool results in the last few steps stay whole for as long as possible.
    private static let recentStepsKept = 2
    /// Older results are stubbed this many tool steps at a time, counted from the start of the
    /// transcript, so the stubbed prefix moves once a chunk rather than once a step.
    static let stubbedStepChunk = 8

    /// The tokens `messages` may use, given the model's context and what the system prompt and
    /// tool definitions already take.
    static func budget(contextLength: Int?, system: String, tools: [AgentToolSpec]) -> Int {
        let total = Int(Double(contextLength ?? defaultContextLength) * usableFraction)
        let overhead = estimate(system) + tools.reduce(0) { sum, tool in
            sum + estimate(tool.name) + estimate(tool.description) + estimate(tool.parameters.encodedString())
        }
        return max(total - overhead, 1_000)
    }

    /// `messages` fitted to `budget` tokens. Older tool results go first, then the oldest whole
    /// turns, then what's left of the newest results. An assistant message is never separated from
    /// its results, which providers reject.
    static func fit(_ messages: [AgentWireMessage], budget: Int) -> [AgentWireMessage] {
        var fitted = messages
        guard size(of: fitted) > budget else { return fitted }

        stubOlderResults(&fitted, budget: budget)
        guard size(of: fitted) > budget else { return fitted }

        dropOldestTurns(&fitted, budget: budget)
        guard size(of: fitted) > budget else { return fitted }

        shrinkResults(&fitted, budget: budget)
        return fitted
    }

    static func estimate(_ text: String) -> Int {
        text.utf8.count / 4 + 1
    }

    private static func size(of messages: [AgentWireMessage]) -> Int {
        messages.reduce(0) { sum, message in
            switch message {
            case .user(let text), .context(let text):
                return sum + estimate(text)
            case .assistant(let text, let calls):
                return sum + estimate(text ?? "") + calls.reduce(0) { $0 + estimate($1.name) + estimate($1.arguments) }
            case .tool(_, let content):
                return sum + estimate(content)
            }
        }
    }

    /// Stubs the oldest results a whole chunk of steps at a time (the first `stubbedStepChunk`
    /// steps, then the first twice that, and so on) until the messages fit. A longer transcript
    /// needs as many chunks or more, so a result once stubbed stays stubbed. Only when every whole
    /// chunk isn't enough does it stub everything before the last `recentStepsKept` steps.
    private static func stubOlderResults(_ messages: inout [AgentWireMessage], budget: Int) {
        let toolSteps = messages.indices.filter {
            if case .assistant(_, let calls) = messages[$0] { return !calls.isEmpty }
            return false
        }
        let stubbable = toolSteps.count - recentStepsKept
        guard stubbable > 0 else { return }
        var boundaries = Array(stride(from: stubbedStepChunk, through: stubbable, by: stubbedStepChunk))
        if boundaries.last != stubbable { boundaries.append(stubbable) }

        var total = size(of: messages)
        var stubbedUpTo = 0
        for boundary in boundaries {
            // The first step whose results stay.
            let end = toolSteps[boundary]
            for index in stubbedUpTo..<end {
                if case .tool(let callId, let content) = messages[index] {
                    total += estimate(stubbedResult) - estimate(content)
                    messages[index] = .tool(callId: callId, content: stubbedResult)
                }
            }
            stubbedUpTo = end
            if total <= budget { return }
        }
    }

    /// Removes whole turns from the start, always leaving the latest one. The latest context note
    /// stays, after the first query left, so the model still knows where things stand.
    private static func dropOldestTurns(_ messages: inout [AgentWireMessage], budget: Int) {
        let latestContext = messages.last { if case .context = $0 { true } else { false } }
        var dropped = false
        while size(of: messages) > budget {
            let userIndices = messages.indices.filter {
                if case .user = messages[$0] { return true }
                return false
            }
            guard userIndices.count > 1 else { break }
            messages.removeSubrange(0..<userIndices[1])
            dropped = true
        }
        if dropped, let latestContext, !messages.contains(latestContext) {
            messages.insert(latestContext, at: min(1, messages.count))
        }
    }

    private static func shrinkResults(_ messages: inout [AgentWireMessage], budget: Int) {
        for limit in [8_000, 2_000, 500] {
            for index in messages.indices {
                if case .tool(let callId, let content) = messages[index], content.count > limit {
                    messages[index] = .tool(callId: callId, content: AgentToolResultRenderer.truncate(content, to: limit))
                }
            }
            if size(of: messages) <= budget { return }
        }
    }
}
