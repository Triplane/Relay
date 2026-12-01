import Foundation
import Testing
@testable import Relay

private func pair(_ key: String, _ value: String, enabled: Bool = true) -> KeyValuePair {
    KeyValuePair(key: key, value: value, enabled: enabled)
}

/// Layered lookup and nested expansion in `VariableResolver`.
struct LayeredVariableResolverTests {
    private func layer(_ scope: VariableResolver.Scope, _ pairs: KeyValuePair...) -> VariableResolver.Layer {
        VariableResolver.Layer(scope: scope, variables: pairs)
    }

    @Test func higherLayersShadowLowerOnes() {
        let resolver = VariableResolver(layers: [
            layer(.folder("Inner"), pair("a", "inner")),
            layer(.folder("Outer"), pair("a", "outer"), pair("b", "outer")),
            layer(.environment("Staging"), pair("b", "env"), pair("c", "env")),
            layer(.collection("API"), pair("c", "collection"), pair("d", "collection")),
            layer(.workspace(""), pair("d", "workspace"), pair("e", "workspace")),
            layer(.global, pair("e", "global"), pair("f", "global"))
        ])

        #expect(resolver.resolve("{{a}} {{b}} {{c}} {{d}} {{e}} {{f}}").output == "inner outer env collection workspace global")
        #expect(resolver.matches(in: "{{a}}{{b}}{{c}}{{d}}{{e}}{{f}}").map(\.scope) == [
            .folder("Inner"), .folder("Outer"), .environment("Staging"), .collection("API"), .workspace(""), .global
        ])
    }

    @Test func lockedValueShadowsLowerLayers() {
        let resolver = VariableResolver(layers: [
            layer(.environment("Prod"), KeyValuePair(key: "token", secret: true, isValueMissing: true)),
            layer(.workspace(""), pair("token", "workspace-token"))
        ])
        let result = resolver.resolve("{{token}}")
        #expect(result.output == "{{token}}")
        #expect(result.missing == ["token"])
    }

    @Test func nestedTokensAreLookedUpFromTheTopOfTheChain() {
        let resolver = VariableResolver(layers: [
            layer(.environment("Staging"), pair("host", "staging.example.com")),
            layer(.workspace(""), pair("baseUrl", "https://{{host}}/v1"), pair("host", "localhost"))
        ])
        #expect(resolver.resolve("{{baseUrl}}/users").output == "https://staging.example.com/v1/users")

        let match = resolver.matches(in: "{{baseUrl}}").first
        #expect(match?.value == "https://staging.example.com/v1")
        #expect(match?.scope == .workspace(""))
    }

    @Test func missingNestedNamesAreReported() {
        let resolver = VariableResolver(workspaceVariables: [pair("baseUrl", "https://{{host}}")], globalVariables: [])
        let result = resolver.resolve("{{baseUrl}}/x")
        #expect(result.output == "https://{{host}}/x")
        #expect(result.missing == ["host"])
    }

    @Test func cyclesLeaveTokensLiteral() {
        let resolver = VariableResolver(
            workspaceVariables: [pair("a", "x{{b}}"), pair("b", "y{{a}}"), pair("self", "{{self}}"), pair("ok", "fine")],
            globalVariables: []
        )
        let result = resolver.resolve("{{a}} {{self}} {{ok}}")
        #expect(result.output == "{{a}} {{self}} fine")
        #expect(result.missing.contains("a"))
        #expect(result.missing.contains("self"))
        #expect(resolver.matches(in: "{{a}}{{ok}}").map(\.name) == ["ok"])
    }

    @Test func expansionStopsAtMaximumDepth() {
        // v0 → v1 → … → v12, deeper than the cap.
        var variables = (0..<12).map { pair("v\($0)", "{{v\($0 + 1)}}") }
        variables.append(pair("v12", "end"))
        let resolver = VariableResolver(workspaceVariables: variables, globalVariables: [])

        #expect(resolver.resolve("{{v0}}").output == "{{v10}}")
        #expect(resolver.resolve("{{v0}}").missing == ["v10"])
        #expect(resolver.resolve("{{v5}}").output == "end")
    }

    @Test func fanOutStaysBounded() {
        // Each level doubles the length; memoising keeps the work linear in the number of names.
        var variables = (0..<9).map { pair("f\($0)", "{{f\($0 + 1)}}{{f\($0 + 1)}}") }
        variables.append(pair("f9", String(repeating: "x", count: 4_000)))
        let resolver = VariableResolver(workspaceVariables: variables, globalVariables: [])

        // f1 would be 1,024,000 characters, past the cap, so f0 keeps its tokens.
        let result = resolver.resolve("{{f0}}")
        #expect(result.output == "{{f1}}{{f1}}")
        #expect(result.missing == ["f1", "f1"])
        #expect((resolver.resolve("{{f2}}").output as NSString).length == 4_000 * 128)
    }

    @Test func resolveRequestReportsNestedMissingOnce() {
        let resolver = VariableResolver(workspaceVariables: [pair("baseUrl", "https://{{host}}")], globalVariables: [])
        let request = HTTPRequestModel(
            url: "{{baseUrl}}/a",
            headers: [KeyValuePair(key: "Origin", value: "{{baseUrl}}")],
            workspaceId: UUID()
        )
        #expect(resolver.resolveRequest(request).missing == ["host"])
    }
}

