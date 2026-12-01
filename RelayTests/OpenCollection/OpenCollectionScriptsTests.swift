import Foundation
import Testing
@testable import Relay

struct OpenCollectionScriptsTests {
    private func value(_ yaml: String) throws -> DocumentValue {
        try DocumentValue.parse(yaml).value
    }

    private func assertions(_ yaml: String) throws -> String {
        try #require(OpenCollectionScripts.assertionsCode(try value(yaml)).code)
    }

    // MARK: Phases

    @Test func scriptTypesGoToTheirPhasesInBrunosOrder() throws {
        let translation = OpenCollectionScripts.translate(
            scripts: try value("""
            - type: tests
              code: test("t", () => {});
            - type: before-request
              code: req.setHeader("A", "1");
            - type: after-response
              code: bru.setVar("x", 1);
            - type: hooks
              code: console.log("hook");
            """),
            requestVariables: [KeyValuePair(key: "id", value: "42"), KeyValuePair(key: "off", value: "1", enabled: false)]
        )

        #expect(translation.scripts.preRequest == """
        // Imported from Bruno: request variables
        bru.setVar("id", "42");

        req.setHeader("A", "1");
        """)
        #expect(translation.scripts.postResponse == "bru.setVar(\"x\", 1);\n\ntest(\"t\", () => {});")
        #expect(translation.droppedScriptCount == 1)
        #expect(translation.convertedBrunoFeatures)
    }

    @Test func connectionsDropPostResponsePieces() throws {
        let translation = OpenCollectionScripts.translate(
            scripts: try value("[{type: before-request, code: a()}, {type: after-response, code: b()}]"),
            assertions: try value("[{expression: res.status, operator: eq, value: '200'}]"),
            preRequestOnly: true
        )
        #expect(translation.scripts.preRequest == "a()")
        #expect(translation.scripts.postResponse.isEmpty)
        #expect(translation.droppedPostResponseCount == 2)
    }

    @Test func emptyInputGivesNoScripts() {
        let translation = OpenCollectionScripts.translate(scripts: nil)
        #expect(translation.scripts.isEmpty)
        #expect(!translation.convertedBrunoFeatures)
    }

    // MARK: Actions

    @Test func actionsSetVariablesByScope() throws {
        let code = try #require(OpenCollectionScripts.actionsCode(try value("""
        - type: set-variable
          phase: after-response
          selector: { expression: res.body.token, method: jsonq }
          variable: { name: token, scope: runtime }
        - type: set-variable
          selector: { expression: res.status, method: jsonq }
          variable: { name: status, scope: request }
        - type: set-variable
          selector: { expression: res.body.id, method: jsonq }
          variable: { name: id, scope: collection }
        - type: set-variable
          selector: { expression: res.body.off, method: jsonq }
          variable: { name: off, scope: runtime }
          disabled: true
        - type: set-variable
          phase: before-request
          selector: { expression: "1", method: jsonq }
          variable: { name: early, scope: runtime }
        """)))

        #expect(code.contains(#"bru.setEnvVar("token", (res.body.token));"#))
        #expect(code.contains(#"bru.setVar("status", (res.status));"#))
        #expect(code.contains(#"pm.collectionVariables.set("id", (res.body.id));"#))
        #expect(!code.contains("off"))
        #expect(!code.contains("early"))
        #expect(RequestScriptRunner().validate(code) == nil)
    }

    @Test func actionsRunAgainstTheResponse() async throws {
        let code = try #require(OpenCollectionScripts.actionsCode(try value("""
        - type: set-variable
          selector: { expression: res.body.token, method: jsonq }
          variable: { name: token, scope: runtime }
        - type: set-variable
          selector: { expression: res.body.missing.deep, method: jsonq }
          variable: { name: broken, scope: runtime }
        """)))

        let outcome = await ScriptTestSupport.runPost(code)

        #expect(outcome.failure == nil)
        #expect(outcome.variableWrites.contains { $0.operation == .set(key: "token", value: "abc") })
        // An expression that throws is logged, and the others still run, as in Bruno.
        #expect(outcome.report.logs.contains { $0.message.hasPrefix("broken: ") })
    }

    // MARK: Assertions

    @Test func assertionsBecomeNamedTests() throws {
        let code = try assertions("""
        - expression: res.status
          operator: eq
          value: "200"
        - expression: res.body.items
          operator: isArray
        - expression: res.body.off
          operator: eq
          value: "1"
          disabled: true
        """)

        #expect(code.hasPrefix("// Imported from Bruno: assertions\n(() => {"))
        #expect(code.contains(#"test("res.status eq 200", () => {"#))
        #expect(code.contains(#"test("res.body.items isArray", () => {"#))
        #expect(!code.contains("res.body.off"))
        #expect(RequestScriptRunner().validate(code) == nil)
    }

    @Test func unknownOperatorsAreLeftOutAndReported() throws {
        let (code, unknown) = OpenCollectionScripts.assertionsCode(try value("""
        - { expression: res.status, operator: approximately, value: "200" }
        - { expression: res.status, operator: eq, value: "200" }
        """))
        #expect(unknown == ["approximately"])
        #expect(code?.contains("approximately") == false)
    }

    @Test func everyOperatorGeneratesValidCode() throws {
        let operators = OpenCollectionScripts.binaryOperators.union(OpenCollectionScripts.unaryOperators).sorted()
        let yaml = operators.map { "- { expression: res.status, operator: \($0), value: \"1, 2\" }" }.joined(separator: "\n")
        let (code, unknown) = OpenCollectionScripts.assertionsCode(try value(yaml))
        #expect(unknown.isEmpty)
        let source = try #require(code)
        #expect(RequestScriptRunner().validate(source) == nil)
        for op in operators {
            #expect(source.contains("res.status \(op)"))
        }
    }

    @Test func assertionsPassAndFailAsInBruno() async throws {
        let code = try assertions("""
        - { expression: res.status, operator: eq, value: "200" }
        - { expression: res.status, operator: neq, value: "'200'" }
        - { expression: res.body.token, operator: eq, value: '"abc"' }
        - { expression: res.body.items, operator: length, value: "2" }
        - { expression: "res.body.items[0].id", operator: in, value: "[1, 3]" }
        - { expression: res.status, operator: between, value: "199, 299" }
        - { expression: res.body.token, operator: startsWith, value: ab }
        - { expression: res.body.token, operator: endsWith, value: x }
        - { expression: res.body.token, operator: matches, value: /^a.c$/ }
        - { expression: res.body, operator: isJson }
        - { expression: res.body.missing, operator: isUndefined }
        - { expression: res.status, operator: lt, value: "{{limit}}" }
        - { expression: res.status, operator: eq, value: "${res.status}" }
        """)

        let outcome = await ScriptTestSupport.runPost(
            code,
            layers: ScriptTestSupport.layers(environment: [KeyValuePair(key: "limit", value: "300")])
        )

        #expect(outcome.failure == nil)
        func status(_ name: String) -> ScriptTestResult.Status? { outcome.test(named: name)?.status }
        #expect(status("res.status eq 200") == .passed)
        // A quoted value stays a string, as Bruno reads it, so it differs from the number.
        #expect(status("res.status neq '200'") == .passed)
        #expect(status(#"res.body.token eq "abc""#) == .passed)
        #expect(status("res.body.items length 2") == .passed)
        #expect(status("res.body.items[0].id in [1, 3]") == .passed)
        #expect(status("res.status between 199, 299") == .passed)
        #expect(status("res.body.token startsWith ab") == .passed)
        #expect(status("res.body.token endsWith x") == .failed)
        #expect(status("res.body.token matches /^a.c$/") == .passed)
        #expect(status("res.body isJson") == .passed)
        #expect(status("res.body.missing isUndefined") == .passed)
        #expect(status("res.status lt {{limit}}") == .passed)
        #expect(status("res.status eq ${res.status}") == .passed)
    }

    @Test func requestVariablesAreSetForTheSend() async throws {
        let code = try #require(OpenCollectionScripts.requestVariablesCode([
            KeyValuePair(key: "userId", value: "42"),
            KeyValuePair(key: "quoted", value: "say \"hi\"\n"),
        ]))
        #expect(RequestScriptRunner().validate(code) == nil)

        let outcome = await ScriptTestSupport.runPre(code)

        #expect(outcome.failure == nil)
        #expect(outcome.localVariables.contains { $0.key == "userId" && $0.value == "42" })
        #expect(outcome.localVariables.contains { $0.key == "quoted" && $0.value == "say \"hi\"\n" })
    }

    @Test func jsStringEscapesEverythingAStringLiteralCantHold() {
        let input = "a\"b\\c\nd" + "\u{2028}" + "\u{1}"
        let expected = ["\"a", "\\\"b", "\\\\c", "\\nd", "\\u2028", "\\u0001\""].joined()
        #expect(OpenCollectionScripts.jsString(input) == expected)
    }
}
