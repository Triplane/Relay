import Foundation
import Testing
@testable import Relay

struct ScriptCompletionContextTests {
    private func context(_ textWithCaret: String) -> ScriptCompletionContext? {
        let caret = (textWithCaret as NSString).range(of: "|").location
        let text = textWithCaret.replacingOccurrences(of: "|", with: "")
        return ScriptCompletionContext.parse(text, caret: caret)
    }

    @Test func membersAfterADot() {
        let parsed = context("pm.response.he|")
        #expect(parsed?.kind == .member([.init(name: "pm", isCall: false), .init(name: "response", isCall: false)]))
        #expect(parsed?.partial == "he")
        #expect(parsed?.replacementRange == NSRange(location: 12, length: 2))
    }

    @Test func callsAreSkippedOver() {
        let parsed = context("expect(res.json().a).to.|")
        #expect(parsed?.kind == .member([.init(name: "expect", isCall: true), .init(name: "to", isCall: false)]))
        #expect(parsed?.partial == "")
    }

    @Test func globalsNeedNoDot() {
        let parsed = context("const x = 1;\nexp|")
        #expect(parsed?.kind == .global)
        #expect(parsed?.partial == "exp")
    }

    @Test func nothingInStringsCommentsOrNewNames() {
        #expect(context("console.log('pm.re|')") == nil)
        #expect(context("// pm.re|") == nil)
        #expect(context("/* pm.\n re|") == nil)
        #expect(context("const resp|") == nil)
        #expect(context("items[0].|") == nil)
        #expect(context("1.|") == nil)
    }

    @Test func moduleNamesInsideRequire() {
        let parsed = context("const _ = require('lo|")
        #expect(parsed?.kind == .module)
        #expect(parsed?.partial == "lo")
    }
}

struct ScriptCompletionCatalogTests {
    private func labels(_ text: String, phase: ScriptPhase = .postResponse, explicit: Bool = false) -> [String] {
        guard let context = ScriptCompletionContext.parse(text, caret: (text as NSString).length) else { return [] }
        return ScriptCompletionCatalog.suggestions(for: context, phase: phase, explicit: explicit).map(\.label)
    }

    @Test func membersOfTheRelayObject() {
        #expect(labels("pm.").starts(with: ["environment", "variables"]))
        #expect(labels("relay.env") == ["environment"])
        #expect(labels("pm.response.to.have.").contains("status"))
        #expect(labels("expect(1).to.be.").contains("equal"))
        #expect(labels("expect(1).").contains("toBe"))
        #expect(labels("res.get").contains("getStatus"))
    }

    @Test func phaseFiltering() {
        #expect(labels("pm.", phase: .preRequest).contains("response") == false)
        #expect(labels("pm.", phase: .postResponse).contains("response"))
        #expect(labels("pm.execution.", phase: .postResponse).contains("skipRequest") == false)
    }

    @Test func globalsNeedTwoCharactersUnlessAsked() {
        #expect(labels("e").isEmpty)
        #expect(labels("ex").contains("expect"))
        #expect(!labels("e", explicit: true).isEmpty)
    }

    @Test func prefixMatchesComeFirst() {
        let results = labels("pm.response.to.have.st")
        #expect(results.prefix(3).contains("status"))
        #expect(results.allSatisfy { $0.lowercased().contains("st") })
    }

    @Test func methodsInsertParentheses() throws {
        let context = try #require(ScriptCompletionContext.parse("pm.environment.se", caret: 17))
        let item = try #require(ScriptCompletionCatalog.suggestions(for: context, phase: .preRequest).first)
        #expect(item.insertText == "set()")
        #expect(item.caretOffset == 1)
    }

    @Test func modules() {
        #expect(labels("require('") == ScriptLibraryLoader.moduleNames)
    }

    @Test func everyCompletionIsDocumented() {
        let members = ScriptCompletionCatalog.globals + ScriptCompletionCatalog.types.values.flatMap { $0 }
        for member in members {
            #expect(!member.summary.isEmpty, "\(member.name)")
        }
        for module in ScriptLibraryLoader.moduleNames {
            #expect(ScriptCompletionCatalog.moduleSummaries[module] != nil, "\(module)")
        }
    }

