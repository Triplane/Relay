import Foundation
import JavaScriptCore

/// Runs generator scripts in JavaScriptCore.
///
/// The sandbox is JavaScriptCore's own default rather than something built here: a bare `JSContext`
/// has `JSON`, `Math`, `Date` and `RegExp`, and no `fetch`, `XMLHttpRequest`, `require`,
/// `setTimeout`, or any route to the filesystem. The host injects nothing beyond `relay-prelude.js`,
/// which is itself plain JavaScript.
///
/// Runaway scripts are the one hazard left, and JavaScriptCore's execution time limit
/// (`JSContextGroupSetExecutionTimeLimit`) is SPI — absent from the public headers — so it is not an
/// option for an app that keeps a Mac App Store-compatible posture. Instead every script runs on a
/// worker thread while the caller waits with a deadline. A script that blows the deadline cannot
/// block the UI. Its worker is abandoned (the thread keeps spinning until the script ends, if it
/// ever does) and the generator is poisoned in a `PoisonRegistry`, so generating again from the
/// same source reports the timeout without abandoning another thread. An edit that still loops is
/// a new source and does run, so abandoned workers are also counted, and past
/// `ScriptLimits.maximumAbandonedSessions` generators are refused until relaunch. Unlike request
/// scripts, a worker is abandoned, and counted, as soon as it misses the deadline, without a grace
/// period: the caller is blocked on it, and the next generation can't wait.
///
/// Request scripts run on a separate engine (`RequestScriptRunner`) that does inject host
/// functions; this one stays host-free. Both share `JSCore` and handle runaways the same way.
nonisolated final class ScriptRuntime: @unchecked Sendable {
    static let shared = ScriptRuntime()

    /// Generous next to the few milliseconds a real generator needs, but short enough that a
    /// mistake in the editor surfaces as an error rather than a hang.
    static let defaultTimeout: TimeInterval = 2.0

    private let timeout: TimeInterval
    private let preludeSource: String
    /// Generators that hung, by id, and the threads abandoned to them.
    let poison: PoisonRegistry

    private let lock = NSLock()
    /// Serialises access to the JavaScript contexts, which are not thread-safe. Replaced wholesale
    /// when a script has to be abandoned, since the old worker may never come back.
    private var worker: DispatchQueue
    /// Compiled contexts keyed by generator id.
    private var contexts: [String: CachedContext] = [:]

    private struct CachedContext {
        let context: JSContext
        let source: String
    }

    init(timeout: TimeInterval = ScriptRuntime.defaultTimeout, preludeSource: String? = nil, poison: PoisonRegistry = PoisonRegistry()) {
        self.timeout = timeout
        self.preludeSource = preludeSource ?? Self.bundledPrelude()
        self.poison = poison
        self.worker = Self.makeWorker()
    }

    private static func makeWorker() -> DispatchQueue {
        DispatchQueue(label: "co.triplane.relay.script-runtime.\(UUID().uuidString)", qos: .userInitiated)
    }

    static func bundledPrelude() -> String {
        guard let url = Bundle.main.url(forResource: "relay-prelude", withExtension: "js"),
              let source = try? String(contentsOf: url, encoding: .utf8) else {
            assertionFailure("relay-prelude.js is missing from the app bundle")
            return ""
        }
        return source
    }

    // MARK: - Public API

    /// Reads the `manifest` a generator script declares, without running `generate`.
    func manifest(for source: String, id fallbackId: String) throws -> CodeGenerator.Manifest {
        try run(source: source, cacheKey: nil) { context in
            guard let value = Self.topLevelBinding("manifest", in: context),
                  value.isObject,
                  let raw = value.toDictionary() else {
                throw CodeGeneratorError.invalidManifest("script declares no top-level `manifest` object, e.g. var manifest = { id: 'my-generator', name: 'My Generator' };")
            }

            var normalized = raw
            // A file name is a reasonable identity when the script does not claim one.
            if normalized["id"] == nil { normalized["id"] = fallbackId }
            guard normalized["name"] is String else {
                throw CodeGeneratorError.invalidManifest("`manifest` has no `name`")
            }

            guard let data = try? JSONSerialization.data(withJSONObject: normalized) else {
                throw CodeGeneratorError.invalidManifest("`manifest` needs at least an `id` and a `name`")
            }
            do {
                return try JSONDecoder().decode(CodeGenerator.Manifest.self, from: data)
            } catch let unknown as CodeGenerator.UnknownKind {
                throw CodeGeneratorError.invalidManifest("`kind` must be 'http' or 'websocket', not '\(unknown.value)'")
            } catch {
                throw CodeGeneratorError.invalidManifest("`manifest` needs at least an `id` and a `name`")
            }
        }
    }

    /// Runs a generator against a request, returning the generated code plus anything it logged.
    func generate(_ generator: CodeGenerator, request: ExportRequest) throws -> CodeGenerationResult {
        guard generator.manifest.kind == request.kind else {
            throw CodeGeneratorError.kindMismatch(
                generator: generator.manifest.name,
                generatorKind: generator.manifest.kind,
                requestKind: request.kind
            )
        }
        guard let requestObject = try? request.jsonObject() else {
            throw CodeGeneratorError.invalidRequest
        }

        return try run(source: generator.source, cacheKey: generator.id) { context in
            guard let function = Self.topLevelBinding("generate", in: context), function.isObject else {
                throw CodeGeneratorError.missingEntryPoint
            }

            let relay = context.objectForKeyedSubscript("relay")
            let requestValue = JSValue(object: requestObject, in: context)
            let result = function.call(withArguments: [requestValue as Any, relay as Any])

            if let exception = Self.takeException(from: context) {
                throw Self.error(from: exception)
            }

            guard let result, result.isString, let code = result.toString() else {
                throw CodeGeneratorError.invalidResult(Self.describe(result))
            }

            return CodeGenerationResult(code: code, logs: Self.drainLogs(from: context))
        }
    }

    /// Forgets any compiled context and poisoned state for a generator, so an edited script is
    /// recompiled and a previously runaway one is given another chance.
    func invalidate(id: String) {
        poison.clear(id)
        lock.withLock { contexts[id] = nil }
    }

    func invalidateAll() {
        poison.clearAll()
        lock.withLock { contexts.removeAll() }
    }

    // MARK: - Execution

    /// Runs `body` against a prepared context on the worker thread, waiting no longer than the
    /// deadline. `cacheKey` reuses a compiled context across calls; pass `nil` for a throwaway run.
    private func run<T>(
        source: String,
        cacheKey: String?,
        _ body: @escaping (JSContext) throws -> T
    ) throws -> T {
        // Re-running a script already known to hang would leak another thread for no new
        // information, so report the same timeout until its source changes.
        if let cacheKey, poison.isPoisoned(cacheKey, source: source) {
            throw CodeGeneratorError.timedOut
        }
        if poison.isDisabledByRunaways {
            throw CodeGeneratorError.script(message: ScriptLimits.generatorsDisabledByRunawaysMessage, line: nil)
        }

        let semaphore = DispatchSemaphore(value: 0)
        // The worker can outlive the wait, so it must publish through a box rather than write to
        // anything the caller owns.
        let outcome = DeadlineBox<T, CodeGeneratorError>()
        // `body` runs only on the worker; the caller waits for it or abandons the worker.
        nonisolated(unsafe) let body = body

        currentWorker().async { [weak self] in
            guard let self else { semaphore.signal(); return }
            defer { semaphore.signal() }
            do {
                let context = try self.context(for: source, cacheKey: cacheKey)
                outcome.set(.success(try body(context)))
            } catch let error as CodeGeneratorError {
                outcome.set(.failure(error))
            } catch {
                outcome.set(.failure(.script(message: error.localizedDescription, line: nil)))
            }
        }

        guard semaphore.wait(timeout: .now() + timeout) == .success else {
            abandonWorker(poisoning: cacheKey, source: source)
            throw CodeGeneratorError.timedOut
        }

        switch outcome.value {
        case .success(let value): return value
        case .failure(let error): throw error
        case nil: throw CodeGeneratorError.script(message: "Script produced no result", line: nil)
        }
    }

    private func currentWorker() -> DispatchQueue {
        lock.lock()
        defer { lock.unlock() }
        return worker
    }

    /// The worker is still busy and may never come back. Drop it, along with every context it
    /// owns, so the next generation runs on a healthy thread.
    private func abandonWorker(poisoning cacheKey: String?, source: String) {
        if let cacheKey { poison.poison(cacheKey, source: source) }
        poison.recordAbandonedThread()
        lock.withLock {
            worker = Self.makeWorker()
            contexts.removeAll()
        }
    }

    /// A compiled context for `source`, reused when the script has not changed so that typing in
    /// the generator editor does not recompile the prelude on every keystroke.
    ///
    /// Only ever called on the worker thread.
    private func context(for source: String, cacheKey: String?) throws -> JSContext {
        if let cacheKey, let cached = cachedContext(cacheKey, source: source) {
            Self.resetLogs(in: cached)
            return cached
        }

        // Its own virtual machine, so one generator can never observe or corrupt another's heap.
        guard let context = JSCore.makeContext() else {
            throw CodeGeneratorError.script(message: "Could not create a JavaScript context", line: nil)
        }

        // JSContext's default exception handler records the throw on `context.exception`, which is
        // exactly what is wanted here — a custom handler would only have to reimplement it.
        context.evaluateScript(preludeSource)
        if let exception = Self.takeException(from: context) {
            throw CodeGeneratorError.script(
                message: "Internal prelude error: \(Self.error(from: exception).message)",
                line: nil
            )
        }

        context.evaluateScript(source)
        if let exception = Self.takeException(from: context) {
            throw Self.error(from: exception)
        }

        if let cacheKey {
            lock.lock()
            contexts[cacheKey] = CachedContext(context: context, source: source)
            lock.unlock()
        }
        return context
    }

    private func cachedContext(_ id: String, source: String) -> JSContext? {
        lock.lock()
        defer { lock.unlock() }
        guard let cached = contexts[id], cached.source == source else { return nil }
        return cached.context
    }

    // MARK: - Bridging helpers

    /// A name the script declared at its top level, or nil. `var` and `function` declarations
    /// become properties of the global object, but `const`, `let` and `class` ones don't: they
    /// live in the global lexical scope, which a later script in the same context can still read
    /// by name. `typeof` keeps an undeclared name from throwing.
    private static func topLevelBinding(_ name: String, in context: JSContext) -> JSValue? {
        if let value = context.objectForKeyedSubscript(name), !value.isUndefined, !value.isNull {
            return value
        }
        let value = context.evaluateScript("typeof \(name) === 'undefined' ? undefined : \(name)")
        _ = takeException(from: context)
        guard let value, !value.isUndefined, !value.isNull else { return nil }
        return value
    }

    private static func takeException(from context: JSContext) -> JSValue? {
        JSCore.takeException(from: context)
    }

    private static func drainLogs(from context: JSContext) -> [String] {
        guard let logs = context.objectForKeyedSubscript("__relayLogs"),
              let array = logs.toArray() as? [String] else { return [] }
        resetLogs(in: context)
        return array
    }

    private static func resetLogs(in context: JSContext) {
        context.evaluateScript("__relayLogs = [];")
    }

    private static func error(from exception: JSValue) -> CodeGeneratorError {
        let message = exception.objectForKeyedSubscript("message")
            .flatMap { $0.isUndefined ? nil : $0.toString() }
            ?? exception.toString()
            ?? "Unknown error"
        let line = exception.objectForKeyedSubscript("line").flatMap { value -> Int? in
            value.isNumber ? Int(value.toInt32()) : nil
        }
        return .script(message: message, line: line)
    }

    private static func describe(_ value: JSValue?) -> String {
        JSCore.describe(value)
    }
}
