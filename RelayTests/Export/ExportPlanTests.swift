import Foundation
import Testing
@testable import Relay

struct ExportPlanTests {
    typealias Support = ExportTestSupport

    // MARK: - Variables

    @Test func ownRowsComeFirstThenInheritedOnesByPrecedence() {
        let merged = ExportPlan.merge(
            own: [KeyValuePair(key: "a", value: "own"), KeyValuePair(key: "b", value: "own-off", enabled: false), KeyValuePair(key: "c", value: "own-off", enabled: false)],
            inherited: [
                [KeyValuePair(key: "a", value: "folder"), KeyValuePair(key: "b", value: "folder")],
                [KeyValuePair(key: "b", value: "collection"), KeyValuePair(key: "d", value: "collection"), KeyValuePair(key: "e", value: "off", enabled: false)],
            ]
        )

        #expect(Support.rows(merged) == ["a=own", "c=own-off (off)", "b=folder", "d=collection"])
    }

    @Test func onlyTheGlobalsTheExportUsesAreIncluded() {
        let request = Support.request("Ping", url: "https://{{host}}/ping", auth: .custom(.bearer(token: "{{token}}")))
        let source = Support.source(
            requests: [request],
            workspaceVariables: [KeyValuePair(key: "token", value: "{{prefix}}-t")],
            globalVariables: [
                KeyValuePair(key: "host", value: "{{domain}}"),
                KeyValuePair(key: "domain", value: "example.com"),
                KeyValuePair(key: "prefix", value: "p"),
                KeyValuePair(key: "unused", value: "x"),
                KeyValuePair(key: "off", value: "x", enabled: false),
            ]
        )

        let plan = ExportPlan(source: source, options: ExportOptions(), foldsEnvironment: true)

        #expect(Support.rows(plan.variables) == ["token={{prefix}}-t", "host={{domain}}", "domain=example.com", "prefix=p"])
        #expect(plan.undefinedVariableNames().isEmpty)
    }

    // MARK: - Auth

    @Test func theRootTakesTheAuthItInherits() {
        func rootAuth(_ root: AuthPolicy, ancestors: [AuthPolicy] = [], workspace: AuthPolicy = .inherit, globals: AuthPolicy = .none) -> AuthPolicy {
            let source = Support.source(
                requests: [],
                root: ExportLevel(name: "Root", auth: root),
                isFolder: !ancestors.isEmpty,
                ancestors: ancestors.map { ExportLevel(name: "Level", auth: $0) },
                workspaceAuth: workspace,
                globalAuth: globals
            )
            return ExportPlan(source: source, options: ExportOptions(includesSecrets: true), foldsEnvironment: true).auth
        }
        let bearer = AuthPolicy.custom(.bearer(token: "t"))
        let basic = AuthPolicy.custom(.basic(username: "u", password: "p"))

        #expect(rootAuth(.inherit) == .none)
        #expect(rootAuth(.inherit, globals: basic) == basic)
        #expect(rootAuth(.inherit, workspace: bearer, globals: basic) == bearer)
        #expect(rootAuth(.inherit, ancestors: [basic, .inherit], workspace: bearer) == basic)
        #expect(rootAuth(.inherit, ancestors: [basic, .none], workspace: bearer) == .none)
        #expect(rootAuth(bearer, ancestors: [.none]) == bearer)
        #expect(rootAuth(.custom(.none), workspace: bearer) == .none)
    }

    // MARK: - Settings and scripts

    @Test func settingsComeFromTheNearestLevelThatSetsThem() {
        let source = Support.source(
            requests: [],
            root: ExportLevel(name: "Root", settings: RequestSettings(followsRedirects: false)),
            isFolder: true,
            ancestors: [
                ExportLevel(name: "Collection", settings: RequestSettings(timeout: 10, maximumRedirects: 4)),
                ExportLevel(name: "Parent", settings: RequestSettings(maximumRedirects: 6)),
            ],
            workspaceSettings: RequestSettings(timeout: 20, verifiesCertificates: false)
        )

        let plan = ExportPlan(source: source, options: ExportOptions(), foldsEnvironment: true)

        #expect(plan.settings == RequestSettings(timeout: 10, followsRedirects: false, maximumRedirects: 6, verifiesCertificates: false))
    }

    @Test func aCollectionsOwnSwitchedOffScriptsStayAsTheyAre() {
        let scripts = ScriptSet(preRequest: "console.log(1);", isEnabled: false)
        let source = Support.source(requests: [], root: ExportLevel(name: "Root", scripts: scripts))

        let plan = ExportPlan(source: source, options: ExportOptions(), foldsEnvironment: false)

        #expect(plan.scripts == scripts)
        #expect(plan.warnings.warnings.isEmpty)
    }

    @Test func enclosingScriptsRunBeforeAFoldersOwnEvenWhenItsAreSwitchedOff() {
        let source = Support.source(
            requests: [],
            root: ExportLevel(name: "Root", scripts: ScriptSet(preRequest: "own();", isEnabled: false)),
            isFolder: true,
            ancestors: [ExportLevel(name: "Shop", scripts: ScriptSet(postResponse: "check();"))]
        )

        let plan = ExportPlan(source: source, options: ExportOptions(), foldsEnvironment: false)

        #expect(plan.scripts == ScriptSet(preRequest: "", postResponse: "// From \"Shop\"\n(async function () {\ncheck();\n})();"))
        #expect(plan.warnings.warnings.kinds == [.mergedInheritedScripts])
    }

    // MARK: - Secrets

    @Test func redactionKeepsReferencesAndBlanksSealedValues() {
        var redaction = SecretRedaction(includesSecrets: true)
        let sealed = FieldCipher.prefix + "c2VhbGVk"
        #expect(FieldCipher.isSealed(sealed))

        let auth = redaction.auth(.custom(.basic(username: "ada", password: sealed)))
        let rows = redaction.variables([
            KeyValuePair(key: "kept", value: "visible", secret: true),
            KeyValuePair(key: "sealed", value: sealed),
        ])

        #expect(auth == .custom(.basic(username: "ada", password: "")))
        #expect(Support.rows(rows) == ["kept=visible (secret)", "sealed="])
        #expect(redaction.unavailableCount == 2)
        #expect(redaction.omittedCount == 0)

        var omitting = SecretRedaction(includesSecrets: false)
        #expect(omitting.auth(.custom(.basic(username: "u", password: "{{user}}:{{pass}}"))) == .custom(.basic(username: "u", password: "{{user}}:{{pass}}")))
        #expect(omitting.auth(.custom(.bearer(token: "Bearer {{x}}"))) == .custom(.bearer(token: "")))
        #expect(omitting.omittedCount == 1)
    }
}