    @Test func methodsCarryTheirParameters() throws {
        let context = try #require(ScriptCompletionContext.parse("pm.environment.se", caret: 17))
        let item = try #require(ScriptCompletionCatalog.suggestions(for: context, phase: .preRequest).first)
        #expect(item.parameters == "(key, value)")
        #expect(item.summary != nil)
        let property = try #require(items("pm.").first { $0.label == "environment" })
        #expect(property.parameters == nil)
    }

    private func items(_ text: String) -> [ScriptCompletionItem] {
        guard let context = ScriptCompletionContext.parse(text, caret: (text as NSString).length) else { return [] }
        return ScriptCompletionCatalog.suggestions(for: context, phase: .postResponse)
    }
}

/// Every name the catalog offers exists in a real session, so completion never suggests something
/// that isn't there.
struct ScriptCompletionConformanceTests {
    @Test func catalogPathsExistInTheRuntime() async {
        var expressions: [String] = []
        func walk(_ prefix: String, _ type: ScriptCompletionCatalog.TypeName, depth: Int) {
            guard depth < 3 else { return }
            for member in ScriptCompletionCatalog.types[type] ?? [] {
                // Calls need arguments to be meaningful; only check that the name is defined.
                let path = "\(prefix).\(member.name)"
                expressions.append(path)
                if member.kind == .property, let next = member.returns, next != type, next != .assertion {
                    walk(path, next, depth: depth + 1)
                }
            }
        }
        walk("pm", .relay, depth: 0)
        walk("bru", .bru, depth: 0)
        walk("req", .req, depth: 0)
        walk("res", .res, depth: 0)
        walk("expect(1)", .assertion, depth: 2)
        walk("pm.response.to", .assertion, depth: 2)
        walk("assert", .assert, depth: 2)
        walk("console", .console, depth: 2)
        walk("_", .lodash, depth: 2)
        walk("CryptoJS", .cryptoJS, depth: 2)

        // Checks the name exists on its parent without reading it: some properties are undefined
        // for this request (a GET has no body), and chai's terminal properties assert when read.
        let checks = expressions.map { path -> String in
            let dot = path.lastIndex(of: ".")!
            let parent = String(path[..<dot])
            let name = String(path[path.index(after: dot)...])
            return "try { if (!('\(name)' in Object(\(parent)))) missing.push('\(path)'); } catch (e) { missing.push('\(path): ' + e.message); }"
        }
        let source = "const missing = [];\n" + checks.joined(separator: "\n") + "\nconsole.log(JSON.stringify(missing));"
        let outcome = await ScriptTestSupport.runPost(source)

        #expect(outcome.failure == nil, "\(outcome.errorMessages)")
        let missing = outcome.logMessages.last ?? ""
        let unexpected = (try? JSONDecoder().decode([String].self, from: Data(missing.utf8))) ?? [missing]
        #expect(unexpected.isEmpty, "\(unexpected)")
    }
}

struct ScriptSnippetsTests {
    @Test func everySnippetIsValidJavaScript() {
        let runner = RequestScriptRunner()
        for snippet in ScriptSnippet.catalog {
            #expect(runner.validate(snippet.code) == nil, "\(snippet.title)")
        }
    }

    @Test func snippetsUseRelayRatherThanThePostmanShim() throws {
        let shim = try Regex(#"\bpm\."#)
        for snippet in ScriptSnippet.catalog {
            #expect(!snippet.code.contains(shim), "\(snippet.title)")
        }
    }

    @Test func snippetsAreFilteredByPhase() {
        #expect(ScriptSnippet.catalog(for: .preRequest).allSatisfy { $0.phases.contains(.preRequest) })
        #expect(ScriptSnippet.catalog(for: .postResponse).contains { $0.title == "Status code is 200" })
        #expect(!ScriptSnippet.catalog(for: .preRequest).contains { $0.title == "Status code is 200" })
    }
}