/// The variables a request sees through `AppState`.
@MainActor
struct VariableResolutionChainTests {
    @Test func requestInNestedFolderSeesEveryLayer() {
        let fixture = CollectionFixture()
        let appState = fixture.appState
        appState.workspaces[0].variables = [pair("w", "workspace"), pair("shared", "workspace")]
        appState.workspaces[0].collections[0].variables = [pair("c", "collection"), pair("shared", "collection")]
        appState.workspaces[0].collections[0].items.updateFolder(fixture.folderId, \.variables, to: [pair("outer", "users"), pair("shared", "users")])
        appState.workspaces[0].collections[0].items.updateFolder(fixture.innerFolderId, \.variables, to: [pair("shared", "admin")])
        let environmentId = appState.createEnvironment(in: fixture.workspaceId, name: "Staging", variables: [pair("e", "env"), pair("shared", "env")])
        #expect(appState.activeEnvironmentIds[fixture.workspaceId] == environmentId)

        let deep = appState.requests[fixture.deepId]!
        let resolver = appState.variableResolver(for: deep)
        #expect(resolver.resolve("{{shared}} {{outer}} {{e}} {{c}} {{w}}").output == "admin users env collection workspace")
        #expect(resolver.matches(in: "{{shared}}").first?.scope == .folder("Admin"))

        let top = appState.requests[fixture.topLevelId]!
        #expect(appState.variableResolver(for: top).resolve("{{shared}}").output == "env")
    }

    @Test func draftsSeeEnvironmentWorkspaceAndGlobals() {
        let fixture = CollectionFixture()
        let appState = fixture.appState
        appState.workspaces[0].collections[0].variables = [pair("c", "collection")]
        appState.createEnvironment(in: fixture.workspaceId, name: "Prod", variables: [pair("e", "env")])
        let draft = HTTPRequestModel(workspaceId: fixture.workspaceId)

        let result = appState.variableResolver(for: draft).resolve("{{e}} {{c}}")
        #expect(result.output == "env {{c}}")
        #expect(result.missing == ["c"])
    }

    @Test func noEnvironmentOrDeletedEnvironmentAddsNothing() {
        let fixture = CollectionFixture()
        let appState = fixture.appState
        let request = appState.requests[fixture.topLevelId]!
        let environmentId = appState.createEnvironment(in: fixture.workspaceId, variables: [pair("e", "env")])!

        appState.setActiveEnvironment(nil, in: fixture.workspaceId)
        #expect(appState.variableResolver(for: request).resolve("{{e}}").output == "{{e}}")

        appState.activeEnvironmentIds[fixture.workspaceId] = UUID()
        #expect(appState.variableResolver(for: request).resolve("{{e}}").output == "{{e}}")

        appState.setActiveEnvironment(environmentId, in: fixture.workspaceId)
        #expect(appState.variableResolver(for: request).resolve("{{e}}").output == "env")
    }
}

