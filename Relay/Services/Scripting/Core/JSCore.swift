import Foundation
import JavaScriptCore

/// An exception thrown in JavaScript, with what's needed to point at the line that threw it.
nonisolated struct ScriptErrorInfo: Error, Hashable, Sendable {
    var name: String
    var message: String
    var line: Int?
    var column: Int?
    var sourceURL: String?
    var stack: String?
}

/// JavaScriptCore helpers shared by the code generator runtime and request scripts.
nonisolated enum JSCore {
    /// A context with its own virtual machine, so scripts can't observe or corrupt each other's heap.
    static func makeContext() -> JSContext? {
        JSContext(virtualMachine: JSVirtualMachine())
    }

    /// Takes and clears the context's pending exception.
    static func takeException(from context: JSContext) -> JSValue? {
        guard let exception = context.exception else { return nil }
        context.exception = nil
        return exception
    }

    /// Evaluates `source`, throwing what it throws.
    @discardableResult
    static func evaluate(_ source: String, url: String? = nil, in context: JSContext) throws(ScriptErrorInfo) -> JSValue? {
        let result: JSValue?
        if let url, let sourceURL = URL(string: url) {
            result = context.evaluateScript(source, withSourceURL: sourceURL)
        } else {
            result = context.evaluateScript(source)
        }
        if let exception = takeException(from: context) {
            throw errorInfo(from: exception)
        }
        return result
    }

    /// Checks `source`'s syntax without running any of it. Nil when it's valid.
    static func syntaxError(in source: String, context: JSContext) -> ScriptErrorInfo? {
        var exception: JSValueRef?
        let script = JSStringCreateWithCFString(source as NSString)
        defer { JSStringRelease(script) }
        let valid = JSCheckScriptSyntax(context.jsGlobalContextRef, script, nil, 1, &exception)
        guard !valid, let exception else { return nil }
        guard let value = JSValue(jsValueRef: exception, in: context) else {
            return ScriptErrorInfo(name: "SyntaxError", message: "The script has a syntax error.")
        }
        return errorInfo(from: value)
    }

    static func errorInfo(from exception: JSValue) -> ScriptErrorInfo {
        func string(_ key: String) -> String? {
            guard let value = exception.objectForKeyedSubscript(key), !value.isUndefined, !value.isNull else { return nil }
            return value.toString()
        }
        func int(_ key: String) -> Int? {
            guard let value = exception.objectForKeyedSubscript(key), value.isNumber else { return nil }
            return Int(value.toInt32())
        }
        let isObject = exception.isObject
        return ScriptErrorInfo(
            name: (isObject ? string("name") : nil) ?? "Error",
            message: (isObject ? string("message") : nil) ?? exception.toString() ?? "Unknown error",
            line: isObject ? int("line") : nil,
            column: isObject ? int("column") : nil,
            sourceURL: isObject ? string("sourceURL") : nil,
            stack: isObject ? string("stack") : nil
        )
    }

    static func describe(_ value: JSValue?) -> String {
        guard let value else { return "nothing" }
        if value.isUndefined { return "undefined" }
        if value.isNull { return "null" }
        if value.isBoolean { return "a boolean" }
        if value.isNumber { return "a number" }
        if value.isArray { return "an array" }
        if value.isObject { return "an object" }
        return "a non-string value"
    }
}

/// What an engine remembers about runaway scripts, which can't be interrupted (JavaScriptCore's time
/// limit is SPI), so each one leaves its thread spinning: the scripts that hung, so they aren't run
/// again until edited, and how many threads have been abandoned, so the engine stops running scripts
/// once too many are.
///
/// A poisoned script is keyed by the caller's key (a level's owner and phase, a generator's id) and
/// the SHA-256 of the source that hung, the digest `ScriptApprovals` uses; `hashValue` is randomised
/// per process. Poisoning only stops the same source being retried: every edit that still loops has
/// a new digest and runs (and is abandoned) again, which is what the cap is for.
nonisolated final class PoisonRegistry: @unchecked Sendable {
    private let lock = NSLock()
    private var poisoned: [String: String] = [:]
    private var abandonedThreads = 0

    func isPoisoned(_ key: String, source: String) -> Bool {
        let digest = ScriptApprovals.digest(source)
        return lock.withLock { poisoned[key] == digest }
    }

    func poison(_ key: String, source: String) {
        let digest = ScriptApprovals.digest(source)
        lock.withLock { poisoned[key] = digest }
    }

    func clear(_ key: String) {
        lock.withLock { poisoned[key] = nil }
    }

    func clearAll() {
        lock.withLock { poisoned.removeAll() }
    }

    /// Whether so many runaway threads have been abandoned that scripts are refused until relaunch.
    var isDisabledByRunaways: Bool {
        lock.withLock { abandonedThreads >= ScriptLimits.maximumAbandonedSessions }
    }

    func recordAbandonedThread() {
        lock.withLock { abandonedThreads += 1 }
    }

    /// Forgets every poisoned script and abandoned thread, so scripts run again without a relaunch:
    /// the Developer menu's Reset Runaway Script Limit. Threads already abandoned keep running
    /// until they end.
    func reset() {
        lock.withLock {
            poisoned.removeAll()
            abandonedThreads = 0
        }
    }
}

/// A box a worker thread publishes its result through, since it can outlive the caller's wait.
nonisolated final class DeadlineBox<T, Failure: Error>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Result<T, Failure>?

    var value: Result<T, Failure>? {
        lock.withLock { stored }
    }

    func set(_ result: Result<T, Failure>) {
        lock.withLock { stored = result }
    }
}
