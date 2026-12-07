import Foundation
import Testing
@testable import Relay

/// The engine: promise jobs, levels, errors with line numbers, timeouts and isolation.
struct RequestScriptRuntimeTests {
    @Test func promiseJobsRunBeforeControlReturnsToSwift() async {
        let outcome = await ScriptTestSupport.runPre("""
        Promise.resolve().then(() => console.log('microtask'));
        await null;
        console.log('after await');
        """)

        #expect(outcome.logMessages == ["microtask", "after await"])
        #expect(outcome.failure == nil)
    }

    @Test func consoleCapturesLevelsAndLines() async {
        let outcome = await ScriptTestSupport.runPost("""
        console.log('one', 2, {a: 1});
        console.warn('careful');
        """)

        #expect(outcome.report.logs.map(\.message) == [#"one 2 {"a":1}"#, "careful"])
        #expect(outcome.report.logs.map(\.level) == [.log, .warn])
        #expect(outcome.report.logs.map(\.line) == [1, 2])
    }

    @Test func runtimeErrorsReportTheirLine() async {
        let outcome = await ScriptTestSupport.runPre("""
        const a = 1;
        null.x;
        """)

        let error = outcome.failure
        #expect(error?.line == 2)
        #expect(error?.name == "TypeError")
        #expect(error?.origin.phase == .preRequest)
    }

    @Test func syntaxErrorsReportTheirLine() async {
        let outcome = await ScriptTestSupport.runPre("""
        let x = 1;
        let = = 2;
        """)

        #expect(outcome.failure?.line == 2)
        #expect(outcome.failure?.name == "SyntaxError")
    }

    @Test func levelsRunInOrderWithTheirOwnScope() async {
        let session = ScriptTestSupport.session()
        defer { session.close() }
        let collection = ScriptTestSupport.level("const x = 'collection'; console.log(x);", phase: .preRequest, owner: .collection(ScriptTestSupport.collectionId), name: "API")
        let request = ScriptTestSupport.level("const x = 'request'; console.log(x);", phase: .preRequest)

        let outcome = await session.run(.preRequest, levels: [collection, request])

        #expect(outcome.logMessages == ["collection", "request"])
        #expect(outcome.report.logs.map(\.origin.owner) == [.collection(ScriptTestSupport.collectionId), request.owner])
        #expect(outcome.failure == nil)
    }

    @Test func preRequestErrorStopsLaterLevels() async {
        let session = ScriptTestSupport.session()
        defer { session.close() }
        let outcome = await session.run(.preRequest, levels: [
            ScriptTestSupport.level("throw new Error('nope')", phase: .preRequest, owner: .collection(ScriptTestSupport.collectionId)),
            ScriptTestSupport.level("console.log('not reached')", phase: .preRequest)
        ])

        #expect(outcome.failure?.message == "nope")
        #expect(outcome.logMessages.isEmpty)
    }

    @Test func postResponseErrorStillRunsLaterLevels() async {
        let session = ScriptTestSupport.session()
        defer { session.close() }
        let outcome = await session.run(.postResponse, levels: [
            ScriptTestSupport.level("throw new Error('nope')", phase: .postResponse, owner: .collection(ScriptTestSupport.collectionId)),
            ScriptTestSupport.level("console.log('reached')", phase: .postResponse)
        ], response: ScriptTestSupport.response())

        #expect(outcome.failure == nil)
        #expect(outcome.report.errors.map(\.message) == ["nope"])
        #expect(outcome.logMessages == ["reached"])
    }

    @Test func globalsDontLeakBetweenSessions() async {
        _ = await ScriptTestSupport.runPre("globalThis.leaked = 1; Array.prototype.evil = 1;")
        let outcome = await ScriptTestSupport.runPre("console.log(typeof leaked, typeof [].evil);")

        #expect(outcome.logMessages == ["undefined undefined"])
    }

    @Test func hostObjectIsNotReachable() async {
        let outcome = await ScriptTestSupport.runPre("""
        console.log(typeof __relayHost, typeof host, typeof internal, typeof fetch, typeof XMLHttpRequest, typeof process);
        """)

        #expect(outcome.logMessages == ["undefined undefined undefined undefined undefined undefined"])
    }