/// Environment, collection and folder variable editing, and its undo.
@MainActor
struct EnvironmentEditingTests {
    @Test func createRenameDuplicateMoveDeleteWithUndo() {
        let fixture = CollectionFixture()
        let appState = fixture.appState
        let workspaceId = fixture.workspaceId
        var environments: [WorkspaceEnvironment] { appState.workspaces[0].environments }

        var stagingId: UUID?
        fixture.perform { stagingId = appState.createEnvironment(in: workspaceId, name: "Staging", undoWith: fixture.registrar) }
        let staging = try! #require(stagingId)
        fixture.perform { appState.createEnvironment(in: workspaceId, name: "Prod", undoWith: fixture.registrar) }
        #expect(environments.map(\.name) == ["Staging", "Prod"])
        #expect(appState.activeEnvironmentIds[workspaceId] == staging)

        fixture.perform { appState.renameEnvironment(staging, in: workspaceId, to: "Stage", undoWith: fixture.registrar) }
        fixture.perform { appState.duplicateEnvironment(staging, in: workspaceId, undoWith: fixture.registrar) }
        #expect(environments.map(\.name) == ["Stage", "Stage (Copy)", "Prod"])
        #expect(environments[1].id != staging)

        fixture.perform { appState.moveEnvironment(staging, in: workspaceId, to: 2, undoWith: fixture.registrar) }
        #expect(environments.map(\.name) == ["Stage (Copy)", "Prod", "Stage"])

        fixture.perform { appState.deleteEnvironment(staging, in: workspaceId, undoWith: fixture.registrar) }
        #expect(environments.map(\.name) == ["Stage (Copy)", "Prod"])
        #expect(appState.activeEnvironmentIds[workspaceId] == nil)

        fixture.undoManager.undo()
        #expect(environments.map(\.name) == ["Stage (Copy)", "Prod", "Stage"])
        #expect(appState.activeEnvironmentIds[workspaceId] == staging)

        fixture.undoManager.undo()
        fixture.undoManager.undo()
        fixture.undoManager.undo()
        #expect(environments.map(\.name) == ["Staging", "Prod"])

        fixture.undoManager.undo()
        fixture.undoManager.undo()
        #expect(environments.isEmpty)
        #expect(appState.activeEnvironmentIds[workspaceId] == nil)

        fixture.undoManager.redo()
        #expect(environments.map(\.id) == [staging])
        #expect(appState.activeEnvironmentIds[workspaceId] == staging)
    }

    /// A copy that lost the secret flag would write the value into the workspace folder.
    @Test func duplicatingAnEnvironmentKeepsSecretsSecret() throws {
        let fixture = CollectionFixture()
        let appState = fixture.appState
        let workspaceId = fixture.workspaceId
        let secret = KeyValuePair(key: "password", value: "env-secret-value", secret: true)
        let sourceId = try #require(appState.createEnvironment(in: workspaceId, name: "Prod", variables: [pair("host", "h"), secret]))

        let copyId = try #require(appState.duplicateEnvironment(sourceId, in: workspaceId))
        let copy = try #require(appState.environment(copyId, in: workspaceId))
        #expect(copy.variables.map(\.secret) == [false, true])
        #expect(copy.variables.map(\.value) == ["h", "env-secret-value"])
        #expect(Set(copy.variables.map(\.id)).isDisjoint(with: appState.environment(sourceId, in: workspaceId)!.variables.map(\.id)))

        let projection = try WorkspaceDocuments.project(workspace: appState.workspaces[0], requests: appState.requests)
        for (path, data) in projection.files {
            #expect(!String(decoding: data, as: UTF8.self).contains("env-secret-value"), "\(path) holds the secret")
        }
        #expect(projection.secrets.values.filter { $0 == "env-secret-value" }.count == 2)
    }

