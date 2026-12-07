import Foundation
import JavaScriptCore

/// What one phase of a send's scripts produced.
nonisolated struct ScriptPhaseOutcome: Sendable {
    /// The request after pre-request edits; nil when the scripts didn't change it.
    var request: HTTPRequestModel?
    /// Changes to persisted variables, in the order they were made.
    var variableWrites: [ScriptVariableWrite] = []
    /// `pm.variables` values, carried to the rest of the send.
    var localVariables: [KeyValuePair] = []
    /// `Set-Cookie` values from `sendRequest` responses.
    var cookies: [StoredCookie] = []
    var report = ScriptReport()
    /// The error that stopped the phase. Pre-request failures stop the send.
    var failure: ScriptErrorEntry?
    var cancelled = false
    var skipRequest = false
}

/// The scripts of one send: a JavaScript context shared by both phases and every level, on its own
/// serial queue.
///
/// Every entry into JavaScript is a "slice" on that queue (run a level, fire a timer, deliver a
/// `sendRequest` response). JavaScriptCore runs promise jobs when the outermost call returns, so
/// each slice drains its own microtasks. A level is finished once its function has settled, its
/// async tests have settled, and no timers or requests it started are pending.
///
/// A watchdog enforces the phase's deadline. A slice still running at the deadline, and still the
/// same slice `ScriptLimits.runawayGracePeriod` later, is a synchronous runaway that can't be
/// interrupted (JavaScriptCore's time limit is SPI), so the session abandons its queue (the thread
/// leaks, as with code generators) and the runner's `PoisonRegistry` pauses the script until it's
/// edited and counts the thread.
///
/// State is split by lifetime: `current` (`PhaseState`) is replaced whole when a phase starts, and
/// the rest lives as long as the session. Both are behind `lock`; `context` and `api` are touched
/// only on `queue`. `generation` is bumped whenever a phase ends, so a timer, response or watchdog
/// scheduled for an earlier phase finds it stale and does nothing.
nonisolated final class ScriptSession: @unchecked Sendable {
    struct Configuration: Sendable {
        var request: HTTPRequestModel
        var info: ScriptInfo
        var variables: ScriptVariableState
        var transport: ScriptTransport?
        /// Wall-clock limit per phase, timers and requests included.
        var timeout: TimeInterval
    }

    /// Wraps a level's source in an async function, so `let` and `const` stay in the level and
    /// top-level `await` works. Nothing precedes the source on its line, so line numbers match the
    /// editor.
    static func wrap(_ source: String) -> String {
        "(async function () {" + source + "\n})"
    }

    private let configuration: Configuration
    private let runner: RequestScriptRunner
    private let queue: DispatchQueue

    // Queue only.
    private var context: JSContext?
    private var api: JSValue?

    /// Where the current level is. A level settles once its function and its async tests have; it
    /// finishes once nothing it started (a slice, a timer, a `sendRequest`) is still pending, and
    /// the session moves on from it exactly once.
    private enum LevelProgress {
        /// No level has started in this phase yet.
        case notStarted
        /// The level's function or async tests are still running.
        case running
        /// The level has settled; it finishes when its timers and requests are done.
        case settled
        /// The session has moved past the level.
        case finished
    }

    /// Everything that belongs to one phase, replaced whole when the next phase starts.
    private struct PhaseState {
        var phase: ScriptPhase = .preRequest
        var levels: [ScriptLevelSource] = []
        var levelIndex = 0
        var levelProgress = LevelProgress.notStarted
        /// The first error, which stops a pre-request phase.
        var failure: ScriptErrorEntry?
        var report = ScriptReport()
        /// Resumed exactly once, by whichever of finishing, the deadline or a cancel comes first.
        var continuation: CheckedContinuation<ScriptPhaseOutcome, Never>?
        var deadline: DispatchTime = .now()
        /// Timers and requests the phase's scripts are waiting on.
        var pendingOperations = 0
        var timers: [Int: DispatchWorkItem] = [:]
        var sendTasks: [Int: Task<Void, Never>] = [:]
        var sendCount = 0
        /// `Set-Cookie` values from `sendRequest` responses, taken by the outcome.
        var cookies: [StoredCookie] = []
        var skipRequest = false
        var nextRequest: String?
        /// The request as the pre-request scripts left it, read back before the phase ends.
        var exportedRequest: ScriptRequestData?

        /// The level running now, or the first one before any has started.
        var currentLevel: ScriptLevelSource? {
            levels.indices.contains(levelIndex) ? levels[levelIndex] : levels.first
        }
    }

    // Lock-protected.
    private let lock = NSLock()
    private var current = PhaseState()
    /// Shared by both phases: pre-request writes are visible to post-response scripts.
    private var variables: ScriptVariableState
    /// Bumped whenever a phase ends, times out or is cancelled, so blocks scheduled for it do nothing.
    private var generation = 0
    private var watchdog: DispatchSourceTimer?
    /// Counts slices, so the watchdog can tell whether the one it saw is still running.
    private var sliceSerial = 0
    /// The serial of the slice running now; nil between slices.
    private var runningSlice: Int?
    /// A runaway slice kept the queue, so nothing more runs on it.
    private var abandoned = false
    private var cancelled = false
    private var closed = false
    /// Hints are shown once per send, not once per phase.
    private var shownHints: Set<String> = []

    init(configuration: Configuration, runner: RequestScriptRunner) {
        self.configuration = configuration
        self.runner = runner
        self.variables = configuration.variables
        self.queue = DispatchQueue(label: "co.triplane.relay.request-script.\(UUID().uuidString)", qos: .userInitiated)
    }

    deinit {
        watchdog?.cancel()
    }

    // MARK: - Running a phase

    /// Runs one phase's levels, outermost first. `response` and `sentRequest` (the resolved request
    /// as sent, read-only to scripts) are for the post-response phase; `refreshedVariables` replaces
    /// the variable snapshot after `AppState` has applied the previous phase's writes.
    func run(
        _ phase: ScriptPhase,
        levels: [ScriptLevelSource],
        response: HTTPResponseModel? = nil,
        sentRequest: HTTPRequestModel? = nil,
        refreshedVariables: ScriptVariableState? = nil
    ) async -> ScriptPhaseOutcome {
        guard !levels.isEmpty else {
            return lock.withLock { ScriptPhaseOutcome(localVariables: variables.local) }
        }
        if runner.poison.isDisabledByRunaways {
            let entry = ScriptErrorEntry(
                kind: .unavailable,
                name: "",
                message: ScriptLimits.scriptsDisabledByRunawaysMessage,
                origin: levels[0].origin
            )
            var report = ScriptReport()
            report.errors.append(entry)
            return lock.withLock { ScriptPhaseOutcome(localVariables: variables.local, report: report, failure: entry) }
        }

        let payload = phasePayload(phase: phase, response: response, sentRequest: sentRequest)

        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<ScriptPhaseOutcome, Never>) in
                let generation: Int? = lock.withLock {
                    if cancelled || abandoned || closed {
                        let failure = abandoned ? timeoutEntry(for: levels[0], abandoned: true) : nil
                        continuation.resume(returning: ScriptPhaseOutcome(
                            localVariables: variables.local,
                            report: ScriptReport(errors: failure.map { [$0] } ?? []),
                            failure: failure,
                            cancelled: cancelled
                        ))
                        return nil
                    }
                    self.generation += 1
                    current = PhaseState(
                        phase: phase,
                        levels: levels,
                        continuation: continuation,
                        deadline: .now() + configuration.timeout
                    )
                    if let refreshedVariables { variables = refreshedVariables }
                    return self.generation
                }
                guard let generation else { return }
                armWatchdog(generation: generation)
                queue.async { [self] in beginPhase(generation: generation, payload: payload) }
            }
        } onCancel: {
            cancel()
        }
    }

    /// Stops the phase in progress: pending timers and requests are dropped, and the phase returns
    /// straight away as cancelled.
    func cancel() {
        lock.lock()
        cancelled = true
        generation += 1
        cancelPendingWork()
        let continuation = current.continuation
        current.continuation = nil
        let outcome = makeOutcome(failure: nil)
        stopWatchdog()
        // A slice still running when the deadline (plus grace) passes is a runaway, cancelled or not.
        if let runningSlice, let level = current.currentLevel {
            Self.watchdogQueue.asyncAfter(deadline: current.deadline + ScriptLimits.runawayGracePeriod) { [weak self] in
                self?.abandonIfStillRunning(slice: runningSlice, level: level)
            }
        }
        lock.unlock()
        continuation?.resume(returning: {
            var outcome = outcome
            outcome.cancelled = true
            return outcome
        }())
    }

    /// Releases the context. The session can't run again afterwards.
    func close() {
        let releasesContext: Bool = lock.withLock {
            closed = true
            generation += 1
            cancelPendingWork()
            if runningSlice == nil { stopWatchdog() }
            return !abandoned
        }
        guard releasesContext else { return }
        queue.async { [self] in
            api = nil
            context = nil
        }
    }

    // MARK: - Phase steps (queue)

    private func beginPhase(generation: Int, payload: String) {
        guard isCurrent(generation) else { return }
        if context == nil {
            do throws(ScriptErrorInfo) {
                try makeContext()
            } catch {
                let level = lock.withLock { current.levels.first }
                if let level {
                    record(error: ScriptErrorEntry(name: "Error", message: "Relay couldn't start the script engine: \(error.message)", origin: level.origin))
                }
                finishPhase(generation: generation)
                return
            }
        }
        _ = slice(generation: generation, checksLevel: false) {
            api?.invokeMethod("beginPhase", withArguments: [payload])
        }
        runLevel(0, generation: generation)
    }

    private func runLevel(_ index: Int, generation: Int) {
        guard isCurrent(generation) else { return }
        let level: ScriptLevelSource? = lock.withLock {
            let stop = current.phase == .preRequest && (current.failure != nil || current.skipRequest)
            guard index < current.levels.count, !stop else { return nil }
            current.levelIndex = index
            current.levelProgress = .running
            return current.levels[index]
        }
        guard let level else {
            finishPhase(generation: generation)
            return
        }

        if runner.poison.isPoisoned(level.poisonKey, source: level.source) {
            record(error: ScriptErrorEntry(
                kind: .poisoned,
                name: "",
                message: "This script didn't finish within \(Self.formatSeconds(configuration.timeout)) on its last run, so it's paused until you edit it.",
                origin: level.origin
            ))
            lock.withLock { current.levelProgress = .finished }
            runLevel(index + 1, generation: generation)
            return
        }

        let descriptor = ScriptRequestBridge.json(ScriptLevelDescriptor(
            index: index,
            kind: level.owner.kindLabel.lowercased(),
            ownerId: level.owner.id.uuidString,
            ownerName: level.name,
            url: level.sourceURL,
            source: level.source
        ))

        slice(generation: generation) {
            guard let context, let api else { return }
            do throws(ScriptErrorInfo) {
                let function = try JSCore.evaluate(Self.wrap(level.source), url: level.sourceURL, in: context)
                api.invokeMethod("runLevel", withArguments: [function as Any, descriptor])
            } catch {
                // A syntax error: the level never runs.
                record(error: entry(from: error, level: level))
                lock.withLock { _ = settleLevel(index) }
            }
        }
    }

    /// Marks level `index` settled, returning it, if it's the level running now. Lock held.
    private func settleLevel(_ index: Int) -> ScriptLevelSource? {
        guard index == current.levelIndex, current.levels.indices.contains(index) else { return nil }
        if current.levelProgress == .running { current.levelProgress = .settled }
        return current.levels[index]
    }

    /// Moves to the next level once the current one has finished. Called at the end of every slice.
    private func checkLevelFinished(generation: Int) {
        let index: Int? = lock.withLock {
            guard generation == self.generation, current.continuation != nil, !abandoned,
                  current.levelProgress == .settled, current.pendingOperations == 0, runningSlice == nil else { return nil }
            current.levelProgress = .finished
            return current.levelIndex
        }
        guard let index else { return }
        queue.async { [self] in runLevel(index + 1, generation: generation) }
    }

    private func finishPhase(generation: Int) {
        // Read the request scripts left behind before giving up the queue.
        if lock.withLock({ current.phase == .preRequest && generation == self.generation && !abandoned }), let context {
            let json = api?.invokeMethod("exportRequest", withArguments: [])
            let exception = JSCore.takeException(from: context)
            if let json, json.isString, let data = ScriptRequestBridge.decode(ScriptRequestData.self, from: json.toString()) {
                lock.withLock { current.exportedRequest = data }
            } else if let level = lock.withLock({ current.levels.last }) {
                let message = exception.map { JSCore.errorInfo(from: $0).message } ?? "the request couldn't be read back"
                record(error: ScriptErrorEntry(name: "Error", message: "The script's changes to the request were lost: \(message)", origin: level.origin))
            }
        }

        lock.lock()
        guard generation == self.generation, let continuation = current.continuation else {
            lock.unlock()
            return
        }
        current.continuation = nil
        stopWatchdog()
        cancelPendingWork()
        let outcome = makeOutcome(failure: current.phase == .preRequest ? current.failure : nil)
        lock.unlock()
        continuation.resume(returning: outcome)
    }

    /// Builds the outcome from the current state. Lock held.
    private func makeOutcome(failure: ScriptErrorEntry?) -> ScriptPhaseOutcome {
        var outcome = ScriptPhaseOutcome()
        outcome.variableWrites = variables.writes
        outcome.localVariables = variables.local
        outcome.cookies = current.cookies
        current.cookies = []
        var report = current.report
        report.nextRequest = current.nextRequest
        report.skippedRequest = current.skipRequest
        report.enforceLimits()
        outcome.report = report
        outcome.failure = failure
        outcome.skipRequest = current.skipRequest
        if current.phase == .preRequest, let exportedRequest = current.exportedRequest, let lastLevel = current.levels.last {
            do {
                if let applied = try ScriptRequestBridge.apply(exportedRequest, to: configuration.request) {
                    outcome.request = applied.request
                    for warning in applied.warnings {
                        outcome.report.logs.append(ScriptLogEntry(level: .warn, message: warning, origin: lastLevel.origin))
                    }
                }
            } catch {
                let entry = ScriptErrorEntry(name: "TypeError", message: error.message, origin: lastLevel.origin)
                outcome.report.errors.append(entry)
                outcome.failure = outcome.failure ?? entry
            }
        }
        return outcome
    }

    // MARK: - Slices

    /// Runs `body` as one entry into JavaScript. Returns false when the phase is no longer current.
    @discardableResult
    private func slice(generation: Int, checksLevel: Bool = true, _ body: () -> Void) -> Bool {
        let proceed: Bool = lock.withLock {
            guard generation == self.generation, current.continuation != nil, !abandoned, !closed else { return false }
            sliceSerial += 1
            runningSlice = sliceSerial
            return true
        }
        guard proceed else { return false }

        body()

        let stillValid: Bool = lock.withLock {
            runningSlice = nil
            return !abandoned
        }
        guard stillValid else { return false }
        if let context, let exception = JSCore.takeException(from: context),
           let level = lock.withLock({ current.currentLevel }) {
            record(error: entry(from: JSCore.errorInfo(from: exception), level: level))
        }
        if checksLevel { checkLevelFinished(generation: generation) }
        return true
    }

    private func isCurrent(_ generation: Int) -> Bool {
        lock.withLock { generation == self.generation && current.continuation != nil && !abandoned && !closed }
    }

    // MARK: - Watchdog

    /// Where every session's deadlines and runaway checks run: a serial queue of its own at the
    /// scripts' QoS. A watchdog below the work it polices can be starved by it on a busy machine,
    /// and so can one on a global queue, whose pool starts only about one thread per core: with
    /// that many busy at once (on a 3-core CI runner, a few scripts and tests are enough) it fired
    /// seconds late or not at all. A queue made with a label gets a thread even then. Its blocks
    /// only take the lock and resume a continuation, so one queue serves every session.
    private static let watchdogQueue = DispatchQueue(label: "co.triplane.relay.request-script.watchdog", qos: .userInitiated)

    private func armWatchdog(generation: Int) {
        let timer = DispatchSource.makeTimerSource(queue: Self.watchdogQueue)
        timer.schedule(deadline: lock.withLock { current.deadline })
        timer.setEventHandler { [weak self] in self?.deadlinePassed(generation: generation) }
        lock.withLock {
            watchdog?.cancel()
            watchdog = timer
        }
        timer.resume()
    }

    /// Lock held.
    private func stopWatchdog() {
        watchdog?.cancel()
        watchdog = nil
    }

    private func deadlinePassed(generation: Int) {
        lock.lock()
        guard generation == self.generation else {
            lock.unlock()
            return
        }
        let level = current.currentLevel
        let runningSlice = self.runningSlice
        // Later blocks for this phase are stale from here on.
        self.generation += 1
        cancelPendingWork()
        watchdog = nil
        guard let continuation = current.continuation else {
            lock.unlock()
            return
        }
        current.continuation = nil
        var failure: ScriptErrorEntry?
        if let level {
            let entry = timeoutEntry(for: level, abandoned: false)
            current.report.errors.append(entry)
            current.failure = current.failure ?? entry
            failure = entry
        }
        let outcome = makeOutcome(failure: current.phase == .preRequest ? (current.failure ?? failure) : nil)
        lock.unlock()
        continuation.resume(returning: outcome)

        // A slice still running might just be slow (a big JSON.parse at the deadline). If it's
        // still the same slice after a grace period it's a runaway: abandon the queue and pause
        // the script until it's edited.
        if let runningSlice, let level {
            Self.watchdogQueue.asyncAfter(deadline: .now() + ScriptLimits.runawayGracePeriod) { [weak self] in
                self?.abandonIfStillRunning(slice: runningSlice, level: level)
            }
        }
    }

    private func abandonIfStillRunning(slice: Int, level: ScriptLevelSource) {
        let runaway: Bool = lock.withLock {
            guard runningSlice == slice, !abandoned else { return false }
            abandoned = true
            return true
        }
        guard runaway else { return }
        runner.poison.poison(level.poisonKey, source: level.source)
        runner.poison.recordAbandonedThread()
    }

    private func timeoutEntry(for level: ScriptLevelSource, abandoned: Bool) -> ScriptErrorEntry {
        let limit = Self.formatSeconds(configuration.timeout)
        let message = abandoned
            ? "The script didn't finish within \(limit) and is still running. Restart Relay to stop it."
            : "The script didn't finish within \(limit)."
        return ScriptErrorEntry(kind: .timeout, name: "", message: message, origin: level.origin)
    }

    private static func formatSeconds(_ seconds: TimeInterval) -> String {
        seconds == seconds.rounded() ? "\(Int(seconds)) s" : String(format: "%.1f s", seconds)
    }

    /// Drops pending timers and requests. Lock held.
    private func cancelPendingWork() {
        current.timers.values.forEach { $0.cancel() }
        current.timers.removeAll()
        current.sendTasks.values.forEach { $0.cancel() }
        current.sendTasks.removeAll()
        current.pendingOperations = 0
    }

    // MARK: - Recording

    private func record(error entry: ScriptErrorEntry) {
        lock.withLock {
            current.report.errors.append(entry)
            if current.failure == nil { current.failure = entry }
        }
    }

    private func entry(from error: ScriptErrorInfo, level: ScriptLevelSource) -> ScriptErrorEntry {
        let (origin, line, column) = locate(url: error.sourceURL, line: error.line, column: error.column, stack: error.stack, fallback: level)
        return ScriptErrorEntry(name: error.name, message: ScriptReport.clamp(error.message), origin: origin, line: line, column: column)
    }

    /// The level and line a frame belongs to: the reported URL if it's a level's, otherwise the first
    /// level frame in the stack (for errors thrown inside a library), otherwise the current level.
    private func locate(url: String?, line: Int?, column: Int?, stack: String?, fallback: ScriptLevelSource) -> (ScriptOrigin, Int?, Int?) {
        let levels = lock.withLock { current.levels }
        if let url, let level = levels.first(where: { $0.sourceURL == url }) {
            return (level.origin, line, column)
        }
        if let stack, let frame = Self.firstScriptFrame(in: stack),
           let level = levels.first(where: { $0.sourceURL == frame.url }) {
            return (level.origin, frame.line, frame.column)
        }
        return (fallback.origin, nil, nil)
    }

    static func firstScriptFrame(in stack: String) -> (url: String, line: Int, column: Int)? {
        for frame in stack.split(separator: "\n") {
            guard let range = frame.range(of: "relay-script://") else { continue }
            let location = frame[range.lowerBound...]
            let parts = location.split(separator: ":")
            // relay-script, //…/phase.js, line, column
            guard parts.count >= 4, let line = Int(parts[parts.count - 2]), let column = Int(parts[parts.count - 1]) else { continue }
            let url = parts.dropLast(2).joined(separator: ":")
            return (url, line, column)
        }
        return nil
    }

    private func origin(forURL url: String?) -> ScriptOrigin? {
        lock.withLock {
            if let url, let level = current.levels.first(where: { $0.sourceURL == url }) { return level.origin }
            return current.currentLevel?.origin
        }
    }

    // MARK: - Context

    private struct ContextError: Error {
        let message: String
    }

    private func makeContext() throws(ScriptErrorInfo) {
        guard let context = JSCore.makeContext() else {
            throw ScriptErrorInfo(name: "Error", message: "Couldn't create a JavaScript context.")
        }
        let host = JSValue(newObjectIn: context)!
        installHost(on: host)
        let factory = try JSCore.evaluate(
            "(function (host) {\n" + runner.libraries.preludeSource() + "\n;return internal;\n})",
            url: "relay-internal://prelude.js",
            in: context
        )
        guard let factory, let api = factory.call(withArguments: [host]), api.isObject else {
            if let exception = JSCore.takeException(from: context) {
                throw JSCore.errorInfo(from: exception)
            }
            throw ScriptErrorInfo(name: "Error", message: "The script prelude didn't load.")
        }
        if let exception = JSCore.takeException(from: context) {
            throw JSCore.errorInfo(from: exception)
        }
        self.context = context
        self.api = api
    }

    private func phasePayload(phase: ScriptPhase, response: HTTPResponseModel?, sentRequest: HTTPRequestModel?) -> String {
        struct Payload: Encodable {
            var phase: String
            var eventName: String
            var request: ScriptRequestData
            var requestReadOnly: Bool
            var response: ScriptResponseData?
            var info: ScriptInfo
            var environmentName: String?
            var moduleNames: [String]
        }
        let request = sentRequest ?? configuration.request
        return ScriptRequestBridge.json(Payload(
            phase: phase.rawValue,
            eventName: phase.postmanEventName,
            request: ScriptRequestBridge.data(from: request),
            requestReadOnly: phase == .postResponse,
            response: response.map(ScriptRequestBridge.data(from:)),
            info: configuration.info,
            environmentName: configuration.variables.environmentName,
            moduleNames: ScriptLibraryLoader.moduleNames
        ))
    }

    // MARK: - Host functions

    /// The functions the prelude captures as `host`. They run on the session queue during a slice,
    /// capture the session weakly and never hold a `JSValue`, so the context can be released.
    private func installHost(on host: JSValue) {
        let variable: @convention(block) (String, String, JSValue, JSValue) -> JSValue = { [weak self] op, scope, key, value in
            let context = JSContext.current()!
            guard let self else { return JSValue(undefinedIn: context) }
            return self.hostVariable(op: op, scope: scope, key: key.isUndefined || key.isNull ? "" : key.toString(), value: value, in: context)
        }
        host.setObject(variable, forKeyedSubscript: "variable" as NSString)

        let replaceIn: @convention(block) (String) -> String = { [weak self] text in
            self?.lock.withLock { self?.variables.replaceIn(text) } ?? text
        }
        host.setObject(replaceIn, forKeyedSubscript: "replaceIn" as NSString)

        let report: @convention(block) (String, String) -> Void = { [weak self] kind, json in
            self?.hostReport(kind: kind, json: json)
        }
        host.setObject(report, forKeyedSubscript: "report" as NSString)

        let setTimer: @convention(block) (Int, Double, Bool) -> Void = { [weak self] id, milliseconds, repeats in
            self?.hostSetTimer(id: id, milliseconds: milliseconds, repeats: repeats)
        }
        host.setObject(setTimer, forKeyedSubscript: "setTimer" as NSString)

        let clearTimer: @convention(block) (Int) -> Void = { [weak self] id in
            self?.hostClearTimer(id: id)
        }
        host.setObject(clearTimer, forKeyedSubscript: "clearTimer" as NSString)

        let sendRequest: @convention(block) (Int, String) -> String = { [weak self] id, json in
            self?.hostSendRequest(id: id, json: json) ?? "The script session has ended."
        }
        host.setObject(sendRequest, forKeyedSubscript: "sendRequest" as NSString)

        let levelSettled: @convention(block) (Int, JSValue) -> Void = { [weak self] index, error in
            self?.hostLevelSettled(index: index, errorJSON: error.isString ? error.toString() : nil)
        }
        host.setObject(levelSettled, forKeyedSubscript: "levelSettled" as NSString)

        let loadLibrary: @convention(block) (String) -> JSValue = { [weak self] name in
            let context = JSContext.current()!
            guard let self else { return JSValue(undefinedIn: context) }
            return self.hostLoadLibrary(name, in: context)
        }
        host.setObject(loadLibrary, forKeyedSubscript: "loadLibrary" as NSString)

        // The prelude refuses more than 65,536 bytes, as the Web Crypto spec does, and throws
        // when it gets back fewer bytes than it asked for, so a failure never fills zeros.
        let randomBytes: @convention(block) (Int) -> [UInt8] = { count in
            guard count >= 0, count <= 65_536 else { return [] }
            var bytes = [UInt8](repeating: 0, count: count)
            guard SecRandomCopyBytes(kSecRandomDefault, count, &bytes) == errSecSuccess else { return [] }
            return bytes
        }
        host.setObject(randomBytes, forKeyedSubscript: "randomBytes" as NSString)

        let uuid: @convention(block) () -> String = { UUID().uuidString.lowercased() }
        host.setObject(uuid, forKeyedSubscript: "uuid" as NSString)

        let skipRequest: @convention(block) () -> Bool = { [weak self] in
            guard let self else { return false }
            return self.lock.withLock {
                guard self.current.phase == .preRequest else { return false }
                self.current.skipRequest = true
                return true
            }
        }
        host.setObject(skipRequest, forKeyedSubscript: "skipRequest" as NSString)

        let setNextRequest: @convention(block) (JSValue) -> Void = { [weak self] value in
            let text = value.isNull || value.isUndefined ? nil : value.toString()
            self?.lock.withLock { self?.current.nextRequest = text }
        }
        host.setObject(setNextRequest, forKeyedSubscript: "setNextRequest" as NSString)

        let hint: @convention(block) (String, String) -> Void = { [weak self] key, message in
            self?.hostHint(key: key, message: message)
        }
        host.setObject(hint, forKeyedSubscript: "hint" as NSString)
    }

    private func hostVariable(op: String, scope scopeName: String, key: String, value: JSValue, in context: JSContext) -> JSValue {
        guard let scope = ScriptVariableScope(rawValue: scopeName) else { return JSValue(undefinedIn: context) }
        // The prelude has already turned objects into JSON with its own `JSON.stringify`, which a
        // script can't replace; what's left (numbers, booleans, functions) is stored as text.
        let stringValue: String = value.isUndefined || value.isNull ? "" : value.toString()

        var warning: String?
        let result: JSValue = lock.withLock {
            switch op {
            case "get":
                if let found = variables.get(key, in: scope).value { return JSValue(object: found, in: context) }
                return JSValue(undefinedIn: context)
            case "has":
                return JSValue(bool: variables.get(key, in: scope) != .missing, in: context)
            case "set":
                warning = variables.set(key, stringValue, in: scope)
                return JSValue(undefinedIn: context)
            case "unset":
                warning = variables.unset(key, in: scope)
                return JSValue(undefinedIn: context)
            case "clear":
                warning = variables.clear(scope)
                return JSValue(undefinedIn: context)
            case "toObject":
                return JSValue(object: ScriptRequestBridge.json(variables.toObject(scope)), in: context)
            case "name":
                return variables.environmentName.map { JSValue(object: $0, in: context) } ?? JSValue(undefinedIn: context)
            case "available":
                return JSValue(bool: variables.isAvailable(scope), in: context)
            default:
                return JSValue(undefinedIn: context)
            }
        }
        if let warning, let origin = origin(forURL: nil) {
            appendLog(ScriptLogEntry(level: .warn, message: warning, origin: origin, line: nil))
        }
        return result
    }

    private func hostReport(kind: String, json: String) {
        guard let object = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any] else { return }
        let url = object["url"] as? String
        let line = (object["line"] as? NSNumber)?.intValue
        guard let origin = origin(forURL: url) else { return }
        switch kind {
        case "test":
            let result = ScriptTestResult(
                kind: (object["kind"] as? String) == "assertion" ? .assertion : .test,
                name: ScriptReport.clamp(object["name"] as? String ?? ""),
                status: ScriptTestResult.Status(rawValue: object["status"] as? String ?? "") ?? .failed,
                message: (object["message"] as? String).map(ScriptReport.clamp),
                duration: (object["duration"] as? NSNumber).map { $0.doubleValue / 1000 },
                origin: origin,
                line: line
            )
            lock.withLock {
                if current.report.tests.count < ScriptReport.maximumTests {
                    current.report.tests.append(result)
                } else {
                    current.report.appendNotice("Results were truncated to \(ScriptReport.maximumTests) tests.")
                }
            }
        case "log":
            appendLog(ScriptLogEntry(
                level: ScriptLogEntry.Level(rawValue: object["level"] as? String ?? "") ?? .log,
                message: ScriptReport.clamp(object["message"] as? String ?? ""),
                origin: origin,
                line: line
            ))
        case "error":
            let level = lock.withLock { current.levels.first { $0.origin == origin } ?? current.levels.first }
            guard let level else { return }
            let info = ScriptErrorInfo(
                name: object["name"] as? String ?? "Error",
                message: object["message"] as? String ?? "",
                line: line,
                column: (object["column"] as? NSNumber)?.intValue,
                sourceURL: url,
                stack: object["stack"] as? String
            )
            record(error: entry(from: info, level: level))
        default:
            break
        }
    }

    private func appendLog(_ entry: ScriptLogEntry) {
        lock.withLock {
            if current.report.logs.count < ScriptReport.maximumLogEntries {
                current.report.logs.append(entry)
            } else {
                current.report.appendNotice("Console output was truncated to \(ScriptReport.maximumLogEntries) lines.")
            }
        }
    }

    private func hostHint(key: String, message: String) {
        let show = lock.withLock { shownHints.insert(key).inserted }
        if show, let origin = origin(forURL: nil) {
            appendLog(ScriptLogEntry(level: .info, message: message, origin: origin))
        }
    }

    private func hostLevelSettled(index: Int, errorJSON: String?) {
        let level = lock.withLock { settleLevel(index) }
        guard let level, let errorJSON,
              let object = (try? JSONSerialization.jsonObject(with: Data(errorJSON.utf8))) as? [String: Any] else { return }
        let info = ScriptErrorInfo(
            name: object["name"] as? String ?? "Error",
            message: object["message"] as? String ?? "",
            line: (object["line"] as? NSNumber)?.intValue,
            column: (object["column"] as? NSNumber)?.intValue,
            sourceURL: object["url"] as? String,
            stack: object["stack"] as? String
        )
        record(error: entry(from: info, level: level))
    }

    private func hostLoadLibrary(_ name: String, in context: JSContext) -> JSValue {
        guard let source = runner.libraries.source(forModule: name) else {
            context.exception = JSValue(newErrorFromMessage: "Module '\(name)' isn't available in Relay scripts. Available: \(ScriptLibraryLoader.moduleNames.joined(separator: ", ")).", in: context)
            return JSValue(undefinedIn: context)
        }
        let wrapper = "(function (module, exports, define, window, self, global, process, Buffer, setImmediate) {\n" + source + "\n;return module.exports;\n})"
        guard let url = URL(string: "relay-lib://\(name).js"),
              let function = context.evaluateScript(wrapper, withSourceURL: url), context.exception == nil else {
            return JSValue(undefinedIn: context)
        }
        let module = JSValue(newObjectIn: context)!
        let exports = JSValue(newObjectIn: context)!
        module.setObject(exports, forKeyedSubscript: "exports" as NSString)
        let global = context.globalObject!
        let undefined = JSValue(undefinedIn: context)!
        return function.call(withArguments: [module, exports, undefined, global, global, global, undefined, undefined, undefined]) ?? undefined
    }

    private func hostSetTimer(id: Int, milliseconds: Double, repeats: Bool) {
        let delay = max(0, milliseconds.isFinite ? milliseconds : 0) / 1000
        lock.withLock {
            guard current.continuation != nil, !abandoned else { return }
            current.pendingOperations += 1
            scheduleLocked(timer: id, delay: delay, repeats: repeats, generation: generation)
        }
    }

    /// Registers and schedules a timer. Lock held, so a cancel can't slip in between.
    private func scheduleLocked(timer id: Int, delay: TimeInterval, repeats: Bool, generation: Int) {
        let item = DispatchWorkItem { [weak self] in
            self?.fire(timer: id, delay: delay, repeats: repeats, generation: generation)
        }
        current.timers[id] = item
        queue.asyncAfter(deadline: .now() + delay, execute: item)
    }

    private func fire(timer id: Int, delay: TimeInterval, repeats: Bool, generation: Int) {
        let live: Bool = lock.withLock {
            guard generation == self.generation, current.timers[id] != nil else { return false }
            if !repeats {
                current.timers[id] = nil
                current.pendingOperations -= 1
            }
            return true
        }
        guard live else { return }
        slice(generation: generation) {
            api?.invokeMethod("fireTimer", withArguments: [id])
        }
        if repeats {
            lock.withLock {
                // Intervals never fire faster than every millisecond, so they can't starve the queue.
                guard current.timers[id] != nil, generation == self.generation else { return }
                scheduleLocked(timer: id, delay: max(delay, 0.001), repeats: true, generation: generation)
            }
        }
    }

    private func hostClearTimer(id: Int) {
        lock.withLock {
            if let item = current.timers.removeValue(forKey: id) {
                item.cancel()
                current.pendingOperations -= 1
            }
        }
    }

    /// Starts a `sendRequest`, returning an error message, or an empty string when it's on its way.
    private func hostSendRequest(id: Int, json: String) -> String {
        guard let transport = configuration.transport else {
            return "pm.sendRequest isn't available here."
        }
        guard let data = ScriptRequestBridge.decode(ScriptRequestData.self, from: json) else {
            return "pm.sendRequest needs a URL string or a request object."
        }
        guard !data.url.trimmingCharacters(in: .whitespaces).isEmpty else {
            return "pm.sendRequest needs a URL."
        }
        let request: HTTPRequestModel
        do {
            request = try ScriptRequestBridge.request(from: data, workspaceId: configuration.request.workspaceId)
        } catch {
            return error.message
        }
        return lock.withLock {
            guard current.continuation != nil, !abandoned else { return "The script session has ended." }
            guard current.sendCount < ScriptLimits.maximumSendsPerPhase else {
                return "A script can send at most \(ScriptLimits.maximumSendsPerPhase) requests per phase."
            }
            current.sendCount += 1
            current.pendingOperations += 1
            let generation = self.generation
            // Registered in the same critical section, so a cancel either sees it or prevents it.
            current.sendTasks[id] = Task.detached { [weak self] in
                let result = await transport(request)
                self?.completeSend(id: id, result: result, generation: generation)
            }
            return ""
        }
    }

    private func completeSend(id: Int, result: NetworkService.SendOutcome, generation: Int) {
        queue.async { [self] in
            let live: Bool = lock.withLock {
                guard generation == self.generation, current.sendTasks.removeValue(forKey: id) != nil else { return false }
                current.pendingOperations -= 1
                current.cookies.append(contentsOf: result.setCookies)
                return true
            }
            guard live else { return }
            let response = result.response
            let error: Any = result.failure.map { $0.message.isEmpty ? "The request failed." : $0.message } ?? NSNull()
            let json = ScriptRequestBridge.json(ScriptRequestBridge.data(from: response))
            slice(generation: generation) {
                api?.invokeMethod("resolveSend", withArguments: [id, error, json])
            }
        }
    }
}