    @Test func requireOfAnUnknownModuleThrows() async {
        let outcome = await ScriptTestSupport.runPre("require('fs')")

        #expect(outcome.failure?.message.contains("Module 'fs' isn't available") == true)
    }

    @Test func timersRunAndTheLevelWaitsForThem() async {
        let outcome = await ScriptTestSupport.runPre("""
        setTimeout(() => console.log('second'), 20);
        setTimeout(() => console.log('first'), 5);
        const id = setTimeout(() => console.log('never'), 10);
        clearTimeout(id);
        let ticks = 0;
        const interval = setInterval(() => { ticks++; if (ticks === 3) { clearInterval(interval); console.log('ticks', ticks); } }, 1);
        """)

        #expect(outcome.logMessages.sorted() == ["first", "second", "ticks 3"])
        #expect(outcome.logMessages.firstIndex(of: "first")! < outcome.logMessages.firstIndex(of: "second")!)
    }

    @Test func asyncTimeoutCancelsPendingTimers() async {
        let outcome = await ScriptTestSupport.runPre("setTimeout(() => console.log('late'), 5000);", timeout: 0.3)

        #expect(outcome.failure?.kind == .timeout)
        #expect(outcome.logMessages.isEmpty)
    }

    // A phase that never returned would otherwise hang the run.
    @Test(.timeLimit(.minutes(1))) func runawayScriptIsAbandonedAndPausedUntilEdited() async {
        let runner = RequestScriptRunner()
        // Well past the deadline plus the grace period, so it's still taken for a runaway when the
        // watchdog runs late under load, but finite.
        let spin: TimeInterval = 6
        let level = ScriptTestSupport.level(ScriptTestSupport.busyWait(seconds: spin), phase: .preRequest)

        let first = runner.makeSession(configuration(timeout: 0.3))
        let outcome = await first.run(.preRequest, levels: [level])
        #expect(outcome.failure?.kind == .timeout)
        // The runaway is confirmed after a grace period, in case the slice was only slow. The
        // watchdog schedules that check only after returning the phase, and it poisons only the
        // slice still running, so a poisoned script also shows the phase returned at the deadline
        // rather than when the loop ended. (Timing the await instead measures how soon this task
        // resumes, which on a busy 3-core runner was seconds after the loop ended.)
        let poison = runner.poison
        #expect(await ScriptTestSupport.eventually { poison.isPoisoned(level.poisonKey, source: level.source) })
        #expect(!poison.isDisabledByRunaways)

        let second = runner.makeSession(configuration(timeout: 0.3))
        let paused = await second.run(.preRequest, levels: [level])
        #expect(paused.failure?.kind == .poisoned)

        let edited = ScriptTestSupport.level("console.log('fixed')", phase: .preRequest)
        let third = runner.makeSession(configuration(timeout: 0.3))
        let fixed = await third.run(.preRequest, levels: [edited])
        #expect(fixed.failure == nil)
        #expect(fixed.logMessages == ["fixed"])
    }

    @Test func scriptsAreRefusedOnceTooManyThreadsAreAbandoned() async {
        let runner = RequestScriptRunner()
        for _ in 0..<ScriptLimits.maximumAbandonedSessions { runner.poison.recordAbandonedThread() }

        let session = runner.makeSession(configuration(timeout: 5))
        defer { session.close() }
        let outcome = await session.run(.preRequest, levels: [ScriptTestSupport.level("console.log('ran')", phase: .preRequest)])

        #expect(outcome.failure?.kind == .unavailable)
        #expect(outcome.failure?.message == ScriptLimits.scriptsDisabledByRunawaysMessage)
        #expect(outcome.logMessages.isEmpty)
    }

    @Test func poisonIsKeyedByTheSourcesDigest() {
        let registry = PoisonRegistry()
        registry.poison("request/1/preRequest", source: "while (true) {}")

        #expect(registry.isPoisoned("request/1/preRequest", source: "while (true) {}"))
        #expect(!registry.isPoisoned("request/1/preRequest", source: "while (true) {} "))
        #expect(!registry.isPoisoned("request/2/preRequest", source: "while (true) {}"))

        registry.clear("request/1/preRequest")
        #expect(!registry.isPoisoned("request/1/preRequest", source: "while (true) {}"))
    }