    @Test func environmentVariablesUndo() {
        let fixture = CollectionFixture()
        let appState = fixture.appState
        let id = appState.createEnvironment(in: fixture.workspaceId, variables: [pair("host", "old")])!

        fixture.perform {
            appState.setEnvironmentVariables(id, in: fixture.workspaceId, to: [pair("host", "new")], undoWith: fixture.registrar)
        }
        #expect(appState.environment(id, in: fixture.workspaceId)?.variables.first?.value == "new")
        fixture.undoManager.undo()
        #expect(appState.environment(id, in: fixture.workspaceId)?.variables.first?.value == "old")
        fixture.undoManager.redo()
        #expect(appState.environment(id, in: fixture.workspaceId)?.variables.first?.value == "new")
    }

    @Test func activeEnvironmentSurvivesWorkspaceDeleteUndo() {
        let fixture = CollectionFixture()
        let appState = fixture.appState
        let other = appState.createWorkspace(name: "Other", selectingIn: nil)
        let id = appState.createEnvironment(in: fixture.workspaceId)!

        fixture.perform { appState.deleteWorkspace(appState.workspaces[0], restoringSelectionIn: nil, undoWith: fixture.registrar) }
        #expect(appState.workspaces.map(\.id) == [other.id])
        fixture.undoManager.undo()

        #expect(appState.activeEnvironment(forWorkspace: fixture.workspaceId)?.id == id)
    }

    @Test func collectionAndFolderVariablesUndo() {
        let fixture = CollectionFixture()
        let appState = fixture.appState

        fixture.perform { appState.setVariables(at: .collection(fixture.collectionId), to: [pair("c", "1")], undoWith: fixture.registrar) }
        fixture.perform { appState.setVariables(at: .folder(fixture.innerFolderId), to: [pair("f", "2")], undoWith: fixture.registrar) }
        #expect(appState.collection(withId: fixture.collectionId)?.variables.map(\.value) == ["1"])
        #expect(appState.collectionItem(withId: fixture.innerFolderId)?.variables.map(\.value) == ["2"])

        fixture.undoManager.undo()
        #expect(appState.collectionItem(withId: fixture.innerFolderId)?.variables.isEmpty == true)
        fixture.undoManager.undo()
        #expect(appState.collection(withId: fixture.collectionId)?.variables.isEmpty == true)
        fixture.undoManager.redo()
        fixture.undoManager.redo()
        #expect(appState.collectionItem(withId: fixture.innerFolderId)?.variables.map(\.value) == ["2"])
    }

    @Test func copiedAndMovedFoldersKeepTheirVariables() throws {
        let fixture = CollectionFixture()
        let appState = fixture.appState
        appState.setVariables(at: .folder(fixture.folderId), to: [pair("outer", "1")])
        appState.setVariables(at: .folder(fixture.innerFolderId), to: [pair("inner", "2")])

        // Next to the original, which adds " (Copy)" to the name.
        let duplicate = try #require(appState.copyItem(fixture.folderId, to: .collection(fixture.collectionId, index: 99)))
        let copied = try #require(appState.collectionItem(withId: duplicate))
        #expect(copied.name == "Users (Copy)")
        #expect(copied.variables.map(\.value) == ["1"])
        #expect(copied.children.last?.variables.map(\.value) == ["2"])
        #expect(copied.children.last?.id != fixture.innerFolderId)

        #expect(appState.moveItem(fixture.innerFolderId, to: .collection(fixture.otherCollectionId, index: 0)))
        #expect(appState.collectionItem(withId: fixture.innerFolderId)?.variables.map(\.value) == ["2"])
    }
}

