import Foundation
import Testing
@testable import Relay

/// Times the request script engine: a session's first phase (context and prelude), and the first
/// use of each library, which is parsed lazily. Run in Release with `TEST_RUNNER_RELAY_BENCHMARK=1`;
/// signed builds run without the JIT, so check those by hand too.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["RELAY_BENCHMARK"] != nil))
struct ScriptingBenchmarks {
    @Test func timeScriptEngine() async {
        let clock = ContinuousClock()
        var rows: [String] = []

        func time(_ label: String, _ source: String, phase: ScriptPhase = .postResponse) async {
            let session = ScriptTestSupport.session()
            defer { session.close() }
            let start = clock.now
            _ = await session.run(phase, levels: [ScriptTestSupport.level(source, phase: phase)], response: ScriptTestSupport.response())
            rows.append(label.padding(toLength: 28, withPad: " ", startingAt: 0) + "\(clock.now - start)")
        }

        await time("warm-up", "1")
        await time("empty session", "1")
        await time("console + variables", "console.log(pm.environment.get('baseUrl')); pm.variables.set('a', 1);")
        await time("first expect (chai)", "test('a', () => expect(res.status).toBe(200));")
        await time("lodash", "_.get({}, 'a');")
        await time("crypto-js", "CryptoJS.HmacSHA256('a', 'b').toString();")
        await time("moment", "moment().format();")
        await time("uuid", "require('uuid').v4();")
        await time("ajv schema", "pm.response.to.have.jsonSchema({ type: 'object' });")
        await time("xml2js", "xml2Json('<a>1</a>');")
        await time("cheerio", "cheerio.load('<p>x</p>')('p').text();")

        let table = rows.joined(separator: "\n")
        print(table)
        Attachment.record(table, named: "script-engine-timings.txt")
    }
}
