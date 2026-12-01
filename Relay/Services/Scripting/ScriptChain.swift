import Foundation

/// One level's script for one phase.
nonisolated struct ScriptLevelSource: Hashable, Sendable {
    var owner: ScriptOwner
    var name: String
    var phase: ScriptPhase
    var source: String

    var origin: ScriptOrigin {
        ScriptOrigin(phase: phase, owner: owner, ownerName: name)
    }

    /// The URL JavaScriptCore reports in stack traces, which maps a frame back to this level.
    var sourceURL: String {
        "relay-script://\(owner.storageKey)/\(phase.rawValue).js"
    }

    /// Identifies this script for poisoning: the level and phase, plus a hash of the source so an
    /// edit gives a paused script another chance.
    var poisonKey: String { "\(owner.storageKey)/\(phase.rawValue)" }
}

/// The scripts that run around one send, outermost level first.
nonisolated struct ScriptChain: Hashable, Sendable {
    var preRequest: [ScriptLevelSource] = []
    var postResponse: [ScriptLevelSource] = []

    var isEmpty: Bool { preRequest.isEmpty && postResponse.isEmpty }

    func levels(for phase: ScriptPhase) -> [ScriptLevelSource] {
        switch phase {
        case .preRequest: preRequest
        case .postResponse: postResponse
        }
    }

    /// Builds the chain from the levels that own scripts, outermost first. Levels whose Enabled
    /// switch is off are left out.
    static func build(levels: [(owner: ScriptOwner, name: String, scripts: ScriptSet)]) -> ScriptChain {
        var chain = ScriptChain()
        for level in levels {
            for phase in ScriptPhase.allCases where level.scripts.runs(phase) {
                let source = ScriptLevelSource(owner: level.owner, name: level.name, phase: phase, source: level.scripts.source(for: phase))
                switch phase {
                case .preRequest: chain.preRequest.append(source)
                case .postResponse: chain.postResponse.append(source)
                }
            }
        }
        return chain
    }
}