/// How the new fields are stored.
struct ScopedVariablePersistenceTests {
    private let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    @Test func folderVariablesRoundTripAndEmptyOnesAreOmitted() throws {
        let withVariables = CollectionItem.folder(id: UUID(), name: "A", children: [], variables: [pair("k", "v")])
        let without = CollectionItem.folder(id: UUID(), name: "B", children: [], variables: [])
        let workspace = Workspace(collections: [Collection(items: [withVariables, without])])
        let projection = try WorkspaceDocumentFixtures.project(workspace)

        #expect(WorkspaceDocumentFixtures.allText(projection).components(separatedBy: "\"variables\"").count == 2)
        let items = try WorkspaceDocumentFixtures.roundTrip(workspace).workspace.collections[0].items
        #expect(items.map(\.id) == [withVariables.id, without.id])
        #expect(items[0].variables.map(\.key) == ["k"])
        #expect(items[0].variables.map(\.value) == ["v"])
        #expect(items[1].variables.isEmpty)
    }

    @Test func activeEnvironmentIdsRoundTripAndLegacyFilesDecode() throws {
        let legacy = try JSONDecoder().decode(StorageService.PersistedAppState.self, from: Data(#"{"draftOrder":[]}"#.utf8))
        #expect(legacy.activeEnvironmentIds == nil)

        let workspaceId = UUID(), environmentId = UUID()
        let state = StorageService.PersistedAppState(
            lastWorkspaceId: nil,
            draftOrder: nil,
            activeEnvironmentIds: [workspaceId.uuidString: environmentId.uuidString, "junk": "junk"]
        )
        let decoded = try JSONDecoder().decode(StorageService.PersistedAppState.self, from: JSONEncoder().encode(state))
        #expect(AppState.activeEnvironmentIds(from: decoded.activeEnvironmentIds) == [workspaceId: environmentId])
    }
}

/// Postman environment files.
struct PostmanEnvironmentImportTests {
    private func document(_ text: String, expecting: ImportFormat? = nil) throws -> ImportedDocument {
        try ImportFormatDetector.importDocument(text, expecting: expecting)
    }

    @Test func importsValuesEnabledStateAndRenames() throws {
        let text = #"""
        {
          "id": "1", "name": "Staging", "_postman_variable_scope": "environment",
          "values": [
            { "key": "baseUrl", "value": "https://{{api host}}", "enabled": true },
            { "key": "api host", "value": "staging.example", "enabled": true },
            { "key": "token", "value": "", "type": "secret", "enabled": true },
            { "key": "old", "value": "x", "enabled": false },
            { "key": "count", "value": 3 },
            { "key": "baseUrl", "value": "dupe" }
          ]
        }
        """#
        guard case .environment(let imported) = try document(text) else {
            Issue.record("Expected an environment")
            return
        }
        let environment = imported.environment
        #expect(environment.name == "Staging")
        #expect(environment.variables.map(\.key) == ["baseUrl", "api_host", "token", "old", "count"])
        #expect(environment.variables[0].value == "https://{{api_host}}")
        #expect(environment.variables[3].enabled == false)
        #expect(environment.variables[4].value == "3")
        // Postman's secret type becomes Relay's secret flag.
        #expect(environment.variables.map(\.secret) == [false, false, true, false, false])
        #expect(imported.warnings.kinds == [
            .renamedEnvironmentVariables([ImportPlan.VariableRename(from: "api host", to: "api_host")]),
            .duplicateVariables(["baseUrl"]),
            .emptySecretValues(count: 1),
        ])
    }

    @Test func recognisesEnvironmentsWithoutTheScopeMarker() throws {
        guard case .environment(let imported) = try document(#"{"id": "1", "name": "Dev", "values": []}"#, expecting: .postman) else {
            Issue.record("Expected an environment")
            return
        }
        #expect(imported.environment.name == "Dev")
        #expect(ImportFormatDetector.looksImportable(#"{"name": "Dev", "values": []}"#, as: .postman))
    }

    @Test func expectingOpenAPIRejectsEnvironmentsAndCollectionsStillWork() throws {
        #expect(throws: ImportError.formatMismatch(found: .postman, expected: .openAPI)) {
            try ImportFormatDetector.importDocument(#"{"name": "Dev", "values": [], "_postman_variable_scope": "environment"}"#, expecting: .openAPI)
        }
        guard case .collection(let result) = try document(#"{"info": {"name": "A"}, "item": []}"#.replacingOccurrences(of: "[]", with: #"[{"name": "P", "request": {"method": "GET", "url": "https://e.com"}}]"#)) else {
            Issue.record("Expected a collection")
            return
        }
        #expect(result.format == .postman)
        // Globals files are still rejected.
        #expect(throws: ImportError.self) {
            try ImportFormatDetector.importDocument(#"{"id": "1", "values": [], "_postman_variable_scope": "globals"}"#)
        }
    }

    @Test @MainActor func addingAnImportedEnvironmentIsOneUndoStep() {
        let fixture = CollectionFixture()
        let appState = fixture.appState
        let environment = WorkspaceEnvironment(name: "Imported", variables: [pair("host", "x")])

        fixture.perform {
            appState.addEnvironment(environment, to: fixture.workspaceId, actionName: "Import Postman Environment", undoWith: fixture.registrar)
        }
        #expect(appState.workspaces[0].environments.map(\.id) == [environment.id])
        #expect(appState.activeEnvironmentIds[fixture.workspaceId] == environment.id)
        #expect(fixture.undoManager.undoActionName == "Import Postman Environment")

        fixture.undoManager.undo()
        #expect(appState.workspaces[0].environments.isEmpty)
        #expect(appState.activeEnvironmentIds[fixture.workspaceId] == nil)

        fixture.undoManager.redo()
        #expect(appState.workspaces[0].environments.map(\.id) == [environment.id])
    }
}

/// The list of variables a request can use, for the request editor's Variables popover.
struct ResolverVariableListTests {
    @Test func listsEachNameOnceWithTheWinningLayerAndExpandedValue() {
        let resolver = VariableResolver(layers: [
            VariableResolver.Layer(scope: .environment("Staging"), variables: [pair("host", "staging.example")]),
            VariableResolver.Layer(scope: .workspace("Main"), variables: [
                pair("host", "localhost"),
                pair("baseUrl", "https://{{host}}"),
                pair("loop", "{{loop}}"),
                pair("off", "x", enabled: false)
            ]),
            VariableResolver.Layer(scope: .global, variables: [KeyValuePair(key: "token", secret: true, isValueMissing: true)])
        ])

        let variables = resolver.variables()

        #expect(variables.map(\.name) == ["baseUrl", "host", "loop", "token"])
        #expect(variables[0].value == "https://staging.example")
        #expect(variables[0].rawValue == "https://{{host}}")
        #expect(variables[1].scope == .environment("Staging"))
        #expect(variables[2].value == nil)
        #expect(variables[3].isLocked)
        #expect(variables[3].value == nil)
    }
}

/// Each variable knows where it's edited, so the Variables popover can open the right editor.
@MainActor
struct VariableLocationTests {
    @Test func variablesReportWhereTheyAreDefined() {
        let fixture = CollectionFixture()
        let appState = fixture.appState
        appState.globals.variables = [pair("g", "1")]
        appState.workspaces[0].variables = [pair("w", "1")]
        appState.workspaces[0].collections[0].variables = [pair("c", "1")]
        appState.workspaces[0].collections[0].items.updateFolder(fixture.innerFolderId, \.variables, to: [pair("f", "1")])
        let environmentId = appState.createEnvironment(in: fixture.workspaceId, variables: [pair("e", "1")])!

        let variables = appState.variableResolver(for: appState.requests[fixture.deepId]!).variables()
        let locations = Dictionary(uniqueKeysWithValues: variables.map { ($0.name, $0.location) })

        #expect(locations["f"] == .folder(fixture.innerFolderId))
        #expect(locations["e"] == .environment(workspaceId: fixture.workspaceId, environmentId: environmentId))
        #expect(locations["c"] == .collection(fixture.collectionId))
        #expect(locations["w"] == .workspace(fixture.workspaceId))
        #expect(locations["g"] == .global)
    }
}
