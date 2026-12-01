import Foundation
import Testing
@testable import Relay

/// The runtime's job is to run untrusted scripts without letting them reach anything, hang the UI,
/// or fail in a way the user cannot act on.
struct ScriptRuntimeTests {
    private let runtime = ScriptRuntime()

    private func generator(_ source: String, id: String = "test") -> CodeGenerator {
        CodeGenerator(
            manifest: CodeGenerator.Manifest(id: id, name: id),
            source: source,
            isBuiltIn: false,
            fileURL: nil
        )
    }

    private var request: ExportRequest {
        get throws { try CodeGenFixtures.exportRequest(for: CodeGenFixtures.getWithQuery) }
    }

    @Test func runsAGeneratorAndReturnsItsString() throws {
        let result = try runtime.generate(
            generator("function generate(req) { return req.method + ' ' + req.url; }"),
            request: try request
        )

        #expect(result.code == "GET https://api.example.com/v1/issues?state=open&q=needs%20review")
    }

    @Test func capturesConsoleOutputSeparatelyFromTheGeneratedCode() throws {
        let result = try runtime.generate(
            generator("function generate() { console.log('hello', 42); return 'code'; }"),
            request: try request
        )

        #expect(result.code == "code")
        #expect(result.logs == ["hello 42"])
    }

    @Test func logsDoNotLeakBetweenRunsOfTheSameGenerator() throws {
        let script = generator("function generate() { console.log('once'); return ''; }")
        _ = try runtime.generate(script, request: try request)
        let second = try runtime.generate(script, request: try request)

        #expect(second.logs == ["once"])
    }

    @Test func reportsAThrownErrorWithItsLineNumber() throws {
        let error = #expect(throws: CodeGeneratorError.self) {
            try runtime.generate(
                generator("function generate() {\n  throw new Error('boom');\n}"),
                request: try request
            )
        }

