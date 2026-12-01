import Foundation
import JavaScriptCore

/// Sends a request for `pm.sendRequest`, outside history.
typealias ScriptTransport = @Sendable (HTTPRequestModel) async -> NetworkService.SendOutcome

/// Runs request scripts. Each send gets its own `ScriptSession`; this holds what outlives one:
/// the library sources and the runaway registry (poisoned scripts and abandoned threads).
///
/// Unlike the code generator runtime (`ScriptRuntime`), request scripts get host functions: the
/// variable store, timers, `sendRequest` and result reporting. Every type here is `nonisolated`, as
/// the session's queue calls into them while the main actor awaits the session.
nonisolated final class RequestScriptRunner: @unchecked Sendable {
    static let shared = RequestScriptRunner()

    let libraries: ScriptLibraryLoader
    /// Runaway scripts and abandoned threads, shared by every session this runner makes.
    let poison = PoisonRegistry()

    init(libraries: ScriptLibraryLoader = .bundled) {
        self.libraries = libraries
    }

    func makeSession(_ configuration: ScriptSession.Configuration) -> ScriptSession {
        ScriptSession(configuration: configuration, runner: self)
    }

    /// Checks a script's syntax without running any of it. Nil when it's valid.
    func validate(_ source: String) -> ScriptErrorInfo? {
        guard let context = JSCore.makeContext() else { return nil }
        return JSCore.syntaxError(in: ScriptSession.wrap(source), context: context)
    }
}
