import AppKit
import Foundation
import Testing
@testable import Relay

/// The sidebar's Copy As menu: `AppState.generatedCode(for:with:)` and grouped menu items.
@MainActor
struct CopyAsCodeTests {
    private func makeAppState(
        script: String,
        resolvesVariables: Bool = true,
        revealsCredentials: Bool = true
    ) async throws -> (appState: AppState, request: HTTPRequestModel, generator: CodeGenerator) {
        let registry = CodeGeneratorRegistry(runtime: ScriptRuntime(), loadUserSources: {
            [(id: "mine", source: "var manifest = { id: 'mine', name: 'Mine' };\n" + script, url: nil)]
        })
        await registry.load()

        let appState = AppState(persistsChanges: false, codeGenerators: registry, environment: .test())
        appState.environment.preferences = AppState.Preferences(
            requestDefaults: RequestBuildDefaults(userAgent: "Tests/1", timeout: 5),
            defaultMethod: .get,
            maxHistoryEntries: 10,
            resolvesVariablesInCode: resolvesVariables,
            revealsCredentialsInCode: revealsCredentials
        )
        let workspace = Workspace(name: "Tests", variables: [KeyValuePair(key: "id", value: "42")])
        appState.workspaces = [workspace]
        let draftId = appState.createDraft(in: workspace.id)
        appState.requests[draftId]?.url = "https://example.com/users/{{id}}"
        appState.requests[draftId]?.auth = .custom(.bearer(token: "s3cret"))
        return (appState, try #require(appState.requests[draftId]), try #require(registry["mine"]))
    }

    private let summary = """
    function generate(req) {
        var agent = req.headers.filter(function (h) { return h.name === 'User-Agent'; })[0];
        return [req.url, req.auth.token, agent.value].join(' ');
    }
    """

    @Test func theCodeRevealsVariablesAndCredentials() async throws {
        let (appState, request, generator) = try await makeAppState(script: summary)

        let code = try await appState.generatedCode(for: request, with: generator)
        #expect(code == "https://example.com/users/42 s3cret Tests/1")
    }

    @Test func theCodeFollowsThePreviewOptions() async throws {
        let (appState, request, generator) = try await makeAppState(
            script: summary,
            resolvesVariables: false,
            revealsCredentials: false
        )

        let code = try await appState.generatedCode(for: request, with: generator)
        #expect(code.contains("{{id}}"))
        #expect(!code.contains("s3cret"))
        #expect(code.contains(ExportRequest.Auth.redactedValue))
    }

    @Test func logsComeBeforeTheCode() async throws {
        let (appState, request, generator) = try await makeAppState(
            script: "function generate(req) { console.log('note'); return 'code'; }"
        )

        #expect(try await appState.generatedCode(for: request, with: generator) == "// note\n\ncode")
    }

    @Test func aFailingGeneratorThrows() async throws {
        let (appState, request, generator) = try await makeAppState(
            script: "function generate(req) { throw new Error('nope'); }"
        )

        await #expect(throws: CodeGeneratorError.self) {
            try await appState.generatedCode(for: request, with: generator)
        }
    }

    @Test func previewOptionsAreOnUntilTurnedOff() throws {
        let suite = "CopyAsCodeTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(AppState.Preferences.current(in: defaults).resolvesVariablesInCode)
        #expect(AppState.Preferences.current(in: defaults).revealsCredentialsInCode)

        defaults.set(false, forKey: CodeGeneratorPreferences.resolvesVariablesKey)
        defaults.set(false, forKey: CodeGeneratorPreferences.revealsCredentialsKey)
        #expect(!AppState.Preferences.current(in: defaults).resolvesVariablesInCode)
        #expect(!AppState.Preferences.current(in: defaults).revealsCredentialsInCode)
    }

    /// Two generators can share a name (Shell's and PHP's cURL), so each item has to run its own.
    @Test func groupedMenuItemsRunTheirOwnActions() throws {
        var chosen: [String] = []
        let controller = OverflowMenuController()
        let menu = NSMenu()
        controller.populate(menu, with: [
            .submenu("Copy As", items: [
                .header("Shell"),
                OverflowMenuItem(title: "cURL") { chosen.append("shell") },
                .header("PHP"),
                OverflowMenuItem(title: "cURL") { chosen.append("php") },
            ]),
        ])

        let items = try #require(menu.items.first?.submenu?.items)
        #expect(items.map(\.title) == ["Shell", "cURL", "PHP", "cURL"])
        #expect(items.map(\.isSectionHeader) == [true, false, true, false])
        controller.performItem(items[3])
        controller.performItem(items[1])
        #expect(chosen == ["php", "shell"])
    }
}