        guard case .script(let message, let line) = try #require(error) else {
            Issue.record("expected a script error, got \(String(describing: error))")
            return
        }
        #expect(message == "boom")
        #expect(line == 2)
    }

    @Test func reportsASyntaxErrorRatherThanFailingSilently() throws {
        let error = #expect(throws: CodeGeneratorError.self) {
            try runtime.generate(generator("function generate( {"), request: try request)
        }

        guard case .script = try #require(error) else {
            Issue.record("expected a script error, got \(String(describing: error))")
            return
        }
    }

    @Test func reportsAMissingEntryPoint() throws {
        let error = #expect(throws: CodeGeneratorError.self) {
            try runtime.generate(generator("var manifest = { id: 'x', name: 'X' };"), request: try request)
        }

        #expect(try #require(error) == .missingEntryPoint)
    }

    @Test func rejectsANonStringResult() throws {
        let error = #expect(throws: CodeGeneratorError.self) {
            try runtime.generate(generator("function generate() { return 42; }"), request: try request)
        }

        #expect(try #require(error) == .invalidResult("a number"))
    }

    @Test func readsAManifestWithoutRunningTheGenerator() throws {
        let manifest = try runtime.manifest(
            for: """
            var manifest = { id: 'go-nethttp', name: 'net/http', group: 'Go', language: 'go', fileExtension: 'go', order: 60 };
            function generate() { throw new Error('should not run'); }
            """,
            id: "ignored"
        )

        #expect(manifest.id == "go-nethttp")
        #expect(manifest.name == "net/http")
        #expect(manifest.group == "Go")
        #expect(manifest.fileExtension == "go")
        #expect(manifest.order == 60)
    }

    @Test func fallsBackToTheFileNameWhenAManifestOmitsAnId() throws {
        let manifest = try runtime.manifest(for: "var manifest = { name: 'Mine' };", id: "my-generator")

        #expect(manifest.id == "my-generator")
        #expect(manifest.group == "")
    }

    /// `const` and `let` don't make properties of the global object, which is where `var` and
    /// function declarations go, so they're looked up by name instead.
    @Test func readsAConstManifestAndAnArrowGenerate() throws {
        let source = "const manifest = { id: 'arrow', name: 'Arrow' };\nlet generate = (req) => req.method;"
        let manifest = try runtime.manifest(for: source, id: "fallback")
        #expect(manifest.id == "arrow")

        let result = try runtime.generate(
            CodeGenerator(manifest: manifest, source: source, isBuiltIn: false, fileURL: nil),
            request: try request
        )
        #expect(result.code == "GET")
    }

    @Test func rejectsAScriptWithNoManifest() throws {
        let error = #expect(throws: CodeGeneratorError.self) {
            try runtime.manifest(for: "function generate() { return ''; }", id: "x")
        }

        guard case .invalidManifest = try #require(error) else {
            Issue.record("expected an invalid manifest error, got \(String(describing: error))")
            return
        }
    }

    // MARK: - Sandbox

    /// Nothing is injected into the context beyond the prelude, so the usual escape hatches simply
    /// are not there. This pins that, because a future convenience added to the context would
    /// silently widen what a downloaded generator can do.
    @Test(arguments: [
        "fetch", "XMLHttpRequest", "require", "setTimeout", "setInterval",
        "process", "window", "document", "localStorage", "importScripts",
    ])
    func hostCapabilitiesAreAbsentFromTheContext(name: String) throws {
        let result = try runtime.generate(
            generator("function generate() { return typeof \(name); }"),
            request: try request
        )

        #expect(result.code == "undefined")
    }

    // MARK: - Runaway scripts

    /// A generator that keeps its thread busy for `seconds` and then ends, longer than the 0.3 s
    /// deadline these tests use. `while (true) {}` would leave the abandoned thread spinning for
    /// the rest of the test run and slow every other test.
    private func runaway(seconds: TimeInterval = 1.5) -> String {
        "function generate() { const end = Date.now() + \(Int(seconds * 1000)); while (Date.now() < end) {} return ''; }"
    }

    @Test func abandonsARunawayScriptInsteadOfHanging() throws {
        let impatient = ScriptRuntime(timeout: 0.3)
        let spin: TimeInterval = 3
        let start = Date()

        let error = #expect(throws: CodeGeneratorError.self) {
            try impatient.generate(
                generator(runaway(seconds: spin), id: "runaway"),
                request: try request
            )
        }

        #expect(try #require(error) == .timedOut)
        // It returned at the deadline, not when the loop ended.
        #expect(Date().timeIntervalSince(start) < spin)
    }

    /// A runaway generator leaves its thread spinning, so generating from it again would abandon
    /// another thread for nothing. It stays poisoned until its source changes.
    @Test func aRunawayScriptIsNotRetriedUntilItChanges() throws {
        let impatient = ScriptRuntime(timeout: 0.3)
        let looping = generator(runaway(), id: "runaway")
        _ = try? impatient.generate(looping, request: try request)

        let start = Date()
        let error = #expect(throws: CodeGeneratorError.self) {
            try impatient.generate(looping, request: try request)
        }

        #expect(try #require(error) == .timedOut)
        // Reported from the poison record, without waiting out the deadline again.
        #expect(Date().timeIntervalSince(start) < 0.3)
    }

    /// An edit that still loops is a new source, so it runs and abandons another thread; past the
    /// cap, generators are refused until relaunch, as request scripts are.
    @Test func runawayThreadsCountTowardsTheCap() throws {
        let poison = PoisonRegistry()
        for _ in 1..<ScriptLimits.maximumAbandonedSessions { poison.recordAbandonedThread() }
        let impatient = ScriptRuntime(timeout: 0.3, poison: poison)

        let error = #expect(throws: CodeGeneratorError.self) {
            try impatient.generate(generator(runaway(), id: "runaway"), request: try request)
        }
        #expect(try #require(error) == .timedOut)
        #expect(poison.isDisabledByRunaways)

        let refused = #expect(throws: CodeGeneratorError.self) {
            try impatient.generate(generator("function generate() { return 'code'; }", id: "healthy"), request: try request)
        }
        #expect(try #require(refused) == .script(message: ScriptLimits.generatorsDisabledByRunawaysMessage, line: nil))
    }

    @Test func aRunawayScriptDoesNotBreakLaterGenerations() throws {
        let impatient = ScriptRuntime(timeout: 0.3)
        _ = try? impatient.generate(
            generator(runaway(), id: "runaway"),
            request: try request
        )

        let result = try impatient.generate(
            generator("function generate() { return 'still working'; }", id: "healthy"),
            request: try request
        )
        #expect(result.code == "still working")
    }

    @Test func editingARunawayScriptClearsItsPoisonedState() throws {
        let impatient = ScriptRuntime(timeout: 0.3)
        _ = try? impatient.generate(
            generator(runaway(), id: "same-id"),
            request: try request
        )

        let fixed = try impatient.generate(
            generator("function generate() { return 'fixed'; }", id: "same-id"),
            request: try request
        )
        #expect(fixed.code == "fixed")
    }
}