    @Test func abandonedThreadsDisableTheEngineAtTheCap() {
        let registry = PoisonRegistry()
        for _ in 1..<ScriptLimits.maximumAbandonedSessions { registry.recordAbandonedThread() }
        #expect(!registry.isDisabledByRunaways)
        registry.recordAbandonedThread()
        #expect(registry.isDisabledByRunaways)
    }

    /// Scripts share the global object with the runtime, so the runtime keeps its own copies of
    /// the built-ins it uses: a level that replaces them can't break logging, tests, variables,
    /// `sendRequest` or reading the request back.
    @Test func reassignedBuiltInsDontBreakTheRuntime() async {
        let transport: ScriptTransport = { request in
            .received(NetworkService.SendResult(response: ScriptTestSupport.response(body: #"{"access_token":"t-1"}"#, for: request), setCookies: []))
        }
        let session = ScriptTestSupport.session(transport: transport)
        defer { session.close() }
        let tamper = ScriptTestSupport.level("""
        const broken = () => { throw new Error('tampered'); };
        JSON.stringify = broken;
        JSON.parse = broken;
        Object.keys = broken;
        Object.assign = broken;
        Object.defineProperty = broken;
        Array.isArray = broken;
        Promise.resolve = broken;
        Promise.allSettled = broken;
        Promise = undefined;
        Error = undefined;
        TypeError = undefined;
        Date.now = broken;
        """, phase: .preRequest, owner: .collection(ScriptTestSupport.collectionId), name: "API")
        let request = ScriptTestSupport.level("""
        console.log({ a: 1 }, [1, 2]);
        test('sync', () => {});
        test('async', async () => { await null; });
        pm.environment.set('object', { b: 2 });
        const response = await pm.sendRequest('https://auth.example.com/ping');
        console.log(response.code, response.json().access_token);
        pm.request.headers.add({ key: 'X-Tampered', value: 'no' });
        """, phase: .preRequest)

        let outcome = await session.run(.preRequest, levels: [tamper, request])

        #expect(outcome.report.errors.isEmpty, "\(outcome.errorMessages)")
        #expect(outcome.logMessages == [#"{"a":1} [1,2]"#, "200 t-1"])
        #expect(outcome.test(named: "sync")?.status == .passed)
        #expect(outcome.test(named: "async")?.status == .passed)
        #expect(outcome.variableWrites == [
            ScriptVariableWrite(location: .environment(workspaceId: ScriptTestSupport.workspaceId, environmentId: ScriptTestSupport.environmentId), operation: .set(key: "object", value: #"{"b":2}"#))
        ])
        #expect(outcome.request?.headers.contains { $0.key == "X-Tampered" } == true)
    }

    @Test func cancellingReturnsPromptly() async {
        let session = ScriptTestSupport.session(timeout: 10)
        defer { session.close() }
        let task = Task {
            await session.run(.preRequest, levels: [ScriptTestSupport.level("await new Promise(r => setTimeout(r, 5000));", phase: .preRequest)])
        }
        try? await Task.sleep(for: .milliseconds(50))
        task.cancel()
        let started = Date()
        let outcome = await task.value
        #expect(outcome.cancelled)
        #expect(Date().timeIntervalSince(started) < 1)
    }

    @Test func validateChecksSyntaxWithoutRunning() {
        let runner = RequestScriptRunner()
        #expect(runner.validate("console.log(1)") == nil)
        #expect(runner.validate("while (true) {}") == nil)
        let error = runner.validate("let x = 1;\nlet = = 2;")
        #expect(error?.line == 2)
    }

    private func configuration(timeout: TimeInterval) -> ScriptSession.Configuration {
        let request = ScriptTestSupport.request()
        return ScriptSession.Configuration(
            request: request,
            info: ScriptInfo(requestName: request.name, requestId: request.id.uuidString),
            variables: ScriptVariableState(layers: ScriptTestSupport.layers()),
            transport: nil,
            timeout: timeout
        )
    }
}
